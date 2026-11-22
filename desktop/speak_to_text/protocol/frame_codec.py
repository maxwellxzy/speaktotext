"""Stateful incremental Big-Endian binary frame encoder/decoder.

Wire format (7-byte header + payload):
  - Magic[2]: 0x53 ('S'), 0x54 ('T')
  - Type[1]:  UInt8 MsgType (0x01 .. 0x7F)
  - Length[4]: Big-Endian UInt32 payload length (0 .. 4 * 1024 * 1024)
  - Payload[Length]: raw bytes (UTF-8 JSON or PCM16)
"""

from __future__ import annotations

import struct
from typing import Any

from .messages import MsgType, ProtocolConstants, ProtocolFrame, encode_json_payload

_HEADER_STRUCT = struct.Struct(">2sBI")


class FrameCodecError(Exception):
    """Base error for binary frame encoding/decoding failures."""


class PayloadTooLargeError(FrameCodecError):
    def __init__(self, size: int) -> None:
        self.size = size
        super().__init__(f"Frame payload size {size} exceeds max {ProtocolConstants.MAX_PAYLOAD_SIZE}")


class UnknownMsgTypeError(FrameCodecError):
    def __init__(self, raw_type: int) -> None:
        self.raw_type = raw_type
        super().__init__(f"Unknown message type: 0x{raw_type:02X}")


class FrameCodec:
    """Incremental stream frame decoder with Magic re-synchronization and OOM guard."""

    def __init__(self) -> None:
        self._buffer = bytearray()

    @property
    def buffered_byte_count(self) -> int:
        return len(self._buffer)

    def reset(self) -> None:
        self._buffer.clear()

    @staticmethod
    def encode(msg_type: MsgType | int, payload: bytes = b"") -> bytes:
        length = len(payload)
        if length > ProtocolConstants.MAX_PAYLOAD_SIZE:
            raise PayloadTooLargeError(length)
        type_byte = int(msg_type)
        if not (0 <= type_byte <= 0xFF):
            raise UnknownMsgTypeError(type_byte)
        header = _HEADER_STRUCT.pack(ProtocolConstants.MAGIC, type_byte, length)
        return header + payload if payload else header

    @classmethod
    def encode_json(cls, msg_type: MsgType | int, value: Any) -> bytes:
        return cls.encode(msg_type, encode_json_payload(value))

    def append(self, chunk: bytes) -> list[ProtocolFrame]:
        """Appends raw TCP/stream bytes and extracts all complete frames."""
        if chunk:
            self._buffer.extend(chunk)

        frames: list[ProtocolFrame] = []
        while True:
            if not self._resync_to_magic():
                break

            if len(self._buffer) < ProtocolConstants.HEADER_SIZE:
                break

            magic, type_raw, length = _HEADER_STRUCT.unpack_from(self._buffer, 0)
            if magic != ProtocolConstants.MAGIC:
                # Defensive: should not happen after _resync_to_magic
                del self._buffer[:1]
                continue

            if length > ProtocolConstants.MAX_PAYLOAD_SIZE:
                # Consume invalid header so caller can recover or close session cleanly.
                del self._buffer[: ProtocolConstants.HEADER_SIZE]
                raise PayloadTooLargeError(length)

            total_size = ProtocolConstants.HEADER_SIZE + length
            if len(self._buffer) < total_size:
                break

            payload = bytes(self._buffer[ProtocolConstants.HEADER_SIZE : total_size]) if length else b""
            del self._buffer[:total_size]

            try:
                msg_type = MsgType(type_raw)
            except ValueError as exc:
                raise UnknownMsgTypeError(type_raw) from exc

            frames.append(ProtocolFrame(msg_type=msg_type, payload=payload))

        return frames

    def _resync_to_magic(self) -> bool:
        """Advances buffer until `ST` (0x53 0x54) sits at index 0, keeping at most 1 trailing 0x53."""
        buf = self._buffer
        while len(buf) >= 2:
            if buf[0] == ProtocolConstants.MAGIC0 and buf[1] == ProtocolConstants.MAGIC1:
                return True
            idx = buf.find(ProtocolConstants.MAGIC0, 1)
            if idx == -1:
                buf.clear()
                return False
            del buf[:idx]
        return False
