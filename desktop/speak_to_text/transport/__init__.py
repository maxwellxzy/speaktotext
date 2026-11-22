"""Transport layer: asyncio TCP_NODELAY server, mDNS/Bonjour broadcaster, and QR pairing."""

from .mdns import MdnsBroadcaster, MdnsStatus
from .pairing_qr import generate_qr_matrix, generate_qr_svg, pairing_json_string, primary_lan_ipv4
from .tcp_server import ClientSessionInfo, ServerCallbacks, SpeakToTextTCPServer

__all__ = [
    "ClientSessionInfo",
    "MdnsBroadcaster",
    "MdnsStatus",
    "ServerCallbacks",
    "SpeakToTextTCPServer",
    "generate_qr_matrix",
    "generate_qr_svg",
    "pairing_json_string",
    "primary_lan_ipv4",
]
