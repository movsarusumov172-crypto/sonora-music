"""Панель домашнего ПК-помощника: держит SSH-туннель до VPS и показывает работу yt-dlp.

Запуск (из папки backend):
    .venv\\Scripts\\python.exe scripts\\helper_dashboard.py --env .local\\ios-local.env \\
        --tunnel-key .local\\sonora-tunnel-key --vps sonora-tunnel@<адрес VPS>

Пока окно открыто, туннель поднят: VPS отдаёт работу с YouTube этому ПК. Окно закрыли —
туннель закрылся, VPS через несколько секунд снова всё делает сам.
Только стандартная библиотека Python: панель не должна ничего доустанавливать.
"""

import argparse
import http.client
import json
import os
import ssl
import subprocess
import sys
import time
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path

REFRESH_SECONDS = 1.0
REQUEST_TIMEOUT_SECONDS = 2.0
# Туннель упал — пробуем снова не сразу, чтобы не долбить VPS при отключённом интернете.
RECONNECT_DELAY_SECONDS = 5.0
TUNNEL_LISTEN = "172.19.0.1:18090"
HELPER_PORT = 58001
BAR_WIDTH = 20
MEBIBYTE = 1024 * 1024

CLEAR_SCREEN = "\x1b[H\x1b[2J"
GREEN = "\x1b[32m"
RED = "\x1b[31m"
YELLOW = "\x1b[33m"
BOLD = "\x1b[1m"
DIM = "\x1b[2m"
RESET = "\x1b[0m"


