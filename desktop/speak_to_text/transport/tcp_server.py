"""Asyncio TCP_NODELAY server implementing the SpeakToText binary frame protocol."""

from __future__ import annotations

import asyncio
import logging
import socket
import struct
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Any

from ..protocol.frame_codec import FrameCodec, FrameCodecError
from ..protocol.messages import (
    AudioStartPayload,
    AuthOKPayload,
    AuthPayload,
    ClientTextFinalPayload,
    ClientTextPartialPayload,
    ClientTextStartPayload,
    ErrorPayload,
    MsgType,
    ProtocolConstants,
    ProtocolFrame,
    SyncConfigPayload,
    TextAIDeltaPayload,
    TextFinalPayload,
    TextPartialPayload,
    decode_json_payload,
)

logger = logging.getLogger(__name__)

_U64_BE = struct.Struct(">Q")


@dataclass
class ClientSessionInfo:
    peer_address: str
    device_name: str
    transport: str
    authenticated: bool = False
    last_rtt_ms: int | None = None


@dataclass
class ServerCallbacks:
    build_auth_ok: Callable[[], AuthOKPayload]
    on_client_connected: Callable[[ClientSessionInfo], Awaitable[None] | None] | None = None
    on_client_disconnected: Callable[[str], Awaitable[None] | None] | None = None
    on_rtt_updated: Callable[[int], Awaitable[None] | None] | None = None
    on_sync_config: Callable[[SyncConfigPayload], Awaitable[None] | None] | None = None
    on_audio_start: Callable[[AudioStartPayload], Awaitable[None] | None] | None = None
    on_audio_pcm: Callable[[bytes], Awaitable[None] | None] | None = None
    on_audio_end: Callable[[], Awaitable[None] | None] | None = None
    on_audio_cancel: Callable[[], Awaitable[None] | None] | None = None
    on_client_text_start: Callable[[ClientTextStartPayload], Awaitable[None] | None] | None = None
    on_client_text_partial: Callable[[ClientTextPartialPayload], Awaitable[None] | None] | None = None
    on_client_text_final: Callable[[ClientTextFinalPayload], Awaitable[None] | None] | None = None
    on_error: Callable[[str], Awaitable[None] | None] | None = None


async def _maybe_await(res: Any) -> None:
    if asyncio.iscoroutine(res):
        await res


