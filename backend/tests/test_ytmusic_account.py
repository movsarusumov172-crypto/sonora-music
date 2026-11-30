import os

os.environ.setdefault("API_TOKEN", "test-secret")
os.environ.setdefault("DATABASE_URL", "sqlite:///./test_music.db")
os.environ.setdefault("PUBLIC_BASE_URL", "https://testserver")
os.environ.setdefault("SIGNING_SECRET", "test-separate-signing-secret")

import json
from typing import ClassVar

import pytest
from fastapi.testclient import TestClient

from app import ytmusic_account
from app.config import settings
from app.main import app

COOKIE = "VISITOR=1; SAPISID=abc/def; __Secure-3PAPISID=abc/def"

HOME = [
    {
        "title": "Миксы для вас",
        "contents": [
            {
                "title": "Мой супермикс",
                "playlistId": "RDTMAK5uy_supermix",
                "description": "Miyagi, Andy Panda",
                "thumbnails": [{"url": "https://yt3.googleusercontent.com/m=w120-h120-l90-rj"}],
            },
            {"title": "Без идентификатора"},
        ],
    },
    {
        "title": "Находки дня",
        "contents": [
            {
                "title": "Kosandra",
                "videoId": "HbkC9qHA6wU",
                "artists": [{"name": "Miyagi"}, {"name": "Andy Panda"}],
                "thumbnails": [{"url": "https://yt3.googleusercontent.com/s=w60-h60-l90-rj"}],
            },
            {"title": "Плохой id", "videoId": "short"},
        ],
    },
    {"title": "Альбомы для вас", "contents": [{"title": "Альбом", "browseId": "MPREb_x"}]},
]

PLAYLIST_TRACKS = [
    {
        "videoId": "HbkC9qHA6wU",
        "title": "Kosandra",
        "artists": [{"name": "Miyagi"}],
        "duration_seconds": 215,
        "thumbnails": [{"url": "https://yt3.googleusercontent.com/s=w60-h60-l90-rj"}],
    },
    {"videoId": "YpGABjngMmY", "title": "Короткое", "artists": [], "duration_seconds": 20},
]


class FakeYTMusic:
    calls: ClassVar[list[tuple[str, object]]] = []
    fail_playlist = False
    logged_in = True

    def __init__(self, auth, language="en"):
        FakeYTMusic.calls.append(("init", auth if isinstance(auth, str) else "headers"))

    def get_account_info(self):
        # Так ведёт себя ytmusicapi без входа: меню аккаунта нет, разбор падает.
        if not FakeYTMusic.logged_in:
            raise KeyError("Unable to find 'header'")
        return {"accountName": "Владелец", "channelHandle": "@owner"}

    def get_home(self, limit=3):
        FakeYTMusic.calls.append(("home", limit))
        return HOME

    def get_playlist(self, playlist_id, limit=100):
        if FakeYTMusic.fail_playlist:
            raise KeyError("contents")
        return {"title": "Мой супермикс", "thumbnails": [], "tracks": PLAYLIST_TRACKS}

    def get_watch_playlist(self, playlistId=None, limit=25):
        return {
            "tracks": [
                {
                    "videoId": "HbkC9qHA6wU",
                    "title": "Kosandra",
                    "artists": [{"name": "Miyagi"}],
                    "length": "3:35",
                    "thumbnail": [{"url": "https://i.ytimg.com/vi/HbkC9qHA6wU/hqdefault.jpg"}],
                }
            ]
        }


@pytest.fixture(autouse=True)
def fake_ytmusic(monkeypatch, tmp_path):
    monkeypatch.setattr(settings, "storage_dir", tmp_path)
    monkeypatch.setattr(ytmusic_account, "YTMusic", FakeYTMusic)
    FakeYTMusic.calls = []
    FakeYTMusic.fail_playlist = False
    FakeYTMusic.logged_in = True
    ytmusic_account._clear_home_cache()
    yield
    ytmusic_account._clear_home_cache()


@pytest.fixture
def client():
    return TestClient(app, headers={"Authorization": "Bearer test-secret"})


def connect(client):
    response = client.put("/api/v1/ytmusic/account", json={"cookie": COOKIE})
    assert response.status_code == 200
    return response


def test_connect_saves_private_browser_auth(client):
    assert client.get("/api/v1/ytmusic/account").json() == {"connected": False}
    assert connect(client).json() == {"connected": True}
    saved = json.loads(ytmusic_account.auth_file().read_text(encoding="utf-8"))
    assert saved["cookie"] == COOKIE
    assert saved["authorization"].startswith("SAPISIDHASH ")
    if os.name == "posix":
        assert ytmusic_account.auth_file().stat().st_mode & 0o777 == 0o600
    assert client.get("/api/v1/ytmusic/account").json() == {"connected": True}


def test_cookie_without_sapisid_is_rejected(client):
    response = client.put("/api/v1/ytmusic/account", json={"cookie": "VISITOR=1; PREF=hl=ru"})
    assert response.status_code == 422
    assert not ytmusic_account.auth_file().exists()


def test_cookie_without_signing_part_is_rejected_not_crashing(client):
    response = client.put("/api/v1/ytmusic/account", json={"cookie": "VISITOR=1; SAPISID=abc/def"})
    assert response.status_code == 422
    assert "__Secure-3PAPISID" in response.json()["message"]


