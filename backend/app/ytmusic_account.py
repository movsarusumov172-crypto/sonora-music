"""Личный аккаунт YouTube Music: главная, миксы и плейлисты владельца сервера.

YouTube Music принимает только вход через cookie браузера: вход по коду Google
(OAuth) его внутренний API отклоняет с HTTP 400 (проверено 2026-11-30). Поэтому
сервер хранит заголовки браузера в файле с правами 600 и ходит с ними в
YouTube Music через ytmusicapi. У каждой копии сервера свой аккаунт и свой файл.
"""

import json
import logging
import os
import re
import threading
import time
from pathlib import Path

from fastapi import APIRouter, HTTPException, Response
from ytmusicapi import YTMusic
from ytmusicapi.helpers import get_authorization, sapisid_from_cookie

from app import youtube_music
from app.config import settings
from app.schemas import (
    YouTubeMusicAccountOut,
    YouTubeMusicCookieInput,
    YouTubeMusicHomeOut,
    YouTubePlaylistOut,
)
from app.search_intent import CATEGORY_MUSIC

logger = logging.getLogger(__name__)

API_PREFIX = "/api/v1/ytmusic"
ORIGIN = "https://music.youtube.com"
# ytmusicapi считает подпись запросов из этого cookie: без него вход не работает.
REQUIRED_COOKIE_NAME = "__Secure-3PAPISID"
# Так ytmusicapi сообщает об отказе YouTube: вход устарел или cookie чужой.
AUTH_REJECTED_MARKERS = ("HTTP 401", "HTTP 403")
LANGUAGE = "ru"
HOME_SHELVES_LIMIT = 12
HOME_CACHE_SECONDS = 30 * 60
PLAYLIST_LIMIT = 200
MIX_FALLBACK_LIMIT = 100
PLAYLIST_ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{2,80}$")
VIDEO_ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{11}$")
_DURATION_TEXT = re.compile(r"^(?:(\d+):)?(\d{1,2}):(\d{2})$")

router = APIRouter()
_home_cache: tuple[float, dict] | None = None
_home_lock = threading.Lock()


def auth_file() -> Path:
    """Файл входа лежит в хранилище этой копии сервера: у гостевой копии он свой."""
    return settings.storage_dir / "secrets" / "ytmusic-browser.json"


@router.get(API_PREFIX + "/account", response_model=YouTubeMusicAccountOut)
def account():
    return {"connected": auth_file().is_file()}


@router.put(API_PREFIX + "/account", response_model=YouTubeMusicAccountOut)
def connect(payload: YouTubeMusicCookieInput):
    """Сохраняет cookie, если YouTube Music с ним отвечает. Значение нигде не логируется."""
    cookie = payload.cookie.strip()
    if cookie.lower().startswith("cookie:"):
        cookie = cookie.split(":", 1)[1].strip()
    try:
        headers = _browser_headers(cookie)
    except (KeyError, ValueError) as error:
        raise HTTPException(
            422,
            f"В cookie нет {REQUIRED_COOKIE_NAME}: скопируйте строку cookie целиком "
            "из запроса music.youtube.com, войдя в аккаунт",
        ) from error
    try:
        # Главная открывается и без входа, поэтому проверяем именно аккаунт.
        _require_login(YTMusic(headers, language=LANGUAGE))
    except Exception as error:
        logger.warning("Проверка cookie YouTube Music не прошла: %s", type(error).__name__)
        if _is_auth_rejection(error):
            raise HTTPException(
                422, "YouTube Music не принял cookie: войдите заново и скопируйте его ещё раз"
            ) from error
        raise HTTPException(
            502, "YouTube Music не ответил при проверке cookie, попробуйте ещё раз позже"
        ) from error
    _write_private(auth_file(), json.dumps(headers, ensure_ascii=True))
    _clear_home_cache()
    return {"connected": True}


@router.delete(API_PREFIX + "/account", status_code=204)
def disconnect():
    auth_file().unlink(missing_ok=True)
    _clear_home_cache()
    return Response(status_code=204)


