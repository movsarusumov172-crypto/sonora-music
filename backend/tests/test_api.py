import os

os.environ["API_TOKEN"] = "test-secret"
os.environ["DATABASE_URL"] = "sqlite:///./test_music.db"
os.environ["PUBLIC_BASE_URL"] = "https://testserver"
os.environ["SIGNING_SECRET"] = "test-separate-signing-secret"

import pytest
from fastapi.testclient import TestClient

from app.database import Base, Session, engine
from app.main import app
from app.models import Track


@pytest.fixture(autouse=True)
def reset_database(monkeypatch):
    from app.config import settings

    monkeypatch.setattr(settings, "use_x_accel", False)
    Base.metadata.drop_all(engine)
    Base.metadata.create_all(engine)
    yield
    Base.metadata.drop_all(engine)


@pytest.fixture
def client():
    return TestClient(app, headers={"Authorization": "Bearer test-secret"})


def add_track(tmp_path):
    from app.config import settings

    settings.storage_dir = tmp_path
    audio = tmp_path / "audio"
    audio.mkdir()
    (audio / "track.mp3").write_bytes(b"0123456789")
    with Session() as db:
        track = Track(
            title="Song",
            artist="Artist",
            duration_seconds=10,
            source="upload",
            file_size_bytes=10,
            file_name="track.mp3",
            mime_type="audio/mpeg",
            sha256="a" * 64,
        )
        db.add(track)
        db.commit()
        return track.id


def test_authentication():
    client = TestClient(app)
    assert client.get("/api/v1/tracks").status_code == 401
    assert client.get("/api/v1/health").status_code == 200


def test_range_and_favorite(client, tmp_path):
    track_id = add_track(tmp_path)
    link = client.post(f"/api/v1/tracks/{track_id}/stream-link").json()["stream_url"]
    response = client.get(link, headers={"Range": "bytes=2-5"})
    assert response.status_code == 206
    assert response.content == b"2345"
    assert response.headers["content-range"] == "bytes 2-5/10"
    assert client.post(f"/api/v1/favorites/{track_id}").status_code == 204
    assert client.get("/api/v1/favorites").json()["total"] == 1


def test_playlist_and_playback(client, tmp_path):
    track_id = add_track(tmp_path)
    playlist = client.post("/api/v1/playlists", json={"name": "Test"}).json()
    response = client.post(
        f"/api/v1/playlists/{playlist['id']}/tracks", json={"track_id": track_id}
    )
    assert response.status_code == 204
    assert client.get(f"/api/v1/playlists/{playlist['id']}/tracks").json()["total"] == 1
    response = client.put(
        "/api/v1/playback/state",
        json={"track_id": track_id, "position_seconds": 3, "is_playing": True},
    )
    assert response.status_code == 200
    assert client.get("/api/v1/playback/state").json()["position_seconds"] == 3


