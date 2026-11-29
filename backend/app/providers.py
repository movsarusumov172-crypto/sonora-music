import html
import re
from abc import ABC, abstractmethod

import httpx
from fastapi import HTTPException

from app import search_intent
from app.config import settings

YOUTUBE_SEARCH_URL = "https://www.googleapis.com/youtube/v3/search"
YOUTUBE_VIDEOS_URL = "https://www.googleapis.com/youtube/v3/videos"
MUSIC_CATEGORY_ID = "10"
REQUEST_TIMEOUT_SECONDS = 10.0
#: YouTube отдаёт до 50 результатов за один вызов search.list.
MAX_RESULTS_PER_REQUEST = 50
_DURATION_PATTERN = re.compile(r"^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$")


class SearchProvider(ABC):
    @abstractmethod
    def search(self, query: str, limit: int, offset: int) -> tuple[list[dict], int]:
        pass


class YouTubeProvider(SearchProvider):
    """Поиск по полному видеокаталогу YouTube.

    Основная категория — широкая: без ограничения `videoCategoryId`, чтобы находились
    записи с маленьких каналов, неофициальные версии, phonk, slowed и уникальные видео.
    Музыкальная категория используется, только если широкая дала мало результатов:
    каждый вызов `search.list` стоит 100 единиц суточной квоты ключа.
    """

    def search(
        self, query: str, limit: int, offset: int, mode: str = "all"
    ) -> tuple[list[dict], int]:
        if not settings.youtube_api_key:
            raise HTTPException(503, "Ключ YouTube Data API не настроен")
        if offset > 500:
            raise HTTPException(422, "Слишком большое смещение для YouTube")
        intent = search_intent.resolve(query, mode)
        plan = search_intent.MODE_PLAN[intent.mode]

        primary_category, primary_terms = plan[0]
        primary_query = search_intent.build_query(intent.query, primary_terms)
        items, total = self._search_videos(primary_query, intent, primary_category, limit, offset)

        if len(plan) > 1 and len(items) < limit:
            secondary_category, secondary_terms = plan[1]
            secondary_query = search_intent.build_query(intent.query, secondary_terms)
            extra, extra_total = self._search_videos(
                secondary_query, intent, secondary_category, limit - len(items), 0
            )
            seen = {item["source_id"] for item in items}
            added = 0
            for item in extra:
                if item["source_id"] in seen:
                    continue
                seen.add(item["source_id"])
                items.append(item)
                added += 1
            total = total + max(0, extra_total - (len(extra) - added))
        return items, total

    def _search_videos(
        self,
        query: str,
        intent: search_intent.SearchIntent,
        category: str,
        limit: int,
        offset: int,
    ) -> tuple[list[dict], int]:
        """Одна категория поиска YouTube: `(позиции, всего)`."""
        params = {
            "part": "snippet",
            "type": "video",
            "q": query,
            "maxResults": MAX_RESULTS_PER_REQUEST,
            "key": settings.youtube_api_key,
            "relevanceLanguage": intent.language,
        }
        if category == search_intent.CATEGORY_MUSIC:
            params["videoCategoryId"] = MUSIC_CATEGORY_ID
        videos = []
        total = 0
        try:
            with httpx.Client(timeout=REQUEST_TIMEOUT_SECONDS, follow_redirects=False) as client:
                while len(videos) < offset + limit:
                    response = client.get(YOUTUBE_SEARCH_URL, params=params)
                    response.raise_for_status()
                    result = response.json()
                    videos.extend(result["items"])
                    total = int(result["pageInfo"]["totalResults"])
                    token = result.get("nextPageToken")
                    if not token:
                        break
                    params["pageToken"] = token
                page = videos[offset : offset + limit]
                durations = self._fetch_durations(client, page)
        except (httpx.HTTPError, ValueError, KeyError, TypeError) as error:
            raise HTTPException(503, "Не удалось получить результаты YouTube") from error

        items = [
            youtube_item(
                video["id"]["videoId"],
                video["snippet"],
                durations.get(video["id"]["videoId"]),
                category=category,
            )
            for video in page
        ]
        return items, total

    def _fetch_durations(self, client: httpx.Client, videos: list[dict]) -> dict[str, float]:
        """Длительности видео одним запросом: 1 единица квоты на 50 видео."""
        if not videos:
            return {}
        try:
            response = client.get(
                YOUTUBE_VIDEOS_URL,
                params={
                    "part": "contentDetails",
                    "id": ",".join(video["id"]["videoId"] for video in videos),
                    "key": settings.youtube_api_key,
                },
            )
            response.raise_for_status()
            payload = response.json()
        except (httpx.HTTPError, ValueError, KeyError, TypeError):
            # Длительность украшает результат, но без неё поиск всё равно состоялся.
            return {}

        durations: dict[str, float] = {}
        for video in payload.get("items", []):
            seconds = parse_iso_duration(video.get("contentDetails", {}).get("duration", ""))
            if seconds is not None:
                durations[video["id"]] = seconds
        return durations


def youtube_item(
    video_id: str,
    snippet: dict,
    duration_seconds: float | None,
    category: str = search_intent.CATEGORY_WIDE,
) -> dict:
    """Видео YouTube в форме SearchResult.

    Метаданные сохраняются как есть: название, канал и дата публикации. Никаких
    выводов об авторских правах: канал и популярность ничего не говорят о правах.
    """
    thumbnails = snippet.get("thumbnails", {})
    image = thumbnails.get("high") or thumbnails.get("default") or {}
    channel = html.unescape(snippet.get("channelTitle", ""))
    return {
        "id": f"youtube:{video_id}",
        "title": html.unescape(snippet["title"]),
        "artist": channel,
        "duration_seconds": duration_seconds,
        "artwork_url": image.get("url"),
        "source": "youtube",
        "source_label": "YouTube",
        "source_id": video_id,
        "source_url": f"https://www.youtube.com/watch?v={video_id}",
        "track_id": None,
        "available_locally": False,
        "can_import": True,
        "search_category": category,
        "channel": channel,
        "published_at": snippet.get("publishedAt"),
        "album": None,
        "release_year": None,
    }


def parse_iso_duration(value: str) -> float | None:
    """`PT1H2M3S` → 3723. Прямые эфиры (`P0D`) и непонятные значения — None."""
    match = _DURATION_PATTERN.match(value or "")
    if not match or not any(match.groups()):
        return None
    hours, minutes, seconds = (int(part) if part else 0 for part in match.groups())
    return float(hours * 3600 + minutes * 60 + seconds)
