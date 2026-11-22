"""Optional mDNS/Bonjour service advertisement for `_speaktotext._tcp.local.`."""

from __future__ import annotations

import logging
import socket
from dataclasses import dataclass

from ..protocol.messages import ProtocolConstants

logger = logging.getLogger(__name__)


@dataclass(frozen=True)
class MdnsStatus:
    active: bool
    available: bool
    message: str


class MdnsBroadcaster:
    """Publishes `_speaktotext._tcp.local.` via `zeroconf`, degrading gracefully if unavailable."""

    def __init__(self, service_name: str | None = None) -> None:
        self._service_name = service_name or socket.gethostname() or "SpeakToText-Desktop"
        self._zeroconf = None
        self._service_info = None
        self._status = MdnsStatus(active=False, available=self._check_available(), message="未启动")

    @property
    def status(self) -> MdnsStatus:
        return self._status

    @staticmethod
    def _check_available() -> bool:
        try:
            import zeroconf  # noqa: F401
            return True
        except ImportError:
            return False

    def start(self, host_ip: str, port: int) -> MdnsStatus:
        self.stop()
        try:
            from zeroconf import IPVersion, ServiceInfo, Zeroconf
        except ImportError:
            self._status = MdnsStatus(
                active=False,
                available=False,
                message="未安装 zeroconf（已降级为扫码/手动 IP 连接）",
            )
            return self._status

        try:
            clean_name = self._service_name.replace(".", "-").strip() or "SpeakToText"
            full_name = f"{clean_name}.{ProtocolConstants.BONJOUR_SERVICE_FULL}"
            packed_ip = socket.inet_aton(host_ip if host_ip != "0.0.0.0" else "127.0.0.1")
            info = ServiceInfo(
                type_=ProtocolConstants.BONJOUR_SERVICE_FULL,
                name=full_name,
                addresses=[packed_ip],
                port=port,
                properties={b"v": b"1", b"platform": b"desktop"},
                server=f"{clean_name}.local.",
            )
            zc = Zeroconf(ip_version=IPVersion.V4Only)
            zc.register_service(info)
            self._zeroconf = zc
            self._service_info = info
            self._status = MdnsStatus(
                active=True,
                available=True,
                message=f"mDNS 已广播 {ProtocolConstants.BONJOUR_SERVICE_FULL} ({host_ip}:{port})",
            )
        except Exception as exc:
            logger.warning("Failed to start mDNS advertisement: %s", exc)
            self._zeroconf = None
            self._service_info = None
            self._status = MdnsStatus(
                active=False,
                available=True,
                message=f"mDNS 广播失败（仍支持扫码/手动 IP）：{exc}",
            )
        return self._status

    def stop(self) -> None:
        if self._zeroconf is not None:
            try:
                if self._service_info is not None:
                    self._zeroconf.unregister_service(self._service_info)
            except Exception:
                pass
            try:
                self._zeroconf.close()
            except Exception:
                pass
        self._zeroconf = None
        self._service_info = None
        self._status = MdnsStatus(active=False, available=self._check_available(), message="已停止")