class SpeakToTextTCPServer:
    """Single-active-client asyncio TCP server with TCP_NODELAY and FIFO audio/text dispatch queue."""

    def __init__(
        self,
        callbacks: ServerCallbacks,
        host: str = "0.0.0.0",
        port: int = ProtocolConstants.DEFAULT_TCP_PORT,
        pairing_token: str = "",
        heartbeat_interval_sec: float = 5.0,
    ) -> None:
        self.callbacks = callbacks
        self.host = host
        self.port = port
        self.pairing_token = pairing_token
        self.heartbeat_interval_sec = heartbeat_interval_sec

        self._server: asyncio.AbstractServer | None = None
        self._active_writer: asyncio.StreamWriter | None = None
        self._active_session: ClientSessionInfo | None = None
        self._write_lock = asyncio.Lock()
        self._audio_queue: asyncio.Queue[tuple[str, Any]] | None = None
        self._audio_worker_task: asyncio.Task[None] | None = None
        self._heartbeat_task: asyncio.Task[None] | None = None
        self._pending_pings: dict[bytes, int] = {}

    @property
    def is_running(self) -> bool:
        return self._server is not None and self._server.is_serving()

    @property
    def bound_port(self) -> int:
        if self._server and self._server.sockets:
            return int(self._server.sockets[0].getsockname()[1])
        return self.port

    @property
    def active_session(self) -> ClientSessionInfo | None:
        return self._active_session

    async def start(self) -> int:
        if self._server is not None:
            return self.bound_port
        self._server = await asyncio.start_server(
            self._handle_connection,
            host=self.host,
            port=self.port,
            reuse_address=True,
        )
        return self.bound_port

    async def stop(self) -> None:
        await self._close_active_client(reason="server stopping")
        if self._server is not None:
            self._server.close()
            await self._server.wait_closed()
            self._server = None

    def set_pairing_token(self, token: str) -> None:
        self.pairing_token = token

    async def send_frame(self, msg_type: MsgType, payload: bytes = b"") -> None:
        writer = self._active_writer
        if writer is None or writer.is_closing():
            return
        encoded = FrameCodec.encode(msg_type, payload)
        async with self._write_lock:
            if writer is self._active_writer and not writer.is_closing():
                writer.write(encoded)
                await writer.drain()

    async def send_json(self, msg_type: MsgType, payload_obj: Any) -> None:
        writer = self._active_writer
        if writer is None or writer.is_closing():
            return
        encoded = FrameCodec.encode_json(msg_type, payload_obj)
        async with self._write_lock:
            if writer is self._active_writer and not writer.is_closing():
                writer.write(encoded)
                await writer.drain()

    async def send_partial(self, payload: TextPartialPayload) -> None:
        await self.send_json(MsgType.TEXT_PARTIAL, payload)

    async def send_ai_delta(self, payload: TextAIDeltaPayload) -> None:
        await self.send_json(MsgType.TEXT_AI_DELTA, payload)

    async def send_final(self, payload: TextFinalPayload) -> None:
        await self.send_json(MsgType.TEXT_FINAL, payload)

    async def send_error(self, code: str, message: str) -> None:
        await self.send_json(MsgType.ERROR, ErrorPayload(code=code, message=message))

    async def send_sync_config(self, payload: SyncConfigPayload) -> None:
        await self.send_json(MsgType.SYNC_CONFIG, payload)

    async def send_heartbeat_ping(self) -> None:
        if self._active_session is None or not self._active_session.authenticated:
            return
        now_ns = time.monotonic_ns()
        token_bytes = _U64_BE.pack(now_ns)
        if len(self._pending_pings) > 16:
            self._pending_pings.clear()
        self._pending_pings[token_bytes] = now_ns
        await self.send_frame(MsgType.HEARTBEAT, token_bytes)

    async def _handle_connection(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        sock = writer.get_extra_info("socket")
        if sock is not None:
            try:
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            except OSError as exc:
                logger.debug("Unable to set TCP_NODELAY: %s", exc)

        peer = writer.get_extra_info("peername")
        peer_str = f"{peer[0]}:{peer[1]}" if isinstance(peer, tuple) and len(peer) >= 2 else str(peer)

        if self._active_writer is not None:
            await self._close_active_client(reason="replaced by new client")

        self._active_writer = writer
        self._active_session = ClientSessionInfo(
            peer_address=peer_str,
            device_name="Unknown Device",
            transport="wifi",
            authenticated=False,
        )
        self._pending_pings.clear()
        self._audio_queue = asyncio.Queue(maxsize=512)
        self._audio_worker_task = asyncio.create_task(self._run_audio_worker(self._audio_queue))
        self._heartbeat_task = asyncio.create_task(self._run_heartbeat_loop())

        codec = FrameCodec()
        disconnect_reason = "client disconnected"

        try:
            while not reader.at_eof():
                chunk = await reader.read(8192)
                if not chunk:
                    break
                try:
                    frames = codec.append(chunk)
                except FrameCodecError as exc:
                    disconnect_reason = f"frame error: {exc}"
                    await self.send_error("INVALID_FRAME", str(exc))
                    break

                for frame in frames:
                    keep_going = await self._dispatch_frame(frame, writer)
                    if not keep_going:
                        disconnect_reason = "authentication failed"
                        break
                else:
                    continue
                break
        except asyncio.CancelledError:
            disconnect_reason = "cancelled"
        except Exception as exc:
            disconnect_reason = str(exc)
            if self.callbacks.on_error:
                await _maybe_await(self.callbacks.on_error(f"TCP session error: {exc}"))
        finally:
            if self._active_writer is writer:
                await self._close_active_client(reason=disconnect_reason)
            else:
                try:
                    writer.close()
                    await writer.wait_closed()
                except Exception:
                    pass

    async def _dispatch_frame(self, frame: ProtocolFrame, writer: asyncio.StreamWriter) -> bool:
        mtype = frame.msg_type

        if mtype == MsgType.HEARTBEAT:
            sent_ns = self._pending_pings.pop(frame.payload, None)
            if sent_ns is not None:
                rtt_ms = max(0, (time.monotonic_ns() - sent_ns) // 1_000_000)
                if self._active_session is not None:
                    self._active_session.last_rtt_ms = rtt_ms
                if self.callbacks.on_rtt_updated:
                    await _maybe_await(self.callbacks.on_rtt_updated(rtt_ms))
            else:
                await self.send_frame(MsgType.HEARTBEAT, frame.payload)
            return True

        if mtype == MsgType.AUTH:
            try:
                auth = decode_json_payload(frame.payload, AuthPayload)
            except Exception as exc:
                await self.send_error("INVALID_FRAME", f"Invalid AUTH payload: {exc}")
                return False

            expected = self.pairing_token.strip()
            if expected and auth.token != expected and auth.transport != "bt":
                await self.send_error("AUTH_FAILED", "Invalid pairing token")
                return False

            if self._active_session is not None:
                self._active_session.device_name = auth.device or self._active_session.peer_address
                self._active_session.transport = auth.transport or "wifi"
                self._active_session.authenticated = True

            auth_ok = self.callbacks.build_auth_ok()
            await self.send_json(MsgType.AUTH_OK, auth_ok)
            if self.callbacks.on_client_connected and self._active_session is not None:
                await _maybe_await(self.callbacks.on_client_connected(self._active_session))
            return True

        if self._active_session is None or not self._active_session.authenticated:
            await self.send_error("AUTH_FAILED", "Client must authenticate before sending session frames")
            return False

        if mtype == MsgType.SYNC_CONFIG:
            try:
                sync = decode_json_payload(frame.payload, SyncConfigPayload)
            except Exception as exc:
                await self.send_error("INVALID_FRAME", f"Invalid SYNC_CONFIG payload: {exc}")
                return True
            if self.callbacks.on_sync_config:
                await _maybe_await(self.callbacks.on_sync_config(sync))
            return True

        if mtype == MsgType.AUDIO_START:
            try:
                start_payload = decode_json_payload(frame.payload, AudioStartPayload)
            except Exception as exc:
                await self.send_error("INVALID_FRAME", f"Invalid AUDIO_START payload: {exc}")
                return True
            if self._audio_queue is not None:
                await self._audio_queue.put(("start", start_payload))
            return True

        if mtype == MsgType.AUDIO_PCM:
            if self._audio_queue is not None:
                if self._audio_queue.full():
                    logger.warning("Audio PCM queue full; dropping oldest audio packet to preserve low latency")
                    try:
                        item = self._audio_queue.get_nowait()
                        if item[0] != "pcm":
                            await self._audio_queue.put(item)
                    except asyncio.QueueEmpty:
                        pass
                await self._audio_queue.put(("pcm", frame.payload))
            return True

        if mtype == MsgType.AUDIO_END:
            if self._audio_queue is not None:
                await self._audio_queue.put(("end", None))
            return True

        if mtype == MsgType.AUDIO_CANCEL:
            if self._audio_queue is not None:
                retained: list[tuple[str, Any]] = []
                while not self._audio_queue.empty():
                    try:
                        kind, data = self._audio_queue.get_nowait()
                        if kind != "pcm":
                            retained.append((kind, data))
                        self._audio_queue.task_done()
                    except asyncio.QueueEmpty:
                        break
                for item in retained:
                    await self._audio_queue.put(item)
                await self._audio_queue.put(("cancel", None))
            return True

        if mtype == MsgType.CLIENT_TEXT_START:
            try:
                ct_start = decode_json_payload(frame.payload, ClientTextStartPayload)
            except Exception as exc:
                await self.send_error("INVALID_FRAME", f"Invalid CLIENT_TEXT_START payload: {exc}")
                return True
            if self._audio_queue is not None:
                await self._audio_queue.put(("client_text_start", ct_start))
            return True

        if mtype == MsgType.CLIENT_TEXT_PARTIAL:
            try:
                ct_partial = decode_json_payload(frame.payload, ClientTextPartialPayload)
            except Exception as exc:
                await self.send_error("INVALID_FRAME", f"Invalid CLIENT_TEXT_PARTIAL payload: {exc}")
                return True
            if self._audio_queue is not None:
                await self._audio_queue.put(("client_text_partial", ct_partial))
            return True

        if mtype == MsgType.CLIENT_TEXT_FINAL:
            try:
                ct_final = decode_json_payload(frame.payload, ClientTextFinalPayload)
            except Exception as exc:
                await self.send_error("INVALID_FRAME", f"Invalid CLIENT_TEXT_FINAL payload: {exc}")
                return True
            if self._audio_queue is not None:
                await self._audio_queue.put(("client_text_final", ct_final))
            return True

        return True

    async def _run_audio_worker(self, queue: asyncio.Queue[tuple[str, Any]]) -> None:
        try:
            while True:
                kind, data = await queue.get()
                try:
                    if kind == "stop":
                        break
                    if kind == "start" and self.callbacks.on_audio_start:
                        await _maybe_await(self.callbacks.on_audio_start(data))
                    elif kind == "pcm" and self.callbacks.on_audio_pcm:
                        await _maybe_await(self.callbacks.on_audio_pcm(data))
                    elif kind == "end" and self.callbacks.on_audio_end:
                        await _maybe_await(self.callbacks.on_audio_end())
                    elif kind == "cancel" and self.callbacks.on_audio_cancel:
                        await _maybe_await(self.callbacks.on_audio_cancel())
                    elif kind == "client_text_start" and self.callbacks.on_client_text_start:
                        await _maybe_await(self.callbacks.on_client_text_start(data))
                    elif kind == "client_text_partial" and self.callbacks.on_client_text_partial:
                        await _maybe_await(self.callbacks.on_client_text_partial(data))
                    elif kind == "client_text_final" and self.callbacks.on_client_text_final:
                        await _maybe_await(self.callbacks.on_client_text_final(data))
                except Exception as exc:
                    logger.exception("Audio worker error on %s", kind)
                    if self.callbacks.on_error:
                        await _maybe_await(self.callbacks.on_error(str(exc)))
                finally:
                    queue.task_done()
        except asyncio.CancelledError:
            pass

    async def _run_heartbeat_loop(self) -> None:
        try:
            while True:
                await asyncio.sleep(self.heartbeat_interval_sec)
                if self._active_session and self._active_session.authenticated:
                    await self.send_heartbeat_ping()
        except asyncio.CancelledError:
            pass

    async def _close_active_client(self, reason: str) -> None:
        was_authenticated = bool(self._active_session and self._active_session.authenticated)

        if self._heartbeat_task is not None:
            self._heartbeat_task.cancel()
            try:
                await self._heartbeat_task
            except asyncio.CancelledError:
                pass
            self._heartbeat_task = None

        if self._audio_worker_task is not None:
            if self._audio_queue is not None:
                try:
                    self._audio_queue.put_nowait(("stop", None))
                except asyncio.QueueFull:
                    self._audio_worker_task.cancel()
            try:
                await asyncio.wait_for(self._audio_worker_task, timeout=1.0)
            except (asyncio.CancelledError, asyncio.TimeoutError):
                self._audio_worker_task.cancel()
            self._audio_worker_task = None
        self._audio_queue = None

        writer = self._active_writer
        self._active_writer = None
        self._active_session = None
        self._pending_pings.clear()

        if writer is not None:
            try:
                writer.close()
                await writer.wait_closed()
            except Exception:
                pass

        if was_authenticated and self.callbacks.on_client_disconnected:
            await _maybe_await(self.callbacks.on_client_disconnected(reason))
