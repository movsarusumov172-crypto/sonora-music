import httpx
import pytest
from fastapi import HTTPException

from app import deezer


def test_public_playlist_returns_tracks_and_limits_short_songs(monkeypatch):
    def respond(request):
        if request.url.path.endswith('/tracks'):
            return httpx.Response(200, json={'data': [
                {'id': 1, 'title': 'Song', 'duration': 180,
                 'artist': {'name': 'Artist'}, 'album': {'title': 'Album'}},
                {'id': 2, 'title': 'Short', 'duration': 59, 'artist': {'name': 'Artist'}},
            ]})
        return httpx.Response(200, json={'title': 'List', 'nb_tracks': 2,
                                         'creator': {'name': 'Owner'}})

    client = httpx.Client
    monkeypatch.setattr(deezer.httpx, 'Client',
                        lambda **kwargs: client(transport=httpx.MockTransport(respond), **kwargs))
    result = deezer.playlist('123')
    assert result['title'] == 'List'
    assert result['total_count'] == 2
    assert [item['title'] for item in result['items']] == ['Song']
    assert not result['items'][0]['can_import']


def test_deezer_api_failure_is_reported(monkeypatch):
    client = httpx.Client
    monkeypatch.setattr(deezer.httpx, 'Client', lambda **kwargs: client(
        transport=httpx.MockTransport(lambda request: httpx.Response(200, json={'error': {}})),
        **kwargs,
    ))
    with pytest.raises(HTTPException) as error:
        deezer.playlist('123')
    assert error.value.status_code == 404


def test_deezer_endpoint_rejects_non_numeric_id(monkeypatch):
    from fastapi.testclient import TestClient

    from app.config import settings
    from app.main import app

    monkeypatch.setattr(settings, "api_token", "test-secret")
    client = TestClient(app, headers={"Authorization": "Bearer test-secret"})
    assert client.get("/api/v1/deezer/playlists/not-a-number").status_code == 422


def test_playlist_is_cached_without_repeating_network_request(monkeypatch):
    class FakeRedis:
        value = None

        def get(self, key):
            return self.value

        def setex(self, key, ttl, value):
            assert ttl == 3600
            self.value = value

        def close(self):
            pass

    redis = FakeRedis()
    calls = []
    monkeypatch.setattr(deezer.Redis, "from_url", lambda *args, **kwargs: redis)

    def fetch(playlist_id):
        calls.append(playlist_id)
        return {"id": playlist_id, "title": "List", "items": []}

    monkeypatch.setattr(deezer, "playlist", fetch)
    assert deezer.cached_playlist("123")["title"] == "List"
    assert deezer.cached_playlist("123")["title"] == "List"
    assert calls == ["123"]


def test_short_link_checks_redirect_target_before_using_it(monkeypatch):
    requests = []

    def respond(request):
        requests.append(str(request.url))
        return httpx.Response(302, headers={"location": "https://www.deezer.com/ru/playlist/123"})

    client = httpx.Client
    monkeypatch.setattr(deezer.httpx, "Client", lambda **kwargs: client(
        transport=httpx.MockTransport(respond), **kwargs
    ))
    assert deezer.resolve_short_link("https://deezer.page.link/example") == "123"
    assert requests == ["https://deezer.page.link/example"]


def test_short_link_rejects_redirect_to_private_hosts(monkeypatch):
    requests = []

    def respond(request):
        requests.append(str(request.url))
        return httpx.Response(302, headers={"location": "http://127.0.0.1/private"})

    client = httpx.Client
    monkeypatch.setattr(deezer.httpx, "Client", lambda **kwargs: client(
        transport=httpx.MockTransport(respond), **kwargs
    ))
    with pytest.raises(HTTPException) as error:
        deezer.resolve_short_link("https://deezer.page.link/example")
    assert error.value.status_code == 422
    assert len(requests) == 1
