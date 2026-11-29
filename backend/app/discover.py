"""Подборки YouTube для главной страницы приложения.

Личную ленту YouTube Data API не отдаёт, поэтому подборки — это поиск по музыкальной
категории YouTube с заранее заданными запросами. Порядок подборок на главной выбирает
приложение по истории прослушиваний пользователя.

В запросах есть слова «официальный клип» / «official music video»: без них YouTube отдаёт
часовые сборники и радио, а с ними — песни. Часовая длительность отсекается отдельно.

Каждый поиск стоит 100 единиц суточной квоты ключа, поэтому результаты кешируются.
"""

import logging
import threading
import time
from dataclasses import dataclass

import httpx
from fastapi import HTTPException

from app.config import settings
from app.providers import is_music_video, parse_iso_duration, youtube_item
from app.search_intent import CATEGORY_MUSIC

logger = logging.getLogger(__name__)

YOUTUBE_SEARCH_URL = "https://www.googleapis.com/youtube/v3/search"
YOUTUBE_VIDEOS_URL = "https://www.googleapis.com/youtube/v3/videos"
MUSIC_CATEGORY_ID = "10"
CACHE_TTL_SECONDS = 6 * 60 * 60
MAX_ITEMS_PER_CATEGORY = 50
# Часовые сборники («sad songs mix 1 hour») — не песни, в подборки их не берём.
MAX_SONG_DURATION_SECONDS = 12 * 60
REQUEST_TIMEOUT_SECONDS = 10.0


@dataclass(frozen=True)
class Category:
    id: str
    title: str
    language: str
    mood: str
    query: str
    region_code: str
    relevance_language: str


CATEGORIES = (
    Category(
        "miyagi",
        "Miyagi & Andy Panda",
        "ru",
        "hits",
        "Miyagi Andy Panda official",
        "RU",
        "ru",
    ),
    Category(
        "ru_hits", "Русские хиты", "ru", "hits",
        "современный русский рэп хиты официальный клип", "RU", "ru",
    ),
    Category(
        "foreign_hits",
        "Зарубежные хиты",
        "foreign",
        "hits",
        "top hits official music video",
        "US",
        "en",
    ),
    Category(
        "ru_sad",
        "Русские грустные",
        "ru",
        "sad",
        "грустные песни официальный клип",
        "RU",
        "ru",
    ),
    Category(
        "foreign_sad",
        "Зарубежные грустные",
        "foreign",
        "sad",
        "sad songs official video",
        "US",
        "en",
    ),
    Category(
        "ru_love",
        "Русские о любви",
        "ru",
        "love",
        "песни о любви официальный клип",
        "RU",
        "ru",
    ),
    Category(
        "foreign_love",
        "Зарубежные о любви",
        "foreign",
        "love",
        "love songs official video",
        "US",
        "en",
    ),
)
CATEGORIES_BY_ID = {category.id: category for category in CATEGORIES}
MUSIC_QUERIES = {
    "miyagi": "Miyagi Andy Panda",
    "ru_hits": "русский рэп хиты",
    "foreign_hits": "popular music hits",
    "ru_sad": "русский рэп грустные",
    "foreign_sad": "sad songs",
    "ru_love": "русские песни о любви",
    "foreign_love": "love songs",
}

_cache: dict[str, tuple[float, list[dict]]] = {}
_cache_lock = threading.Lock()


def category_out(category: Category) -> dict:
    return {
        "id": category.id,
        "title": category.title,
        "language": category.language,
        "mood": category.mood,
    }


def get_category(category_id: str) -> Category:
    category = CATEGORIES_BY_ID.get(category_id)
    if category is None:
        raise HTTPException(404, "Подборка не найдена")
    return category


def category_items(category: Category) -> list[dict]:
    """Песни подборки из кеша или, если кеш устарел, из YouTube."""
    now = time.monotonic()
    with _cache_lock:
        cached = _cache.get(category.id)
        if cached and now - cached[0] < CACHE_TTL_SECONDS:
            return cached[1]
    items = fetch_category_items(category)
    with _cache_lock:
        _cache[category.id] = (now, items)
    return items


def clear_cache() -> None:
    with _cache_lock:
        _cache.clear()


def fetch_category_items(category: Category) -> list[dict]:
    from app import youtube_music

    try:
        music_query = MUSIC_QUERIES.get(category.id, category.query)
        items, _ = youtube_music.search(music_query, MAX_ITEMS_PER_CATEGORY, 0)
        if category.id == "miyagi":
            items = [
                item for item in items
                if any(name in (item["title"] + " " + item["artist"]).casefold()
                       for name in ("miyagi", "мияги"))
                and not any(word in item["title"].casefold()
                            for word in ("snippet", "тизер", "teaser"))
            ]
        if items:
            return items
        if not settings.youtube_api_key:
            return []
    except youtube_music.MusicProviderError as error:
        logger.info("Подборка YouTube Music недоступна; используем YouTube Data API")
        if not settings.youtube_api_key:
            raise HTTPException(503, str(error)) from error
    if not settings.youtube_api_key:
        raise HTTPException(503, "Ключ YouTube Data API не настроен")
    search_params = {
        "part": "snippet",
        "type": "video",
        "videoCategoryId": MUSIC_CATEGORY_ID,
        "q": category.query,
        "regionCode": category.region_code,
        "relevanceLanguage": category.relevance_language,
        "maxResults": MAX_ITEMS_PER_CATEGORY,
        "key": settings.youtube_api_key,
    }
    try:
        with httpx.Client(timeout=REQUEST_TIMEOUT_SECONDS, follow_redirects=False) as client:
            search = client.get(YOUTUBE_SEARCH_URL, params=search_params)
            search.raise_for_status()
            videos = search.json()["items"]
            ids = [video["id"]["videoId"] for video in videos]
            durations = fetch_durations(client, ids)
    except (httpx.HTTPError, ValueError, KeyError, TypeError) as error:
        raise HTTPException(503, f"Не удалось получить подборку «{category.title}»") from error

    if category.id == "miyagi":
        videos = [
            video for video in videos
            if any(name in video["snippet"].get("title", "").casefold()
                   for name in ("miyagi", "мияги"))
            and not any(word in video["snippet"].get("title", "").casefold()
                        for word in ("snippet", "тизер", "teaser"))
        ]
    items = select_songs(videos, durations)
    return items


def select_songs(videos: list[dict], durations: dict[str, float]) -> list[dict]:
    """Оставляет песни: с известной длительностью и не длиннее лимита.

    Без длительности — прямой эфир, радио или недоступное видео: в подборке им не место.
    """
    items = []
    for video in videos:
        video_id = video["id"]["videoId"]
        duration = durations.get(video_id)
        if not is_music_video(video["snippet"], duration) or duration > MAX_SONG_DURATION_SECONDS:
            continue
        items.append(youtube_item(video_id, video["snippet"], duration, category=CATEGORY_MUSIC))
    return items


def fetch_durations(client: httpx.Client, video_ids: list[str]) -> dict[str, float]:
    """Длительности видео одним запросом (1 единица квоты на 50 видео)."""
    if not video_ids:
        return {}
    response = client.get(
        YOUTUBE_VIDEOS_URL,
        params={
            "part": "contentDetails",
            "id": ",".join(video_ids),
            "key": settings.youtube_api_key,
        },
    )
    response.raise_for_status()
    durations = {}
    for video in response.json()["items"]:
        seconds = parse_iso_duration(video["contentDetails"]["duration"])
        if seconds is not None:
            durations[video["id"]] = seconds
    return durations
