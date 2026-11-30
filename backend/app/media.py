import hashlib
import http.client
import json
import logging
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

import httpx

from app.config import settings
from app.database import Session
from app.models import ImportJob, Track
from app.storage_lock import serialize_storage, storage_lock


class MediaProcessingError(Exception):
    pass


logger = logging.getLogger(__name__)
MAX_ARTWORK_BYTES = 5 * 1024 * 1024
ARTWORK_SIDE_PIXELS = 720
# Кадры YouTube в порядке качества и фильтр, вырезающий из них квадрат без полей.
# maxresdefault — 1280×720 без полей, есть не у всех видео. hqdefault — 480×360: кадр 16:9
# с чёрными полосами сверху и снизу, поэтому квадрат берём высотой с сам кадр (iw*9/16).
YOUTUBE_STILLS = (
    ("maxresdefault", "crop=ih:ih"),
    ("hqdefault", "crop=iw*9/16:iw*9/16"),
)


def save_youtube_artwork(video_id: str, checksum: str) -> str | None:
    """Сохраняет квадратную обложку из кадра YouTube (фиксированный хост, без перенаправлений)."""
    if not re.fullmatch(r"[A-Za-z0-9_-]{11}", video_id):
        return None
    for still_name, crop_filter in YOUTUBE_STILLS:
        filename = _save_square_still(video_id, still_name, crop_filter, checksum)
        if filename:
            return filename
    return None


def _save_square_still(
    video_id: str, still_name: str, crop_filter: str, checksum: str
) -> str | None:
    filename = checksum + ".jpg"
    destination = settings.storage_dir / "artwork" / filename
    downloaded = settings.storage_dir / "temp" / (checksum + ".cover.part")
    square = settings.storage_dir / "temp" / (checksum + ".square.part")
    try:
        if not _download_youtube_still(video_id, still_name, downloaded):
            return None
        subprocess.run(
            [
                "ffmpeg", "-nostdin", "-protocol_whitelist", "file,pipe", "-v", "error",
                "-i", str(downloaded), "-frames:v", "1",
                "-vf", f"{crop_filter},scale={ARTWORK_SIDE_PIXELS}:{ARTWORK_SIDE_PIXELS}",
                "-q:v", "3", "-f", "image2", "-update", "1", "-vcodec", "mjpeg", str(square),
            ],
            check=True,
            capture_output=True,
            timeout=30,
        )
        os.replace(square, destination)
        return filename
    except (httpx.HTTPError, OSError, subprocess.SubprocessError, MediaProcessingError) as error:
        logger.warning(
            "Не удалось сохранить обложку YouTube %s (%s): %s",
            video_id, still_name, type(error).__name__,
        )
        return None
    finally:
        downloaded.unlink(missing_ok=True)
        square.unlink(missing_ok=True)


def _download_youtube_still(video_id: str, still_name: str, target: Path) -> bool:
    """Скачивает кадр. False — у видео нет такого кадра (YouTube отвечает 404)."""
    with httpx.stream(
        "GET", f"https://i.ytimg.com/vi/{video_id}/{still_name}.jpg",
        follow_redirects=False, timeout=15.0,
    ) as response:
        if response.status_code == 404:
            return False
        response.raise_for_status()
        if not response.headers.get("content-type", "").lower().startswith("image/jpeg"):
            return False
        size = 0
        with target.open("wb") as image:
            for chunk in response.iter_bytes():
                size += len(chunk)
                if size > MAX_ARTWORK_BYTES:
                    raise MediaProcessingError("Обложка превышает допустимый размер")
                image.write(chunk)
    with target.open("rb") as image:
        return image.read(3) == b"\xff\xd8\xff"


FORMATS = {
    "mp3": (".mp3", "audio/mpeg"),
    "aac": (".aac", "audio/aac"),
    "flac": (".flac", "audio/flac"),
    "alac": (".m4a", "audio/mp4"),
}


def ensure_storage():
    for folder in ("audio", "artwork", "temp"):
        (settings.storage_dir / folder).mkdir(parents=True, exist_ok=True)


