import hashlib
import json
import logging
import re
import secrets
import uuid
from datetime import UTC, datetime
from pathlib import Path

from anyio import from_thread
from fastapi import Depends, FastAPI, File, Form, HTTPException, Query, Request, UploadFile
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
from fastapi.responses import FileResponse, JSONResponse, Response, StreamingResponse
from fastapi.staticfiles import StaticFiles
from redis import Redis
from redis.exceptions import RedisError
from rq import Queue
from sqlalchemy import delete, func, select, text
from sqlalchemy.orm import Session
from starlette.exceptions import HTTPException as StarletteHTTPException

from app import (
    audio_helper,
    audio_stats,
    deezer,
    discover,
    helper_imports,
    musicbrainz,
    related_artists,
    search_intent,
    sharing,
    spotify_embed,
    youtube_audio,
    ytmusic_account,
)
from app.config import settings
from app.database import get_db
from app.direct_import import ImportErrorDetail, validate_url
from app.media import available_bytes, ensure_storage
from app.models import History, ImportJob, Playlist, PlaylistTrack, State, Track
from app.providers import YouTubeProvider
from app.schemas import (
    DeezerLinkInput,
    DeezerLinkOut,
    HistoryInput,
    ImportInput,
    PlaybackInput,
    PlaylistInput,
    PlaylistOrder,
    QueueInput,
    SimilarArtistsOut,
    TrackInput,
    TrackUpdate,
    YouTubeAudioPrefetchInput,
    YouTubePlaylistOut,
)
from app.signing import signed_url, signed_youtube_audio_url, verify_signature
from app.storage_lock import serialize_storage

app = FastAPI(title="Personal Music API", version="0.1.0")
app.include_router(sharing.router)
app.include_router(ytmusic_account.router)
app.mount(
    sharing.WEB_ASSETS_PREFIX.rstrip("/"),
    StaticFiles(directory=sharing.WEB_ASSETS_DIR),
    name="web",
)
PREFIX = "/api/v1"
logger = logging.getLogger(__name__)
DB = Depends(get_db)
UPLOAD_FILE = File(...)
TITLE_FORM = Form(default=None, max_length=300)
ARTIST_FORM = Form(default=None, max_length=300)


@app.middleware("http")
async def authentication(request: Request, call_next):
    path = request.url.path
    # Поток, обложки и звук YouTube защищены подписью в адресе: AVPlayer не шлёт токен.
    is_media = request.method in ("GET", "HEAD") and (
        (path.startswith(PREFIX + "/tracks/") and path.rsplit("/", 1)[-1] in ("stream", "artwork"))
        or (path.startswith(PREFIX + "/youtube/") and path.endswith("/audio"))
    )
    # Страница «Поделиться» открывается у друзей в браузере: доступ даёт секрет в адресе.
    is_shared = sharing.is_public_path(request.method, path)
    if request.url.path == PREFIX + "/health" or is_media or is_shared:
        return await call_next(request)
    expected = settings.api_token
    header = request.headers.get("authorization", "")
    if not expected or not secrets.compare_digest(header, f"Bearer {expected}"):
        return JSONResponse(
            status_code=401,
            content={"code": "unauthorized", "message": "Требуется токен", "details": None},
        )
    return await call_next(request)


@app.exception_handler(StarletteHTTPException)
async def http_error(request: Request, error: StarletteHTTPException):
    codes = {
        400: "bad_request",
        401: "unauthorized",
        403: "forbidden",
        404: "not_found",
        409: "conflict",
        413: "upload_too_large",
        422: "invalid_input",
        429: "rate_limited",
        503: "service_unavailable",
        507: "insufficient_storage",
    }
    return JSONResponse(
        status_code=error.status_code,
        headers=error.headers,
        content={
            "code": codes.get(error.status_code, "http_error"),
            "message": str(error.detail),
            "details": None,
        },
    )


@app.exception_handler(RequestValidationError)
async def validation_error(request: Request, error: RequestValidationError):
    return JSONResponse(
        status_code=422,
        content={
            "code": "invalid_input",
            "message": "Некорректные данные",
            # В Pydantic v2 метода `json()` нет, а в ошибках лежат несериализуемые
            # значения — приводим их к JSON через кодировщик FastAPI.
            "details": {"errors": jsonable_encoder(error.errors())},
        },
    )


