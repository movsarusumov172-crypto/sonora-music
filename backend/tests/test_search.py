import os
from typing import ClassVar

os.environ.setdefault("API_TOKEN", "test-secret")
os.environ.setdefault("DATABASE_URL", "sqlite:///./test_music.db")
os.environ.setdefault("PUBLIC_BASE_URL", "https://testserver")
os.environ.setdefault("SIGNING_SECRET", "test-separate-signing-secret")

import pytest
from fastapi.testclient import TestClient

from app import musicbrainz, providers, search_intent
from app.main import app


@pytest.fixture(autouse=True)
def reset_database(monkeypatch):
    from app.config import settings
    from app.database import Base, engine

    monkeypatch.setattr(settings, "use_x_accel", False)
    Base.metadata.drop_all(engine)
    Base.metadata.create_all(engine)
    yield
    Base.metadata.drop_all(engine)


@pytest.fixture
def client():
    return TestClient(app, headers={"Authorization": "Bearer test-secret"})


# --- Search Intent Resolver -------------------------------------------------


@pytest.mark.parametrize(
    ("query", "mode"),
    [
        ("drift phonk", "phonk"),
        ("brazilian funk 2026", "phonk"),
        ("artist remix", "remix"),
        ("artist mashup", "remix"),
        ("кавер песни", "remix"),
        ("song slowed reverb", "slowed"),
        ("песня замедленная", "slowed"),
        ("track sped up", "sped_up"),
        ("track nightcore", "sped_up"),
        ("artist official video", "videos"),
        ("концерт artist", "videos"),
        ("песня трек", "tracks"),
    ],
)
def test_resolver_detects_mode_from_query(query, mode):
    assert search_intent.detect_mode(query) == mode
    assert search_intent.resolve(query).mode == mode


def test_resolver_without_markers_keeps_all():
    intent = search_intent.resolve(" просто название ")

    assert intent.mode == "all"
    assert intent.detected_mode is None
    assert intent.youtube_query == "просто название"


def test_resolver_keeps_explicit_mode_over_query_markers():
    intent = search_intent.resolve("drift phonk", "remix")

    assert intent.mode == "remix"
    assert intent.detected_mode == "phonk"


def test_resolver_adds_mode_terms_without_duplicates():
    intent = search_intent.resolve("drift phonk", "phonk")

    assert intent.youtube_query == "drift phonk"
    assert intent.terms == ("phonk",)


def test_resolver_detects_language():
    assert search_intent.resolve("Кино").language == "ru"
    assert search_intent.resolve("Coldplay").language == "en"


def test_plan_always_has_wide_category_first():
    for mode in search_intent.SEARCH_MODES:
        plan = search_intent.MODE_PLAN[mode]
        assert plan[0][0] == search_intent.CATEGORY_WIDE


# --- YouTube-поиск ----------------------------------------------------------


class FakeResponse:
    def __init__(self, payload):
        self.payload = payload

    def raise_for_status(self):
        return None

    def json(self):
        return self.payload


class FakeClient:
    """Подмена httpx.Client: заранее заданные ответы YouTube."""

    requests: ClassVar[list[tuple[str, dict]]] = []
    search_items: ClassVar[list[dict]] = []
    durations: ClassVar[dict[str, str]] = {}

    def __init__(self, **kwargs):
        self.kwargs = kwargs

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def get(self, url, params=None, headers=None):
        FakeClient.requests.append((url, params or {}))
        if "search" in url:
            return FakeResponse(
                {
                    "items": FakeClient.search_items,
                    "pageInfo": {"totalResults": len(FakeClient.search_items)},
                }
            )
        video_ids = [item["id"]["videoId"] for item in FakeClient.search_items]
        durations = {video_id: "PT3M" for video_id in video_ids}
        durations.update(FakeClient.durations)
        return FakeResponse(
            {
                "items": [
                    {"id": key, "contentDetails": {"duration": value}}
                    for key, value in durations.items()
                ]
            }
        )


@pytest.fixture
def fake_youtube(monkeypatch):
    from app import youtube_music
    from app.config import settings

    FakeClient.requests = []
    FakeClient.search_items = []
    FakeClient.durations = {}
    monkeypatch.setattr(settings, "youtube_api_key", "test-key")
    monkeypatch.setattr(providers.httpx, "Client", FakeClient)
    monkeypatch.setattr(youtube_music, "search", lambda *args: ([], 0))
    return FakeClient


