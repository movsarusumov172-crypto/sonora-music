"""Чтение публичных плейлистов Deezer через его API."""

import json
import logging
import re
from urllib.parse import urljoin, urlsplit

import httpx
from fastapi import HTTPException
from redis import Redis
from redis.exceptions import RedisError

from app.config import settings

MAX_TRACKS = 200
PAGE_SIZE = 100
CACHE_SECONDS = 60 * 60
logger = logging.getLogger(__name__)
SHORT_HOSTS = {"deezer.page.link", "link.deezer.com"}
PLAYLIST_HOSTS = {"deezer.com", "www.deezer.com"}


def resolve_short_link(url: str) -> str:
    """Разворачивает только ссылки Deezer, проверяя каждый переход."""
    try:
        with httpx.Client(timeout=10, follow_redirects=False) as client:
            for _ in range(4):
                parts = urlsplit(url)
                host = (parts.hostname or "").lower()
                if (
                    parts.scheme != "https" or parts.username or parts.password
                    or parts.port not in (None, 443) or parts.fragment
                ):
                    break
                if host in PLAYLIST_HOSTS:
                    match = re.fullmatch(r"/(?:[a-z]{2}/)?playlist/([0-9]{1,20})/?", parts.path)
                    if match:
                        return match.group(1)
                    break
                if host not in SHORT_HOSTS:
                    break
                with client.stream("GET", url) as response:
                    if response.status_code not in (301, 302, 303, 307, 308):
                        break
                    location = response.headers.get("location")
                    if not location:
                        break
                    url = urljoin(url, location)
    except (httpx.HTTPError, ValueError) as error:
        raise HTTPException(503, "Не удалось открыть короткую ссылку Deezer") from error
    raise HTTPException(422, "Ссылка не ведёт на публичный плейлист Deezer")


def cached_playlist(playlist_id: str) -> dict:
    key = f"deezer:playlist:v1:{playlist_id}"
    redis = Redis.from_url(settings.redis_url, socket_connect_timeout=2, socket_timeout=2)
    try:
        cached = redis.get(key)
        if cached:
            data = json.loads(cached)
            if isinstance(data, dict):
                return data
            logger.warning("Некорректный формат кеша плейлиста Deezer")
    except (RedisError, ValueError, TypeError) as error:
        logger.warning("Кеш Deezer недоступен: %s", type(error).__name__)
    finally:
        redis.close()

    data = playlist(playlist_id)
    redis = Redis.from_url(settings.redis_url, socket_connect_timeout=2, socket_timeout=2)
    try:
        redis.setex(key, CACHE_SECONDS, json.dumps(data, ensure_ascii=False))
    except RedisError as error:
        logger.warning("Не удалось сохранить кеш Deezer: %s", type(error).__name__)
    finally:
        redis.close()
    return data


def playlist(playlist_id: str) -> dict:
    try:
        with httpx.Client(timeout=12, follow_redirects=False) as client:
            response = client.get(f"https://api.deezer.com/playlist/{playlist_id}")
            response.raise_for_status()
            data = response.json()
            if "error" in data:
                raise HTTPException(404, "Публичный плейлист Deezer не найден")
            total = int(data.get("nb_tracks", 0))
            tracks = []
            for offset in range(0, min(total, MAX_TRACKS), PAGE_SIZE):
                response = client.get(
                    f"https://api.deezer.com/playlist/{playlist_id}/tracks",
                    params={"limit": PAGE_SIZE, "index": offset},
                )
                response.raise_for_status()
                payload = response.json()
                if "error" in payload:
                    raise HTTPException(502, "Не удалось прочитать песни плейлиста Deezer")
                batch = payload["data"]
                if not isinstance(batch, list):
                    raise TypeError("Invalid track list")
                tracks.extend(batch[:MAX_TRACKS - len(tracks)])
                if len(batch) < PAGE_SIZE:
                    break
    except HTTPException:
        raise
    except (httpx.HTTPError, ValueError, KeyError, TypeError) as error:
        raise HTTPException(503, "Не удалось получить плейлист Deezer") from error

    items = []
    for position, track in enumerate(tracks):
        if not isinstance(track, dict):
            continue
        track_id, title = track.get("id"), track.get("title")
        artist = track.get("artist") or {}
        duration = track.get("duration")
        if not isinstance(track_id, int) or not isinstance(title, str) or not isinstance(artist, dict):
            continue
        if not isinstance(duration, (int, float)) or duration < 60:
            continue
        album = track.get("album") or {}
        if not isinstance(album, dict):
            album = {}
        name = artist.get("name") or "Неизвестный исполнитель"
        items.append({
            "id": f"deezer:{playlist_id}:{position}:{track_id}",
            "title": title, "artist": name, "duration_seconds": duration,
            "artwork_url": album.get("cover_medium"), "source": "deezer",
            "source_label": "Deezer", "source_id": str(track_id),
            "source_url": f"https://www.deezer.com/track/{track_id}",
            "track_id": None, "available_locally": False, "can_import": False,
            "search_category": "catalog", "channel": name, "published_at": None,
            "album": album.get("title"), "release_year": None,
        })
    creator = data.get("creator") or {}
    return {
        "id": playlist_id, "title": data.get("title") or "Плейлист Deezer",
        "channel": creator.get("name", "") if isinstance(creator, dict) else "",
        "artwork_url": data.get("picture_medium"), "total_count": total,
        "truncated": total > MAX_TRACKS, "items": items,
    }