def get_track(db: Session, track_id: str) -> Track:
    track = db.get(Track, track_id)
    if track is None:
        raise HTTPException(404, "Трек не найден")
    return track


def utc_time(value: datetime) -> datetime:
    return value.replace(tzinfo=UTC) if value.tzinfo is None else value.astimezone(UTC)


def track_out(track: Track):
    return {
        "id": track.id,
        "title": track.title,
        "artist": track.artist,
        "album": track.album,
        "duration_seconds": track.duration_seconds,
        "artwork_url": signed_url("artwork", track.id)[0] if track.artwork_name else None,
        "stream_url": None,
        "source": track.source,
        "source_id": track.source_id,
        "bitrate_kbps": track.bitrate_kbps,
        "file_size_bytes": track.file_size_bytes,
        "is_favorite": track.is_favorite,
        "created_at": utc_time(track.created_at),
    }


def page(items, total, limit, offset):
    return {"items": items, "total": total, "limit": limit, "offset": offset}


@app.get(PREFIX + "/health")
def health(db: Session = DB):
    db.execute(select(1))
    return {"status": "ok"}


@app.get(PREFIX + "/tracks")
def tracks(
    q: str = "",
    limit: int = Query(50, ge=1, le=100),
    offset: int = Query(0, ge=0),
    db: Session = DB,
):
    query = select(Track)
    if q:
        query = query.where(Track.title.icontains(q) | Track.artist.icontains(q))
    total = db.scalar(select(func.count()).select_from(query.subquery()))
    rows = db.scalars(query.order_by(Track.created_at.desc()).offset(offset).limit(limit)).all()
    return page([track_out(row) for row in rows], total, limit, offset)


@app.get(PREFIX + "/tracks/{track_id}")
def track_detail(track_id: str, db: Session = DB):
    return track_out(get_track(db, track_id))


@app.patch(PREFIX + "/tracks/{track_id}")
def edit_track(track_id: str, payload: TrackUpdate, db: Session = DB):
    track = get_track(db, track_id)
    for key, value in payload.model_dump(exclude_unset=True).items():
        if key in ("title", "artist") and value is None:
            raise HTTPException(422, "Название и исполнитель обязательны")
        setattr(track, key, value)
    db.commit()
    return track_out(track)


@app.post(PREFIX + "/tracks/{track_id}/stream-link")
def stream_link(track_id: uuid.UUID, db: Session = DB):
    track = get_track(db, str(track_id))
    url, expiry = signed_url("stream", track.id)
    return {"stream_url": url, "expires_at": expiry}


@app.get(PREFIX + "/tracks/{track_id}/stream")
@app.head(PREFIX + "/tracks/{track_id}/stream")
def stream(track_id: uuid.UUID, exp: str | None = None, sig: str | None = None, db: Session = DB):
    verify_signature("stream", str(track_id), exp, sig)
    track_id = str(track_id)
    track = get_track(db, track_id)
    path = settings.storage_dir / "audio" / track.file_name
    if not path.is_file():
        raise HTTPException(404, "Аудиофайл отсутствует")
    if settings.use_x_accel:
        return Response(
            headers={
                "X-Accel-Redirect": f"/internal/audio/{track.file_name}",
                "Content-Type": track.mime_type,
            }
        )
    return FileResponse(path, media_type=track.mime_type)


@app.get(PREFIX + "/tracks/{track_id}/artwork")
def artwork(track_id: uuid.UUID, exp: str | None = None, sig: str | None = None, db: Session = DB):
    verify_signature("artwork", str(track_id), exp, sig)
    track = get_track(db, str(track_id))
    if not track.artwork_name:
        raise HTTPException(404, "Обложка отсутствует")
    path = settings.storage_dir / "artwork" / track.artwork_name
    if not path.is_file():
        raise HTTPException(404, "Обложка отсутствует")
    return FileResponse(path)


