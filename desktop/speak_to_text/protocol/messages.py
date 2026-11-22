"""Wire protocol constants, message types, and JSON payload definitions (100% aligned with docs/protocol.md)."""

from __future__ import annotations

import json
from dataclasses import dataclass
from enum import IntEnum
from typing import Any, TypeVar


class ProtocolConstants:
    MAGIC0: int = 0x53  # 'S'
    MAGIC1: int = 0x54  # 'T'
    MAGIC: bytes = b"ST"
    HEADER_SIZE: int = 7
    MAX_PAYLOAD_SIZE: int = 4 * 1024 * 1024  # 4 MB
    DEFAULT_TCP_PORT: int = 19876
    BONJOUR_SERVICE_TYPE: str = "_speaktotext._tcp"
    BONJOUR_SERVICE_FULL: str = "_speaktotext._tcp.local."
    BLUETOOTH_SERVICE_UUID: str = "9A7F3C20-5B4E-4D1A-8E2B-7C1D9E4F6A01"
    BLUETOOTH_SERVICE_NAME: str = "SpeakToText"


class MsgType(IntEnum):
    AUTH = 0x01
    AUTH_OK = 0x02
    AUDIO_START = 0x03
    AUDIO_PCM = 0x04
    AUDIO_END = 0x05
    AUDIO_CANCEL = 0x06

    TEXT_PARTIAL = 0x10
    TEXT_AI_DELTA = 0x11
    TEXT_FINAL = 0x12
    ERROR = 0x13

    SYNC_CONFIG = 0x20
    CLIENT_TEXT_START = 0x30
    CLIENT_TEXT_PARTIAL = 0x31
    CLIENT_TEXT_FINAL = 0x32
    HEARTBEAT = 0x7F


@dataclass(frozen=True)
class ProtocolFrame:
    msg_type: MsgType
    payload: bytes = b""


