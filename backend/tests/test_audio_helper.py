import os

os.environ.setdefault("API_TOKEN", "test-secret")
os.environ.setdefault("DATABASE_URL", "sqlite:///./test_music.db")
os.environ.setdefault("PUBLIC_BASE_URL", "https://testserver")
os.environ.setdefault("SIGNING_SECRET", "test-separate-signing-secret")

import asyncio
from urllib.parse import urlsplit

import httpx
import pytest
from fastapi.testclient import TestClient

from app import audio_helper, audio_stats, helper_imports, youtube_audio
from app.config import settings
from app.database import Base, Session, engine
from app.main import app
from app.models import ImportJob
from app.signing import signed_youtube_audio_url

VIDEO_ID = "abcdefghijk"
HELPER_LINK = f"https://192.168.0.57:58001/api/v1/youtube/{VIDEO_ID}/audio?exp=9&sig=pc"


@pytest.fixture(autouse=True)
def clean_state(monkeypatch):
    monkeypatch.setattr(settings, "audio_helper_url", "https://sonora-pc:18090")
    monkeypatch.setattr(settings, "audio_helper_token", "helper-secret")
    audio_helper.reset()
    youtube_audio.clear_cache()
    audio_stats.reset()
    Base.metadata.drop_all(engine)
    Base.metadata.create_all(engine)
    yield
    audio_helper.reset()
    Base.metadata.drop_all(engine)


@pytest.fixture
def client():
    return TestClient(app, headers={"Authorization": "Bearer test-secret"})


def use_helper(monkeypatch, handler):
    """Подменяет туннель к ПК: запросы VPS к помощнику уходят в `handler`."""
    monkeypatch.setattr(
        audio_helper,
        "_http",
        lambda: httpx.AsyncClient(
            base_url=settings.audio_helper_url, transport=httpx.MockTransport(handler)
        ),
    )


def helper_handler(audio=b"from-pc", calls=None):
    """ПК, который отвечает на проверку, выдаёт ссылку и отдаёт звук по кускам."""

    def handler(request):
        if calls is not None:
            calls.append(request.url.path)
        if request.url.path.endswith("/prefetch"):
            return httpx.Response(202, json={"scheduled": 0})
        if request.url.path.endswith("/audio-link"):
            return httpx.Response(
                200, json={"stream_url": HELPER_LINK, "expires_at": "2099-01-01T00:00:00+00:00"}
            )
        first, last = request.headers["range"].removeprefix("bytes=").split("-")
        piece = audio[int(first) : int(last) + 1]
        content_range = f"bytes {first}-{int(first) + len(piece) - 1}/{len(audio)}"
        return httpx.Response(206, headers={"content-range": content_range}, content=piece)

    return handler


def signed_path():
    url, _ = signed_youtube_audio_url(VIDEO_ID)
    parts = urlsplit(url)
    return f"{parts.path}?{parts.query}"


def test_stream_comes_from_pc_when_it_answers(monkeypatch):
    use_helper(monkeypatch, helper_handler(b"from-pc"))
    monkeypatch.setattr(youtube_audio, "resolve", lambda video_id: pytest.fail("VPS не нужен"))

    response = TestClient(app).get(signed_path(), headers={"Range": "bytes=0-6"})

    assert response.status_code == 206
    assert response.content == b"from-pc"


def test_stream_falls_back_to_vps_when_pc_is_off(monkeypatch):
    def offline(request):
        raise httpx.ConnectError("туннель закрыт")

    use_helper(monkeypatch, offline)
    source = youtube_audio.AudioSource(url="https://upstream.test/a", headers={}, resolved_at=0)
    monkeypatch.setattr(youtube_audio, "resolve", lambda video_id: source)
    monkeypatch.setattr(
        youtube_audio,
        "upstream_client",
        lambda: httpx.AsyncClient(
            transport=httpx.MockTransport(lambda request: httpx.Response(200, content=b"vps"))
        ),
    )

    response = TestClient(app).get(signed_path())

    assert response.status_code == 200
    assert response.content == b"vps"


def test_failed_pc_is_not_asked_again_for_a_while(monkeypatch):
    calls = []

    def offline(request):
        calls.append(request.url.path)
        raise httpx.ConnectError("туннель закрыт")

    use_helper(monkeypatch, offline)

    assert asyncio.run(audio_helper.is_available()) is False
    assert asyncio.run(audio_helper.is_available()) is False
    assert len(calls) == 1, "после сбоя ПК пропускается без новой проверки"


def test_without_helper_settings_pc_is_never_asked(monkeypatch):
    monkeypatch.setattr(settings, "audio_helper_url", "")
    use_helper(monkeypatch, lambda request: pytest.fail("ПК не настроен"))

    assert asyncio.run(audio_helper.is_available()) is False


def test_download_takes_the_song_in_pieces(monkeypatch, tmp_path):
    audio = bytes(range(256)) * 10
    monkeypatch.setattr(audio_helper, "DOWNLOAD_CHUNK_BYTES", 1000)
    use_helper(monkeypatch, helper_handler(audio))
    target = tmp_path / "song.m4a"

    size = asyncio.run(audio_helper.download(VIDEO_ID, target, max_bytes=10_000))

    assert size == len(audio)
    assert target.read_bytes() == audio


