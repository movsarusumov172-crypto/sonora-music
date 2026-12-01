"""Домашний ПК-помощник: yt-dlp работает на нём, VPS только передаёт звук.

ПК держит SSH-туннель до VPS, и через него VPS видит помощника по адресу
`AUDIO_HELPER_URL`. YouTube выдаёт ссылку на звук под IP того, кто её запросил,
поэтому VPS не может скачать звук сам по ссылке ПК — байты идут через помощника:
YouTube → ПК → туннель → VPS → телефон.

ПК бывает выключен. Перед первым обращением помощник коротко проверяется; ответ
помнится `HEALTHY_FOR_SECONDS`, а после сбоя ПК не трогается `PAUSE_AFTER_FAILURE_SECONDS`
— в это время VPS всё делает сам, как без помощника.
"""

import asyncio
import logging
import re
import ssl
import time
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit

import httpx

from app.config import settings

logger = logging.getLogger(__name__)

PROBE_TIMEOUT_SECONDS = 1.0
HEALTHY_FOR_SECONDS = 30.0
PAUSE_AFTER_FAILURE_SECONDS = 120.0
CONNECT_TIMEOUT_SECONDS = 3.0
# yt-dlp на ПК получает ссылку несколько секунд; потом байты идут без пауз.
READ_TIMEOUT_SECONDS = 60.0
# Ссылку помощника обновляем заранее, чтобы она не истекла посреди песни.
LINK_REFRESH_MARGIN_SECONDS = 600
# Целиком песню просим кусками: одним запросом без Range YouTube отдаёт звук
# со скоростью воспроизведения. Такой же размер куска берёт сам yt-dlp.
DOWNLOAD_CHUNK_BYTES = 10 * 1024 * 1024
ACCEPTED = 202
MAX_CACHED_LINKS = 2000
CONTENT_RANGE = re.compile(r"bytes (?P<start>\d+)-\d+/(?P<total>\d+)")


class HelperUnavailable(Exception):
    """ПК не ответил или ответил ошибкой: звук берётся на VPS."""


class HelperRefused(Exception):
    """ПК ответил, но YouTube не отдал звук: VPS попробует сам."""


_healthy_until = 0.0
_paused_until = 0.0
_probe_lock = asyncio.Lock()
_links: dict[str, tuple[str, float]] = {}
_client: httpx.AsyncClient | None = None


def is_configured() -> bool:
    return bool(settings.audio_helper_url and settings.audio_helper_token)


def _http() -> httpx.AsyncClient:
    """Общий клиент: соединения через туннель переиспользуются между кусками звука."""
    global _client
    if _client is None or _client.is_closed:
        # Сертификат ПК выпущен своим центром сертификации — проверяем по нему,
        # а не отключаем проверку.
        verify = ssl.create_default_context(cafile=settings.audio_helper_ca_file or None)
        _client = httpx.AsyncClient(
            base_url=settings.audio_helper_url.rstrip("/"),
            headers={"Authorization": f"Bearer {settings.audio_helper_token}"},
            timeout=httpx.Timeout(READ_TIMEOUT_SECONDS, connect=CONNECT_TIMEOUT_SECONDS),
            verify=verify,
        )
    return _client


def mark_failed(reason: str) -> None:
    global _healthy_until, _paused_until
    _healthy_until = 0.0
    _paused_until = time.monotonic() + PAUSE_AFTER_FAILURE_SECONDS
    logger.warning("ПК-помощник недоступен, звук берёт VPS: %s", reason)


async def is_available() -> bool:
    """Отвечает ли ПК сейчас. Сетевая проверка — не чаще раза в `HEALTHY_FOR_SECONDS`."""
    global _healthy_until
    if not is_configured():
        return False
    async with _probe_lock:
        now = time.monotonic()
        if now < _healthy_until:
            return True
        if now < _paused_until:
            return False
        try:
            response = await _http().post(
                "/api/v1/youtube/audio/prefetch",
                json={"video_ids": []},
                timeout=PROBE_TIMEOUT_SECONDS,
            )
        # OSError: например, нет файла центра сертификации ПК — тогда звук берёт VPS,
        # а не падает каждый запрос.
        except (httpx.HTTPError, OSError) as error:
            mark_failed(f"{type(error).__name__}: {error}")
            return False
        if response.status_code != ACCEPTED:
            mark_failed(f"проверка вернула {response.status_code}")
            return False
        _healthy_until = time.monotonic() + HEALTHY_FOR_SECONDS
        return True


