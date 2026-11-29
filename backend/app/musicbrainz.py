"""MusicBrainz как дополнительный музыкальный каталог.

Каталог ничего не фильтрует и ничего не подменяет: результаты YouTube остаются
основным внешним источником, а записи MusicBrainz приходят отдельным блоком с явной
меткой источника.

MusicBrainz отвечает медленно и просит не чаще одного запроса в секунду, поэтому ответы
кешируются, а любая ошибка не ломает поиск: каталог просто молчит.
"""

import threading
import time
from dataclasses import dataclass

import httpx

MUSICBRAINZ_URL = "https://musicbrainz.org/ws/2/recording"
REQUEST_TIMEOUT_SECONDS = 8.0
CACHE_TTL_SECONDS = 10 * 60
DEFAULT_USER_AGENT = "Sonora/1.0 (personal music server)"

_cache: dict[str, tuple[float, list[dict], int]] = {}
_cache_lock = threading.Lock()


@dataclass(frozen=True)
class CatalogEntry:
    """Запись каталога в общем виде."""

    item: dict
    total: int


def user_agent() -> str:
    """User-Agent, который MusicBrainz требует у клиентов."""
    from app.config import settings

    return settings.musicbrainz_user_agent or DEFAULT_USER_AGENT


def search_recordings(query: str, limit: int, offset: int) -> tuple[list[dict], int]:
    """Записи каталога по запросу: `(позиции, всего)`."""
    if not query.strip():
        return [], 0
    key = f"{query.strip().lower()}|{limit}|{offset}"
    now = time.monotonic()
    with _cache_lock:
        cached = _cache.get(key)
        if cached and now - cached[0] < CACHE_TTL_SECONDS:
            return cached[1], cached[2]

    items, total = _fetch(query, limit, offset)
    with _cache_lock:
        _cache[key] = (now, items, total)
    return items, total


def clear_cache() -> None:
    with _cache_lock:
        _cache.clear()


def _fetch(query: str, limit: int, offset: int) -> tuple[list[dict], int]:
    params = {
        "query": query,
        "fmt": "json",
        "limit": max(1, min(limit, 100)),
        "offset": max(0, offset),
    }
    try:
        with httpx.Client(timeout=REQUEST_TIMEOUT_SECONDS, follow_redirects=False) as client:
            response = client.get(
                MUSICBRAINZ_URL,
                params=params,
                headers={"User-Agent": user_agent(), "Accept": "application/json"},
            )
            response.raise_for_status()
            payload = response.json()
    except (httpx.HTTPError, ValueError, KeyError, TypeError):
        # Каталог дополнительный: при ошибке поиск продолжается без его записей.
        return [], 0

    recordings = payload.get("recordings") or []
    total = int(payload.get("count") or len(recordings))
    items = [recording_item(recording) for recording in recordings]
    return items, total


def recording_item(recording: dict) -> dict:
    """Запись MusicBrainz в общем формате результата поиска."""
    recording_id = str(recording.get("id", ""))
    artist = artist_name(recording)
    release = first_release(recording)
    length = recording.get("length")
    return {
        "id": f"musicbrainz:{recording_id}",
        "title": str(recording.get("title", "")),
        "artist": artist,
        "duration_seconds": float(length) / 1000 if isinstance(length, int) else None,
        "artwork_url": None,
        "source": "musicbrainz",
        "source_label": "MusicBrainz",
        "source_id": recording_id,
        "source_url": f"https://musicbrainz.org/recording/{recording_id}" if recording_id else None,
        "track_id": None,
        "available_locally": False,
        # Запись каталога не является источником для импорта: скачивать нечего.
        "can_import": False,
        "search_category": "catalog",
        "channel": artist,
        "published_at": None,
        "album": release.get("title"),
        "release_year": release.get("year"),
    }


def artist_name(recording: dict) -> str:
    """Исполнитель из credit-строк MusicBrainz."""
    credits = recording.get("artist-credit") or []
    names = []
    for credit in credits:
        name = credit.get("name")
        if name:
            names.append(str(name))
        joinphrase = credit.get("joinphrase")
        if joinphrase:
            names.append(str(joinphrase))
    return "".join(names).strip() or "Неизвестный исполнитель"


def first_release(recording: dict) -> dict:
    """Первый релиз записи: название и год."""
    releases = recording.get("releases") or []
    if not releases:
        return {}
    release = releases[0]
    date = str(release.get("date") or "")
    year = int(date[:4]) if date[:4].isdigit() else None
    return {"title": release.get("title"), "year": year}
