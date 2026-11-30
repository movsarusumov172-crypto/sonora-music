import json

import httpx
import pytest
from fastapi import HTTPException

from app import spotify_embed


def test_embed_reads_tracks_and_filters_short(monkeypatch):
    tracks = [
        {"entityType": "track", "title": "Song", "subtitle": "Artist", "duration": 180000},
        {"entityType": "track", "title": "Short", "subtitle": "Artist", "duration": 59000},
    ]
    entity = {"title": "List", "subtitle": "Owner", "trackList": tracks}
    data = {"props": {"pageProps": {"state": {"data": {"entity": entity}}}}}
    html = '<script id="__NEXT_DATA__">' + json.dumps(data) + '</script>'
    client = httpx.Client
    monkeypatch.setattr(spotify_embed.httpx, "Client", lambda **kwargs: client(
        transport=httpx.MockTransport(lambda request: httpx.Response(200, text=html)), **kwargs
    ))
    result = spotify_embed.playlist("a" * 22)
    assert [item["title"] for item in result["items"]] == ["Song"]
    from app.schemas import YouTubePlaylistOut

    YouTubePlaylistOut.model_validate(result)
    assert result["truncated"] is True
    assert result["items"][0]["can_import"] is False


def test_embed_changes_report_error(monkeypatch):
    client = httpx.Client
    monkeypatch.setattr(spotify_embed.httpx, "Client", lambda **kwargs: client(
        transport=httpx.MockTransport(lambda request: httpx.Response(200, text="changed")), **kwargs
    ))
    with pytest.raises(HTTPException) as error:
        spotify_embed.playlist("a" * 22)
    assert error.value.status_code == 503


def test_invalid_playlist_id_rejected(monkeypatch):
    from fastapi.testclient import TestClient

    from app.config import settings
    from app.main import app

    monkeypatch.setattr(settings, "api_token", "test-secret")
    response = TestClient(app, headers={"Authorization": "Bearer test-secret"}).get(
        "/api/v1/spotify/playlists/not-an-id"
    )
    assert response.status_code == 422