def available_bytes():
    ensure_storage()
    used = sum(path.stat().st_size for path in settings.storage_dir.rglob("*") if path.is_file())
    free = shutil.disk_usage(settings.storage_dir).free
    return max(0, min(settings.storage_limit_bytes - used, free - settings.min_free_bytes))


@serialize_storage
def process_upload(job_id: str):
    ensure_storage()
    with Session() as db:
        job = db.get(ImportJob, job_id)
        if not job or job.status in ("completed", "failed"):
            return
        source = settings.storage_dir / "temp" / job.temp_name
        job.status = "processing"
        db.commit()
        finished = False
        try:
            with source.open("rb") as media_file:
                header = media_file.read(16)
            is_mp3 = header.startswith(b"ID3") or (
                len(header) >= 2 and header[0] == 0xFF and header[1] & 0xE0 == 0xE0
            )
            is_audio = is_mp3 or header.startswith((b"fLaC", b"RIFF")) or header[4:8] == b"ftyp"
            if not is_audio:
                raise MediaProcessingError("Неподдерживаемый формат файла")
            result = subprocess.run(
                [
                    "ffprobe",
                    "-protocol_whitelist",
                    "file,pipe",
                    "-v",
                    "error",
                    "-show_format",
                    "-show_streams",
                    "-of",
                    "json",
                    str(source),
                ],
                check=True,
                capture_output=True,
                text=True,
                timeout=30,
            )
            info = json.loads(result.stdout)
            streams = [stream for stream in info["streams"] if stream.get("codec_type") == "audio"]
            if not streams:
                raise MediaProcessingError("Файл не содержит аудиодорожку")
            audio = streams[0]
            codec = audio.get("codec_name")
            extension, mime = FORMATS.get(codec, (".m4a", "audio/mp4"))
            compatible = codec in FORMATS
            if codec in ("aac", "alac"):
                extension, mime = ".m4a", "audio/mp4"
            output = source.with_suffix(".processed.part")
            output.unlink(missing_ok=True)
            command = [
                "ffmpeg",
                "-nostdin",
                "-protocol_whitelist",
                "file,pipe",
                "-v",
                "error",
                "-i",
                str(source),
                "-map",
                "0:a:0",
                "-vn",
                "-sn",
                "-dn",
                "-map_metadata",
                "0",
            ]
            if compatible:
                command += ["-c:a", "copy"]
            else:
                bitrate = int(audio.get("bit_rate") or info["format"].get("bit_rate") or 128000)
                command += ["-c:a", "aac", "-b:a", str(min(bitrate, 192000))]
            output_format = {".mp3": "mp3", ".flac": "flac"}.get(extension, "ipod")
            output_limit = available_bytes() - 1024 * 1024
            if output_limit <= 0:
                raise MediaProcessingError("Недостаточно места для обработки аудио")
            command += ["-fs", str(output_limit), "-f", output_format, str(output)]
            subprocess.run(command, check=True, capture_output=True, timeout=1800)
            bitrate_probe = subprocess.run(
                [
                    "ffprobe",
                    "-v",
                    "error",
                    "-select_streams",
                    "a:0",
                    "-show_entries",
                    "stream=bit_rate",
                    "-of",
                    "default=noprint_wrappers=1:nokey=1",
                    str(output),
                ],
                check=True,
                capture_output=True,
                text=True,
                timeout=30,
            )
            duration_probe = subprocess.run(
                [
                    "ffprobe",
                    "-v",
                    "error",
                    "-show_entries",
                    "format=duration",
                    "-of",
                    "default=noprint_wrappers=1:nokey=1",
                    str(output),
                ],
                check=True,
                capture_output=True,
                text=True,
                timeout=30,
            )
            original_duration = float(info["format"].get("duration") or 0)
            output_duration = float(duration_probe.stdout.strip())
            if (
                original_duration > 0
                and output_duration + max(0.3, original_duration * 0.03) < original_duration
            ):
                raise MediaProcessingError("Обработанный файл обрезан; проверьте доступное место")
            bitrate_text = bitrate_probe.stdout.strip()
            bitrate_kbps = int(bitrate_text) // 1000 if bitrate_text.isdecimal() else None
            digest = hashlib.sha256()
            with output.open("rb") as media_file:
                for chunk in iter(lambda: media_file.read(1024 * 1024), b""):
                    digest.update(chunk)
            checksum = digest.hexdigest()
            existing = db.query(Track).filter_by(sha256=checksum).first()
            if existing:
                job.track_id = existing.id
                if job.source == "youtube" and not existing.artwork_name:
                    existing.artwork_name = save_youtube_artwork(job.source_id, checksum)
            else:
                tags = {key.lower(): value for key, value in info["format"].get("tags", {}).items()}
                filename = checksum + extension
                target = settings.storage_dir / "audio" / filename
                size = output.stat().st_size
                artwork_name = None
                attached = [
                    stream
                    for stream in info["streams"]
                    if stream.get("disposition", {}).get("attached_pic") == 1
                ]
                if attached and available_bytes() > 6 * 1024 * 1024:
                    artwork_temp = source.with_suffix(".artwork.part")
                    artwork_temp.unlink(missing_ok=True)
                    subprocess.run(
                        [
                            "ffmpeg",
                            "-nostdin",
                            "-protocol_whitelist",
                            "file,pipe",
                            "-v",
                            "error",
                            "-i",
                            str(source),
                            "-map",
                            f"0:{attached[0]['index']}",
                            "-frames:v",
                            "1",
                            "-vf",
                            "scale=1000:1000:force_original_aspect_ratio=decrease",
                            "-f",
                            "image2",
                            "-update",
                            "1",
                            "-vcodec",
                            "mjpeg",
                            str(artwork_temp),
                        ],
                        check=True,
                        capture_output=True,
                        timeout=30,
                    )
                    if artwork_temp.stat().st_size <= 5 * 1024 * 1024:
                        artwork_name = checksum + ".jpg"
                        os.replace(artwork_temp, settings.storage_dir / "artwork" / artwork_name)
                if job.source == "youtube" and not artwork_name:
                    artwork_name = save_youtube_artwork(job.source_id, checksum)
                os.replace(output, target)
                track = Track(
                    title=job.title or tags.get("title") or "Без названия",
                    artist=job.artist or tags.get("artist") or "Неизвестный исполнитель",
                    album=tags.get("album"),
                    duration_seconds=float(info["format"].get("duration") or 0),
                    source=job.source,
                    source_id=job.source_id,
                    bitrate_kbps=bitrate_kbps,
                    file_size_bytes=size,
                    file_name=filename,
                    artwork_name=artwork_name,
                    mime_type=mime,
                    sha256=checksum,
                )
                db.add(track)
                db.flush()
                job.track_id = track.id
            job.status = "completed"
            job.progress = 100
            db.commit()
            finished = True
        except (
            MediaProcessingError,
            ValueError,
            KeyError,
            OSError,
            subprocess.SubprocessError,
        ) as error:
            db.rollback()
            job = db.get(ImportJob, job_id)
            job.status = "failed"
            if isinstance(error, MediaProcessingError):
                job.error = str(error)
            else:
                job.error = f"Не удалось обработать аудио: {type(error).__name__}"
            db.commit()
            finished = True
        finally:
            if finished:
                source.unlink(missing_ok=True)
                source.with_suffix(".processed.part").unlink(missing_ok=True)
                source.with_suffix(".artwork.part").unlink(missing_ok=True)