def test_audio_processing(tmp_path):
    import math
    import struct
    import wave

    from app.config import settings
    from app.media import ensure_storage, process_upload
    from app.models import ImportJob

    settings.storage_dir = tmp_path
    ensure_storage()
    source = tmp_path / "temp" / "sample.upload"
    with wave.open(str(source), "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(8000)
        samples = (int(10000 * math.sin(2 * math.pi * 440 * i / 8000)) for i in range(8000))
        audio.writeframes(b"".join(struct.pack("<h", sample) for sample in samples))
    with Session() as db:
        job = ImportJob(temp_name=source.name)
        db.add(job)
        db.commit()
        job_id = job.id
    process_upload(job_id)
    with Session() as db:
        job = db.get(ImportJob, job_id)
        assert job.status == "completed", job.error
        track = db.get(Track, job.track_id)
        assert (tmp_path / "audio" / track.file_name).is_file()
        assert track.duration_seconds == pytest.approx(1, abs=0.1)
    assert not source.exists()


def test_signed_stream_access(client, tmp_path):
    from urllib.parse import parse_qs, urlsplit

    track_id = add_track(tmp_path)
    link = client.post(f"/api/v1/tracks/{track_id}/stream-link").json()["stream_url"]
    no_auth = TestClient(app)
    assert no_auth.get(link).content == b"0123456789"
    assert no_auth.head(link).status_code == 200
    assert no_auth.get(link, headers={"Range": "bytes=-3"}).content == b"789"
    invalid_range = no_auth.get(link, headers={"Range": "bytes=50-60"})
    assert invalid_range.status_code == 416
    assert invalid_range.headers["content-range"] == "bytes */10"
    assert no_auth.get(link + "x").status_code == 403
    parts = urlsplit(link)
    query = parse_qs(parts.query)
    expired = f"{parts.path}?exp=1&sig={query['sig'][0]}"
    assert no_auth.get(expired).status_code == 403


def test_broken_body_is_reported_as_invalid_input(client):
    """Некорректное тело запроса — 422, а не 500."""
    response = client.post(
        "/api/v1/imports",
        content=b"{not json",
        headers={"Content-Type": "application/json"},
    )

    assert response.status_code == 422
    assert response.json()["code"] == "invalid_input"


def test_queue_contract_and_validation(client, tmp_path):
    track_id = add_track(tmp_path)
    payload = {
        "track_ids": [track_id, track_id],
        "current_index": 1,
        "shuffle": True,
        "repeat_mode": "one",
    }
    assert client.put("/api/v1/queue", json=payload).json() == payload
    payload["current_index"] = 2
    assert client.put("/api/v1/queue", json=payload).status_code == 422
    invalid = {"track_id": None, "position_seconds": 1, "is_playing": False}
    assert client.put("/api/v1/playback/state", json=invalid).status_code == 422


def test_search_history_and_delete(client, tmp_path):
    track_id = add_track(tmp_path)
    result = client.get("/api/v1/search", params={"q": "Artist", "source": "library"}).json()
    assert result["total"] == 1
    assert result["items"][0]["track_id"] == track_id
    history = client.post(
        "/api/v1/history", json={"track_id": track_id, "position_seconds": 5, "completed": False}
    )
    assert history.status_code == 201
    assert history.json()["track"]["id"] == track_id
    assert client.get("/api/v1/recommendations").json()["total"] == 1
    payload = {
        "track_ids": [track_id, track_id],
        "current_index": 1,
        "shuffle": False,
        "repeat_mode": "off",
    }
    assert client.put("/api/v1/queue", json=payload).status_code == 200
    assert client.delete(f"/api/v1/tracks/{track_id}").status_code == 204
    assert client.get("/api/v1/queue").json()["track_ids"] == []
    assert client.get("/api/v1/history").json()["total"] == 0
    assert not (tmp_path / "audio" / "track.mp3").exists()


def test_import_is_denied_and_local_search_works(client):
    response = client.post("/api/v1/imports", json={"source": "unsupported", "source_id": "abc"})
    assert response.status_code == 403
    assert (
        client.get("/api/v1/search", params={"q": "test", "source": "library"}).status_code == 200
    )


def test_playlist_reorder_validation(client, tmp_path):
    track_id = add_track(tmp_path)
    playlist_id = client.post("/api/v1/playlists", json={"name": "Test"}).json()["id"]
    client.post(f"/api/v1/playlists/{playlist_id}/tracks", json={"track_id": track_id})
    url = f"/api/v1/playlists/{playlist_id}/tracks/order"
    assert client.put(url, json={"track_ids": []}).status_code == 409
    assert client.put(url, json={"track_ids": [track_id]}).status_code == 204


def test_recover_jobs(tmp_path):
    from app.config import settings
    from app.media import ensure_storage
    from app.models import ImportJob
    from app.worker import recover_jobs

    settings.storage_dir = tmp_path
    ensure_storage()
    (tmp_path / "temp" / "present.upload").write_bytes(b"media")
    with Session() as db:
        db.add_all(
            [
                ImportJob(temp_name="present.upload", status="processing"),
                ImportJob(temp_name="missing.upload", status="queued"),
            ]
        )
        db.commit()

    class FakeQueue:
        def __init__(self):
            self.jobs = []

        def enqueue(self, *args, **kwargs):
            self.jobs.append((args, kwargs))

    queue = FakeQueue()
    assert recover_jobs(queue) == 1
    assert len(queue.jobs) == 1
    with Session() as db:
        missing = db.query(ImportJob).filter_by(temp_name="missing.upload").one()
        assert missing.status == "failed"


def test_canonical_routes_exist():
    import json
    import re
    from pathlib import Path

    canonical = json.loads(Path("shared/openapi.json").read_text(encoding="utf-8"))
    methods = {"get", "post", "put", "patch", "delete", "head"}

    def routes(spec):
        return {
            (re.sub(r"\{[^}]+\}", "{id}", path.removeprefix("/api/v1")), method)
            for path, operations in spec["paths"].items()
            for method in operations
            if method in methods
        }

    assert routes(canonical) <= routes(app.openapi())


def test_direct_import_blocks_private_addresses(monkeypatch):
    import socket

    from app.config import settings
    from app.direct_import import ImportErrorDetail, validate_url

    settings.allowed_import_hosts = "media.example"
    monkeypatch.setattr(
        socket,
        "getaddrinfo",
        lambda *args, **kwargs: [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", 443))],
    )
    with pytest.raises(ImportErrorDetail):
        validate_url("https://media.example/song.mp3")
    with pytest.raises(ImportErrorDetail):
        validate_url("https://127.0.0.1/song.mp3")
    with pytest.raises(ImportErrorDetail):
        validate_url("http://media.example/song.mp3")


def test_import_strips_video(tmp_path):
    import json
    import subprocess

    from app.config import settings
    from app.media import ensure_storage, process_upload
    from app.models import ImportJob

    settings.storage_dir = tmp_path
    ensure_storage()
    source = tmp_path / "temp" / "video.upload"
    subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=32x32:r=1",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:sample_rate=8000",
            "-t",
            "1",
            "-c:v",
            "mpeg4",
            "-c:a",
            "aac",
            "-f",
            "mp4",
            str(source),
        ],
        check=True,
        capture_output=True,
    )
    with Session() as db:
        job = ImportJob(temp_name=source.name)
        db.add(job)
        db.commit()
        job_id = job.id
    process_upload(job_id)
    with Session() as db:
        job = db.get(ImportJob, job_id)
        assert job.status == "completed", job.error
        track = db.get(Track, job.track_id)
        path = tmp_path / "audio" / track.file_name
    probe = subprocess.run(
        ["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(path)],
        check=True,
        capture_output=True,
        text=True,
    )
    assert {stream["codec_type"] for stream in json.loads(probe.stdout)["streams"]} == {"audio"}


def test_direct_import_idempotence(client, monkeypatch):
    import socket

    from app.config import settings
    from app.models import ImportJob

    settings.allowed_import_hosts = "media.example"
    monkeypatch.setattr(
        socket,
        "getaddrinfo",
        lambda *args, **kwargs: [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("8.8.8.8", 443))],
    )
    jobs = []
    monkeypatch.setattr("app.main.Queue.enqueue", lambda self, *args, **kwargs: jobs.append(args))
    payload = {"source": "direct_url", "source_id": "https://media.example/track.mp3"}
    first = client.post("/api/v1/imports", json=payload)
    second = client.post("/api/v1/imports", json=payload)
    assert first.status_code == 202
    assert second.json()["id"] == first.json()["id"]
    assert len(jobs) == 1
    with Session() as db:
        assert db.query(ImportJob).count() == 1