@app.post(PREFIX + "/uploads", status_code=202)
@serialize_storage
def upload(
    file: UploadFile = UPLOAD_FILE,
    title: str | None = TITLE_FORM,
    artist: str | None = ARTIST_FORM,
    db: Session = DB,
):
    ensure_storage()
    name = uuid.uuid4().hex + ".upload"
    path = settings.storage_dir / "temp" / name
    size = 0
    free_space = available_bytes()
    try:
        with path.open("xb") as destination:
            while chunk := file.file.read(1024 * 1024):
                size += len(chunk)
                if size > settings.max_upload_bytes:
                    raise HTTPException(413, "Файл превышает допустимый размер")
                if size > free_space:
                    raise HTTPException(507, "Недостаточно места для файла")
                destination.write(chunk)
        if size == 0:
            raise HTTPException(422, "Файл пуст")
        job = ImportJob(temp_name=name, title=title, artist=artist, source="upload")
        db.add(job)
        db.commit()
        db.refresh(job)
        try:
            Queue("audio", connection=Redis.from_url(settings.redis_url)).enqueue(
                "app.media.process_upload", job.id, job_timeout=1900
            )
        except RedisError:
            db.delete(job)
            db.commit()
            raise HTTPException(503, "Очередь обработки недоступна")
        return {
            "id": job.id,
            "status": job.status,
            "progress": job.progress,
            "track_id": job.track_id,
            "error": job.error,
        }
    except BaseException:
        path.unlink(missing_ok=True)
        raise
    finally:
        file.file.close()


@app.get(PREFIX + "/imports/{job_id}")
def import_status(job_id: str, db: Session = DB):
    job = db.get(ImportJob, job_id)
    if job is None:
        raise HTTPException(404, "Задача не найдена")
    return {
        "id": job.id,
        "status": job.status,
        "progress": job.progress,
        "track_id": job.track_id,
        "error": job.error,
    }


@app.get(PREFIX + "/favorites")
def favorites(limit: int = Query(50, ge=1, le=100), offset: int = Query(0, ge=0), db: Session = DB):
    query = select(Track).where(Track.is_favorite.is_(True))
    total = db.scalar(select(func.count()).select_from(query.subquery()))
    rows = db.scalars(query.order_by(Track.created_at.desc()).limit(limit).offset(offset)).all()
    return page([track_out(row) for row in rows], total, limit, offset)


@app.post(PREFIX + "/favorites/{track_id}", status_code=204)
def add_favorite(track_id: str, db: Session = DB):
    track = get_track(db, track_id)
    track.is_favorite = True
    db.commit()
    return Response(status_code=204)


@app.delete(PREFIX + "/favorites/{track_id}", status_code=204)
def remove_favorite(track_id: str, db: Session = DB):
    track = get_track(db, track_id)
    track.is_favorite = False
    db.commit()
    return Response(status_code=204)


@app.get(PREFIX + "/storage")
def storage(db: Session = DB):
    ensure_storage()
    used = sum(path.stat().st_size for path in settings.storage_dir.rglob("*") if path.is_file())
    count = db.scalar(select(func.count()).select_from(Track))
    return {
        "used_bytes": used,
        "limit_bytes": settings.storage_limit_bytes,
        "free_bytes": available_bytes(),
        "track_count": count,
    }


def get_playlist(db: Session, playlist_id: str):
    playlist = db.get(Playlist, playlist_id)
    if playlist is None:
        raise HTTPException(404, "Плейлист не найден")
    return playlist


def playlist_out(db: Session, playlist: Playlist):
    count = db.scalar(
        select(func.count())
        .select_from(PlaylistTrack)
        .where(PlaylistTrack.playlist_id == playlist.id)
    )
    return {
        "id": playlist.id,
        "name": playlist.name,
        "artwork_url": None,
        "track_count": count,
        "created_at": utc_time(playlist.created_at),
        "share_url": sharing.share_url(playlist),
    }


@app.get(PREFIX + "/playlists")
def playlists(limit: int = Query(50, ge=1, le=100), offset: int = Query(0, ge=0), db: Session = DB):
    total = db.scalar(select(func.count()).select_from(Playlist))
    rows = db.scalars(
        select(Playlist).order_by(Playlist.created_at.desc()).limit(limit).offset(offset)
    ).all()
    return page([playlist_out(db, row) for row in rows], total, limit, offset)


@app.post(PREFIX + "/playlists", status_code=201)
def create_playlist(payload: PlaylistInput, db: Session = DB):
    playlist = Playlist(name=payload.name)
    db.add(playlist)
    db.commit()
    return playlist_out(db, playlist)