def test_download_refuses_file_over_the_limit(monkeypatch, tmp_path):
    use_helper(monkeypatch, helper_handler(b"x" * 500))

    with pytest.raises(audio_helper.HelperRefused):
        asyncio.run(audio_helper.download(VIDEO_ID, tmp_path / "song.m4a", max_bytes=100))


def test_youtube_import_goes_to_pc_when_it_answers(client, monkeypatch):
    use_helper(monkeypatch, helper_handler())
    started = []
    monkeypatch.setattr(helper_imports, "start", lambda *args: started.append(args))
    monkeypatch.setattr("app.main.Queue.enqueue", lambda *args, **kwargs: pytest.fail("не VPS"))

    response = client.post("/api/v1/imports", json={"source": "youtube", "source_id": VIDEO_ID})

    assert response.status_code == 202
    assert started == [(response.json()["id"], VIDEO_ID)]


def test_pc_import_hands_file_to_worker(monkeypatch, tmp_path):
    monkeypatch.setattr(settings, "storage_dir", tmp_path)
    (tmp_path / "temp").mkdir()
    use_helper(monkeypatch, helper_handler(b"song-bytes"))
    monkeypatch.setattr(helper_imports.youtube_music, "song_details", lambda _: ("Song", "Band"))
    queued = []
    monkeypatch.setattr(helper_imports, "_enqueue", lambda *args: queued.append(args))
    with Session() as db:
        job = ImportJob(temp_name="job.upload", source="youtube", source_id=VIDEO_ID)
        db.add(job)
        db.commit()
        job_id = job.id

    asyncio.run(helper_imports._run(job_id, VIDEO_ID))

    assert queued == [(job_id, "app.media.process_upload")]
    assert (tmp_path / "temp" / "job.upload").read_bytes() == b"song-bytes"
    with Session() as db:
        job = db.get(ImportJob, job_id)
        assert (job.status, job.title, job.artist) == ("processing", "Song", "Band")


def test_pc_import_falls_back_to_vps_download(monkeypatch, tmp_path):
    monkeypatch.setattr(settings, "storage_dir", tmp_path)
    (tmp_path / "temp").mkdir()

    def offline(request):
        raise httpx.ConnectError("туннель закрыт")

    use_helper(monkeypatch, offline)
    queued = []
    monkeypatch.setattr(helper_imports, "_enqueue", lambda *args: queued.append(args))
    with Session() as db:
        job = ImportJob(temp_name="job.upload", source="youtube", source_id=VIDEO_ID)
        db.add(job)
        db.commit()
        job_id = job.id

    asyncio.run(helper_imports._run(job_id, VIDEO_ID))

    assert queued == [(job_id, "app.media.process_youtube")]
    assert not (tmp_path / "temp" / "job.upload").exists()


def test_stats_count_resolves_and_need_token(client):
    started = audio_stats.resolve_started()
    audio_stats.resolve_finished(started, succeeded=True)
    audio_stats.resolve_finished(audio_stats.resolve_started(), succeeded=False)

    stats = client.get("/api/v1/youtube/audio/stats").json()

    assert (stats["resolved"], stats["failed"], stats["resolving"]) == (1, 1, 0)
    assert stats["resolve_seconds"]["min"] is not None
    assert TestClient(app).get("/api/v1/youtube/audio/stats").status_code == 401


def test_missing_pc_certificate_means_vps_not_errors(monkeypatch, tmp_path):
    monkeypatch.setattr(settings, "audio_helper_ca_file", str(tmp_path / "нет-такого.pem"))

    assert asyncio.run(audio_helper.is_available()) is False


def test_unexpected_failure_in_pc_import_still_reaches_vps(monkeypatch, tmp_path):
    monkeypatch.setattr(settings, "storage_dir", tmp_path)
    (tmp_path / "temp").mkdir()
    use_helper(monkeypatch, helper_handler(b"song-bytes"))

    def broken_details(video_id):
        raise RuntimeError("неожиданная поломка")

    monkeypatch.setattr(helper_imports.youtube_music, "song_details", broken_details)
    queued = []
    monkeypatch.setattr(helper_imports, "_enqueue", lambda *args: queued.append(args))
    with Session() as db:
        job = ImportJob(temp_name="job.upload", source="youtube", source_id=VIDEO_ID)
        db.add(job)
        db.commit()
        job_id = job.id

    asyncio.run(helper_imports._run(job_id, VIDEO_ID))

    assert queued == [(job_id, "app.media.process_youtube")]


def piece_handler(content_range, content=b"ABCD"):
    def handler(request):
        if request.url.path.endswith("/audio-link"):
            return helper_handler()(request)
        return httpx.Response(206, headers={"content-range": content_range}, content=content)

    return handler


def test_download_rejects_a_piece_from_the_wrong_place(monkeypatch, tmp_path):
    monkeypatch.setattr(audio_helper, "DOWNLOAD_CHUNK_BYTES", 4)
    use_helper(monkeypatch, piece_handler("bytes 0-3/8"))

    with pytest.raises(audio_helper.HelperRefused):
        asyncio.run(audio_helper.download(VIDEO_ID, tmp_path / "song.m4a", max_bytes=100))


def test_download_stops_on_empty_pieces(monkeypatch, tmp_path):
    use_helper(monkeypatch, piece_handler("bytes 0-3/8", content=b""))

    with pytest.raises(audio_helper.HelperRefused):
        asyncio.run(audio_helper.download(VIDEO_ID, tmp_path / "song.m4a", max_bytes=100))
