"""Звук видео YouTube без видео: ссылка на аудиодорожку и её подготовка заранее.

Сервер не скачивает песню целиком: он получает через yt-dlp прямую ссылку на
аудиодорожку (формат 140, стерео AAC) и отдаёт телефону звук потоком. Получение
ссылки занимает несколько секунд, поэтому ссылки кешируются и готовятся заранее —
для песен, которые пользователь вот-вот откроет (первые в подборках и выдаче поиска,
следующие в очереди).
"""

import asyncio
import logging
import re
import threading
import time
from collections.abc import Awaitable, Callable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass

import httpx
import yt_dlp
from fastapi import HTTPException
from starlette.concurrency import run_in_threadpool

from app import audio_stats
from app.config import settings
from app.media import YOUTUBE_AUDIO_FORMAT

logger = logging.getLogger(__name__)

VIDEO_ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{11}$")
# Ссылки googlevideo живут около 6 часов; берём с запасом.
URL_TTL_SECONDS = 4 * 60 * 60
# Сколько ссылок готовится заранее одновременно: каждая — запуск yt-dlp (и deno для
# защиты YouTube), а у сервера 2 ядра. 15 одновременных запусков душили друг друга
# так, что звук не приходил и за минуту (замер 2026-11-30), а вместе с другими сервисами
# на VPS кончалась память и ядро убивало API. Поэтому на VPS заранее готовим по одной
# песне, а на домашнем ПК, который мощнее, число поднимают в его .env.
PREFETCH_WORKERS = settings.youtube_prefetch_workers
# Для песен, которые человек включил прямо сейчас; остальные ждут.
PLAYBACK_RESOLVE_SLOTS = settings.youtube_resolve_slots
# nginx-код «клиент ушёл»: песню уже переключили, звук никому не нужен.
CLIENT_CLOSED_REQUEST = 499
MAX_PREFETCH_IDS = 50
# Больше в очереди не держим: при быстром листании песни устаревают раньше, чем до них
# дойдёт очередь, а каждая — это запрос yt-dlp к YouTube.
MAX_QUEUED_PREFETCH = 30
# Ссылок в памяти не больше этого: устаревшие и самые старые выбрасываются.
MAX_CACHED_SOURCES = 2000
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
# Поставлены в подготовку, но ещё не начаты: повторная просьба их не дублирует.
_queued: set[str] = set()
_lock = threading.Lock()
_executor = ThreadPoolExecutor(max_workers=PREFETCH_WORKERS, thread_name_prefix="yt-audio")


_playback_slots = asyncio.Semaphore(PLAYBACK_RESOLVE_SLOTS)
# Включённые песни, которые ждут свободного места для yt-dlp: для панели на ПК.
_waiting_listeners = 0


def is_valid_video_id(video_id: str) -> bool:
    return bool(VIDEO_ID_PATTERN.match(video_id))


async def resolve_for_listener(
    video_id: str, is_gone: Callable[[], Awaitable[bool]]
) -> AudioSource:
    """Ссылка для песни, которую человек включил.

    Готовая ссылка отдаётся сразу. Новых получений идёт не больше `PLAYBACK_RESOLVE_SLOTS`
    одновременно; если пока песня ждала своей очереди, её уже переключили, yt-dlp для неё
    не запускается: при быстром листании сервер иначе готовил бы песни, которые никто
    не дослушает.
    """
    global _waiting_listeners
    cached = _fresh_cached(video_id)
    if cached:
        return cached
    _waiting_listeners += 1
    try:
        await _playback_slots.acquire()
    finally:
        _waiting_listeners -= 1
    try:
        if await is_gone():
            raise HTTPException(CLIENT_CLOSED_REQUEST, "Песню уже переключили")
        return await run_in_threadpool(resolve, video_id)
    finally:
        _playback_slots.release()


def waiting_count() -> int:
    """Песни в очереди на yt-dlp: заранее готовящиеся и включённые, но ждущие места."""
    with _lock:
        return len(_queued) + _waiting_listeners


def _fresh_cached(video_id: str) -> AudioSource | None:
    with _lock:
        cached = _cache.get(video_id)
        if cached and time.monotonic() - cached.resolved_at < URL_TTL_SECONDS:
            return cached
    return None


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
            started = audio_stats.resolve_started()
            succeeded = False
            try:
                source = _extract(video_id)
                succeeded = True
            finally:
                audio_stats.resolve_finished(started, succeeded)
            with _lock:
                _cache[video_id] = source
                _prune_cache()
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
            if is_fresh or video_id in _in_flight or video_id in _queued:
                continue
            if len(_queued) >= MAX_QUEUED_PREFETCH:
                break
            _queued.add(video_id)
        _executor.submit(_prefetch_one, video_id)
        scheduled += 1
    return scheduled


def _prune_cache() -> None:
    """Вызывается под `_lock`. Сначала уходят устаревшие ссылки, потом самые старые."""
    if len(_cache) <= MAX_CACHED_SOURCES:
        return
    now = time.monotonic()
    expired = [key for key, source in _cache.items() if now - source.resolved_at >= URL_TTL_SECONDS]
    for video_id in expired:
        del _cache[video_id]
    overflow = len(_cache) - MAX_CACHED_SOURCES
    if overflow > 0:
        oldest = sorted(_cache, key=lambda key: _cache[key].resolved_at)[:overflow]
        for video_id in oldest:
            del _cache[video_id]


def clear_cache() -> None:
    with _lock:
        _cache.clear()
        _queued.clear()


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
    with _lock:
        _queued.discard(video_id)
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