@app.patch(PREFIX + "/playlists/{playlist_id}")
def rename_playlist(playlist_id: str, payload: PlaylistInput, db: Session = DB):
    playlist = get_playlist(db, playlist_id)
    playlist.name = payload.name
    db.commit()
    return playlist_out(db, playlist)


@app.delete(PREFIX + "/playlists/{playlist_id}", status_code=204)
def delete_playlist(playlist_id: str, db: Session = DB):
    db.delete(get_playlist(db, playlist_id))
    db.commit()
    return Response(status_code=204)


@app.get(PREFIX + "/playlists/{playlist_id}/tracks")
def playlist_tracks(
    playlist_id: str,
    limit: int = Query(50, ge=1, le=100),
    offset: int = Query(0, ge=0),
    db: Session = DB,
):
    get_playlist(db, playlist_id)
    query = select(Track).join(PlaylistTrack).where(PlaylistTrack.playlist_id == playlist_id)
    total = db.scalar(select(func.count()).select_from(query.subquery()))
    rows = db.scalars(query.order_by(PlaylistTrack.position).limit(limit).offset(offset)).all()
    return page([track_out(row) for row in rows], total, limit, offset)


@app.post(PREFIX + "/playlists/{playlist_id}/tracks", status_code=204)
def add_playlist_track(playlist_id: str, payload: TrackInput, db: Session = DB):
    get_playlist(db, playlist_id)
    track = get_track(db, str(payload.track_id))
    if db.get(PlaylistTrack, (playlist_id, track.id)):
        raise HTTPException(409, "Трек уже в плейлисте")
    position = db.scalar(
        select(func.max(PlaylistTrack.position)).where(PlaylistTrack.playlist_id == playlist_id)
    )
    db.add(PlaylistTrack(playlist_id=playlist_id, track_id=track.id, position=(position or 0) + 1))
    db.commit()
    return Response(status_code=204)


@app.delete(PREFIX + "/playlists/{playlist_id}/tracks/{track_id}", status_code=204)
def delete_playlist_track(playlist_id: str, track_id: str, db: Session = DB):
    entry = db.get(PlaylistTrack, (playlist_id, track_id))
    if entry is None:
        raise HTTPException(404, "Трек в плейлисте не найден")
    db.delete(entry)
    db.commit()
    return Response(status_code=204)


@app.post(PREFIX + "/history", status_code=201)
def add_history(payload: HistoryInput, db: Session = DB):
    track = get_track(db, str(payload.track_id))
    if payload.position_seconds > track.duration_seconds:
        raise HTTPException(422, "Позиция превышает длительность трека")
    event = History(
        track_id=track.id, position_seconds=payload.position_seconds, completed=payload.completed
    )
    db.add(event)
    db.commit()
    return {
        "id": event.id,
        "track": track_out(track),
        "played_at": utc_time(event.played_at),
        "position_seconds": event.position_seconds,
        "completed": event.completed,
    }


@app.get(PREFIX + "/history")
def history(limit: int = Query(50, ge=1, le=100), offset: int = Query(0, ge=0), db: Session = DB):
    total = db.scalar(select(func.count()).select_from(History))
    rows = db.scalars(
        select(History).order_by(History.played_at.desc()).limit(limit).offset(offset)
    ).all()
    return page(
        [
            {
                "id": row.id,
                "track": track_out(get_track(db, row.track_id)),
                "played_at": utc_time(row.played_at),
                "position_seconds": row.position_seconds,
                "completed": row.completed,
            }
            for row in rows
        ],
        total,
        limit,
        offset,
    )


def read_state(db: Session, key: str, default: dict):
    state = db.get(State, key)
    return json.loads(state.value) if state else default


def write_state(db: Session, key: str, value: dict):
    state = db.get(State, key)
    if state is None:
        state = State(key=key, value="")
        db.add(state)
    state.value = json.dumps(value)
    db.commit()
    return value


@app.get(PREFIX + "/queue")
def get_queue(db: Session = DB):
    return read_state(
        db,
        "queue",
        {"track_ids": [], "current_index": None, "shuffle": False, "repeat_mode": "off"},
    )


