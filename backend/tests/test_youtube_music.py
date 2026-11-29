from contextlib import contextmanager

import pytest
from fastapi import HTTPException

from app import youtube_music
from app.providers import YouTubeProvider


def row(video_id="abcdefghijk", title="Kosandra", duration=222):
    return {
        "videoId": video_id,
        "title": title,
        "duration_seconds": duration,
        "artists": [{"name": "Miyagi & Andy Panda"}],
        "album": {"name": "Kosandra"},
        "thumbnails": [{"url": "https://i.ytimg.com/example.jpg"}],
    }


class FakeMusic:
    def search(self, query, filter, limit):
        return [row(), row("lmnopqrstuv", "Short #shorts", 45)]

    def get_playlist(self, playlist_id, limit):
        return {
            "title": "Songs", "trackCount": 2, "author": {"name": "Owner"},
            "thumbnails": [], "tracks": [row(), row("lmnopqrstuv", "Short", 45)],
        }


@pytest.fixture(autouse=True)
def mock_client(monkeypatch):
    @contextmanager
    def fake_client():
        yield FakeMusic()

    youtube_music._cache.clear()
    monkeypatch.setattr(youtube_music, "make_client", fake_client)


def test_search_normalizes_music_metadata_and_filters_short():
    items, total = youtube_music.search("Miyagi", 10, 0)
    assert total == 1
    assert items[0]["title"] == "Kosandra"
    assert items[0]["artist"] == "Miyagi & Andy Panda"
    assert items[0]["album"] == "Kosandra"
    assert items[0]["duration_seconds"] == 222
    assert items[0]["source_id"] == "abcdefghijk"


def test_playlist_preserves_selection_ids_and_excludes_short_tracks():
    result = youtube_music.playlist("PL1234567890")
    assert result["channel"] == "Owner"
    assert result["total_count"] == 2
    assert [item["source_id"] for item in result["items"]] == ["abcdefghijk"]
    assert result["items"][0]["id"] == "youtube:PL1234567890:0:abcdefghijk"


def test_provider_uses_youtube_music_without_official_key(monkeypatch):
    from app.config import settings

    monkeypatch.setattr(settings, "youtube_api_key", "")
    items, _ = YouTubeProvider().search("Miyagi", 10, 0)
    assert items[0]["source_id"] == "abcdefghijk"


def test_discover_uses_music_metadata_for_artist_selection(monkeypatch):
    from app import discover
    from app.config import settings

    monkeypatch.setattr(settings, "youtube_api_key", "")
    items = discover.fetch_category_items(discover.get_category("miyagi"))
    assert [item["title"] for item in items] == ["Kosandra"]


def test_empty_music_search_without_official_key_returns_empty(monkeypatch):
    from app.config import settings

    monkeypatch.setattr(settings, "youtube_api_key", "")
    monkeypatch.setattr(youtube_music, "search", lambda *args: ([], 0))
    assert YouTubeProvider().search("missing", 10, 0) == ([], 0)


def test_provider_reports_failure_if_both_sources_unavailable(monkeypatch):
    from app.config import settings

    monkeypatch.setattr(settings, "youtube_api_key", "")
    def unavailable(*args):
        raise youtube_music.MusicProviderError("YouTube Music недоступен")

    monkeypatch.setattr(youtube_music, "search", unavailable)
    with pytest.raises(HTTPException) as error:
        YouTubeProvider().search("missing", 10, 0)
    assert error.value.status_code == 503
