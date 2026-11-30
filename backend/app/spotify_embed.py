"""Публичные сведения Spotify из страницы виджета; без токенов и обхода защиты."""

import json
from html.parser import HTMLParser

import httpx
from fastapi import HTTPException

MAX_HTML_BYTES = 2_000_000


class EmbedDataParser(HTMLParser):
    def __init__(self):
        super().__init__()
        self.reading = False
        self.parts = []

    def handle_starttag(self, tag, attrs):
        if tag == "script" and dict(attrs).get("id") == "__NEXT_DATA__":
            self.reading = True

    def handle_data(self, data):
        if self.reading:
            self.parts.append(data)

    def handle_endtag(self, tag):
        if tag == "script":
            self.reading = False


def playlist(playlist_id: str) -> dict:
    try:
        with httpx.Client(timeout=15, follow_redirects=False) as client, client.stream(
            "GET", f"https://open.spotify.com/embed/playlist/{playlist_id}",
            headers={"User-Agent": "Mozilla/5.0", "Accept": "text/html"},
        ) as response:
            response.raise_for_status()
            chunks = []
            size = 0
            for chunk in response.iter_bytes():
                size += len(chunk)
                if size > MAX_HTML_BYTES:
                    raise HTTPException(503, "Ответ Spotify слишком большой")
                chunks.append(chunk)
        parser = EmbedDataParser()
        parser.feed(b"".join(chunks).decode("utf-8"))
        data = json.loads("".join(parser.parts))
        entity = data["props"]["pageProps"]["state"]["data"]["entity"]
        tracks = entity["trackList"]
        if not isinstance(tracks, list):
            raise TypeError("Некорректный список")
    except (httpx.HTTPError, UnicodeError, ValueError, KeyError, TypeError) as error:
        raise HTTPException(503, "Не удалось прочитать публичный плейлист Spotify") from error

    items = []
    for position, track in enumerate(tracks):
        if not isinstance(track, dict) or track.get("entityType") != "track":
            continue
        title, artist = track.get("title"), track.get("subtitle")
        if not isinstance(title, str) or not title or not isinstance(artist, str) or not artist:
            continue
        duration = track.get("duration")
        if isinstance(duration, (int, float)) and duration < 60_000:
            continue
        items.append({
            "id": f"spotify:{playlist_id}:{position}", "title": title, "artist": artist,
            "duration_seconds": duration / 1000 if isinstance(duration, (int, float)) else None,
            "artwork_url": None, "source": "spotify", "source_id": str(position),
            "source_url": None, "track_id": None, "available_locally": False,
            "can_import": False, "source_label": "Spotify", "search_category": None,
            "channel": None, "published_at": None, "album": None, "release_year": None,
        })
    return {
        "id": playlist_id, "title": entity.get("title") or "Плейлист Spotify",
        "channel": entity.get("subtitle") or "Spotify", "artwork_url": None,
        "total_count": len(tracks), "truncated": True, "items": items,
    }