@app.put(PREFIX + "/queue")
def put_queue(payload: QueueInput, db: Session = DB):
    if payload.current_index is not None and payload.current_index >= len(payload.track_ids):
        raise HTTPException(422, "Индекс за пределами очереди")
    for track_id in payload.track_ids:
        get_track(db, str(track_id))
    return write_state(db, "queue", payload.model_dump(mode="json"))


@app.get(PREFIX + "/playback/state")
def get_playback(db: Session = DB):
    return read_state(
        db,
        "playback",
        {
            "track_id": None,
            "position_seconds": 0,
            "is_playing": False,
            "updated_at": datetime.now(UTC).isoformat(),
        },
    )


@app.put(PREFIX + "/playback/state")
def put_playback(payload: PlaybackInput, db: Session = DB):
    if payload.track_id:
        track = get_track(db, str(payload.track_id))
        if payload.position_seconds > track.duration_seconds:
            raise HTTPException(422, "Позиция превышает длительность трека")
    elif payload.position_seconds != 0 or payload.is_playing:
        raise HTTPException(
            422, "Без трека позиция должна быть нулевой, а воспроизведение остановлено"
        )
    value = payload.model_dump(mode="json")
    value["updated_at"] = datetime.now(UTC).isoformat()
    return write_state(db, "playback", value)


@app.put(PREFIX + "/playlists/{playlist_id}/tracks/order", status_code=204)
def reorder_playlist(playlist_id: str, payload: PlaylistOrder, db: Session = DB):
    get_playlist(db, playlist_id)
    entries = db.scalars(
        select(PlaylistTrack).where(PlaylistTrack.playlist_id == playlist_id).with_for_update()
    ).all()
    requested = [str(track_id) for track_id in payload.track_ids]
    if len(requested) != len(set(requested)) or set(requested) != {row.track_id for row in entries}:
        raise HTTPException(409, "Список треков плейлиста изменился")
    by_id = {row.track_id: row for row in entries}
    for index, track_id in enumerate(requested):
        by_id[track_id].position = -index - 1
    db.flush()
    for index, track_id in enumerate(requested):
        by_id[track_id].position = index + 1
    db.commit()
    return Response(status_code=204)


@app.get(PREFIX + "/search")
def search(
    q: str = Query(min_length=1, max_length=200),
    source: str = "all",
    search_mode: str = "all",
    limit: int = Query(50, ge=1, le=100),
    offset: int = Query(0, ge=0),
    db: Session = DB,
):
    """Поиск по медиатеке и внешним каталогам.

    Внешние источники идут блоками: сначала медиатека, потом полный видеокаталог YouTube,
    потом дополнительный каталог MusicBrainz. YouTube остаётся основным внешним
    источником, MusicBrainz только дополняет выдачу и ничего не фильтрует.
    """
    if source not in ("all", "library", "youtube", "musicbrainz"):
        raise HTTPException(422, "Неизвестный источник поиска")
    if search_mode not in search_intent.SEARCH_MODES:
        raise HTTPException(422, "Неизвестный режим поиска")

    want_library = source in ("all", "library")
    want_youtube = source in ("all", "youtube")
    want_catalog = source in ("all", "musicbrainz")

    local_total = 0
    rows = []
    if want_library:
        query = select(Track).where(Track.title.icontains(q) | Track.artist.icontains(q))
        local_total = db.scalar(select(func.count()).select_from(query.subquery()))
        if offset < local_total:
            rows = db.scalars(
                query.order_by(Track.created_at.desc()).offset(offset).limit(limit)
            ).all()
    items = [
        {
            "id": f"library:{row.id}",
            "title": row.title,
            "artist": row.artist,
            "duration_seconds": row.duration_seconds,
            "artwork_url": track_out(row)["artwork_url"],
            "source": "library",
            "source_label": "Медиатека",
            "source_id": row.id,
            "source_url": None,
            "track_id": row.id,
            "available_locally": True,
            "can_import": False,
            "search_category": "library",
            "channel": None,
            "published_at": None,
            "album": None,
            "release_year": None,
        }
        for row in rows
    ]
    if source == "library":
        return page(items, local_total, limit, offset)

    youtube_total = 0
    catalog_total = 0
    external_offset = max(0, offset - local_total)
    external_limit = limit - len(items)
    if want_youtube:
        if external_limit > 0:
            external, youtube_total = YouTubeProvider().search(
                q, external_limit, external_offset, mode=search_mode
            )
            items.extend(external)
        else:
            # Страницу целиком заняла медиатека: нужен только общий счётчик.
            _, youtube_total = YouTubeProvider().search(q, 1, 0, mode=search_mode)

    if want_catalog:
        catalog_offset = max(0, offset - local_total - youtube_total)
        remaining = limit - len(items)
        # Каталог запрашиваем, только когда до него дошла очередь: он не спешит.
        if remaining > 0 and (source == "musicbrainz" or catalog_offset > 0):
            catalog_items, catalog_total = musicbrainz.search_recordings(
                q, remaining, catalog_offset
            )
            items.extend(catalog_items)
    return page(items, local_total + youtube_total + catalog_total, limit, offset)