def process_import(job_id: str):
    from app.direct_import import ImportErrorDetail, download_audio

    ensure_storage()
    with Session() as db:
        job = db.get(ImportJob, job_id)
        if not job or job.status in ("completed", "failed"):
            return
        source = settings.storage_dir / "temp" / job.temp_name
        job.status = "processing"
        db.commit()
        source.unlink(missing_ok=True)
        for attempt in range(3):
            try:
                with storage_lock():
                    download_audio(job.source_id, source)
                break
            except (OSError, TimeoutError, http.client.HTTPException) as error:
                source.unlink(missing_ok=True)
                if attempt < 2:
                    time.sleep(2**attempt)
                    continue
                job.status = "failed"
                job.error = f"Не удалось получить файл: {type(error).__name__}"
                db.commit()
                return
            except ImportErrorDetail as error:
                source.unlink(missing_ok=True)
                job.status = "failed"
                job.error = str(error)
                db.commit()
                return
    process_upload(job_id)


# Формат 140 — стерео AAC 128 кбит/с в m4a: iPhone играет его без перекодирования.
# Запасной вариант — другой стерео AAC в m4a. Многоканальные форматы (5.1, 384 кбит/с)
# втрое тяжелее и на телефоне всё равно сводятся в стерео.
YOUTUBE_AUDIO_FORMAT = "140/bestaudio[ext=m4a][acodec^=mp4a][audio_channels<=2]"
# Параллельная загрузка фрагментов. Замер на 9,8 МБ: 1 поток — 19,6 с, 4 — 22,0 с,
# 8 — 15,0 с, 16 — 17,6 с.
YOUTUBE_CONCURRENT_FRAGMENTS = 8
YOUTUBE_SOCKET_TIMEOUT_SECONDS = 30


