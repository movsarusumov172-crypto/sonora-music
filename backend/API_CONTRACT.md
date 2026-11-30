# Personal Music — API contract v1.0.0

Status: agreed starting specification for backend and iOS implementation; not a report of deployed functionality.
Machine-readable source of truth: `shared/openapi.json` (OpenAPI 3.1). Both agents must use the same files. No unilateral breaking changes; update both files and notify the other agent if an interface changes.

## Transport and conventions

- Base URL: `https://YOUR_VPS_DOMAIN/api/v1`. The domain is configurable in iOS settings; no production URL or token is supplied by this contract.
- JSON UTF-8, snake_case keys, UUID identifiers, ISO 8601 UTC timestamps, seconds for durations/positions, bytes for sizes, kbit/s for bitrate.
- Normal API requests use `Authorization: Bearer <TOKEN>`. Store the token in iOS Keychain and in server environment secrets; never log it. Health check is public and reveals no sensitive information.
- List endpoints return `{ "items": [], "total": 0, "limit": 50, "offset": 0 }`. Default limit 50, max 100, offset 0. Search source: all (default), library, youtube. Search uses the same pagination shape; external provider pagination may be mapped internally.
- Error body: `{ "code": "track_not_found", "message": "Track not found", "details": null }`. Normalize framework validation errors to this shape. Use 401 invalid/missing bearer, 403 forbidden/invalid signed URL, 404 missing resource, 409 conflict, 422 invalid payload, 429 rate limited, 507 insufficient storage. 204 responses have no body.
- Nullable response fields must be included with null when absent. Clients tolerate additive fields. No audio or images embedded as base64 in JSON.

## Endpoints

All paths relative to `/api/v1`.

| Method | Path | Request | Success |
|---|---|---|---|
| GET | /health | — | 200 Health |
| GET | /search | q, source, search_mode, limit, offset | 200 SearchResultPage |
| GET | /youtube/playlists/{playlist_id} | public YouTube playlist ID | 200 YouTubePlaylist |
| GET | /discover/categories | — | 200 DiscoverCategoryPage |
| GET | /discover/categories/{category_id}/items | limit, offset | 200 SearchResultPage |
| POST | /youtube/{video_id}/audio-link | — | 200 StreamLink |
| GET, HEAD | /youtube/{video_id}/audio | exp, sig; optional Range header | 200/206 audio/mp4 |
| POST | /youtube/audio/prefetch | YouTubeAudioPrefetch | 202 {scheduled} |
| GET | /tracks | limit, offset | 200 TrackPage |
| GET | /tracks/{id} | — | 200 Track |
| DELETE | /tracks/{id} | — | 204 |
| POST | /tracks/{id}/stream-link | — | 200 StreamLink |
| GET, HEAD | /tracks/{id}/stream | exp, sig; optional Range header | 200/206 binary or headers |
| GET | /tracks/{id}/artwork | exp, sig | 200 binary image |
| POST | /imports | ImportRequest | 202 ImportJob |
| GET | /imports/{id} | — | 200 ImportJob |
| POST | /uploads | multipart file, optional title, artist | 202 ImportJob |
| GET | /favorites | limit, offset | 200 TrackPage |
| POST, DELETE | /favorites/{track_id} | — | 204 |
| GET | /playlists | limit, offset | 200 PlaylistPage |
| POST | /playlists | PlaylistCreate | 201 Playlist |
| PATCH | /playlists/{id} | PlaylistPatch | 200 Playlist |
| DELETE | /playlists/{id} | — | 204 |
| GET | /playlists/{id}/tracks | limit, offset | 200 TrackPage |
| POST | /playlists/{id}/tracks | PlaylistAdd | 204 |
| DELETE | /playlists/{id}/tracks/{track_id} | — | 204 |
| PUT | /playlists/{id}/tracks/order | PlaylistOrder | 204 |
| POST | /playlists/{id}/share | — | 200 PlaylistShare |
| DELETE | /playlists/{id}/share | — | 204 |
| GET | /shared/playlists/{token} | public, no bearer | 200 SharedPlaylist |
| GET | /history | limit, offset | 200 HistoryEntryPage |
| POST | /history | HistoryCreate | 201 HistoryEntry |
| GET | /recommendations | limit, offset | 200 TrackPage |
| GET, PUT | /queue | PUT: Queue | 200 Queue |
| GET, PUT | /playback/state | PUT: PlaybackUpdate | 200 PlaybackState |
| GET | /storage | — | 200 Storage |