@app.get(PREFIX + "/discover/categories")
def discover_categories():
    items = [discover.category_out(category) for category in discover.CATEGORIES]
    return page(items, len(items), len(items), 0)


@app.get(PREFIX + "/youtube/playlists/{playlist_id}", response_model=YouTubePlaylistOut)
def youtube_playlist(playlist_id: str):
    if not re.fullmatch(r"[A-Za-z0-9_-]{10,80}", playlist_id):
        raise HTTPException(422, "Некорректный идентификатор плейлиста YouTube")
    return YouTubeProvider().playlist(playlist_id)


@app.get(PREFIX + "/spotify/playlists/{playlist_id}", response_model=YouTubePlaylistOut)
def spotify_playlist(playlist_id: str):
    if not re.fullmatch(r"[A-Za-z0-9]{22}", playlist_id):
        raise HTTPException(422, "Некорректный ID плейлиста Spotify")
    return spotify_embed.playlist(playlist_id)


@app.get(PREFIX + "/deezer/playlists/{playlist_id}", response_model=YouTubePlaylistOut)
def deezer_playlist(playlist_id: str):
    if not re.fullmatch(r"[0-9]{1,20}", playlist_id):
        raise HTTPException(422, "Некорректный идентификатор плейлиста Deezer")
    return deezer.cached_playlist(playlist_id)


@app.post(PREFIX + "/deezer/resolve", response_model=DeezerLinkOut)
def resolve_deezer_link(payload: DeezerLinkInput):
    return {"playlist_id": deezer.resolve_short_link(payload.url)}


@app.get(PREFIX + "/discover/categories/{category_id}/items")
def discover_category_items(
    category_id: str,
    limit: int = Query(50, ge=1, le=100),
    offset: int = Query(0, ge=0),
):
    category = discover.get_category(category_id)
    items = discover.category_items(category)
    return page(items[offset : offset + limit], len(items), limit, offset)


def _checked_video_id(video_id: str) -> str:
    if not youtube_audio.is_valid_video_id(video_id):
        raise HTTPException(422, "Некорректный идентификатор YouTube")
    return video_id


@app.post(PREFIX + "/youtube/{video_id}/audio-link")
def youtube_audio_link(video_id: str):
    """Подписанная ссылка на звук видео. Подготовка ссылки YouTube начинается сразу."""
    _checked_video_id(video_id)
    youtube_audio.prefetch([video_id])
    url, expires_at = signed_youtube_audio_url(video_id)
    return {"stream_url": url, "expires_at": expires_at}


@app.post(PREFIX + "/youtube/audio/prefetch", status_code=202)
def youtube_audio_prefetch(payload: YouTubeAudioPrefetchInput):
    """Заранее готовит звук песен, которые пользователь вот-вот откроет."""
    video_ids = [_checked_video_id(video_id) for video_id in payload.video_ids]
    return {"scheduled": youtube_audio.prefetch(video_ids)}


@app.get(PREFIX + "/youtube/audio/stats")
def youtube_audio_stats():
    """Счётчики yt-dlp и потоков звука — для панели в терминале домашнего ПК."""
    # Места для включённых песен и для подготовки заранее — вместе столько yt-dlp сразу.
    slots = youtube_audio.PLAYBACK_RESOLVE_SLOTS + youtube_audio.PREFETCH_WORKERS
    return audio_stats.snapshot(youtube_audio.waiting_count(), slots)


