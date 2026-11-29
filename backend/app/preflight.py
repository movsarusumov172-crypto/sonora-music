import re
from urllib.parse import urlsplit

from app.config import settings


def configuration_errors() -> list[str]:
    errors = []
    if len(settings.api_token) < 32 or "replace-with" in settings.api_token:
        errors.append("API_TOKEN must be a unique random value of at least 32 characters")
    if len(settings.signing_secret) < 32 or "replace-with" in settings.signing_secret:
        errors.append("SIGNING_SECRET must be a unique random value of at least 32 characters")
    if settings.api_token and settings.api_token == settings.signing_secret:
        errors.append("API_TOKEN and SIGNING_SECRET must differ")
    url = urlsplit(settings.public_base_url)
    if (
        url.scheme != "https"
        or not url.hostname
        or url.username
        or url.password
        or url.query
        or url.fragment
        or re.fullmatch(r"(?:/[A-Za-z0-9_-]+)*/?", url.path) is None
    ):
        errors.append(
            "PUBLIC_BASE_URL must be HTTPS with a valid optional path and no credentials or query"
        )
    if not settings.database_url.startswith("postgresql+psycopg://"):
        errors.append("DATABASE_URL must use PostgreSQL with the psycopg driver")
    if settings.signed_url_ttl_seconds <= 0:
        errors.append("SIGNED_URL_TTL_SECONDS must be positive")
    if (
        settings.max_upload_bytes <= 0
        or settings.storage_limit_bytes <= 0
        or settings.min_free_bytes < 0
    ):
        errors.append("Storage limits are invalid")
    return errors


def main() -> None:
    errors = configuration_errors()
    if errors:
        for error in errors:
            print(error)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