def test_cookie_that_youtube_rejects_is_not_saved(client, monkeypatch):
    def rejected(self):
        raise RuntimeError("Server returned HTTP 401: Unauthorized")

    monkeypatch.setattr(FakeYTMusic, "get_account_info", rejected)
    response = client.put("/api/v1/ytmusic/account", json={"cookie": COOKIE})
    assert response.status_code == 422
    assert COOKIE not in response.text
    assert not ytmusic_account.auth_file().exists()


def test_logged_out_cookie_is_rejected_even_though_home_opens(client):
    # Главная YouTube Music открывается и без входа: проверка должна это видеть.
    FakeYTMusic.logged_in = False
    response = client.put("/api/v1/ytmusic/account", json={"cookie": COOKIE})
    assert response.status_code == 422
    assert not ytmusic_account.auth_file().exists()


def test_home_is_not_served_after_login_is_lost(client):
    connect(client)
    FakeYTMusic.logged_in = False
    response = client.get("/api/v1/ytmusic/home", params={"refresh": "true"})
    assert response.status_code == 409
    assert "устарел" in response.json()["message"]


def test_network_failure_while_connecting_is_not_blamed_on_cookie(client, monkeypatch):
    def unreachable(self):
        raise ConnectionError("timed out")

    monkeypatch.setattr(FakeYTMusic, "get_account_info", unreachable)
    response = client.put("/api/v1/ytmusic/account", json={"cookie": COOKIE})
    assert response.status_code == 502
    assert not ytmusic_account.auth_file().exists()


def test_expired_login_is_reported_instead_of_radio(client, monkeypatch):
    connect(client)

    def expired(self, *args, **kwargs):
        raise RuntimeError("Server returned HTTP 403: Forbidden")

    monkeypatch.setattr(FakeYTMusic, "get_playlist", expired)
    monkeypatch.setattr(FakeYTMusic, "get_watch_playlist", expired)
    response = client.get("/api/v1/ytmusic/playlists/RDTMAK5uy_supermix")
    assert response.status_code == 409


def test_duplicate_song_on_shelf_is_listed_once(client, monkeypatch):
    connect(client)
    song = HOME[1]["contents"][0]
    monkeypatch.setattr(
        FakeYTMusic,
        "get_home",
        lambda self, limit=3: [{"title": "Дубли", "contents": [song, song]}],
    )
    shelves = client.get("/api/v1/ytmusic/home", params={"refresh": "true"}).json()["shelves"]
    assert len(shelves[0]["songs"]) == 1


def test_home_needs_connected_account(client):
    assert client.get("/api/v1/ytmusic/home").status_code == 409


def test_home_splits_songs_and_mixes_and_skips_albums(client):
    connect(client)
    shelves = client.get("/api/v1/ytmusic/home").json()["shelves"]
    assert [shelf["title"] for shelf in shelves] == ["Миксы для вас", "Находки дня"]
    mix = shelves[0]["playlists"][0]
    assert mix["playlist_id"] == "RDTMAK5uy_supermix"
    assert mix["subtitle"] == "Miyagi, Andy Panda"
    assert mix["artwork_url"].endswith("=w544-h544-l90-rj")
    song = shelves[1]["songs"]
    assert len(song) == 1
    assert song[0]["artist"] == "Miyagi, Andy Panda"
    assert song[0]["duration_seconds"] is None
    assert song[0]["source_id"] == "HbkC9qHA6wU"


def test_home_is_cached_until_refresh(client):
    connect(client)
    client.get("/api/v1/ytmusic/home")
    client.get("/api/v1/ytmusic/home")
    home_calls = [call for call in FakeYTMusic.calls if call[0] == "home"]
    assert len(home_calls) == 1, "второй запрос взят из кеша"
    client.get("/api/v1/ytmusic/home", params={"refresh": "true"})
    assert len([call for call in FakeYTMusic.calls if call[0] == "home"]) == 2


def test_mix_opens_as_playable_songs(client):
    connect(client)
    body = client.get("/api/v1/ytmusic/playlists/RDTMAK5uy_supermix").json()
    assert body["title"] == "Мой супермикс"
    assert [item["source_id"] for item in body["items"]] == ["HbkC9qHA6wU"], "короткое отброшено"
    assert body["items"][0]["id"] == "ytmusic:RDTMAK5uy_supermix:0:HbkC9qHA6wU"


def test_mix_falls_back_to_radio(client):
    connect(client)
    FakeYTMusic.fail_playlist = True
    body = client.get("/api/v1/ytmusic/playlists/RDAMVMradio").json()
    assert body["items"][0]["duration_seconds"] == 215


def test_bad_playlist_id_and_disconnect(client):
    connect(client)
    assert client.get("/api/v1/ytmusic/playlists/bad.id!").status_code in (404, 422)
    assert client.delete("/api/v1/ytmusic/account").status_code == 204
    assert client.get("/api/v1/ytmusic/account").json() == {"connected": False}
    assert client.get("/api/v1/ytmusic/home").status_code == 409


def test_ytmusic_routes_need_api_token():
    anonymous = TestClient(app)
    assert anonymous.get("/api/v1/ytmusic/account").status_code == 401
    assert anonymous.put("/api/v1/ytmusic/account", json={"cookie": COOKIE}).status_code == 401
