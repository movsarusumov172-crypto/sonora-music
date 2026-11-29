import os

os.environ.setdefault("API_TOKEN", "test-secret")
os.environ.setdefault("DATABASE_URL", "sqlite:///./test_music.db")
os.environ.setdefault("PUBLIC_BASE_URL", "https://testserver")
os.environ.setdefault("SIGNING_SECRET", "test-separate-signing-secret")

import pytest
from fastapi.testclient import TestClient

from app import discover
from app.main import app


@pytest.fixture
def client():
    return TestClient(app, headers={"Authorization": "Bearer test-secret"})


@pytest.fixture(autouse=True)
def empty_cache():
    discover.clear_cache()
    yield
    discover.clear_cache()


def fake_items(count):
    return [
        {
            "id": f"youtube:video{index:06d}",
            "title": f"Song {index}",
            "artist": "Channel",
            "duration_seconds": 200.0,
            "artwork_url": None,
            "source": "youtube",
            "source_id": f"video{index:06d}",
            "source_url": None,
            "track_id": None,
            "available_locally": False,
            "can_import": True,
        }
        for index in range(count)
    ]


def test_lists_categories_with_language_and_mood(client):
    response = client.get("/api/v1/discover/categories")
    assert response.status_code == 200
    body = response.json()
    ids = [item["id"] for item in body["items"]]
    assert "ru_sad" in ids and "foreign_love" in ids
    assert body["total"] == len(ids)
    ru_sad = next(item for item in body["items"] if item["id"] == "ru_sad")
    assert ru_sad == {
        "id": "ru_sad",
        "title": "Русские грустные",
        "language": "ru",
        "mood": "sad",
    }


def test_category_items_are_cached_and_paginated(client, monkeypatch):
    calls = []

    def fetch(category):
        calls.append(category.id)
        return fake_items(10)

    monkeypatch.setattr(discover, "fetch_category_items", fetch)
    first = client.get("/api/v1/discover/categories/ru_hits/items?limit=4&offset=0")
    second = client.get("/api/v1/discover/categories/ru_hits/items?limit=4&offset=4")

    assert first.status_code == 200
    assert [item["title"] for item in first.json()["items"]] == [f"Song {i}" for i in range(4)]
    assert second.json()["items"][0]["title"] == "Song 4"
    assert first.json()["total"] == 10
    assert calls == ["ru_hits"], "второй запрос должен прийти из кеша"


def test_unknown_category_is_not_found(client):
    response = client.get("/api/v1/discover/categories/unknown/items")
    assert response.status_code == 404
    assert response.json()["code"] == "not_found"


def test_missing_api_key_is_reported(client, monkeypatch):
    from app import youtube_music
    from app.config import settings

    monkeypatch.setattr(settings, "youtube_api_key", "")
    def unavailable(*args):
        raise youtube_music.MusicProviderError("YouTube Music недоступен")

    monkeypatch.setattr(youtube_music, "search", unavailable)
    response = client.get("/api/v1/discover/categories/foreign_sad/items")
    assert response.status_code == 503


def test_requires_token():
    response = TestClient(app).get("/api/v1/discover/categories")
    assert response.status_code == 401


@pytest.mark.parametrize(
    ("value", "seconds"),
    [("PT3M20S", 200.0), ("PT1H2M3S", 3723.0), ("PT45S", 45.0), ("P0D", None), ("bad", None)],
)
def test_parses_youtube_durations(value, seconds):
    assert discover.parse_iso_duration(value) == seconds


def test_youtube_item_unescapes_html():
    from app.providers import youtube_item

    snippet = {"title": "Don&#39;t Stop &amp; Go", "channelTitle": "A&amp;B", "thumbnails": {}}
    item = youtube_item("abcdefghijk", snippet, 180.0)
    assert item["title"] == "Don't Stop & Go"
    assert item["artist"] == "A&B"
    assert item["duration_seconds"] == 180.0


def test_select_songs_keeps_only_videos_with_known_short_duration():
    videos = [
        {"id": {"videoId": "song"}, "snippet": {"title": "Song", "channelTitle": "A"}},
        {"id": {"videoId": "short"}, "snippet": {"title": "Short", "channelTitle": "B"}},
        {"id": {"videoId": "under"}, "snippet": {"title": "Quick", "channelTitle": "B"}},
        {"id": {"videoId": "shorts"}, "snippet": {"title": "Song #shorts", "channelTitle": "B"}},
        {"id": {"videoId": "mix"}, "snippet": {"title": "Mix", "channelTitle": "C"}},
        {"id": {"videoId": "gone"}, "snippet": {"title": "Gone", "channelTitle": "D"}},
    ]
    durations = {"song": 200.0, "short": 60.0, "under": 59.0, "shorts": 120.0, "mix": 3600.0}

    songs = discover.select_songs(videos, durations)

    assert [song["source_id"] for song in songs] == ["song", "short"]


def test_categories_use_queries_that_return_songs():
    for category in discover.CATEGORIES:
        assert "официальный клип" in category.query or "official" in category.query
        assert category.region_code in {"RU", "US"}
        assert category.relevance_language in {"ru", "en"}


def test_miyagi_category_filters_unrelated_results(monkeypatch):
    import httpx

    from app import youtube_music
    from app.config import settings

    monkeypatch.setattr(settings, "youtube_api_key", "test-key")
    monkeypatch.setattr(youtube_music, "search", lambda *args: ([], 0))

    def respond(request):
        if request.url.path.endswith("/search"):
            return httpx.Response(200, json={"items": [
                {"id": {"videoId": "abcdefghijk"},
                 "snippet": {"title": "Miyagi - Song", "channelTitle": "Hajime"}},
                {"id": {"videoId": "lmnopqrstuv"},
                 "snippet": {"title": "Unrelated song", "channelTitle": "Other"}},
                {"id": {"videoId": "12345678901"},
                 "snippet": {"title": "Miyagi - snippet", "channelTitle": "Hajime"}},
            ]})
        return httpx.Response(200, json={"items": [
            {"id": video_id, "contentDetails": {"duration": "PT3M"}}
            for video_id in ("abcdefghijk", "lmnopqrstuv", "12345678901")
        ]})

    transport = httpx.MockTransport(respond)
    original_client = httpx.Client
    monkeypatch.setattr(
        discover.httpx, "Client", lambda **kwargs: original_client(transport=transport, **kwargs)
    )
    results = discover.fetch_category_items(discover.get_category("miyagi"))
    assert [item["source_id"] for item in results] == ["abcdefghijk"]