def test_temporary_cleanup_protects_active_files(tmp_path):
    import os
    import time

    from app.config import settings
    from app.maintenance import clean_old_temporary_files
    from app.media import ensure_storage
    from app.models import ImportJob

    settings.storage_dir = tmp_path
    ensure_storage()
    active = tmp_path / "temp" / "active.upload"
    stale = tmp_path / "temp" / "stale.upload"
    for path in (active, stale):
        path.write_bytes(b"x")
        old = time.time() - 2 * 86400
        os.utime(path, (old, old))
    with Session() as db:
        db.add(ImportJob(temp_name=active.name, status="queued"))
        db.commit()
    assert clean_old_temporary_files() == 1
    assert active.exists()
    assert not stale.exists()


def test_migration_preserves_existing_jobs(tmp_path):
    import os
    import subprocess
    import sys

    database_path = tmp_path / "migration.db"
    environment = os.environ.copy()
    environment["DATABASE_URL"] = f"sqlite:///{database_path.as_posix()}"
    subprocess.run(
        [sys.executable, "-m", "alembic", "upgrade", "81c18d920b68"],
        env=environment,
        check=True,
        capture_output=True,
    )
    import sqlite3

    with sqlite3.connect(database_path) as connection:
        connection.execute(
            "INSERT INTO import_jobs (id, status, temp_name, created_at) VALUES (?, ?, ?, ?)",
            ("old-job", "queued", "old.upload", "2026-01-01 00:00:00"),
        )
    subprocess.run(
        [sys.executable, "-m", "alembic", "upgrade", "head"],
        env=environment,
        check=True,
        capture_output=True,
    )
    with sqlite3.connect(database_path) as connection:
        assert connection.execute("SELECT source FROM import_jobs").fetchone()[0] == "upload"