def snippet(title: str, channel: str = "Канал") -> dict:
    return {
        "title": title,
        "channelTitle": channel,
        "publishedAt": "2026-05-04T10:00:00Z",
        "thumbnails": {"high": {"url": "https://i.ytimg.com/vi/x/hqdefault.jpg"}},
    }


def test_wide_search_has_no_category_restriction(fake_youtube):
    fake_youtube.search_items = [{"id": {"videoId": "abc"}, "snippet": snippet("Песня")}]

    items, _ = providers.YouTubeProvider().search("песня", 10, 0)

    search_params = next(p for url, p in fake_youtube.requests if "search" in url)
    assert "videoCategoryId" not in search_params
    assert items[0]["source"] == "youtube"
    assert items[0]["search_category"] == "wide"


def test_music_category_used_when_wide_search_is_sparse(fake_youtube):
    fake_youtube.search_items = [{"id": {"videoId": "abc"}, "snippet": snippet("Песня")}]

    providers.YouTubeProvider().search("песня", 10, 0)

    searches = [p for url, p in fake_youtube.requests if "search" in url]
    assert len(searches) == 2
    assert "videoCategoryId" not in searches[0]
    assert searches[1]["videoCategoryId"] == "10"


def test_second_category_skipped_when_enough_results(fake_youtube):
    fake_youtube.search_items = [
        {"id": {"videoId": f"id{index}"}, "snippet": snippet(f"Песня {index}")}
        for index in range(10)
    ]

    providers.YouTubeProvider().search("песня", 10, 0)

    searches = [p for url, p in fake_youtube.requests if "search" in url]
    assert len(searches) == 1


def test_mode_terms_reach_youtube(fake_youtube):
    fake_youtube.search_items = [{"id": {"videoId": "abc"}, "snippet": snippet("Песня")}]

    providers.YouTubeProvider().search("drift", 5, 0, mode="phonk")

    search_params = next(p for url, p in fake_youtube.requests if "search" in url)
    assert search_params["q"] == "drift phonk"


def test_original_youtube_metadata_is_kept(fake_youtube):
    fake_youtube.search_items = [
        {
            "id": {"videoId": "abc"},
            "snippet": snippet("Песня &amp; Клип", "Канал &amp; Co"),
        }
    ]

    items, _ = providers.YouTubeProvider().search("песня", 5, 0)

    assert items[0]["title"] == "Песня & Клип"
    assert items[0]["channel"] == "Канал & Co"
    assert items[0]["published_at"] == "2026-05-04T10:00:00Z"
    assert items[0]["source_label"] == "YouTube"


def test_duration_is_filled(fake_youtube):
    fake_youtube.search_items = [{"id": {"videoId": "abc"}, "snippet": snippet("Песня")}]
    fake_youtube.durations = {"abc": "PT3M20S"}

    items, _ = providers.YouTubeProvider().search("песня", 5, 0)

    assert items[0]["duration_seconds"] == 200.0


def test_search_excludes_short_clips_and_explicit_shorts(fake_youtube):
    fake_youtube.search_items = [
        {"id": {"videoId": "short"}, "snippet": snippet("Песня")},
        {"id": {"videoId": "tagged"}, "snippet": snippet("Песня #shorts")},
        {"id": {"videoId": "long"}, "snippet": snippet("Полная песня")},
    ]
    fake_youtube.durations = {"short": "PT59S", "tagged": "PT2M", "long": "PT1M"}
    items, _ = providers.YouTubeProvider().search("песня", 10, 0)
    assert [item["source_id"] for item in items] == ["long"]


def test_no_copyright_inference_in_result(fake_youtube):
    fake_youtube.search_items = [
        {"id": {"videoId": "abc"}, "snippet": snippet("Песня", "Маленький канал")}
    ]

    items, _ = providers.YouTubeProvider().search("песня", 5, 0)

    assert "copyright" not in items[0]
    assert "copyright_status" not in items[0]


# --- MusicBrainz ------------------------------------------------------------


