import httpx
import pytest
from fastapi import HTTPException

from app import related_artists


def test_similar_artists_uses_matched_recording_and_excludes_seed(monkeypatch):
    related_artists._cache.clear()
    calls = []

    def respond(request):
        calls.append(request.url.path)
        if request.url.path == "/recording-search/json":
            return httpx.Response(200, json=[{
                "artist_credit_name": "MiyaGi & Andy Panda",
                "recording_name": "Kosandra",
                "recording_mbid": "recording-id",
            }])
        if request.url.path == "/recording-mbid-lookup/json":
            return httpx.Response(200, json=[{"artist_credit_mbids": ["artist-id"]}])
        return httpx.Response(200, json=[
            {"name": "Miyagi & Эндшпиль"},
            {"name": "Скриптонит"},
            {"name": "Скриптонит"},
            {"name": "TumaniYO"},
        ])

    original_client = httpx.Client
    monkeypatch.setattr(
        related_artists.httpx, "Client",
        lambda **kwargs: original_client(transport=httpx.MockTransport(respond), **kwargs),
    )
    assert related_artists.similar_artists("Miyagi & Andy Panda", "Kosandra") == [
        "Скриптонит", "TumaniYO"
    ]
    related_artists.similar_artists("Miyagi & Andy Panda", "Kosandra")
    assert len(calls) == 3


def test_does_not_accept_unrelated_recording():
    entry = {"recording_mbid": "x", "recording_name": "Kosandra", "artist_credit_name": "Other"}
    assert not related_artists._matches(entry, "Miyagi", "Kosandra")


def test_remote_failure_is_reported(monkeypatch):
    related_artists._cache.clear()
    original_client = httpx.Client
    monkeypatch.setattr(
        related_artists.httpx, "Client",
        lambda **kwargs: original_client(
            transport=httpx.MockTransport(lambda request: httpx.Response(503)), **kwargs
        ),
    )
    with pytest.raises(HTTPException) as error:
        related_artists.similar_artists("Miyagi", "Kosandra")
    assert error.value.status_code == 503


def test_similar_artists_endpoint_requires_valid_input(monkeypatch):
    from fastapi.testclient import TestClient

    from app.config import settings
    from app.main import app

    monkeypatch.setattr(settings, "api_token", "test-secret")
    client = TestClient(app, headers={"Authorization": "Bearer test-secret"})
    monkeypatch.setattr(related_artists, "similar_artists", lambda artist, title: ["Другой"])
    response = client.get(
        "/api/v1/recommendations/similar-artists", params={"artist": "Miyagi", "title": "Kosandra"}
    )
    assert response.status_code == 200
    assert response.json() == {"artists": ["Другой"]}
    assert client.get("/api/v1/recommendations/similar-artists", params={"artist": "x"}).status_code == 422