def test_embedded_artwork_is_saved_separately(tmp_path):
    import subprocess

    from app.config import settings
    from app.media import ensure_storage, process_upload
    from app.models import ImportJob

    settings.storage_dir = tmp_path
    ensure_storage()
    cover = tmp_path / "cover.jpg"
    source = tmp_path / "temp" / "cover.upload"
    subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "color=c=red:s=32x32",
            "-frames:v",
            "1",
            "-update",
            "1",
            str(cover),
        ],
        check=True,
        capture_output=True,
    )
    subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440",
            "-i",
            str(cover),
            "-t",
            "1",
            "-map",
            "0:a",
            "-map",
            "1:v",
            "-c:a",
            "libmp3lame",
            "-c:v",
            "copy",
            "-disposition:v",
            "attached_pic",
            "-f",
            "mp3",
            str(source),
        ],
        check=True,
        capture_output=True,
    )
    with Session() as db:
        job = ImportJob(temp_name=source.name)
        db.add(job)
        db.commit()
        job_id = job.id
    process_upload(job_id)
    with Session() as db:
        job = db.get(ImportJob, job_id)
        assert job.status == "completed", job.error
        track = db.get(Track, job.track_id)
        assert track.artwork_name
        assert (tmp_path / "artwork" / track.artwork_name).is_file()


def test_upload_reports_storage_exhaustion(client, monkeypatch, tmp_path):
    from app.config import settings

    settings.storage_dir = tmp_path
    monkeypatch.setattr("app.main.available_bytes", lambda: 2)
    response = client.post("/api/v1/uploads", files={"file": ("song.mp3", b"123", "audio/mpeg")})
    assert response.status_code == 507
    assert not list((tmp_path / "temp").iterdir())


def test_responses_match_shared_contract(client, tmp_path):
    import json
    from pathlib import Path

    from jsonschema import Draft202012Validator, FormatChecker

    from app.config import settings

    settings.storage_dir = tmp_path
    contract = json.loads(Path("shared/openapi.json").read_text(encoding="utf-8"))

    def check(response, schema_name, status=200):
        assert response.status_code == status
        schema = {
            "$ref": f"#/components/schemas/{schema_name}",
            "components": contract["components"],
        }
        Draft202012Validator(schema, format_checker=FormatChecker()).validate(response.json())

    track_id = add_track(tmp_path)
    check(client.get("/api/v1/health"), "Health")
    check(client.get("/api/v1/tracks"), "TrackPage")
    check(client.get(f"/api/v1/tracks/{track_id}"), "Track")
    check(client.post(f"/api/v1/tracks/{track_id}/stream-link"), "StreamLink")
    check(
        client.get("/api/v1/search", params={"q": "Song", "source": "library"}), "SearchResultPage"
    )
    check(client.get("/api/v1/favorites"), "TrackPage")
    check(client.get("/api/v1/playlists"), "PlaylistPage")
    check(client.post("/api/v1/playlists", json={"name": "Test"}), "Playlist", 201)
    check(
        client.post(
            "/api/v1/history",
            json={"track_id": track_id, "position_seconds": 1, "completed": False},
        ),
        "HistoryEntry",
        201,
    )
    check(client.get("/api/v1/history"), "HistoryEntryPage")
    check(client.get("/api/v1/recommendations"), "TrackPage")
    check(client.get("/api/v1/queue"), "Queue")
    check(client.get("/api/v1/playback/state"), "PlaybackState")
    check(client.get("/api/v1/storage"), "Storage")
    check(
        client.post("/api/v1/imports", json={"source": "unsupported", "source_id": "test"}),
        "Error",
        403,
    )


def test_production_configuration_preflight(monkeypatch):
    from app.config import settings
    from app.preflight import configuration_errors

    monkeypatch.setattr(settings, "api_token", "x" * 40)
    monkeypatch.setattr(settings, "signing_secret", "y" * 40)
    monkeypatch.setattr(settings, "public_base_url", "https://music.example.org")
    monkeypatch.setattr(settings, "database_url", "postgresql+psycopg://user:pass@db/music")
    assert configuration_errors() == []
    monkeypatch.setattr(settings, "signing_secret", "x" * 40)
    assert configuration_errors()
    monkeypatch.setattr(settings, "public_base_url", "http://example.org")
    assert len(configuration_errors()) >= 2


