"""Поиск исполнителей по совместным прослушиваниям ListenBrainz."""

import re
import threading
import time
from difflib import SequenceMatcher

import httpx
from fastapi import HTTPException

from app.musicbrainz import user_agent

BASE_URL = "https://labs.api.listenbrainz.org"
ALGORITHM = "session_based_days_7500_session_300_contribution_5_threshold_10_limit_100_filter_True_skip_30"
CACHE_SECONDS = 24 * 60 * 60
REQUEST_TIMEOUT = 8.0
MAX_ARTISTS = 12
_cache: dict[tuple[str, str], tuple[float, list[str]]] = {}
_lock = threading.Lock()


def normalized(value: str) -> str:
    return " ".join(re.findall(r"[^\W_]+", value.casefold()))


def similar_artists(artist: str, title: str) -> list[str]:
    key = (normalized(artist), normalized(title))
    with _lock:
        cached = _cache.get(key)
        if cached and time.monotonic() - cached[0] < CACHE_SECONDS:
            return cached[1]
    result = _fetch(artist, title)
    with _lock:
        if len(_cache) >= 256:
            _cache.pop(next(iter(_cache)))
        _cache[key] = (time.monotonic(), result)
    return result


def _fetch(artist: str, title: str) -> list[str]:
    headers = {"User-Agent": user_agent(), "Accept": "application/json"}
    try:
        with httpx.Client(timeout=REQUEST_TIMEOUT, follow_redirects=False, headers=headers) as client:
            response = client.get(
                f"{BASE_URL}/recording-search/json", params={"query": f"{artist} {title}"}
            )
            response.raise_for_status()
            recordings = response.json()
            if not isinstance(recordings, list):
                raise TypeError("Unexpected recording response")
            recording = next((entry for entry in recordings if _matches(entry, artist, title)), None)
            if not recording:
                return []
            response = client.get(
                f"{BASE_URL}/recording-mbid-lookup/json",
                params={"recording_mbid": recording["recording_mbid"]},
            )
            response.raise_for_status()
            details = response.json()
            if not isinstance(details, list) or not details:
                return []
            artist_ids = details[0].get("artist_credit_mbids", [])
            if not artist_ids:
                return []
            response = client.get(
                f"{BASE_URL}/similar-artists/json",
                params={"artist_mbids": artist_ids[0], "algorithm": ALGORITHM},
            )
            response.raise_for_status()
            candidates = response.json()
            if not isinstance(candidates, list):
                raise TypeError("Unexpected artist response")
    except (httpx.HTTPError, ValueError, KeyError, TypeError) as error:
        raise HTTPException(503, "Сервис похожих исполнителей недоступен") from error

    seed = normalized(artist)
    seed_words = {word for word in seed.split() if len(word) >= 4}
    seen = {seed}
    result = []
    for entry in candidates:
        name = entry.get("name") if isinstance(entry, dict) else None
        if not isinstance(name, str) or not name.strip():
            continue
        key = normalized(name)
        candidate_words = {word for word in key.split() if len(word) >= 4}
        if not key or key in seen or key in seed or seed_words.intersection(candidate_words):
            continue
        seen.add(key)
        result.append(name.strip())
        if len(result) == MAX_ARTISTS:
            break
    return result


def _matches(entry: dict, artist: str, title: str) -> bool:
    if not isinstance(entry, dict) or not entry.get("recording_mbid"):
        return False
    candidate_artist = normalized(str(entry.get("artist_credit_name", "")))
    candidate_title = normalized(str(entry.get("recording_name", "")))
    artist_tokens = set(normalized(artist).split())
    if not artist_tokens.intersection(candidate_artist.split()):
        return False
    return SequenceMatcher(None, normalized(title), candidate_title).ratio() >= 0.6