@dataclass(frozen=True)
class AuthPayload:
    token: str
    device: str
    transport: str

    def to_dict(self) -> dict[str, Any]:
        return {
            "token": self.token,
            "device": self.device,
            "transport": self.transport,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> AuthPayload:
        return cls(
            token=str(data.get("token", "")),
            device=str(data.get("device", "")),
            transport=str(data.get("transport", "wifi")),
        )


@dataclass(frozen=True)
class PresetSummary:
    id: str
    name: str
    isBuiltin: bool

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "name": self.name,
            "isBuiltin": self.isBuiltin,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> PresetSummary:
        return cls(
            id=str(data["id"]),
            name=str(data["name"]),
            isBuiltin=bool(data.get("isBuiltin", False)),
        )


@dataclass(frozen=True)
class AuthOKPayload:
    speechMode: str
    liveInject: bool
    aiEnabled: bool
    activePresetId: str
    presets: list[PresetSummary]
    noiseMode: str | None = None
    voiceprintEnrolled: bool | None = None

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {
            "speechMode": self.speechMode,
            "liveInject": self.liveInject,
            "aiEnabled": self.aiEnabled,
            "activePresetId": self.activePresetId,
            "presets": [p.to_dict() for p in self.presets],
        }
        if self.noiseMode is not None:
            out["noiseMode"] = self.noiseMode
        if self.voiceprintEnrolled is not None:
            out["voiceprintEnrolled"] = self.voiceprintEnrolled
        return out

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> AuthOKPayload:
        presets = [PresetSummary.from_dict(p) for p in data.get("presets", [])]
        return cls(
            speechMode=str(data.get("speechMode", "zh_to_zh")),
            liveInject=bool(data.get("liveInject", True)),
            aiEnabled=bool(data.get("aiEnabled", False)),
            activePresetId=str(data.get("activePresetId", "typo")),
            presets=presets,
            noiseMode=data.get("noiseMode"),
            voiceprintEnrolled=data.get("voiceprintEnrolled"),
        )


@dataclass(frozen=True)
class AudioStartPayload:
    sampleRate: int = 16000
    channels: int = 1
    bitDepth: int = 16
    speechMode: str = "zh_to_zh"
    liveInject: bool = True
    aiEnabled: bool = False
    presetId: str | None = None
    noiseMode: str | None = None

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {
            "sampleRate": self.sampleRate,
            "channels": self.channels,
            "bitDepth": self.bitDepth,
            "speechMode": self.speechMode,
            "liveInject": self.liveInject,
            "aiEnabled": self.aiEnabled,
            "presetId": self.presetId,
        }
        if self.noiseMode is not None:
            out["noiseMode"] = self.noiseMode
        return out

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> AudioStartPayload:
        return cls(
            sampleRate=int(data.get("sampleRate", 16000)),
            channels=int(data.get("channels", 1)),
            bitDepth=int(data.get("bitDepth", 16)),
            speechMode=str(data.get("speechMode", "zh_to_zh")),
            liveInject=bool(data.get("liveInject", True)),
            aiEnabled=bool(data.get("aiEnabled", False)),
            presetId=data.get("presetId"),
            noiseMode=data.get("noiseMode"),
        )


@dataclass(frozen=True)
class TextPartialPayload:
    committed: str
    volatile: str
    translated: str
    latencyMs: int

    def to_dict(self) -> dict[str, Any]:
        return {
            "committed": self.committed,
            "volatile": self.volatile,
            "translated": self.translated,
            "latencyMs": self.latencyMs,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> TextPartialPayload:
        return cls(
            committed=str(data.get("committed", "")),
            volatile=str(data.get("volatile", "")),
            translated=str(data.get("translated", "")),
            latencyMs=int(data.get("latencyMs", 0)),
        )


@dataclass(frozen=True)
class TextAIDeltaPayload:
    text: str
    presetName: str

    def to_dict(self) -> dict[str, Any]:
        return {
            "text": self.text,
            "presetName": self.presetName,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> TextAIDeltaPayload:
        return cls(
            text=str(data.get("text", "")),
            presetName=str(data.get("presetName", "")),
        )


@dataclass(frozen=True)
class TextFinalPayload:
    raw: str
    translated: str
    final: str
    injected: bool
    totalMs: int

    def to_dict(self) -> dict[str, Any]:
        return {
            "raw": self.raw,
            "translated": self.translated,
            "final": self.final,
            "injected": self.injected,
            "totalMs": self.totalMs,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> TextFinalPayload:
        return cls(
            raw=str(data.get("raw", "")),
            translated=str(data.get("translated", "")),
            final=str(data.get("final", "")),
            injected=bool(data.get("injected", False)),
            totalMs=int(data.get("totalMs", 0)),
        )


@dataclass(frozen=True)
class ErrorPayload:
    code: str
    message: str

    def to_dict(self) -> dict[str, Any]:
        return {
            "code": self.code,
            "message": self.message,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> ErrorPayload:
        return cls(
            code=str(data.get("code", "")),
            message=str(data.get("message", "")),
        )


@dataclass(frozen=True)
class SyncConfigPayload:
    speechMode: str | None = None
    liveInject: bool | None = None
    aiEnabled: bool | None = None
    activePresetId: str | None = None
    presets: list[PresetSummary] | None = None
    noiseMode: str | None = None
    voiceprintEnrolled: bool | None = None

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {}
        if self.speechMode is not None:
            out["speechMode"] = self.speechMode
        if self.liveInject is not None:
            out["liveInject"] = self.liveInject
        if self.aiEnabled is not None:
            out["aiEnabled"] = self.aiEnabled
        if self.activePresetId is not None:
            out["activePresetId"] = self.activePresetId
        if self.presets is not None:
            out["presets"] = [p.to_dict() for p in self.presets]
        if self.noiseMode is not None:
            out["noiseMode"] = self.noiseMode
        if self.voiceprintEnrolled is not None:
            out["voiceprintEnrolled"] = self.voiceprintEnrolled
        return out

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> SyncConfigPayload:
        raw_presets = data.get("presets")
        presets = [PresetSummary.from_dict(p) for p in raw_presets] if raw_presets is not None else None
        return cls(
            speechMode=data.get("speechMode"),
            liveInject=data.get("liveInject"),
            aiEnabled=data.get("aiEnabled"),
            activePresetId=data.get("activePresetId"),
            presets=presets,
            noiseMode=data.get("noiseMode"),
            voiceprintEnrolled=data.get("voiceprintEnrolled"),
        )


@dataclass(frozen=True)
class ClientTextStartPayload:
    speechMode: str = "zh_to_zh"
    liveInject: bool = True
    aiEnabled: bool = False
    presetId: str | None = None
    source: str = "ios_speech_analyzer"

    def to_dict(self) -> dict[str, Any]:
        return {
            "speechMode": self.speechMode,
            "liveInject": self.liveInject,
            "aiEnabled": self.aiEnabled,
            "presetId": self.presetId,
            "source": self.source,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> ClientTextStartPayload:
        return cls(
            speechMode=str(data.get("speechMode", "zh_to_zh")),
            liveInject=bool(data.get("liveInject", True)),
            aiEnabled=bool(data.get("aiEnabled", False)),
            presetId=data.get("presetId"),
            source=str(data.get("source", "ios_speech_analyzer")),
        )


@dataclass(frozen=True)
class ClientTextPartialPayload:
    committed: str = ""
    volatile: str = ""

    @property
    def full_text(self) -> str:
        return self.committed + self.volatile

    def to_dict(self) -> dict[str, Any]:
        return {
            "committed": self.committed,
            "volatile": self.volatile,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> ClientTextPartialPayload:
        return cls(
            committed=str(data.get("committed", "")),
            volatile=str(data.get("volatile", "")),
        )


@dataclass(frozen=True)
class ClientTextFinalPayload:
    text: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {"text": self.text}

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> ClientTextFinalPayload:
        return cls(text=str(data.get("text", "")))


@dataclass(frozen=True)
class PairingQRPayload:
    v: int
    name: str
    host: str
    port: int
    token: str

    def to_dict(self) -> dict[str, Any]:
        return {
            "v": self.v,
            "name": self.name,
            "host": self.host,
            "port": self.port,
            "token": self.token,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> PairingQRPayload:
        return cls(
            v=int(data.get("v", 1)),
            name=str(data.get("name", "")),
            host=str(data.get("host", "")),
            port=int(data.get("port", ProtocolConstants.DEFAULT_TCP_PORT)),
            token=str(data.get("token", "")),
        )


T = TypeVar("T")


def encode_json_payload(obj: Any) -> bytes:
    """Encodes a protocol payload dataclass or dict to compact UTF-8 JSON bytes."""
    raw = obj.to_dict() if hasattr(obj, "to_dict") else obj
    return json.dumps(raw, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def decode_json_payload(payload: bytes, cls: type[T]) -> T:
    """Decodes UTF-8 JSON bytes into the target protocol dataclass."""
    parsed = json.loads(payload.decode("utf-8"))
    if not isinstance(parsed, dict):
        raise ValueError("Protocol JSON payload must be an object")
    return cls.from_dict(parsed)  # type: ignore[attr-defined]
