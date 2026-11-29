import base64
import hashlib
import hmac
import time
from datetime import UTC, datetime

from fastapi import HTTPException

from app.config import settings


def signature(kind: str, track_id: str, expiry: int) -> str:
    if not settings.signing_secret:
        raise HTTPException(503, "Не настроен ключ подписи")
    message = f"{kind}:{track_id}:{expiry}".encode()
    digest = hmac.new(settings.signing_secret.encode(), message, hashlib.sha256).digest()
    return base64.urlsafe_b64encode(digest).rstrip(b"=").decode()


def signed_url(kind: str, track_id: str) -> tuple[str, datetime]:
    if not settings.public_base_url.startswith("https://"):
        raise HTTPException(503, "Не настроен публичный HTTPS адрес")
    expiry = int(time.time()) + settings.signed_url_ttl_seconds
    value = signature(kind, track_id, expiry)
    base = settings.public_base_url.rstrip("/")
    url = f"{base}/api/v1/tracks/{track_id}/{kind}?exp={expiry}&sig={value}"
    return url, datetime.fromtimestamp(expiry, UTC)


def verify_signature(kind: str, track_id: str, expiry: str | None, value: str | None) -> None:
    if not expiry or not value or len(expiry) > 12 or not expiry.isdecimal():
        raise HTTPException(403, "Ссылка недействительна или истекла")
    expiry_timestamp = int(expiry)
    if expiry_timestamp <= int(time.time()) or not hmac.compare_digest(
        signature(kind, track_id, expiry_timestamp), value
    ):
        raise HTTPException(403, "Ссылка недействительна или истекла")
