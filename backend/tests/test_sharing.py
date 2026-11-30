import os

os.environ.setdefault("API_TOKEN", "test-secret")
os.environ.setdefault("DATABASE_URL", "sqlite:///./test_music.db")
os.environ.setdefault("PUBLIC_BASE_URL", "https://testserver")
os.environ.setdefault("SIGNING_SECRET", "test-separate-signing-secret")

from urllib.parse import urlsplit

import pytest
from fastapi.testclient import TestClient

from app.config import settings
from app.database import Base, Session, engine
from app.main import app
from app.models import Track
from app.sharing import russian_songs_count


@pytest.fixture(autouse=True)
def reset_database(monkeypatch, tmp_path):
    monkeypatch.setattr(settings, "use_x_accel", False)
    monkeypatch.setattr(settings, "storage_dir", tmp_path)
    Base.metadata.drop_all(engine)
    Base.metadata.create_all(engine)
    yield
    Base.metadata.drop_all(engine)


@pytest.fixture
def client():
    return TestClient(app, headers={"Authorization": "Bearer test-secret"})


@pytest.fixture
def anonymous():
    return TestClient(app)


def add_track(tmp_path, title, *, artwork=False):
    audio = tmp_path / "audio"
    audio.mkdir(exist_ok=True)
    file_name = f"{title}.mp3"
    (audio / file_name).write_bytes(b"0123456789")
    artwork_name = None
    if artwork:
        (tmp_path / "artwork").mkdir(exist_ok=True)
        artwork_name = f"{title}.jpg"
        (tmp_path / "artwork" / artwork_name).write_bytes(b"jpeg")
    with Session() as db:
        track = Track(
            title=title,
            artist="Artist",
            duration_seconds=10,
            source="upload",
            file_size_bytes=10,
            file_name=file_name,
            mime_type="audio/mpeg",
            sha256=title.ljust(64, "0")[:64],
            artwork_name=artwork_name,
        )
        db.add(track)
        db.commit()
        return track.id


def shared_playlist(client, tmp_path, name="Вечер"):
    playlist = client.post("/api/v1/playlists", json={"name": name}).json()
    for title in ("first", "second"):
        track_id = add_track(tmp_path, title, artwork=title == "second")
        client.post(f"/api/v1/playlists/{playlist['id']}/tracks", json={"track_id": track_id})
    share = client.post(f"/api/v1/playlists/{playlist['id']}/share")
    assert share.status_code == 200
    return playlist["id"], share.json()["url"]


def token_of(url):
    return urlsplit(url).path.rsplit("/", 1)[-1]


def relative(url):
    parts = urlsplit(url)
    return f"{parts.path}?{parts.query}" if parts.query else parts.path


def test_share_link_is_stable_and_listed(client, tmp_path):
    playlist_id, url = shared_playlist(client, tmp_path)
    assert url.startswith("https://testserver/share/")
    again = client.post(f"/api/v1/playlists/{playlist_id}/share").json()["url"]
    assert again == url
    listed = client.get("/api/v1/playlists").json()["items"][0]
    assert listed["share_url"] == url


def test_not_shared_playlist_has_no_link(client):
    client.post("/api/v1/playlists", json={"name": "Личный"})
    assert client.get("/api/v1/playlists").json()["items"][0]["share_url"] is None


def test_friend_opens_playlist_without_token(client, anonymous, tmp_path):
    _, url = shared_playlist(client, tmp_path)
    response = anonymous.get(f"/api/v1/shared/playlists/{token_of(url)}")
    assert response.status_code == 200
    assert response.headers["cache-control"] == "no-store"
    body = response.json()
    assert body["name"] == "Вечер"
    assert body["track_count"] == 2
    assert [track["title"] for track in body["tracks"]] == ["first", "second"]
    first, second = body["tracks"]
    assert set(first) == {"id", "title", "artist", "duration_seconds", "artwork_url", "stream_url"}
    assert first["artwork_url"] is None
    assert anonymous.get(relative(second["artwork_url"])).status_code == 200
    stream = anonymous.get(relative(first["stream_url"]), headers={"Range": "bytes=0-3"})
    assert stream.status_code == 206
    assert stream.content == b"0123"