@router.get(API_PREFIX + "/home", response_model=YouTubeMusicHomeOut)
def home(refresh: bool = False):
    """Полки главной YouTube Music. Кешируются на 30 минут, `refresh=true` — заново."""
    global _home_cache
    with _home_lock:
        cached = _home_cache
    if not refresh and cached and time.monotonic() - cached[0] < HOME_CACHE_SECONDS:
        return cached[1]
    # Запрос к YouTube идёт без замка: он долгий, а подключение и отключение аккаунта
    # не должны его ждать. Два одновременных обновления просто сходят в YouTube дважды.
    raw_shelves = _call(_personal_home)
    result = {"shelves": [shelf for shelf in map(_shelf, enumerate(raw_shelves)) if shelf]}
    with _home_lock:
        _home_cache = (time.monotonic(), result)
    return result


@router.get(API_PREFIX + "/playlists/{playlist_id}", response_model=YouTubePlaylistOut)
def playlist(playlist_id: str):
    """Песни микса или плейлиста. Миксы, которые не открываются как плейлист, — через радио."""
    if not PLAYLIST_ID_PATTERN.fullmatch(playlist_id):
        raise HTTPException(422, "Некорректный идентификатор плейлиста YouTube Music")
    try:
        data = _call(lambda client: client.get_playlist(playlist_id, limit=PLAYLIST_LIMIT))
        rows = data.get("tracks") or []
        title = data.get("title") or "Микс"
        artwork = youtube_music.thumbnail(data.get("thumbnails"))
    except HTTPException as error:
        if error.status_code != 502:
            raise
        data = _call(
            lambda client: client.get_watch_playlist(
                playlistId=playlist_id, limit=MIX_FALLBACK_LIMIT
            )
        )
        rows = [_watch_row(row) for row in data.get("tracks") or []]
        title = "Микс"
        artwork = None
    items = []
    for position, row in enumerate(rows):
        item = youtube_music.music_item(row) if isinstance(row, dict) else None
        if item is not None:
            item["id"] = f"ytmusic:{playlist_id}:{position}:{item['source_id']}"
            items.append(item)
    return {
        "id": playlist_id,
        "title": title,
        "channel": "YouTube Music",
        "artwork_url": artwork or (items[0]["artwork_url"] if items else None),
        "total_count": len(items),
        "truncated": len(rows) >= PLAYLIST_LIMIT,
        "items": items,
    }


def _call(request):
    """Запрос к YouTube Music от имени владельца с понятными ошибками."""
    path = auth_file()
    if not path.is_file():
        raise HTTPException(409, "YouTube Music не подключён: вставьте cookie в настройках")
    try:
        client = YTMusic(str(path), language=LANGUAGE)
        return request(client)
    except Exception as error:
        # ytmusicapi бросает разные исключения: от разбора ответа до HTTP 401/403.
        logger.warning("Запрос к YouTube Music не удался: %s", type(error).__name__)
        if _is_auth_rejection(error):
            # 409, а не 502: запасной путь через радио не должен подменять устаревший вход.
            raise HTTPException(
                409, "Вход в YouTube Music устарел: вставьте новый cookie в настройках"
            ) from error
        raise HTTPException(
            502,
            "YouTube Music не ответил. Если ошибка повторяется, подключите аккаунт заново",
        ) from error


def _is_auth_rejection(error: Exception) -> bool:
    if isinstance(error, LoginLostError):
        return True
    text = str(error)
    return any(marker in text for marker in AUTH_REJECTED_MARKERS)


class LoginLostError(Exception):
    """YouTube Music отвечает, но уже без входа: Google аннулировал скопированный cookie."""


def _require_login(client: YTMusic) -> None:
    # Без входа YouTube не присылает меню аккаунта, и ytmusicapi падает на его разборе.
    try:
        account_name = client.get_account_info().get("accountName")
    except KeyError as error:
        raise LoginLostError from error
    if not account_name:
        raise LoginLostError


def _personal_home(client: YTMusic) -> list:
    """Главная только от имени аккаунта: общую главную вместо личной не показываем."""
    _require_login(client)
    return client.get_home(limit=HOME_SHELVES_LIMIT)


