import http.client
import ipaddress
import socket
import ssl
import time
from pathlib import Path
from urllib.parse import urlsplit

from app.config import settings
from app.media import available_bytes


class ImportErrorDetail(Exception):
    pass


def validate_url(url: str) -> tuple[str, str, str]:
    try:
        parsed = urlsplit(url)
        host = parsed.hostname
        port = parsed.port
    except ValueError as error:
        raise ImportErrorDetail("Некорректный адрес") from error
    allowed = {
        name.strip().lower() for name in settings.allowed_import_hosts.split(",") if name.strip()
    }
    if (
        parsed.scheme != "https"
        or not host
        or parsed.username
        or parsed.password
        or port not in (None, 443)
        or host.lower() not in allowed
        or parsed.fragment
    ):
        raise ImportErrorDetail("Адрес не соответствует разрешённому HTTPS-источнику")
    blocked = ("youtube.com", "youtube-nocookie.com", "youtu.be", "googlevideo.com")
    if any(host == domain or host.endswith("." + domain) for domain in blocked):
        raise ImportErrorDetail("Скачивание из YouTube не поддерживается")
    try:
        ipaddress.ip_address(host)
    except ValueError:
        pass
    else:
        raise ImportErrorDetail("IP-адрес в URL запрещён")
    try:
        addresses = {item[4][0] for item in socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)}
    except socket.gaierror as error:
        raise ImportErrorDetail("Не удалось определить адрес источника") from error
    if not addresses or any(not ipaddress.ip_address(address).is_global for address in addresses):
        raise ImportErrorDetail("Источник указывает на запрещённый сетевой адрес")
    path = parsed.path or "/"
    if parsed.query:
        path += "?" + parsed.query
    return host, min(addresses), path


def download_audio(url: str, destination: Path) -> None:
    host, address, path = validate_url(url)
    limit = min(settings.max_upload_bytes, available_bytes())
    if limit <= 0:
        raise ImportErrorDetail("Недостаточно места")
    tls_context = ssl.create_default_context()
    connection = http.client.HTTPSConnection(host, timeout=30, context=tls_context)
    try:
        raw_socket = socket.create_connection((address, 443), timeout=15)
        connection.sock = tls_context.wrap_socket(raw_socket, server_hostname=host)
        connection.request(
            "GET", path, headers={"Host": host, "Accept": "audio/*,application/octet-stream"}
        )
        response = connection.getresponse()
        if response.status != 200:
            raise ImportErrorDetail(
                f"Источник вернул HTTP {response.status}; перенаправления запрещены"
            )
        content_length = response.getheader("Content-Length")
        if content_length and (not content_length.isdecimal() or int(content_length) > limit):
            raise ImportErrorDetail("Файл превышает доступный объём")
        received = 0
        started_at = time.monotonic()
        with destination.open("xb") as output:
            while chunk := response.read(1024 * 1024):
                if time.monotonic() - started_at > 1800:
                    raise ImportErrorDetail("Превышено время загрузки")
                received += len(chunk)
                if received > limit:
                    raise ImportErrorDetail("Файл превышает доступный объём")
                output.write(chunk)
        if received == 0:
            raise ImportErrorDetail("Источник вернул пустой файл")
    finally:
        connection.close()
