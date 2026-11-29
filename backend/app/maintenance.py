import argparse
import time

from sqlalchemy import select

from app.config import settings
from app.database import Session
from app.media import ensure_storage
from app.models import ImportJob, Track

TEMP_MAX_AGE_SECONDS = 24 * 60 * 60


def clean_old_temporary_files() -> int:
    ensure_storage()
    with Session() as db:
        active = db.scalars(
            select(ImportJob.temp_name).where(ImportJob.status.in_(["queued", "processing"]))
        ).all()
    active_stems = {name.rsplit(".", 1)[0] for name in active}
    removed = 0
    for path in (settings.storage_dir / "temp").iterdir():
        if not path.is_file() or path.name.split(".", 1)[0] in active_stems:
            continue
        if time.time() - path.stat().st_mtime < TEMP_MAX_AGE_SECONDS:
            continue
        path.unlink()
        removed += 1
    return removed


def orphan_files():
    ensure_storage()
    with Session() as db:
        tracks = db.scalars(select(Track)).all()
        audio = {track.file_name for track in tracks}
        artwork = {track.artwork_name for track in tracks if track.artwork_name}
    for folder, known in (("audio", audio), ("artwork", artwork)):
        for path in (settings.storage_dir / folder).iterdir():
            if (
                path.is_file()
                and path.name not in known
                and time.time() - path.stat().st_mtime >= TEMP_MAX_AGE_SECONDS
            ):
                yield path


def main():
    parser = argparse.ArgumentParser(description="List orphaned media and optionally remove it")
    parser.add_argument("--delete-orphans", action="store_true")
    args = parser.parse_args()
    for path in orphan_files():
        print(path)
        if args.delete_orphans:
            path.unlink()


if __name__ == "__main__":
    main()