def _browser_headers(cookie: str) -> dict[str, str]:
    # По заголовку SAPISIDHASH ytmusicapi понимает, что это вход через браузер;
    # перед каждым запросом библиотека пересчитывает его из cookie сама.
    return {
        "accept": "*/*",
        "content-type": "application/json",
        "x-goog-authuser": "0",
        "x-origin": ORIGIN,
        "authorization": get_authorization(sapisid_from_cookie(cookie) + " " + ORIGIN),
        "cookie": cookie,
    }


def _write_private(path: Path, text: str) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temporary = path.with_suffix(".part")
    descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as file:
        file.write(text)
    os.replace(temporary, path)


def _clear_home_cache() -> None:
    global _home_cache
    with _home_lock:
        _home_cache = None


def _shelf(indexed: tuple[int, dict]) -> dict | None:
    """Полка главной: песни отдельно, миксы и плейлисты отдельно. Альбомы пока не берём."""
    index, raw = indexed
    if not isinstance(raw, dict):
        return None
    songs = []
    playlists = []
    # Одна песня дважды на полке дала бы два одинаковых id в списке приложения.
    seen_video_ids = set()
    for item in raw.get("contents") or []:
        if not isinstance(item, dict):
            continue
        if item.get("videoId"):
            song = _home_song(item)
            if song and song["source_id"] not in seen_video_ids:
                seen_video_ids.add(song["source_id"])
                songs.append(song)
        elif item.get("playlistId"):
            card = _playlist_card(item)
            if card:
                playlists.append(card)
    if not songs and not playlists:
        return None
    return {
        "id": f"shelf-{index}",
        "title": str(raw.get("title") or "YouTube Music"),
        "songs": songs,
        "playlists": playlists,
    }


def _home_song(item: dict) -> dict | None:
    """Песня с главной. Длительности YouTube Music здесь не присылает — плеер узнает её сам."""
    video_id = item.get("videoId")
    title = item.get("title")
    if not isinstance(video_id, str) or not VIDEO_ID_PATTERN.fullmatch(video_id):
        return None
    if not isinstance(title, str) or not title.strip():
        return None
    artist = _artists(item.get("artists")) or "Неизвестно"
    album = item.get("album")
    return {
        "id": f"youtube:{video_id}",
        "title": title,
        "artist": artist,
        "duration_seconds": None,
        "artwork_url": youtube_music.thumbnail(item.get("thumbnails")),
        "source": "youtube",
        "source_label": "YouTube Music",
        "source_id": video_id,
        "source_url": f"https://www.youtube.com/watch?v={video_id}",
        "track_id": None,
        "available_locally": False,
        "can_import": True,
        "search_category": CATEGORY_MUSIC,
        "channel": artist,
        "published_at": None,
        "album": album.get("name") if isinstance(album, dict) else None,
        "release_year": None,
    }


def _playlist_card(item: dict) -> dict | None:
    playlist_id = item.get("playlistId")
    title = item.get("title")
    if not isinstance(playlist_id, str) or not PLAYLIST_ID_PATTERN.fullmatch(playlist_id):
        return None
    if not isinstance(title, str) or not title.strip():
        return None
    subtitle = item.get("description") or _artists(item.get("artists")) or None
    return {
        "playlist_id": playlist_id,
        "title": title,
        "subtitle": str(subtitle) if subtitle else None,
        "artwork_url": youtube_music.thumbnail(item.get("thumbnails")),
    }


def _watch_row(row: dict) -> dict:
    """Песня из радио-микса в том же виде, что песня плейлиста."""
    if not isinstance(row, dict):
        return {}
    normalized = dict(row)
    normalized["thumbnails"] = row.get("thumbnail") or row.get("thumbnails")
    normalized["duration_seconds"] = _duration_from_text(row.get("length"))
    return normalized


def _duration_from_text(text: object) -> float | None:
    if not isinstance(text, str):
        return None
    match = _DURATION_TEXT.fullmatch(text.strip())
    if not match:
        return None
    hours, minutes, seconds = (int(part or 0) for part in match.groups())
    return float(hours * 3600 + minutes * 60 + seconds)


def _artists(entries: object) -> str:
    if not isinstance(entries, list):
        return ""
    names = [entry.get("name") for entry in entries if isinstance(entry, dict)]
    return ", ".join(name for name in names if isinstance(name, str) and name)