def test_musicbrainz_item_is_marked_as_catalog(monkeypatch):
    recording = {
        "id": "abc-123",
        "title": "Track",
        "length": 200000,
        "artist-credit": [{"name": "Artist", "joinphrase": " & "}, {"name": "Second"}],
        "releases": [{"title": "Album", "date": "2024-05-06"}],
    }
    monkeypatch.setattr(
        musicbrainz,
        "_fetch",
        lambda query, limit, offset: ([musicbrainz.recording_item(recording)], 1),
    )

    items, total = musicbrainz.search_recordings("track", 10, 0)

    assert total == 1
    assert items[0]["source"] == "musicbrainz"
    assert items[0]["source_label"] == "MusicBrainz"
    assert items[0]["can_import"] is False
    assert items[0]["album"] == "Album"
    assert items[0]["release_year"] == 2024
    assert items[0]["artist"] == "Artist & Second"


def test_musicbrainz_failure_does_not_break_search(monkeypatch):
    class BrokenClient:
        def __init__(self, **kwargs):
            pass

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def get(self, *args, **kwargs):
            raise musicbrainz.httpx.HTTPError("сеть недоступна")

    monkeypatch.setattr(musicbrainz.httpx, "Client", BrokenClient)
    monkeypatch.setattr(musicbrainz, "_cache", {})

    items, total = musicbrainz.search_recordings("track", 10, 0)

    assert items == []
    assert total == 0


# --- Эндпоинт /search --------------------------------------------------------


def test_search_rejects_unknown_mode(client):
    response = client.get("/api/v1/search", params={"q": "x", "search_mode": "unknown"})

    assert response.status_code == 422


def test_search_rejects_unknown_source(client):
    response = client.get("/api/v1/search", params={"q": "x", "source": "unknown"})

    assert response.status_code == 422


def test_search_passes_mode_to_provider(client, monkeypatch):
    captured = {}

    def fake_search(self, query, limit, offset, mode="all"):
        captured["mode"] = mode
        captured["query"] = query
        return [], 0

    monkeypatch.setattr("app.main.YouTubeProvider.search", fake_search)

    client.get("/api/v1/search", params={"q": "drift", "search_mode": "phonk"})

    assert captured["mode"] == "phonk"


def test_search_keeps_youtube_results_when_catalog_is_empty(client, monkeypatch):
    def fake_search(self, query, limit, offset, mode="all"):
        return (
            [
                {
                    "id": "youtube:abc",
                    "title": "Песня",
                    "artist": "Канал",
                    "duration_seconds": 200.0,
                    "artwork_url": None,
                    "source": "youtube",
                    "source_label": "YouTube",
                    "source_id": "abc",
                    "source_url": "https://www.youtube.com/watch?v=abc",
                    "track_id": None,
                    "available_locally": False,
                    "can_import": True,
                    "search_category": "wide",
                    "channel": "Канал",
                    "published_at": None,
                    "album": None,
                    "release_year": None,
                }
            ],
            1,
        )

    monkeypatch.setattr("app.main.YouTubeProvider.search", fake_search)
    monkeypatch.setattr(
        "app.main.musicbrainz.search_recordings", lambda query, limit, offset: ([], 0)
    )

    body = client.get("/api/v1/search", params={"q": "песня"}).json()

    assert len(body["items"]) == 1
    assert body["items"][0]["source"] == "youtube"


def test_search_musicbrainz_source_returns_only_catalog(client, monkeypatch):
    monkeypatch.setattr(
        "app.main.musicbrainz.search_recordings",
        lambda query, limit, offset: (
            [
                {
                    "id": "musicbrainz:abc",
                    "title": "Track",
                    "artist": "Artist",
                    "duration_seconds": 200.0,
                    "artwork_url": None,
                    "source": "musicbrainz",
                    "source_label": "MusicBrainz",
                    "source_id": "abc",
                    "source_url": "https://musicbrainz.org/recording/abc",
                    "track_id": None,
                    "available_locally": False,
                    "can_import": False,
                    "search_category": "catalog",
                    "channel": "Artist",
                    "published_at": None,
                    "album": "Album",
                    "release_year": 2024,
                }
            ],
            1,
        ),
    )

    body = client.get("/api/v1/search", params={"q": "track", "source": "musicbrainz"}).json()

    assert len(body["items"]) == 1
    assert body["items"][0]["source"] == "musicbrainz"
    assert body["items"][0]["can_import"] is False
