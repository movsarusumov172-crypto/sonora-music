"""Чтение публичных плейлистов Deezer через его API."""

import httpx
from fastapi import HTTPException

MAX_TRACKS = 200
PAGE_SIZE = 100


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