Every request and response schema is specified in `openapi.json`. Path identifiers are UUIDs. The signed playback and artwork routes are exceptions to bearer authentication.

## Search and import lifecycle

1. Search via GET /search?q=...&source=all. For an existing library item, `available_locally=true` means **on the VPS**, not downloaded to iPhone. `track_id` is the UUID of that server track.

### Sources and catalogs

- `source` selects where results come from: `all` (library, then YouTube, then MusicBrainz), `library`, `youtube` (external only), `musicbrainz` (catalog only). Unknown value: 422.
- **YouTube Music is the primary external search** via unauthenticated ytmusicapi; songs are returned in the existing YouTube result format. YouTube Data API remains a fallback on failure or empty results. Shorts and results under 60 seconds are excluded. Search totals represent the fetched results and pagination is limited to 200.
- **MusicBrainz is an additional catalog only.** It never filters, narrows or replaces YouTube results: its entries come as a separate block after the YouTube block, each labelled `source = "musicbrainz"`. A missing or failing MusicBrainz never breaks the search — the catalog just stays silent.
- Every result states its origin explicitly: `source` (`library` / `youtube` / `musicbrainz`), `source_label` (human readable) and `search_category` (`library` / `wide` / `music` / `catalog`). Original YouTube metadata is preserved as is: `channel`, `published_at`, `artwork_url`, `duration_seconds`.
- **No copyright inference.** The server does not decide whether a recording is official, licensed or free based on channel size, popularity or the unofficial nature of a release. No result carries such a flag, and clients must not derive one.
- **YouTube playlist links:** the client extracts the `list` ID and calls `GET /youtube/playlists/{playlist_id}`. YouTube Music is tried first; YouTube Data API is a fallback. The response contains at most 200 entries, excluding unavailable and short videos.
- YouTube imports use yt-dlp on the worker; the client can then save the imported track to the device. YouTube API policies restrict downloading and offline playback; source availability and rights must be respected.

### Search intent

- `search_mode` sets the search intent: `all`, `tracks`, `remix`, `slowed`, `sped_up`, `phonk`, `videos`. Unknown value: 422.
- The server resolves the intent from the query itself (Search Intent Resolver): words like `remix`, `rmx`, `mashup`, `cover`, `slowed`, `reverb`, `sped up`, `nightcore`, `phonk`, `brazilian funk`, `клип`, `трек` select the matching mode and add the matching search terms. Explicit mode words win over the default `all`; a mode chosen in the client wins over the words in the query.
- `all` keeps the query as is. The other modes add terms (`audio`, `remix`, `slowed reverb`, `sped up`, `phonk`, `official video`) and the resolver never drops a term the user already typed.
- The fallback YouTube Data API uses Russian relevance for Cyrillic queries and English otherwise.

2. For YouTube tracks, use the audio-link endpoint or POST /imports with `source=youtube` and a video ID. Direct audio imports use `source=direct_url` and are restricted to `ALLOWED_IMPORT_HOSTS`.
3. For personal audio files, POST /uploads (multipart/form-data, field `file`, optional `title` and `artist`). Both import endpoints return HTTP 202 and an ImportJob.
4. Poll GET /imports/{id} approximately every 1–2 seconds while visible; back off on temporary errors. Status is queued, processing, completed, failed. Progress may be null if unknown. Completed jobs have non-null track_id and progress=100; failed jobs include a useful error message.
5. Import deduplication: repeating a provider/source ID returns the existing active or completed job if the referenced file still exists. Uploads deduplicate by content hash. Never create duplicate audio storage for a repeated successful import.
6. On completion, GET /tracks/{track_id}, then request a fresh signed stream link. Refresh library. No fake success states.

## Home recommendations (discover)

- YouTube Data API does not expose a personal home feed, so recommendations are a fixed set of YouTube music categories: `GET /discover/categories` returns `{id, title, language: ru|foreign, mood: hits|sad|love}`.
- `GET /discover/categories/{id}/items` returns a SearchResultPage of YouTube videos for the category: YouTube search in the Music category with a category-specific query, region and relevance language, videos longer than 12 minutes excluded. Results are cached on the server for 6 hours to stay within the API quota. Unknown category: 404; missing YouTube key or YouTube failure: 503.
- Items use `source = "youtube"` and can play through the embedded YouTube player or be imported by the worker. Categories are ordered by the user's listening history stored on the device.

