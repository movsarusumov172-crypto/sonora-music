import os
from contextlib import contextmanager
from functools import wraps

from app.config import settings


@contextmanager
def storage_lock():
    settings.storage_dir.mkdir(parents=True, exist_ok=True)
    path = settings.storage_dir / ".storage.lock"
    with path.open("a+b") as lock_file:
        if os.name == "nt":
            import msvcrt
            import time

            if os.fstat(lock_file.fileno()).st_size == 0:
                lock_file.write(b"0")
                lock_file.flush()
            while True:
                try:
                    lock_file.seek(0)
                    msvcrt.locking(lock_file.fileno(), msvcrt.LK_NBLCK, 1)
                    break
                except OSError:
                    time.sleep(0.1)
        else:
            import fcntl

            fcntl.flock(lock_file, fcntl.LOCK_EX)
        try:
            yield
        finally:
            if os.name == "nt":
                lock_file.seek(0)
                msvcrt.locking(lock_file.fileno(), msvcrt.LK_UNLCK, 1)
            else:
                fcntl.flock(lock_file, fcntl.LOCK_UN)


def serialize_storage(function):
    @wraps(function)
    def wrapped(*args, **kwargs):
        with storage_lock():
            return function(*args, **kwargs)

    return wrapped
