import html
from abc import ABC, abstractmethod

import httpx
from fastapi import HTTPException

from app.config import settings


class SearchProvider(ABC):
    @abstractmethod
    def search(self, query: str, limit: int, offset: int) -> tuple[list[dict], int]:
        pass


class YouTubeProvider(SearchProvider):
    def search(self, query: str, limit: int, offset: int) -> tuple[list[dict], int]:
        if not settings.youtube_api_key:
            raise HTTPException(503, "Ключ YouTube Data API не настроен")
        if offset > 500:
            raise HTTPException(422, "Слишком большое смещение для YouTube")
        params = {
            "part": "snippet",
            "type": "video",
            "q": query,
            "maxResults": 50,
            "key": settings.youtube_api_key,
        }
        videos = []
        total = 0
        try:
            with httpx.Client(timeout=10.0, follow_redirects=False) as client:
                while len(videos) < offset + limit:
                    response = client.get(
                        "https://www.googleapis.com/youtube/v3/search", params=params
                    )
                    response.raise_for_status()
                    result = response.json()
                    videos.extend(result["items"])
                    total = int(result["pageInfo"]["totalResults"])
                    token = result.get("nextPageToken")
                    if not token:
                        break
                    params["pageToken"] = token
        except (httpx.HTTPError, ValueError, KeyError, TypeError) as error:
            raise HTTPException(503, "Не удалось получить результаты YouTube") from error
        items = [
            youtube_item(video["id"]["videoId"], video["snippet"], None)
            for video in videos[offset : offset + limit]
        ]
        return items, total


def youtube_item(video_id: str, snippet: dict, duration_seconds: float | None) -> dict:
    """Видео YouTube в форме SearchResult.

    YouTube отдаёт названия с HTML-сущностями (`&#39;`, `&amp;`) — раскодируем их.
    """
    thumbnails = snippet.get("thumbnails", {})
    image = thumbnails.get("high") or thumbnails.get("default") or {}
    return {
        "id": f"youtube:{video_id}",
        "title": html.unescape(snippet["title"]),
        "artist": html.unescape(snippet["channelTitle"]),
        "duration_seconds": duration_seconds,
        "artwork_url": image.get("url"),
        "source": "youtube",
        "source_id": video_id,
        "source_url": f"https://www.youtube.com/watch?v={video_id}",
        "track_id": None,
        "available_locally": False,
        "can_import": True,
    }
