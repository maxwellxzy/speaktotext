"""LAN IPv4 discovery, pairing JSON formatting, and QR SVG/matrix generation."""

from __future__ import annotations

import json
import socket

from ..protocol.messages import PairingQRPayload, ProtocolConstants


def primary_lan_ipv4() -> str:
    """Discovers the primary non-loopback LAN IPv4 address using a UDP route probe."""
    sock: socket.socket | None = None
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.settimeout(0.2)
        sock.connect(("192.0.2.1", 80))
        ip = sock.getsockname()[0]
        if ip and not ip.startswith("127.") and not ip.startswith("169.254."):
            return ip
    except OSError:
        pass
    finally:
        if sock is not None:
            sock.close()

    try:
        hostname = socket.gethostname()
        for info in socket.getaddrinfo(hostname, None, socket.AF_INET):
            ip = str(info[4][0])
            if ip and not ip.startswith("127.") and not ip.startswith("169.254."):
                return ip
    except OSError:
        pass

    return "127.0.0.1"


def pairing_json_string(
    host: str | None = None,
    port: int = ProtocolConstants.DEFAULT_TCP_PORT,
    token: str = "",
    name: str | None = None,
) -> str:
    """Encodes pairing metadata into a compact JSON string matching docs/protocol.md."""
    resolved_host = host or primary_lan_ipv4()
    resolved_name = name or socket.gethostname() or "SpeakToText Desktop"
    payload = PairingQRPayload(
        v=1,
        name=resolved_name,
        host=resolved_host,
        port=int(port),
        token=token,
    )
    return json.dumps(payload.to_dict(), ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def generate_qr_matrix(text: str) -> list[list[bool]]:
    """Generates a 2D boolean QR module matrix using `qrcode` (or raises RuntimeError if missing)."""
    try:
        import qrcode
    except ImportError as exc:
        raise RuntimeError("Missing `qrcode` package for QR code generation") from exc

    qr = qrcode.QRCode(
        version=None,
        error_correction=qrcode.constants.ERROR_CORRECT_M,
        box_size=1,
        border=2,
    )
    qr.add_data(text)
    qr.make(fit=True)
    return [[bool(cell) for cell in row] for row in qr.get_matrix()]


def generate_qr_svg(text: str, size_px: int = 180) -> str:
    """Renders a crisp pure-SVG QR code string suitable for QtSvg / HTML."""
    matrix = generate_qr_matrix(text)
    dim = len(matrix)
    if dim == 0:
        return ""
    rects: list[str] = []
    for y, row in enumerate(matrix):
        for x, dark in enumerate(row):
            if dark:
                rects.append(f'<rect x="{x}" y="{y}" width="1" height="1"/>')
    body = "".join(rects)
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{size_px}" height="{size_px}" '
        f'viewBox="0 0 {dim} {dim}" shape-rendering="crispEdges">'
        f'<rect width="{dim}" height="{dim}" fill="#ffffff"/>'
        f'<g fill="#111318">{body}</g></svg>'
    )
