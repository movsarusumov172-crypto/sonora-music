"""Счётчики работы со звуком YouTube для панели в терминале домашнего ПК.

Только память процесса: после перезапуска счёт начинается заново. Время получения
ссылки помнится для последних `RECENT_RESOLVES` запусков yt-dlp — по ним считаются
минимум, среднее и максимум.
"""

import threading
import time
from collections import deque
from dataclasses import dataclass, field

RECENT_RESOLVES = 200


@dataclass
class _Counters:
    started_at: float = field(default_factory=time.time)
    resolving: int = 0
    resolved: int = 0
    failed: int = 0
    durations: deque[float] = field(default_factory=lambda: deque(maxlen=RECENT_RESOLVES))
    streaming: int = 0
    streams_total: int = 0
    bytes_sent: int = 0


_lock = threading.Lock()
_counters = _Counters()


def resolve_started() -> float:
    with _lock:
        _counters.resolving += 1
    return time.monotonic()


def resolve_finished(started: float, succeeded: bool) -> None:
    with _lock:
        _counters.resolving -= 1
        if succeeded:
            _counters.resolved += 1
            _counters.durations.append(time.monotonic() - started)
        else:
            _counters.failed += 1


def stream_opened() -> None:
    with _lock:
        _counters.streaming += 1
        _counters.streams_total += 1


def stream_sent(byte_count: int) -> None:
    with _lock:
        _counters.bytes_sent += byte_count


def stream_closed() -> None:
    with _lock:
        _counters.streaming -= 1


def snapshot(waiting: int, resolve_slots: int) -> dict:
    with _lock:
        durations = list(_counters.durations)
        return {
            "uptime_seconds": round(time.time() - _counters.started_at),
            "resolve_slots": resolve_slots,
            "resolving": _counters.resolving,
            "waiting": waiting,
            "resolved": _counters.resolved,
            "failed": _counters.failed,
            "resolve_seconds": {
                "last": round(durations[-1], 2) if durations else None,
                "min": round(min(durations), 2) if durations else None,
                "avg": round(sum(durations) / len(durations), 2) if durations else None,
                "max": round(max(durations), 2) if durations else None,
            },
            "streaming": _counters.streaming,
            "streams_total": _counters.streams_total,
            "bytes_sent": _counters.bytes_sent,
        }


def reset() -> None:
    """Для тестов."""
    global _counters
    with _lock:
        _counters = _Counters()
