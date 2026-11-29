from pathlib import Path

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    database_url: str = "sqlite:///./music.db"
    redis_url: str = "redis://localhost:6379/0"
    api_token: str = ""
    storage_dir: Path = Path("storage")
    max_upload_bytes: int = 524288000
    storage_limit_bytes: int = 10737418240
    min_free_bytes: int = 1073741824
    youtube_api_key: str = ""
    musicbrainz_user_agent: str = ""
    use_x_accel: bool = False
    public_base_url: str = ""
    signing_secret: str = ""
    signed_url_ttl_seconds: int = 21600
    allowed_import_hosts: str = ""


settings = Settings()
