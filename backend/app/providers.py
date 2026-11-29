import html
import logging
import re
from abc import ABC, abstractmethod

import httpx
from fastapi import HTTPException

from app import search_intent
from app.config import settings

YOUTUBE_SEARCH_URL = "https://www.googleapis.com/youtube/v3/search"
YOUTUBE_VIDEOS_URL = "https://www.googleapis.com/youtube/v3/videos"
YOUTUBE_PLAYLISTS_URL = "https://www.googleapis.com/youtube/v3/playlists"
YOUTUBE_PLAYLIST_ITEMS_URL = "https://www.googleapis.com/youtube/v3/playlistItems"
MUSIC_CATEGORY_ID = "10"
REQUEST_TIMEOUT_SECONDS = 10.0
#: YouTube отдаёт до 50 результатов за один вызов search.list.
MAX_RESULTS_PER_REQUEST = 50
MAX_PLAYLIST_ITEMS = 200
MIN_MUSIC_DURATION_SECONDS = 60
_DURATION_PATTERN = re.compile(r"^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$")
_SHORTS_TITLE = re.compile(r"(?<!\w)(?:#shorts?\b|shorts\b|шортс\b)", re.IGNORECASE)
_SHORTS_TAG = re.compile(r"(?<!\w)#(?:shorts?|shortsvideo)\b", re.IGNORECASE)
logger = logging.getLogger(__name__)


def is_music_video(snippet: dict, duration: float | None) -> bool:
    """Исключает короткие записи и ролики с явной маркировкой Shorts."""
    if duration is None or duration < MIN_MUSIC_DURATION_SECONDS:
        return False
    title = str(snippet.get("title") or "")
    description = str(snippet.get("description") or "")
    return not (_SHORTS_TITLE.search(title) or _SHORTS_TAG.search(description))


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
        from app import youtube_music

        try:
            music_items, music_total = youtube_music.search(query, limit, offset, mode)
            if music_total or not settings.youtube_api_key:
                return music_items, music_total
        except youtube_music.MusicProviderError as error:
            logger.info("YouTube Music недоступен; используем YouTube Data API")
            if not settings.youtube_api_key:
                raise HTTPException(503, str(error)) from error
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

    def playlist(self, playlist_id: str) -> dict:
        """Возвращает публичные метаданные плейлиста и не более 200 видео."""
        from app import youtube_music

        try:
            return youtube_music.playlist(playlist_id)
        except youtube_music.MusicProviderError as error:
            logger.info("Плейлист YouTube Music недоступен; используем YouTube Data API")
            if not settings.youtube_api_key:
                raise HTTPException(503, str(error)) from error
        if not settings.youtube_api_key:
            raise HTTPException(503, "Ключ YouTube Data API не настроен")

        try:
            with httpx.Client(timeout=REQUEST_TIMEOUT_SECONDS, follow_redirects=False) as client:
                playlist_response = client.get(
                    YOUTUBE_PLAYLISTS_URL,
                    params={
                        "part": "snippet,contentDetails",
                        "id": playlist_id,
                        "key": settings.youtube_api_key,
                    },
                )
                playlist_response.raise_for_status()
                playlists = playlist_response.json().get("items", [])
                if not playlists:
                    raise HTTPException(404, "Публичный плейлист не найден")

                playlist = playlists[0]
                playlist_snippet = playlist.get("snippet", {})
                item_count = int(playlist.get("contentDetails", {}).get("itemCount", 0))
                playlist_items = self._fetch_playlist_items(client, playlist_id)
                videos = [
                    item
                    for item in playlist_items
                    if item.get("snippet", {}).get("resourceId", {}).get("videoId")
                ]
                video_ids = [
                    item["snippet"]["resourceId"]["videoId"] for item in videos
                ]
                video_details = self._fetch_video_details(client, video_ids)
        except HTTPException:
            raise
        except (httpx.HTTPError, ValueError, KeyError, TypeError) as error:
            raise HTTPException(503, "Не удалось получить плейлист YouTube") from error

        items = []
        for position, item in enumerate(videos):
            snippet = item["snippet"]
            video_id = snippet["resourceId"]["videoId"]
            details = video_details.get(video_id, {})
            video_snippet = details.get("snippet", snippet)
            duration = parse_iso_duration(
                details.get("contentDetails", {}).get("duration", "")
            )
            if not is_music_video(video_snippet, duration):
                continue
            result = youtube_item(video_id, video_snippet, duration)
            result["id"] = f"youtube:{playlist_id}:{position}:{video_id}"
            items.append(result)

        thumbnails = playlist_snippet.get("thumbnails", {})
        artwork = thumbnails.get("high") or thumbnails.get("default") or {}
        return {
            "id": playlist_id,
            "title": html.unescape(playlist_snippet.get("title", "Плейлист YouTube")),
            "channel": html.unescape(playlist_snippet.get("channelTitle", "")),
            "artwork_url": artwork.get("url"),
            "total_count": item_count,
            "truncated": item_count > len(playlist_items),
            "items": items,
        }

    def _fetch_playlist_items(self, client: httpx.Client, playlist_id: str) -> list[dict]:
        items = []
        params = {
            "part": "snippet",
            "playlistId": playlist_id,
            "maxResults": MAX_RESULTS_PER_REQUEST,
            "key": settings.youtube_api_key,
        }
        while len(items) < MAX_PLAYLIST_ITEMS:
            response = client.get(YOUTUBE_PLAYLIST_ITEMS_URL, params=params)
            response.raise_for_status()
            payload = response.json()
            remaining = MAX_PLAYLIST_ITEMS - len(items)
            items.extend(payload.get("items", [])[:remaining])
            page_token = payload.get("nextPageToken")
            if not page_token or not payload.get("items"):
                break
            params["pageToken"] = page_token
        return items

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
                page = videos[offset : offset + MAX_RESULTS_PER_REQUEST]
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
            if is_music_video(video["snippet"], durations.get(video["id"]["videoId"]))
        ]
        return items[:limit], total

    def _fetch_durations(self, client: httpx.Client, videos: list[dict]) -> dict[str, float]:
        """Длительности видео одним запросом: 1 единица квоты на 50 видео."""
        if not videos:
            return {}
        video_ids = [video["id"]["videoId"] for video in videos]
        details = self._fetch_video_details(client, video_ids)
        return {
            video_id: duration
            for video_id, item in details.items()
            if (
                duration := parse_iso_duration(
                    item.get("contentDetails", {}).get("duration", "")
                )
            )
            is not None
        }

    def _fetch_video_details(self, client: httpx.Client, video_ids: list[str]) -> dict[str, dict]:
        if not video_ids:
            return {}
        try:
            response = client.get(
                YOUTUBE_VIDEOS_URL,
                params={
                    "part": "snippet,contentDetails",
                    "id": ",".join(video_ids),
                    "key": settings.youtube_api_key,
                },
            )
            response.raise_for_status()
            payload = response.json()
        except (httpx.HTTPError, ValueError, KeyError, TypeError):
            # Основной результат остаётся полезным, даже если детали видео недоступны.
            return {}
        return {video["id"]: video for video in payload.get("items", []) if video.get("id")}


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