## YouTube audio without video

- `POST /youtube/{video_id}/audio-link` (bearer) returns a signed StreamLink to `/youtube/{video_id}/audio` and starts resolving the audio track on the server. The iOS app plays YouTube songs in its own player through this link; no video is transferred.
- `GET/HEAD /youtube/{video_id}/audio?exp&sig` is a signed media URL (no bearer). The server obtains the direct audio-only URL (format 140, stereo AAC in MP4) with yt-dlp, caches it for 4 hours and proxies bytes without storing them, forwarding Range and returning 200/206 with Content-Length and Content-Range. An expired upstream URL is resolved again once. Upstream failure: 502.
- `POST /youtube/audio/prefetch` `{"video_ids": [...]}` (up to 50) resolves audio URLs in the background (3 at a time) for songs the user is likely to open: the first tiles of home shelves, the first search results and the next songs of the queue. A prefetched song starts in about 1–2 s, otherwise resolving takes about 5–7 s.
- This path separates audio from YouTube video, which YouTube's API policies prohibit; it exists at the owner's explicit request for a private single-user server.

## Personal YouTube Music account

- Each server copy can connect one YouTube Music account. `PUT /ytmusic/account {"cookie"}` takes the `cookie` header of music.youtube.com, checks it against YouTube Music and stores browser headers in `STORAGE_DIR/secrets/ytmusic-browser.json` (mode 600). The cookie is never logged or echoed. `GET` reports `{connected}`, `DELETE` removes the file.
- OAuth device login is not offered: YouTube Music answered HTTP 400 to every call made with such a token (checked 2026-11-30).
- `GET /ytmusic/home` returns the account's home shelves. Each shelf has `songs` (SearchResult, `duration_seconds` null) and `playlists` (mixes and playlists as `{playlist_id, title, subtitle, artwork_url}`). Albums and artists are left out. The response is cached for 30 minutes; `refresh=true` reloads it. Without an account: 409; YouTube Music failure: 502.
- `GET /ytmusic/playlists/{playlist_id}` returns the songs of a mix or playlist as YouTubePlaylistOut, items playable through `/youtube/{video_id}/audio-link`. A mix that does not open as a playlist falls back to the radio queue (up to 100 songs).

## Shared playlists (web page for friends)

- `POST /playlists/{id}/share` (bearer) enables a public link and returns `{"url": "<PUBLIC_BASE_URL>/share/<token>"}`. It is idempotent. `Playlist.share_url` carries the same link, or null while the playlist is not shared. Without an HTTPS `PUBLIC_BASE_URL` the call returns 503.
- `DELETE /playlists/{id}/share` (bearer) disables the link: the old URL returns 404, and sharing again creates a different token. Stream and artwork URLs already handed out stay valid until they expire (`SIGNED_URL_TTL_SECONDS`, 6 hours by default), so a page that is already open can finish playing.
- The token is 22 URL-safe characters (16 random bytes) and is the only access check. Public routes are GET/HEAD only:
  - `/share/{token}`: an HTML page outside `/api/v1`, not in OpenAPI; 404 page for unknown or disabled tokens;
  - `/web/*`: its static CSS, JS and SVG files;
  - `/api/v1/shared/playlists/{token}`: `SharedPlaylist`.
- `SharedPlaylist` holds the name, `track_count` and up to 500 tracks. Each track has only id, title, artist, duration and signed `stream_url`/`artwork_url` links on the existing signed routes. Responses are `Cache-Control: no-store`. The page fetches the data again when a signed link expires.
- The page is plain HTML/CSS/JS without a build step. It uses a strict Content-Security-Policy, `noindex`, and lazy artwork loading because nginx rate-limits each IP.

## Audio delivery: mandatory AVPlayer compatibility