@dataclass
class Tunnel:
    """SSH-процесс, который пробрасывает порт VPS на помощника этого ПК."""

    command: list[str]
    process: subprocess.Popen | None = None
    reconnects: int = 0
    connected_since: float | None = None
    retry_at: float = 0.0
    last_error: str = ""

    def keep_alive(self) -> None:
        if self.process and self.process.poll() is None:
            return
        if self.process:
            with self.process.stderr as stderr_pipe:
                stderr = stderr_pipe.read().decode(errors="replace").strip()
            self.last_error = stderr.splitlines()[-1] if stderr else "ssh завершился"
            self.process = None
            self.connected_since = None
            self.retry_at = time.monotonic() + RECONNECT_DELAY_SECONDS
            self.reconnects += 1
        if time.monotonic() < self.retry_at:
            return
        self.process = subprocess.Popen(
            self.command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        self.connected_since = time.monotonic()

    def close(self) -> None:
        if self.process and self.process.poll() is None:
            self.process.terminate()


@dataclass
class History:
    """Предыдущий замер — для скорости передачи."""

    bytes_sent: int | None = None
    measured_at: float = field(default_factory=time.monotonic)


def read_env(path: Path) -> dict[str, str]:
    values = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        name, separator, value = line.partition("=")
        if separator and not name.startswith("#"):
            values[name.strip()] = value.strip()
    return values


def fetch_stats(base_url: str, token: str, context: ssl.SSLContext) -> tuple[dict, float]:
    request = urllib.request.Request(
        f"{base_url}/api/v1/youtube/audio/stats", headers={"Authorization": f"Bearer {token}"}
    )
    started = time.monotonic()
    with urllib.request.urlopen(
        request, timeout=REQUEST_TIMEOUT_SECONDS, context=context
    ) as answer:
        stats = json.load(answer)
    return stats, (time.monotonic() - started) * 1000


def seconds(value: float | None) -> str:
    return "—" if value is None else f"{value:.1f} с"


def duration(total_seconds: float) -> str:
    minutes, secs = divmod(int(total_seconds), 60)
    hours, minutes = divmod(minutes, 60)
    return f"{hours} ч {minutes:02d} мин" if hours else f"{minutes} мин {secs:02d} с"


def bar(used: int, total: int) -> str:
    filled = round(BAR_WIDTH * min(used, total) / total) if total else 0
    return "█" * filled + "░" * (BAR_WIDTH - filled)


def tunnel_lines(tunnel: Tunnel) -> list[str]:
    if tunnel.process and tunnel.process.poll() is None:
        since = duration(time.monotonic() - (tunnel.connected_since or time.monotonic()))
        state = f"{GREEN}подключён{RESET} ({since})"
    else:
        wait = max(0.0, tunnel.retry_at - time.monotonic())
        state = f"{RED}нет связи{RESET}, повтор через {wait:.0f} с"
    lines = [f"Туннель до VPS     {state}   переподключений: {tunnel.reconnects}"]
    if tunnel.last_error:
        lines.append(f"{DIM}  последняя ошибка: {tunnel.last_error[:90]}{RESET}")
    return lines


def stats_lines(stats: dict, ping_ms: float, history: History) -> list[str]:
    now = time.monotonic()
    speed = ""
    if history.bytes_sent is not None and now > history.measured_at:
        rate = (stats["bytes_sent"] - history.bytes_sent) / (now - history.measured_at)
        speed = f"   сейчас {rate / MEBIBYTE:.2f} МБ/с"
    history.bytes_sent = stats["bytes_sent"]
    history.measured_at = now
    timing = stats["resolve_seconds"]
    slots = stats["resolve_slots"]
    return [
        (
            f"Помощник           {GREEN}отвечает{RESET} за {ping_ms:.0f} мс,"
            f" работает {duration(stats['uptime_seconds'])}"
        ),
        "",
        f"{BOLD}yt-dlp{RESET}",
        f"  сейчас            {bar(stats['resolving'], slots)} {stats['resolving']} из {slots}",
        f"  в очереди         {stats['waiting']}",
        (
            f"  готово            {GREEN}{stats['resolved']}{RESET}"
            f"   ошибок {RED if stats['failed'] else ''}{stats['failed']}{RESET}"
        ),
        (
            f"  время ссылки      последнее {seconds(timing['last'])}   мин {seconds(timing['min'])}"
            f"   сред {seconds(timing['avg'])}   макс {seconds(timing['max'])}"
        ),
        "",
        f"{BOLD}Звук{RESET}",
        f"  потоков сейчас    {stats['streaming']}   всего {stats['streams_total']}",
        f"  передано          {stats['bytes_sent'] / MEBIBYTE:.1f} МБ{speed}",
    ]


def draw(tunnel: Tunnel, body: list[str]) -> None:
    header = [
        f"{BOLD}Sonora — домашний ПК для yt-dlp{RESET}   {time.strftime('%H:%M:%S')}",
        "",
        *tunnel_lines(tunnel),
    ]
    footer = [
        "",
        f"{DIM}Закрой окно или нажми Ctrl+C — туннель закроется, VPS справится сам.{RESET}",
    ]
    sys.stdout.write(CLEAR_SCREEN + "\n".join(header + body + footer) + "\n")
    sys.stdout.flush()


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--env", type=Path, required=True, help="файл настроек помощника")
    parser.add_argument("--tunnel-key", type=Path, required=True, help="ключ SSH туннеля")
    parser.add_argument("--vps", required=True, help="пользователь@адрес VPS для туннеля")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    env = read_env(args.env)
    helper_host = env["PUBLIC_BASE_URL"].split("://", 1)[1].split(":", 1)[0].split("/", 1)[0]
    base_url = f"https://{helper_host}:{HELPER_PORT}"
    context = ssl.create_default_context(cafile=str(args.env.parent / "ios-local-ca.pem"))
    tunnel = Tunnel(
        command=[
            "ssh",
            "-N",
            "-i",
            str(args.tunnel_key),
            "-o",
            "ExitOnForwardFailure=yes",
            "-o",
            "ServerAliveInterval=15",
            "-o",
            "ServerAliveCountMax=3",
            "-o",
            "BatchMode=yes",
            "-R",
            f"{TUNNEL_LISTEN}:{helper_host}:{HELPER_PORT}",
            args.vps,
        ]
    )
    history = History()
    # Включает цветной вывод в консоли Windows; символы шкалы есть только в UTF-8.
    os.system("")
    sys.stdout.reconfigure(encoding="utf-8")
    try:
        while True:
            tunnel.keep_alive()
            try:
                stats, ping_ms = fetch_stats(base_url, env["API_TOKEN"], context)
                body = stats_lines(stats, ping_ms, history)
            # Любой сбой ответа помощника — повод показать его, а не закрыть туннель.
            except (OSError, ValueError, KeyError, http.client.HTTPException) as error:
                body = [
                    f"Помощник           {RED}не отвечает{RESET}: {error}",
                    f"{YELLOW}  Запусти задачу «Sonora YouTube helper» в Планировщике заданий.{RESET}",
                ]
            draw(tunnel, body)
            time.sleep(REFRESH_SECONDS)
    except KeyboardInterrupt:
        pass
    finally:
        tunnel.close()


if __name__ == "__main__":
    main()