# Заголовки ответа googlevideo, которые нужны AVPlayer для перемотки и буферизации.
_PASSED_AUDIO_HEADERS = ("content-length", "content-range", "last-modified", "etag")


@app.get(PREFIX + "/youtube/{video_id}/audio")
@app.head(PREFIX + "/youtube/{video_id}/audio")
async def youtube_audio_stream(
    video_id: str,
    request: Request,
    exp: str | None = None,
    sig: str | None = None,
):
    """Звук видео YouTube потоком, с поддержкой Range.

    Сервер ничего не сохраняет: байты идут от YouTube к телефону по мере чтения.
    """
    _checked_video_id(video_id)
    verify_signature("ytaudio", video_id, exp, sig)
    upstream = await _open_audio(video_id, request)
    headers = {
        name: upstream.headers[name] for name in _PASSED_AUDIO_HEADERS if name in upstream.headers
    }
    headers["accept-ranges"] = "bytes"
    if request.method == "HEAD":
        await upstream.aclose()
        return Response(status_code=upstream.status_code, headers=headers, media_type="audio/mp4")

    async def body():
        audio_stats.stream_opened()
        try:
            async for chunk in upstream.aiter_bytes():
                audio_stats.stream_sent(len(chunk))
                yield chunk
        finally:
            audio_stats.stream_closed()
            # Закрываем только ответ: соединение с YouTube остаётся для следующих кусков.
            await upstream.aclose()

    return StreamingResponse(
        body(), status_code=upstream.status_code, headers=headers, media_type="audio/mp4"
    )


async def _open_audio(video_id: str, request: Request):
    """Звук с домашнего ПК, если он на связи, иначе — как раньше, с VPS."""
    if await audio_helper.is_available():
        try:
            return await audio_helper.open_stream(
                video_id, request.method, request.headers.get("range")
            )
        except (audio_helper.HelperUnavailable, audio_helper.HelperRefused) as error:
            logger.warning("Звук %s с ПК не получен, берём с VPS: %s", video_id, error)
    return await _open_youtube_audio(video_id, request)


async def _open_youtube_audio(video_id: str, request: Request):
    """Открывает поток от googlevideo. Протухшую ссылку один раз получаем заново."""
    for attempt in range(2):
        source = await youtube_audio.resolve_for_listener(video_id, request.is_disconnected)
        headers = dict(source.headers)
        # Звук отдаём как есть: со сжатием не совпала бы длина файла для перемотки.
        headers["Accept-Encoding"] = "identity"
        if "range" in request.headers:
            headers["Range"] = request.headers["range"]
        client = youtube_audio.upstream_client()
        upstream = await client.send(
            client.build_request(request.method, source.url, headers=headers), stream=True
        )
        if upstream.status_code in (200, 206):
            return upstream
        await upstream.aclose()
        if upstream.status_code == 416:
            raise HTTPException(416, "Запрошенный диапазон вне файла")
        youtube_audio.forget(video_id)
        if attempt == 0 and upstream.status_code in (403, 410):
            continue
        raise HTTPException(502, f"YouTube отказал в звуке (код {upstream.status_code})")
    raise HTTPException(502, "YouTube отказал в звуке")


