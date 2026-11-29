import os

os.environ.setdefault("API_TOKEN", "test-secret")
os.environ.setdefault("DATABASE_URL", "sqlite:///./test_music.db")
os.environ.setdefault("PUBLIC_BASE_URL", "https://testserver")
os.environ.setdefault("SIGNING_SECRET", "test-separate-signing-secret")

import time
from urllib.parse import urlsplit

import httpx
import pytest
from fastapi.testclient import TestClient

from app import youtube_audio
from app.main import app
from app.signing import signed_youtube_audio_url

VIDEO_ID = "abcdefghijk"


@pytest.fixture
def client():
    return TestClient(app, headers={"Authorization": "Bearer test-secret"})


@pytest.fixture(autouse=True)
def empty_cache():
    youtube_audio.clear_cache()
    yield
    youtube_audio.clear_cache()


def signed_path(video_id=VIDEO_ID):
    url, _ = signed_youtube_audio_url(video_id)
    parts = urlsplit(url)
    return f"{parts.path}?{parts.query}"


def fake_source(url="https://upstream.test/audio"):
    return youtube_audio.AudioSource(url=url, headers={"User-Agent": "yt"}, resolved_at=0.0)


def use_upstream(monkeypatch, handler):
    monkeypatch.setattr(
        youtube_audio,
        "upstream_client",
        lambda: httpx.AsyncClient(transport=httpx.MockTransport(handler)),
    )


def test_audio_link_is_signed_and_starts_preparing(client, monkeypatch):
    prepared = []
    monkeypatch.setattr(youtube_audio, "prefetch", lambda ids: prepared.extend(ids) or len(ids))

    response = client.post(f"/api/v1/youtube/{VIDEO_ID}/audio-link")

    assert response.status_code == 200
    stream_url = response.json()["stream_url"]
    assert f"/api/v1/youtube/{VIDEO_ID}/audio?exp=" in stream_url
    assert "&sig=" in stream_url
    assert prepared == [VIDEO_ID]


def test_audio_link_requires_token():
    response = TestClient(app).post(f"/api/v1/youtube/{VIDEO_ID}/audio-link")
    assert response.status_code == 401


def test_rejects_bad_video_id(client):
    assert client.post("/api/v1/youtube/bad id!/audio-link").status_code in (404, 422)
    assert client.post("/api/v1/youtube/short/audio-link").status_code == 422


def test_stream_requires_valid_signature():
    response = TestClient(app).get(f"/api/v1/youtube/{VIDEO_ID}/audio?exp=1&sig=wrong")
    assert response.status_code == 403


def test_stream_proxies_range_without_token(monkeypatch):
    monkeypatch.setattr(youtube_audio, "resolve", lambda video_id: fake_source())
    seen_headers = {}

    def handler(request):
        seen_headers.update(request.headers)
        return httpx.Response(
            206,
            headers={"content-range": "bytes 0-3/100", "content-length": "4"},
            content=b"m4a!",
        )

    use_upstream(monkeypatch, handler)
    response = TestClient(app).get(signed_path(), headers={"Range": "bytes=0-3"})

    assert response.status_code == 206
    assert response.content == b"m4a!"
    assert response.headers["content-range"] == "bytes 0-3/100"
    assert response.headers["accept-ranges"] == "bytes"
    assert response.headers["content-type"].startswith("audio/mp4")
    assert seen_headers["range"] == "bytes=0-3"
    assert seen_headers["user-agent"] == "yt"


def test_expired_upstream_link_is_fetched_again(monkeypatch):
    resolved = []
    monkeypatch.setattr(
        youtube_audio, "resolve", lambda video_id: resolved.append(video_id) or fake_source()
    )
    answers = iter([httpx.Response(403), httpx.Response(200, content=b"audio")])
    use_upstream(monkeypatch, lambda request: next(answers))

    response = TestClient(app).get(signed_path())

    assert response.status_code == 200
    assert response.content == b"audio"
    assert len(resolved) == 2, "протухшая ссылка должна запрашиваться заново один раз"


def test_upstream_failure_is_reported(monkeypatch):
    monkeypatch.setattr(youtube_audio, "resolve", lambda video_id: fake_source())
    use_upstream(monkeypatch, lambda request: httpx.Response(500))

    response = TestClient(app).get(signed_path())

    assert response.status_code == 502


def test_prefetch_validates_ids_and_schedules(client, monkeypatch):
    monkeypatch.setattr(youtube_audio, "prefetch", lambda ids: len(ids))

    accepted = client.post(
        "/api/v1/youtube/audio/prefetch", json={"video_ids": [VIDEO_ID, "zyxwvutsrqp"]}
    )
    rejected = client.post("/api/v1/youtube/audio/prefetch", json={"video_ids": ["../etc"]})

    assert accepted.status_code == 202
    assert accepted.json() == {"scheduled": 2}
    assert rejected.status_code == 422


def test_resolve_uses_cache_and_waits_for_running_resolve(monkeypatch):
    calls = []

    def extract(video_id):
        calls.append(video_id)
        time.sleep(0.05)
        return youtube_audio.AudioSource(
            url="https://upstream.test/audio", headers={}, resolved_at=time.monotonic()
        )

    monkeypatch.setattr(youtube_audio, "_extract", extract)
    from concurrent.futures import ThreadPoolExecutor

    with ThreadPoolExecutor(max_workers=3) as pool:
        results = list(pool.map(youtube_audio.resolve, [VIDEO_ID] * 3))

    assert calls == [VIDEO_ID], "одна и та же ссылка не должна запрашиваться трижды"
    assert all(result.url == "https://upstream.test/audio" for result in results)
    youtube_audio.resolve(VIDEO_ID)
    assert calls == [VIDEO_ID], "повторный запрос — из кеша"
