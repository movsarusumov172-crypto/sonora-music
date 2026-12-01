"""Поиск и публичные плейлисты через неофициальный клиент YouTube Music."""

import functools
import logging
import re
import threading
import time
from contextlib import contextmanager

import requests
from ytmusicapi import YTMusic
from ytmusicapi.exceptions import YTMusicError

from app.providers import MAX_PLAYLIST_ITEMS, is_music_video
from app.search_intent import CATEGORY_MUSIC, build_query, resolve

logger = logging.getLogger(__name__)
TIMEOUT_SECONDS = 10
SEARCH_LIMIT = 200
CACHE_SECONDS = 600
_cache: dict[tuple[str, str, int], tuple[float, list[dict]]] = {}
_lock = threading.Lock()
_VIDEO_ID = re.compile(r"^[A-Za-z0-9_-]{11}$")
# 544 px: хватает на плитку и на полноэкранный плеер при ~35–80 КБ на обложку.
MUSIC_ARTWORK_PIXELS = 544
_GOOGLE_IMAGE_SIZE = re.compile(r"=w\d+-h\d+")


class MusicProviderError(Exception):
    pass


@contextmanager
def make_client():
    with requests.Session() as session:
        session.request = functools.partial(session.request, timeout=TIMEOUT_SECONDS)
        yield YTMusic(requests_session=session, language="en")


def search(query: str, limit: int, offset: int, mode: str = "all") -> tuple[list[dict], int]:
    if offset >= SEARCH_LIMIT:
        return [], SEARCH_LIMIT
    intent = resolve(query, mode)
    requested = min(SEARCH_LIMIT, max(50, offset + limit))
    search_query = build_query(intent.query, intent.terms)
    kind = "videos" if intent.mode == "videos" else "songs"
    key = (search_query.casefold(), kind, requested)
    with _lock:
        cached = _cache.get(key)
    if cached and time.monotonic() - cached[0] < CACHE_SECONDS:
        items = cached[1]
    else:
        try:
            with make_client() as client:
                raw = client.search(search_query, filter=kind, limit=requested)
            items = [item for row in raw if (item := music_item(row)) is not None]
        except Exception as error:
            logger.warning("YouTube Music search failed: %s", type(error).__name__)
            raise MusicProviderError("Не удалось выполнить поиск YouTube Music") from error
        with _lock:
            if len(_cache) >= 128:
                _cache.pop(next(iter(_cache)))
            _cache[key] = (time.monotonic(), items)
    return items[offset : offset + limit], len(items)


def playlist(playlist_id: str) -> dict:
    try:
        with make_client() as client:
            data = client.get_playlist(playlist_id, limit=MAX_PLAYLIST_ITEMS)
        raw_tracks = data["tracks"]
        if not isinstance(raw_tracks, list):
            raise TypeError("Invalid playlist tracks")
        total = data.get("trackCount")
        total = total if isinstance(total, int) else len(raw_tracks)
        items = []
        for position, row in enumerate(raw_tracks[:MAX_PLAYLIST_ITEMS]):
            item = music_item(row)
            if item is not None:
                item["id"] = f"youtube:{playlist_id}:{position}:{item['source_id']}"
                items.append(item)
        author = data.get("author") or {}
        return {
            "id": playlist_id,
            "title": data.get("title") or "Плейлист YouTube",
            "channel": author.get("name", "") if isinstance(author, dict) else str(author),
            "artwork_url": thumbnail(data.get("thumbnails")),
            "total_count": total,
            "truncated": total > MAX_PLAYLIST_ITEMS,
            "items": items,
        }
    except Exception as error:
        logger.warning("YouTube Music playlist failed: %s", type(error).__name__)
        raise MusicProviderError("Не удалось прочитать плейлист YouTube Music") from error


def thumbnail(thumbnails: object) -> str | None:
    if not isinstance(thumbnails, list):
        return None
    for image in reversed(thumbnails):
        if isinstance(image, dict) and isinstance(image.get("url"), str):
            return larger_artwork(image["url"])
    return None


def larger_artwork(url: str) -> str:
    """Та же обложка в 544 px вместо 60–120 px из ответа YouTube Music.

    У картинок googleusercontent размер задаётся в самом адресе (`=w120-h120-…`),
    и сервер отдаёт любой размер: 120 px на экране iPhone выглядят мылом.
    """
    size = f"=w{MUSIC_ARTWORK_PIXELS}-h{MUSIC_ARTWORK_PIXELS}"
    return _GOOGLE_IMAGE_SIZE.sub(size, url, count=1)


def music_item(row: dict) -> dict | None:
    if not isinstance(row, dict) or row.get("isAvailable") is False:
        return None
    video_id = row.get("videoId")
    title = row.get("title")
    duration = row.get("duration_seconds")
    if not isinstance(video_id, str) or not _VIDEO_ID.fullmatch(video_id):
        return None
    if not isinstance(title, str) or not title.strip():
        return None
    if not isinstance(duration, (int, float)) or not is_music_video({"title": title}, duration):
        return None
    artist_entries = row.get("artists") or []
    artists = [item.get("name") for item in artist_entries if isinstance(item, dict)]
    artist = ", ".join(name for name in artists if isinstance(name, str) and name) or "Неизвестно"
    album = row.get("album")
    return {
        "id": f"youtube:{video_id}", "title": title, "artist": artist,
        "duration_seconds": float(duration), "artwork_url": thumbnail(row.get("thumbnails")),
        "source": "youtube", "source_label": "YouTube Music", "source_id": video_id,
        "source_url": f"https://www.youtube.com/watch?v={video_id}",
        "track_id": None, "available_locally": False, "can_import": True,
        "search_category": CATEGORY_MUSIC, "channel": artist, "published_at": None,
        "album": album.get("name") if isinstance(album, dict) else None, "release_year": None,
    }


def song_details(video_id: str) -> tuple[str | None, str | None]:
    """Название и исполнитель песни без запуска yt-dlp. Пустые — если YouTube не ответил."""
    try:
        with make_client() as client:
            details = client.get_song(video_id).get("videoDetails") or {}
    # ValueError: YouTube прислал страницу вместо JSON (например, при 429).
    except (requests.RequestException, YTMusicError, KeyError, TypeError, ValueError) as error:
        # Название не обязательно: без него песня возьмёт теги из файла.
        logger.warning("YouTube Music song details failed: %s", type(error).__name__)
        return None, None
    title = details.get("title")
    artist = details.get("author")
    return (
        title[:300] if isinstance(title, str) and title.strip() else None,
        artist[:300] if isinstance(artist, str) and artist.strip() else None,
    )
