import logging

from redis import Redis
from rq import Queue, Worker
from sqlalchemy import select

from app.config import settings
from app.database import Session
from app.logging_config import configure_logging
from app.maintenance import clean_old_temporary_files
from app.models import ImportJob


def recover_jobs(queue: Queue) -> int:
    recovered = 0
    with Session() as db:
        jobs = db.scalars(select(ImportJob).where(ImportJob.status.in_(["queued", "processing"])))
        for job in jobs:
            path = settings.storage_dir / "temp" / job.temp_name
            if job.source == "upload" and not path.is_file():
                job.status = "failed"
                job.error = "Временный файл отсутствует после перезапуска"
                continue
            job.status = "queued"
            functions = {
                "direct_url": "app.media.process_import",
                "youtube": "app.media.process_youtube",
                "upload": "app.media.process_upload",
            }
            function = functions.get(job.source)
            if function is None:
                job.status = "failed"
                job.error = "Источник импорта больше не поддерживается"
                continue
            queue.enqueue(function, job.id, job_timeout=1900)
            recovered += 1
        db.commit()
    return recovered


if __name__ == "__main__":
    configure_logging()
    connection = Redis.from_url(settings.redis_url)
    queue = Queue("audio", connection=connection)
    recovered = recover_jobs(queue)
    removed = clean_old_temporary_files()
    logging.getLogger(__name__).info(
        "Recovered %s jobs; removed %s temporary files", recovered, removed
    )
    Worker([queue], connection=connection).work()
