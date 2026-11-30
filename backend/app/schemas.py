from datetime import datetime
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, Field


class SimilarArtistsOut(BaseModel):
    artists: list[str]


class DeezerLinkInput(BaseModel):
    url: str = Field(min_length=1, max_length=2048)


class DeezerLinkOut(BaseModel):
    playlist_id: str


class TrackOut(BaseModel):
    id: UUID
    title: str
    artist: str
    album: str | None
    duration_seconds: float
    artwork_url: str | None
    stream_url: str | None
    source: str
    source_id: str | None
    bitrate_kbps: int | None
    file_size_bytes: int | None
    is_favorite: bool
    created_at: datetime


class ImportOut(BaseModel):
    id: UUID
    status: str
    progress: int | None
    track_id: UUID | None
    error: str | None
    model_config = {"from_attributes": True}


class SearchResultOut(BaseModel):
    id: str
    title: str
    artist: str
    duration_seconds: float | None
    artwork_url: str | None
    source: str
    source_label: str | None
    source_id: str
    source_url: str | None
    track_id: UUID | None
    available_locally: bool
    can_import: bool
    search_category: str | None
    channel: str | None
    published_at: str | None
    album: str | None
    release_year: int | None


class YouTubePlaylistOut(BaseModel):
    id: str
    title: str
    channel: str
    artwork_url: str | None
    total_count: int
    truncated: bool
    items: list[SearchResultOut]


class YouTubeMusicCookieInput(BaseModel):
    # Заголовок cookie music.youtube.com: обычно 1–4 КБ.
    cookie: str = Field(min_length=20, max_length=16384)


class YouTubeMusicAccountOut(BaseModel):
    connected: bool


class YouTubeMusicPlaylistCardOut(BaseModel):
    playlist_id: str
    title: str
    subtitle: str | None
    artwork_url: str | None


class YouTubeMusicShelfOut(BaseModel):
    id: str
    title: str
    songs: list[SearchResultOut]
    playlists: list[YouTubeMusicPlaylistCardOut]


class YouTubeMusicHomeOut(BaseModel):
    shelves: list[YouTubeMusicShelfOut]


class PlaylistInput(BaseModel):
    name: str = Field(min_length=1, max_length=200)


class TrackInput(BaseModel):
    track_id: UUID


class TrackUpdate(BaseModel):
    title: str | None = Field(default=None, min_length=1, max_length=300)
    artist: str | None = Field(default=None, min_length=1, max_length=300)
    album: str | None = Field(default=None, max_length=300)


class HistoryInput(BaseModel):
    track_id: UUID
    position_seconds: float = Field(ge=0)
    completed: bool


class PlaylistOrder(BaseModel):
    track_ids: list[UUID]


class QueueInput(BaseModel):
    track_ids: list[UUID] = Field(max_length=1000)
    current_index: int | None = Field(ge=0)
    shuffle: bool
    repeat_mode: Literal["off", "all", "one"]


class PlaybackInput(BaseModel):
    track_id: UUID | None
    position_seconds: float = Field(ge=0)
    is_playing: bool


class ImportInput(BaseModel):
    source: str = Field(min_length=1, max_length=50)
    source_id: str = Field(min_length=1, max_length=2048)


class YouTubeAudioPrefetchInput(BaseModel):
    video_ids: list[str] = Field(max_length=50)
