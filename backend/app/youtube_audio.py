"""Звук видео YouTube без видео: ссылка на аудиодорожку и её подготовка заранее.

Сервер не скачивает песню целиком: он получает через yt-dlp прямую ссылку на
аудиодорожку (формат 140, стерео AAC) и отдаёт телефону звук потоком. Получение
ссылки занимает несколько секунд, поэтому ссылки кешируются и готовятся заранее —
для песен, которые пользователь вот-вот откроет (первые в подборках и выдаче поиска,
следующие в очереди).
"""

import logging
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass

import httpx
import yt_dlp
from fastapi import HTTPException

from app.media import YOUTUBE_AUDIO_FORMAT

logger = logging.getLogger(__name__)

VIDEO_ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{11}$")
# Ссылки googlevideo живут около 6 часов; берём с запасом.
URL_TTL_SECONDS = 4 * 60 * 60
# Сколько ссылок готовится одновременно: каждая — запрос yt-dlp к YouTube.
PREFETCH_WORKERS = 3
MAX_PREFETCH_IDS = 50
WAIT_FOR_OTHER_RESOLVE_SECONDS = 60
EXTRACT_SOCKET_TIMEOUT_SECONDS = 30
UPSTREAM_CONNECT_TIMEOUT_SECONDS = 10.0
UPSTREAM_READ_TIMEOUT_SECONDS = 60.0


@dataclass(frozen=True)
class AudioSource:
    url: str
    headers: dict[str, str]
    resolved_at: float


_cache: dict[str, AudioSource] = {}
_in_flight: dict[str, threading.Event] = {}
_lock = threading.Lock()
_executor = ThreadPoolExecutor(max_workers=PREFETCH_WORKERS, thread_name_prefix="yt-audio")


def is_valid_video_id(video_id: str) -> bool:
    return bool(VIDEO_ID_PATTERN.match(video_id))


def resolve(video_id: str) -> AudioSource:
    """Ссылка на аудиодорожку из кеша или от YouTube.

    Если ту же ссылку уже получает другой запрос (например, предзагрузка), ждём его,
    а не запускаем yt-dlp второй раз.
    """
    while True:
        with _lock:
            cached = _cache.get(video_id)
            if cached and time.monotonic() - cached.resolved_at < URL_TTL_SECONDS:
                return cached
            event = _in_flight.get(video_id)
            is_owner = event is None
            if is_owner:
                event = threading.Event()
                _in_flight[video_id] = event
        if not is_owner:
            event.wait(timeout=WAIT_FOR_OTHER_RESOLVE_SECONDS)
            continue
        try:
            source = _extract(video_id)
            with _lock:
                _cache[video_id] = source
            return source
        finally:
            with _lock:
                _in_flight.pop(video_id, None)
            event.set()


def forget(video_id: str) -> None:
    """Убирает ссылку из кеша: YouTube её больше не принимает."""
    with _lock:
        _cache.pop(video_id, None)


def prefetch(video_ids: list[str]) -> int:
    """Готовит ссылки в фоне. Возвращает, сколько ссылок поставлено в работу."""
    scheduled = 0
    for video_id in video_ids[:MAX_PREFETCH_IDS]:
        with _lock:
            cached = _cache.get(video_id)
            is_fresh = cached and time.monotonic() - cached.resolved_at < URL_TTL_SECONDS
            if is_fresh or video_id in _in_flight:
                continue
        _executor.submit(_prefetch_one, video_id)
        scheduled += 1
    return scheduled


def clear_cache() -> None:
    with _lock:
        _cache.clear()


_upstream: httpx.AsyncClient | None = None


def upstream_client() -> httpx.AsyncClient:
    """Общий клиент для googlevideo.

    Соединения переиспользуются: AVPlayer просит звук несколькими кусками подряд, и без
    этого каждый кусок заново открывал бы защищённое соединение с YouTube.
    Отдельной функцией, чтобы подменять в тестах.
    """
    global _upstream
    if _upstream is None or _upstream.is_closed:
        timeout = httpx.Timeout(
            UPSTREAM_READ_TIMEOUT_SECONDS,
            connect=UPSTREAM_CONNECT_TIMEOUT_SECONDS,
        )
        _upstream = httpx.AsyncClient(timeout=timeout, follow_redirects=True)
    return _upstream


def _prefetch_one(video_id: str) -> None:
    try:
        resolve(video_id)
    except HTTPException as error:
        # Предзагрузка — только ускорение: при ошибке песня получит ссылку при нажатии.
        logger.warning("Не удалось заранее получить звук %s: %s", video_id, error.detail)


def _extract(video_id: str) -> AudioSource:
    options = {
        "format": YOUTUBE_AUDIO_FORMAT,
        "quiet": True,
        "no_warnings": True,
        "noplaylist": True,
        "skip_download": True,
        "socket_timeout": EXTRACT_SOCKET_TIMEOUT_SECONDS,
    }
    try:
        with yt_dlp.YoutubeDL(options) as downloader:
            info = downloader.extract_info(
                f"https://www.youtube.com/watch?v={video_id}", download=False
            )
    except yt_dlp.utils.DownloadError as error:
        raise HTTPException(502, "YouTube не отдал звук этого видео") from error
    url = info.get("url") if isinstance(info, dict) else None
    if not url:
        raise HTTPException(502, "У видео нет подходящей аудиодорожки")
    headers = {str(key): str(value) for key, value in (info.get("http_headers") or {}).items()}
    return AudioSource(url=url, headers=headers, resolved_at=time.monotonic())