def test_upload_to_playback_flow(client, monkeypatch, tmp_path):
    import io
    import math
    import struct
    import wave

    from app.config import settings
    from app.media import process_upload

    settings.storage_dir = tmp_path
    monkeypatch.setattr("app.main.Queue.enqueue", lambda self, *args, **kwargs: None)
    audio_data = io.BytesIO()
    with wave.open(audio_data, "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(8000)
        frames = (int(10000 * math.sin(2 * math.pi * 330 * i / 8000)) for i in range(8000))
        audio.writeframes(b"".join(struct.pack("<h", frame) for frame in frames))
    response = client.post(
        "/api/v1/uploads",
        data={"title": "My recording", "artist": "Me"},
        files={"file": ("sample.wav", audio_data.getvalue(), "audio/wav")},
    )
    assert response.status_code == 202
    job_id = response.json()["id"]
    process_upload(job_id)
    job = client.get(f"/api/v1/imports/{job_id}").json()
    assert job["status"] == "completed"
    track_id = job["track_id"]
    track = client.get(f"/api/v1/tracks/{track_id}").json()
    assert track["title"] == "My recording"
    assert track["artist"] == "Me"
    link = client.post(f"/api/v1/tracks/{track_id}/stream-link").json()["stream_url"]
    audio = TestClient(app).get(link, headers={"Range": "bytes=0-31"})
    assert audio.status_code == 206
    assert len(audio.content) == 32
    assert client.delete(f"/api/v1/tracks/{track_id}").status_code == 204
    removed_job = client.get(f"/api/v1/imports/{job_id}").json()
    assert removed_job["status"] == "failed"
    assert removed_job["track_id"] is None


def test_invalid_audio_job_reports_error(tmp_path):
    from app.config import settings
    from app.media import ensure_storage, process_upload
    from app.models import ImportJob

    settings.storage_dir = tmp_path
    ensure_storage()
    source = tmp_path / "temp" / "invalid.upload"
    source.write_bytes(b"not audio")
    with Session() as db:
        job = ImportJob(temp_name=source.name)
        db.add(job)
        db.commit()
        job_id = job.id
    process_upload(job_id)
    with Session() as db:
        job = db.get(ImportJob, job_id)
        assert job.status == "failed"
        assert job.error == "Неподдерживаемый формат файла"
    assert not source.exists()


def test_prefixed_public_url(monkeypatch, client, tmp_path):
    from app.config import settings
    from app.preflight import configuration_errors

    monkeypatch.setattr(settings, "api_token", "a" * 40)
    monkeypatch.setattr(settings, "signing_secret", "b" * 40)
    monkeypatch.setattr(settings, "database_url", "postgresql+psycopg://user:pass@db/music")
    monkeypatch.setattr(settings, "public_base_url", "https://saverstt.ru/youtubemusicapp")
    assert configuration_errors() == []
    from app.signing import signed_url

    url, _ = signed_url("stream", "00000000-0000-0000-0000-000000000001")
    assert url.startswith("https://saverstt.ru/youtubemusicapp/api/v1/tracks/")
    monkeypatch.setattr(settings, "public_base_url", "https://saverstt.ru/youtubemusicapp/../test")
    assert configuration_errors()


def test_youtube_import_is_queued(client, monkeypatch):
    jobs = []
    monkeypatch.setattr("app.main.Queue.enqueue", lambda self, *args, **kwargs: jobs.append(args))
    payload = {"source": "youtube", "source_id": "abcdefghijk"}
    response = client.post("/api/v1/imports", json=payload)

    assert response.status_code == 202
    assert jobs[0][0] == "app.media.process_youtube"


def test_youtube_download_command_takes_stereo_aac_in_parallel(tmp_path):
    from app.media import youtube_download_command

    command = youtube_download_command("abcdefghijk", tmp_path / "audio.part", 1000)

    format_selector = command[command.index("-f") + 1]
    assert format_selector.startswith("140/"), "стерео AAC 128 кбит/с — первым"
    assert "audio_channels<=2" in format_selector
    assert command[command.index("--concurrent-fragments") + 1] == "8"
    assert command[command.index("--max-filesize") + 1] == "1000"
    assert command[-1] == "https://www.youtube.com/watch?v=abcdefghijk"
    assert command[-2] == "--", "идентификатор не должен читаться как опция"


def youtube_still(tmp_path, width, height):
    import subprocess

    path = tmp_path / f"still-{width}x{height}.jpg"
    subprocess.run(
        [
            "ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"color=c=red:s={width}x{height}",
            "-frames:v", "1", str(path),
        ],
        check=True,
    )
    return path.read_bytes()


def image_size(path):
    import subprocess

    result = subprocess.run(
        [
            "ffprobe", "-v", "error", "-select_streams", "v:0",
            "-show_entries", "stream=width,height", "-of", "csv=p=0", str(path),
        ],
        check=True, capture_output=True, text=True,
    )
    return result.stdout.strip()


def save_artwork_with(monkeypatch, tmp_path, responses):
    import httpx

    from app import media

    storage = tmp_path / "storage"
    monkeypatch.setattr(media.settings, "storage_dir", storage)
    media.ensure_storage()
    requested = []

    def respond(request):
        requested.append(str(request.url).rsplit("/", 1)[-1])
        status, body = responses[requested[-1]]
        return httpx.Response(status, headers={"Content-Type": "image/jpeg"}, content=body)

    client = httpx.Client(transport=httpx.MockTransport(respond))
    monkeypatch.setattr(media.httpx, "stream", client.stream)
    try:
        filename = media.save_youtube_artwork("abcdefghijk", "a" * 64)
    finally:
        client.close()
    return requested, filename and storage / "artwork" / filename


def test_youtube_artwork_is_a_square_from_the_largest_still(monkeypatch, tmp_path):
    responses = {"maxresdefault.jpg": (200, youtube_still(tmp_path, 1280, 720))}
    requested, path = save_artwork_with(monkeypatch, tmp_path, responses)
    assert requested == ["maxresdefault.jpg"]
    assert image_size(path) == "720,720"


def test_youtube_artwork_falls_back_to_letterboxed_still(monkeypatch, tmp_path):
    responses = {
        "maxresdefault.jpg": (404, b""),
        "hqdefault.jpg": (200, youtube_still(tmp_path, 480, 360)),
    }
    requested, path = save_artwork_with(monkeypatch, tmp_path, responses)
    assert requested == ["maxresdefault.jpg", "hqdefault.jpg"]
    assert image_size(path) == "720,720"


def test_youtube_artwork_rejects_bad_id_and_non_images(monkeypatch, tmp_path):
    from app import media

    assert media.save_youtube_artwork("invalid/id", "a" * 64) is None
    responses = {
        "maxresdefault.jpg": (200, b"not an image"),
        "hqdefault.jpg": (200, b"\xff\xd8\xffbroken"),
    }
    _, path = save_artwork_with(monkeypatch, tmp_path, responses)
    assert path is None


def test_music_artwork_is_requested_larger():
    from app.youtube_music import larger_artwork, thumbnail

    small = "https://yt3.googleusercontent.com/abc=w120-h120-l90-rj"
    assert larger_artwork(small) == "https://yt3.googleusercontent.com/abc=w544-h544-l90-rj"
    other = "https://i.ytimg.com/vi/abcdefghijk/hqdefault.jpg"
    assert larger_artwork(other) == other
    thumbnails = [{"url": "https://yt3.googleusercontent.com/x=w60-h60-l90-rj"}, {"url": small}]
    assert thumbnail(thumbnails).endswith("=w544-h544-l90-rj")


def test_public_youtube_playlist_returns_selected_metadata(client, monkeypatch):
    playlist = {
        "id": "PL1234567890",
        "title": "Плейлист",
        "channel": "Канал",
        "artwork_url": None,
        "total_count": 1,
        "truncated": False,
        "items": [
            {
                "id": "youtube:PL1234567890:0:abcdefghijk",
                "title": "Песня",
                "artist": "Исполнитель",
                "duration_seconds": 180,
                "artwork_url": None,
                "source": "youtube",
                "source_label": "YouTube",
                "source_id": "abcdefghijk",
                "source_url": "https://www.youtube.com/watch?v=abcdefghijk",
                "track_id": None,
                "available_locally": False,
                "can_import": False,
                "search_category": "wide",
                "channel": "Исполнитель",
                "published_at": None,
                "album": None,
                "release_year": None,
            }
        ],
    }
    monkeypatch.setattr("app.main.YouTubeProvider.playlist", lambda self, value: playlist)

    response = client.get("/api/v1/youtube/playlists/PL1234567890")

    assert response.status_code == 200
    assert response.json() == playlist
    assert client.get("/api/v1/youtube/playlists/bad").status_code == 422