async def _signed_path(video_id: str) -> str:
    """Путь к звуку на ПК с его подписью. Запрос ссылки заодно запускает там yt-dlp."""
    cached = _links.get(video_id)
    if cached and time.time() < cached[1]:
        return cached[0]
    try:
        response = await _http().post(f"/api/v1/youtube/{video_id}/audio-link")
    except httpx.HTTPError as error:
        mark_failed(type(error).__name__)
        raise HelperUnavailable from error
    if response.status_code != 200:
        mark_failed(f"ссылка на звук вернула {response.status_code}")
        raise HelperUnavailable
    try:
        body = response.json()
        parts = urlsplit(body["stream_url"])
        expires_at = datetime.fromisoformat(body["expires_at"]).timestamp()
    except (ValueError, KeyError, TypeError) as error:
        mark_failed("ссылка на звук пришла в неожиданном виде")
        raise HelperUnavailable from error
    path = f"{parts.path}?{parts.query}"
    if len(_links) >= MAX_CACHED_LINKS:
        # Ссылки нужны на минуты; при переполнении проще начать кеш заново.
        _links.clear()
    _links[video_id] = (path, expires_at - LINK_REFRESH_MARGIN_SECONDS)
    return path


async def open_stream(video_id: str, method: str, range_header: str | None) -> httpx.Response:
    """Открывает поток звука с ПК. Ответ нужно закрыть (`aclose`)."""
    path = await _signed_path(video_id)
    # Звук без сжатия: иначе длина не совпала бы с файлом для перемотки.
    headers = {"Accept-Encoding": "identity"}
    if range_header:
        headers["Range"] = range_header
    client = _http()
    try:
        response = await client.send(
            client.build_request(method, path, headers=headers), stream=True
        )
    except httpx.HTTPError as error:
        mark_failed(type(error).__name__)
        raise HelperUnavailable from error
    if response.status_code in (200, 206, 416):
        return response
    await response.aclose()
    _links.pop(video_id, None)
    if response.status_code >= 500 and response.status_code != 502:
        mark_failed(f"звук вернул {response.status_code}")
        raise HelperUnavailable
    # 502: ПК жив, но YouTube не отдал ему звук этого видео.
    raise HelperRefused(f"ПК не получил звук: код {response.status_code}")


async def download(video_id: str, target: Path, max_bytes: int) -> int:
    """Скачивает звук песни с ПК в файл кусками. Возвращает размер файла."""
    written = 0
    total: int | None = None
    with target.open("wb") as output:
        while total is None or written < total:
            last_byte = written + DOWNLOAD_CHUNK_BYTES - 1
            response = await open_stream(video_id, "GET", f"bytes={written}-{last_byte}")
            try:
                if response.status_code == 416:
                    raise HelperRefused("ПК не отдал запрошенный кусок звука")
                total = _total_size(response, written)
                if total > max_bytes:
                    raise HelperRefused("Файл превышает доступный объём")
                before = written
                async for chunk in response.aiter_bytes():
                    output.write(chunk)
                    written += len(chunk)
                if written == before and written < total:
                    # Пустой кусок повторялся бы бесконечно.
                    raise HelperRefused("ПК прислал пустой кусок звука")
            except httpx.HTTPError as error:
                mark_failed(type(error).__name__)
                raise HelperUnavailable from error
            finally:
                await response.aclose()
    return written


def _total_size(response: httpx.Response, already_written: int) -> int:
    """Полный размер файла из Content-Range (206) или Content-Length (200).

    Кусок должен начинаться ровно там, где закончился файл, — иначе файл молча
    собрался бы из повторов.
    """
    if response.status_code == 206:
        match = CONTENT_RANGE.fullmatch(response.headers.get("content-range", ""))
        if match and int(match["start"]) == already_written:
            return int(match["total"])
        raise HelperRefused("ПК прислал не тот кусок звука")
    content_length = response.headers.get("content-length", "")
    if response.status_code == 200 and already_written == 0 and content_length.isdigit():
        return int(content_length)
    raise HelperRefused("ПК не сообщил размер файла")


def reset() -> None:
    """Для тестов: забыть состояние проверки и ссылки."""
    global _healthy_until, _paused_until, _client
    _healthy_until = 0.0
    _paused_until = 0.0
    _links.clear()
    _client = None
