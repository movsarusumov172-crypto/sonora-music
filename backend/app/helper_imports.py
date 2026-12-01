"""Импорт песен YouTube через домашний ПК: пачками, без yt-dlp на VPS.

Без ПК импорт идёт в единственном worker по одной песне: yt-dlp на VPS тяжёлый.
С ПК VPS только принимает готовый звук — это сетевое ожидание, а не работа
процессора, поэтому песни скачиваются по `HELPER_IMPORT_SLOTS` сразу прямо в процессе
API. Дальше файл идёт в обычную обработку worker (`process_upload`): для звука
YouTube это быстрое копирование без перекодирования.

Если ПК пропал посреди песни, задача уходит в старый путь — yt-dlp на VPS.
"""

import asyncio
import logging

from redis import Redis
from redis.exceptions import RedisError
from rq import Queue
from starlette.concurrency import run_in_threadpool

from app import audio_helper, youtube_music
from app.config import settings
from app.database import Session
from app.media import available_bytes
from app.models import ImportJob

logger = logging.getLogger(__name__)

HELPER_IMPORT_SLOTS = 10
JOB_TIMEOUT_SECONDS = 1900

_slots = asyncio.Semaphore(HELPER_IMPORT_SLOTS)
# Ссылки на запущенные задачи: иначе сборщик мусора может остановить их на полпути.
_tasks: set[asyncio.Task] = set()


def start(job_id: str, video_id: str) -> None:
    """Ставит песню в скачивание с ПК. Вызывается из цикла событий API."""
    task = asyncio.get_running_loop().create_task(_run(job_id, video_id))
    _tasks.add(task)
    task.add_done_callback(_tasks.discard)


async def _run(job_id: str, video_id: str) -> None:
    async with _slots:
        try:
            await _download(job_id, video_id)
        except (audio_helper.HelperUnavailable, audio_helper.HelperRefused) as error:
            logger.warning("Импорт %s с ПК не удался, качает VPS: %s", video_id, error)
            await run_in_threadpool(_enqueue, job_id, "app.media.process_youtube")
            return
        except Exception:
            # Любая другая поломка тоже не должна оставить задачу висеть без очереди:
            # приложение ждало бы её вечно. Отдаём песню старому пути через VPS.
            logger.exception("Импорт %s с ПК сломался, качает VPS", video_id)
            await run_in_threadpool(_enqueue, job_id, "app.media.process_youtube")
            return
    await run_in_threadpool(_enqueue, job_id, "app.media.process_upload")


async def _download(job_id: str, video_id: str) -> None:
    temp_name = await run_in_threadpool(_mark_processing, job_id)
    # Делим свободное место на все одновременные скачивания: вместе они не превысят лимит.
    free = await run_in_threadpool(available_bytes)
    max_bytes = min(settings.max_upload_bytes, free // HELPER_IMPORT_SLOTS)
    target = settings.storage_dir / "temp" / temp_name
    try:
        await audio_helper.download(video_id, target, max_bytes)
    except BaseException:
        target.unlink(missing_ok=True)
        raise
    title, artist = await run_in_threadpool(youtube_music.song_details, video_id)
    await run_in_threadpool(_save_details, job_id, title, artist)


def _mark_processing(job_id: str) -> str:
    with Session() as db:
        job = db.get(ImportJob, job_id)
        job.status = "processing"
        db.commit()
        return job.temp_name


def _save_details(job_id: str, title: str | None, artist: str | None) -> None:
    with Session() as db:
        job = db.get(ImportJob, job_id)
        job.title = title
        job.artist = artist
        db.commit()


def _enqueue(job_id: str, function: str) -> None:
    try:
        Queue("audio", connection=Redis.from_url(settings.redis_url)).enqueue(
            function, job_id, job_timeout=JOB_TIMEOUT_SECONDS
        )
    except RedisError:
        logger.exception("Не удалось поставить импорт %s в очередь обработки", job_id)
        with Session() as db:
            job = db.get(ImportJob, job_id)
            job.status = "failed"
            job.error = "Очередь обработки недоступна"
            db.commit()