def youtube_download_command(video_id: str, output: os.PathLike, max_bytes: int) -> list[str]:
    """Команда yt-dlp: скачать звук видео в `output` без перекодирования.

    Решение JS-проверки YouTube выполняет пакет `yt-dlp-ejs` с deno — без него YouTube
    скрывает часть форматов. Метаданные печатаются в stdout одним JSON.
    """
    return [
        sys.executable,
        "-m",
        "yt_dlp",
        "--ignore-config",
        "--no-playlist",
        "--print-json",
        "--no-simulate",
        "--no-part",
        "--no-progress",
        "--max-filesize",
        str(max_bytes),
        "--socket-timeout",
        str(YOUTUBE_SOCKET_TIMEOUT_SECONDS),
        "--concurrent-fragments",
        str(YOUTUBE_CONCURRENT_FRAGMENTS),
        "-f",
        YOUTUBE_AUDIO_FORMAT,
        "-o",
        str(output),
        "--",
        f"https://www.youtube.com/watch?v={video_id}",
    ]


def process_youtube(job_id: str):
    ensure_storage()
    with Session() as db:
        job = db.get(ImportJob, job_id)
        if not job or job.status in ("completed", "failed"):
            return
        source = settings.storage_dir / "temp" / job.temp_name
        job.status = "processing"
        db.commit()
        try:
            with storage_lock():
                source.unlink(missing_ok=True)
                limit = min(settings.max_upload_bytes, available_bytes())
                if limit <= 0:
                    raise MediaProcessingError("Недостаточно места")
                download = subprocess.run(
                    youtube_download_command(job.source_id, source, limit),
                    check=True,
                    capture_output=True,
                    timeout=1800,
                )
                if not source.is_file() or source.stat().st_size > limit:
                    raise MediaProcessingError("Файл превышает доступный объём")
                try:
                    metadata = json.loads(download.stdout.decode("utf-8"))
                    title = metadata.get("title")
                    artist = metadata.get("artist") or metadata.get("uploader")
                    job.title = title[:300] if isinstance(title, str) and title.strip() else None
                    job.artist = (
                        artist[:300] if isinstance(artist, str) and artist.strip() else None
                    )
                    db.commit()
                except (ValueError, AttributeError) as error:
                    raise MediaProcessingError("Не удалось прочитать метаданные YouTube") from error
        except (MediaProcessingError, OSError, subprocess.SubprocessError) as error:
            source.unlink(missing_ok=True)
            job.status = "failed"
            job.error = (
                str(error)
                if isinstance(error, MediaProcessingError)
                else "Не удалось загрузить аудио из YouTube"
            )
            db.commit()
            return
    process_upload(job_id)
