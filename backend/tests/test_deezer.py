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