def test_stopping_share_breaks_old_link(client, anonymous, tmp_path):
    playlist_id, url = shared_playlist(client, tmp_path)
    assert client.delete(f"/api/v1/playlists/{playlist_id}/share").status_code == 204
    assert anonymous.get(f"/api/v1/shared/playlists/{token_of(url)}").status_code == 404
    assert anonymous.get(relative(url)).status_code == 404
    new_url = client.post(f"/api/v1/playlists/{playlist_id}/share").json()["url"]
    assert new_url != url


def test_unknown_and_malformed_tokens(anonymous):
    assert anonymous.get("/api/v1/shared/playlists/" + "a" * 22).status_code == 404
    assert anonymous.get("/api/v1/shared/playlists/short").status_code == 404
    assert anonymous.get("/share/" + "a" * 22).status_code == 404


def test_share_management_needs_token(client, anonymous, tmp_path):
    playlist_id, _ = shared_playlist(client, tmp_path)
    assert anonymous.post(f"/api/v1/playlists/{playlist_id}/share").status_code == 401
    assert anonymous.delete(f"/api/v1/playlists/{playlist_id}/share").status_code == 401
    assert anonymous.get("/api/v1/playlists").status_code == 401
    # Открыт только GET: другие методы на публичных адресах требуют токен.
    assert anonymous.post("/api/v1/shared/playlists/" + "a" * 22).status_code == 401
    assert anonymous.get("/api/v1/sharedplaylists").status_code == 401


def test_share_unknown_playlist(client):
    missing = "00000000-0000-0000-0000-000000000000"
    assert client.post(f"/api/v1/playlists/{missing}/share").status_code == 404


def test_page_escapes_name_and_sets_headers(client, anonymous, tmp_path):
    _, url = shared_playlist(client, tmp_path, name='<script>alert("x")</script>')
    page = anonymous.get(relative(url))
    assert page.status_code == 200
    assert page.headers["content-type"].startswith("text/html")
    assert "<script>alert" not in page.text
    assert "&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;" in page.text
    assert 'property="og:image"' in page.text
    policy = page.headers["content-security-policy"]
    assert "script-src 'self'" in policy
    assert "media-src 'self' https://testserver" in policy
    assert page.headers["x-robots-tag"] == "noindex"


def test_playlists_load_when_public_address_is_missing(client, monkeypatch, tmp_path):
    shared_playlist(client, tmp_path)
    monkeypatch.setattr(settings, "public_base_url", "")
    response = client.get("/api/v1/playlists")
    assert response.status_code == 200
    assert response.json()["items"][0]["share_url"] is None


def test_page_answers_head(client, anonymous, tmp_path):
    _, url = shared_playlist(client, tmp_path)
    assert anonymous.head(relative(url)).status_code == 200


def test_page_assets_are_public(anonymous):
    for asset in ("share.js", "player.js", "dom.js", "format.js", "share.css"):
        assert anonymous.get(f"/web/{asset}").status_code == 200


def test_share_needs_public_https_address(client, monkeypatch):
    playlist = client.post("/api/v1/playlists", json={"name": "Тест"}).json()
    with monkeypatch.context() as patch:
        patch.setattr(settings, "public_base_url", "")
        assert client.post(f"/api/v1/playlists/{playlist['id']}/share").status_code == 503
    assert client.get("/api/v1/playlists").json()["items"][0]["share_url"] is None


@pytest.mark.parametrize(
    ("count", "text"),
    [(1, "1 песня"), (3, "3 песни"), (5, "5 песен"), (11, "11 песен"), (21, "21 песня")],
)
def test_russian_songs_count(count, text):
    assert russian_songs_count(count) == text
