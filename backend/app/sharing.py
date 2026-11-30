"""Публичные ссылки на плейлисты: веб-страница для друзей и данные для неё.

Ссылка открывает плейлист в обычном браузере без токена API. Доступ даёт только секрет
в адресе (`share_token`). Владелец может отключить ссылку — старый адрес перестаёт работать,
а следующая ссылка будет уже другой.
"""

import html
import re
import secrets
from pathlib import Path
from string import Template
from urllib.parse import urlsplit

from fastapi import APIRouter, Depends, HTTPException, Response
from fastapi.responses import HTMLResponse
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.config import settings
from app.database import get_db
from app.models import Playlist, PlaylistTrack, Track
from app.signing import signed_url

API_PREFIX = "/api/v1"
SHARED_API_PREFIX = API_PREFIX + "/shared/"
SHARE_PAGE_PREFIX = "/share/"
WEB_ASSETS_PREFIX = "/web/"
WEB_ASSETS_DIR = Path(__file__).parent / "web"
PAGE_TEMPLATE_PATH = Path(__file__).parent / "templates" / "share.html"
APP_NAME = "Sonora"

SHARE_TOKEN_BYTES = 16
SHARE_TOKEN_PATTERN = re.compile(r"^[A-Za-z0-9_-]{22}$")
# Страница не листает песни по частям. Лимит покрывает любой разумный плейлист и не даёт
# одним запросом подписать ссылки на всю медиатеку.
MAX_SHARED_TRACKS = 500

router = APIRouter()
DB = Depends(get_db)


def is_public_path(method: str, path: str) -> bool:
    """Адреса, которые открываются без токена: страница, её файлы и данные плейлиста."""
    if method not in ("GET", "HEAD"):
        return False
    return path.startswith((SHARED_API_PREFIX, SHARE_PAGE_PREFIX, WEB_ASSETS_PREFIX))


def share_url(playlist: Playlist) -> str | None:
    """Адрес страницы плейлиста или None, если открыть его по ссылке сейчас нельзя.

    Без HTTPS-адреса сервера ссылка у друга всё равно не откроется. Ошибку о настройке
    показывает `POST /share`; список плейлистов из-за неё ломаться не должен.
    """
    base = settings.public_base_url.rstrip("/")
    if playlist.share_token is None or not base.startswith("https://"):
        return None
    return f"{base}{SHARE_PAGE_PREFIX}{playlist.share_token}"


@router.post(API_PREFIX + "/playlists/{playlist_id}/share")
def share_playlist(playlist_id: str, db: Session = DB):
    """Включает ссылку. Повторный вызов возвращает ту же ссылку."""
    playlist = _get_playlist(db, playlist_id)
    # Адрес проверяем до записи: без него ссылку нельзя отдать.
    _public_base_url()
    if playlist.share_token is None:
        playlist.share_token = secrets.token_urlsafe(SHARE_TOKEN_BYTES)
        db.commit()
    return {"url": share_url(playlist)}


@router.delete(API_PREFIX + "/playlists/{playlist_id}/share", status_code=204)
def stop_sharing_playlist(playlist_id: str, db: Session = DB):
    playlist = _get_playlist(db, playlist_id)
    playlist.share_token = None
    db.commit()
    return Response(status_code=204)


@router.get(SHARED_API_PREFIX + "playlists/{token}")
def shared_playlist(token: str, response: Response, db: Session = DB):
    playlist = _find_shared_playlist(db, token)
    if playlist is None:
        raise HTTPException(404, "Плейлист не найден или ссылка отключена")
    tracks = db.scalars(
        _playlist_tracks_query(playlist.id)
        .order_by(PlaylistTrack.position)
        .limit(MAX_SHARED_TRACKS)
    ).all()
    # В ответе подписанные ссылки со сроком жизни: кешировать его нельзя.
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Robots-Tag"] = "noindex"
    return {
        "name": playlist.name,
        "track_count": _track_count(db, playlist.id),
        "tracks": [_shared_track(track) for track in tracks],
    }