- POST /tracks/{id}/stream-link requires bearer authorization and returns `{ "stream_url": "https://.../api/v1/tracks/.../stream?exp=...&sig=...", "expires_at": "..." }`.
- Default signed URL validity: 6 hours (configurable). `exp` is Unix epoch seconds. `sig` is URL-safe HMAC-SHA256 with a dedicated server secret, covering resource kind, UUID and expiry (canonical message `stream:<uuid>:<exp>` or `artwork:<uuid>:<exp>`). Verify with constant-time comparison. Serve only via HTTPS. Reject expired, altered or mismatched signatures. Do not log full signed query strings. The iOS client treats URLs as opaque; it never computes signatures.
- Track.stream_url may be null; when non-null it is a signed URL, not a permanent public link. Always request a fresh stream-link before beginning a new playback session. On expiry during playback, obtain a new URL and resume from the saved position; no infinite retry loops. Obtain fresh URLs for queued tracks immediately before playback, not when queue is created.
- Track.artwork_url is null or an absolute signed URL; use the same expiration mechanism with resource kind artwork. Refresh track metadata when artwork URLs expire. Cache artwork independently using track ID; Playlist.artwork_url may be the first track's artwork or null.
- GET/HEAD support byte range requests, including open-ended and suffix ranges; return 206 with correct Content-Range and Content-Length; 416 for unsatisfiable supported range, including Content-Range: bytes */SIZE. Advertise Accept-Ranges: bytes. Full GET returns 200. HEAD has no body. Do not gzip audio or load whole files into RAM. Use correct content type, stable ETag, and Nginx internal file delivery where available. Multiple-range requests may be ignored with full 200.
- Preferred compatible container/codec: M4A/AAC or MP3. If remuxing compatible audio is sufficient, avoid lossy re-encoding. Verify actual playback, seeking and range support on physical iPhone. No unsupported AVURLAsset HTTP header tricks or permanent bearer token in stream URL.
- iOS AVPlayer streams by default; no persistent audio downloads unless user explicitly requests offline mode. Metadata and artwork caches are independent of VPS storage. Configure background audio and lock screen commands; test physical-device interruptions and route changes.

## User data semantics

- Favorite POST and DELETE are idempotent. Return 204 on repeated add/remove of a valid track.
- Playlists contain unique track IDs, in ordered sequence. POST with an existing member returns 409. Reorder payload is `{"track_ids":[...]}` containing exactly all current members, once each, in the intended order. A conflicting member set returns 409. Client must fetch full list before reordering. Deleting a playlist never deletes its audio files.
- Queue: `{"track_ids":[],"current_index":null,"shuffle":false,"repeat_mode":"off"}`. Duplicate tracks are allowed in queue. Index is zero-based; null for an empty queue, otherwise in bounds or null if no selection. Repeat modes: off, all, one. PUT replaces entire queue. Client owns immediate playback actions and persists the resulting queue, not one server request per playback tick.
- Playback update: `{"track_id":null,"position_seconds":0,"is_playing":false}`. Server adds `updated_at` and returns PlaybackState. Null track requires zero position and false is_playing. Save on track change, pause, backgrounding and periodically (~15 seconds) during playback; restore position, but do not autoplay unexpectedly on app launch. Single-user last-write-wins; no multi-device realtime sync in v1.
- History: `{"track_id":"<uuid>","position_seconds":42.5,"completed":false}`. Record on track end/change/stop; avoid event per time tick. Server generates id and played_at. GET newest first. Recommendations return library tracks only; simple history-based ranking is sufficient initially.
- GET /storage returns used_bytes (managed media storage), limit_bytes (configured quota), free_bytes (usable capacity limited by quota and filesystem), track_count. No automatic deletion of user library files. DELETE /tracks/{id} is explicit and removes related playlist/favorite/queue/playback references transactionally; ensure history remains consistent (remove affected history records in v1).

## Development and acceptance

Backend agent implements this contract, exports FastAPI runtime OpenAPI separately and compares required routes, methods, payloads and statuses to the canonical contract. Do not overwrite canonical files without coordination. Normalize errors and signed stream handling. Include tests for auth, invalid signatures, 200/206/416, seeking, CRUD, queue validation, quota, import job failure and restart recovery. Use an owned/generated test audio file, not unauthorized source downloads.

iOS agent implements typed Codable models and APIClient based on the canonical spec. MockAPIClient must use these same models and remain development-only. Explicitly handle loading/empty/error states, signed URL refresh, offline network errors, and 204 responses. Run Xcode build and physical-device audio checks where the environment permits; report anything untested.

Both agents: do not wait for the other agent to create the contract. This is the initial shared specification. Server base URL and token are runtime configuration. Integration is complete only after real VPS deployment and an iPhone end-to-end search/import/stream/seek/background playback test; this document does not claim that has been done.