@app.post(PREFIX + "/imports", status_code=202)
def import_from_provider(payload: ImportInput, db: Session = DB):
    if payload.source == "youtube":
        if not re.fullmatch(r"[A-Za-z0-9_-]{11}", payload.source_id):
            raise HTTPException(422, "Некорректный идентификатор YouTube")
    elif payload.source == "direct_url":
        try:
            validate_url(payload.source_id)
        except ImportErrorDetail as error:
            raise HTTPException(403, str(error)) from error
    else:
        raise HTTPException(403, "Источник импорта не поддерживается")
    if db.get_bind().dialect.name == "postgresql":
        digest = hashlib.sha256(payload.source_id.encode()).digest()
        lock_id = int.from_bytes(digest[:8], byteorder="big", signed=True)
        db.execute(text("SELECT pg_advisory_xact_lock(:lock_id)"), {"lock_id": lock_id})
    existing = db.scalars(
        select(ImportJob)
        .where(
            ImportJob.source == payload.source,
            ImportJob.source_id == payload.source_id,
            ImportJob.status.in_(["queued", "processing", "completed"]),
        )
        .order_by(ImportJob.created_at.desc())
    ).first()
    if existing:
        track = db.get(Track, existing.track_id) if existing.track_id else None
        if existing.status != "completed" or (
            track and (settings.storage_dir / "audio" / track.file_name).is_file()
        ):
            return {
                "id": existing.id,
                "status": existing.status,
                "progress": existing.progress,
                "track_id": existing.track_id,
                "error": existing.error,
            }
    job = ImportJob(
        temp_name=uuid.uuid4().hex + ".upload", source=payload.source, source_id=payload.source_id
    )
    db.add(job)
    db.commit()
    # Эндпоинт синхронный и работает в потоке: ПК проверяется и задача ставится
    # через цикл событий API, где живут соединения с ПК.
    if payload.source == "youtube" and from_thread.run(audio_helper.is_available):
        from_thread.run_sync(helper_imports.start, job.id, payload.source_id)
        return {
            "id": job.id,
            "status": job.status,
            "progress": job.progress,
            "track_id": job.track_id,
            "error": job.error,
        }
    try:
        Queue("audio", connection=Redis.from_url(settings.redis_url)).enqueue(
            "app.media.process_youtube" if job.source == "youtube" else "app.media.process_import",
            job.id, job_timeout=1900
        )
    except RedisError as error:
        db.delete(job)
        db.commit()
        raise HTTPException(503, "Очередь обработки недоступна") from error
    return {
        "id": job.id,
        "status": job.status,
        "progress": job.progress,
        "track_id": job.track_id,
        "error": job.error,
    }


@app.get(PREFIX + "/recommendations")
def recommendations(
    limit: int = Query(50, ge=1, le=100), offset: int = Query(0, ge=0), db: Session = DB
):
    plays = func.count(History.id).label("plays")
    query = (
        select(Track)
        .join(History)
        .group_by(Track.id)
        .order_by(plays.desc(), Track.created_at.desc())
    )
    total = db.scalar(select(func.count()).select_from(query.order_by(None).subquery()))
    rows = db.scalars(query.limit(limit).offset(offset)).all()
    return page([track_out(row) for row in rows], total, limit, offset)


@app.get(PREFIX + "/recommendations/similar-artists", response_model=SimilarArtistsOut)
def recommendations_similar_artists(
    artist: str = Query(min_length=2, max_length=100),
    title: str = Query(min_length=1, max_length=150),
):
    """Похожие исполнители по данным совместных прослушиваний ListenBrainz."""
    return {"artists": related_artists.similar_artists(artist.strip(), title.strip())}


@app.delete(PREFIX + "/tracks/{track_id}", status_code=204)
def delete_track(track_id: uuid.UUID, db: Session = DB):
    track = get_track(db, str(track_id))
    queue = read_state(
        db,
        "queue",
        {"track_ids": [], "current_index": None, "shuffle": False, "repeat_mode": "off"},
    )
    current_index = queue["current_index"]
    previous = queue["track_ids"]
    remaining = [item for item in previous if item != track.id]
    if current_index is not None:
        if previous[current_index] == track.id:
            queue["current_index"] = None
        else:
            queue["current_index"] = sum(item != track.id for item in previous[:current_index])
    queue["track_ids"] = remaining
    state = db.get(State, "queue")
    if state:
        state.value = json.dumps(queue)
    state = db.get(State, "playback")
    if state and json.loads(state.value).get("track_id") == track.id:
        state.value = json.dumps(
            {
                "track_id": None,
                "position_seconds": 0,
                "is_playing": False,
                "updated_at": datetime.now(UTC).isoformat(),
            }
        )
    db.execute(delete(PlaylistTrack).where(PlaylistTrack.track_id == track.id))
    db.execute(delete(History).where(History.track_id == track.id))
    for job in db.scalars(select(ImportJob).where(ImportJob.track_id == track.id)):
        job.track_id = None
        job.status = "failed"
        job.progress = None
        job.error = "Трек удалён из медиатеки"
    filename = track.file_name
    artwork_name = track.artwork_name
    db.delete(track)
    db.commit()
    for folder, name in (("audio", filename), ("artwork", artwork_name)):
        if name and name == Path(name).name:
            (settings.storage_dir / folder / name).unlink(missing_ok=True)
    return Response(status_code=204)