# HEAD — для сервисов, которые проверяют ссылку перед превью.
@router.api_route(SHARE_PAGE_PREFIX + "{token}", methods=["GET", "HEAD"], include_in_schema=False)
def share_page(token: str, db: Session = DB):
    playlist = _find_shared_playlist(db, token)
    if playlist is None:
        return _render_page(
            title="Ссылка не работает",
            description="Плейлист удалён или владелец закрыл доступ.",
            image_url=None,
            status_code=404,
        )
    count = _track_count(db, playlist.id)
    first_artwork = db.scalar(
        _playlist_tracks_query(playlist.id)
        .where(Track.artwork_name.is_not(None))
        .order_by(PlaylistTrack.position)
        .limit(1)
    )
    return _render_page(
        title=playlist.name,
        description=f"Плейлист в {APP_NAME} · {russian_songs_count(count)}",
        image_url=signed_url("artwork", first_artwork.id)[0] if first_artwork else None,
        status_code=200,
    )


def russian_songs_count(count: int) -> str:
    """«1 песня», «3 песни», «11 песен»."""
    last_two = count % 100
    last = count % 10
    if last == 1 and last_two != 11:
        word = "песня"
    elif 2 <= last <= 4 and not 12 <= last_two <= 14:
        word = "песни"
    else:
        word = "песен"
    return f"{count} {word}"


def _public_base_url() -> str:
    base = settings.public_base_url.rstrip("/")
    if not base.startswith("https://"):
        raise HTTPException(503, "Не настроен публичный HTTPS адрес")
    return base


def _get_playlist(db: Session, playlist_id: str) -> Playlist:
    playlist = db.get(Playlist, playlist_id)
    if playlist is None:
        raise HTTPException(404, "Плейлист не найден")
    return playlist


def _find_shared_playlist(db: Session, token: str) -> Playlist | None:
    if not SHARE_TOKEN_PATTERN.match(token):
        return None
    return db.scalar(select(Playlist).where(Playlist.share_token == token))


def _playlist_tracks_query(playlist_id: str):
    return select(Track).join(PlaylistTrack).where(PlaylistTrack.playlist_id == playlist_id)


def _track_count(db: Session, playlist_id: str) -> int:
    return db.scalar(
        select(func.count())
        .select_from(PlaylistTrack)
        .where(PlaylistTrack.playlist_id == playlist_id)
    )


def _shared_track(track: Track) -> dict:
    """Только то, что нужно странице: без имён файлов, источников и прочих служебных полей."""
    return {
        "id": track.id,
        "title": track.title,
        "artist": track.artist,
        "duration_seconds": track.duration_seconds,
        "artwork_url": signed_url("artwork", track.id)[0] if track.artwork_name else None,
        "stream_url": signed_url("stream", track.id)[0],
    }


def _render_page(
    *, title: str, description: str, image_url: str | None, status_code: int
) -> HTMLResponse:
    image_meta = ""
    if image_url:
        image_meta = f'<meta property="og:image" content="{html.escape(image_url)}">'
    page = Template(PAGE_TEMPLATE_PATH.read_text(encoding="utf-8")).substitute(
        title=html.escape(title),
        description=html.escape(description),
        app_name=APP_NAME,
        image_meta=image_meta,
    )
    return HTMLResponse(page, status_code=status_code, headers=_page_headers())


def _page_headers() -> dict[str, str]:
    # Обложки и звук приходят по подписанным ссылкам с публичного адреса сервера; локально
    # он может отличаться от адреса страницы, поэтому разрешаем его явно.
    media_origin = "'self'"
    base = urlsplit(settings.public_base_url)
    if base.scheme == "https" and base.netloc:
        media_origin += f" https://{base.netloc}"
    policy = (
        "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; "
        f"img-src {media_origin}; media-src {media_origin}; "
        "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    )
    return {
        "Content-Security-Policy": policy,
        "X-Content-Type-Options": "nosniff",
        "Referrer-Policy": "no-referrer",
        "X-Robots-Tag": "noindex",
        "Cache-Control": "no-store",
    }
