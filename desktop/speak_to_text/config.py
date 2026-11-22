"""Application configuration, platform paths, and shared enums."""

from __future__ import annotations

import json
import os
import sys
from dataclasses import asdict, dataclass, field
from enum import Enum
from pathlib import Path
from typing import Any


class SpeechMode(str, Enum):
    ZH_TO_ZH = "zh_to_zh"
    EN_TO_EN = "en_to_en"
    ZH_TO_EN = "zh_to_en"
    EN_TO_ZH = "en_to_zh"

    @property
    def display_name(self) -> str:
        return {
            SpeechMode.ZH_TO_ZH: "中文",
            SpeechMode.EN_TO_EN: "英文",
            SpeechMode.ZH_TO_EN: "中 → 英",
            SpeechMode.EN_TO_ZH: "英 → 中",
        }[self]

    @property
    def requires_translation(self) -> bool:
        return self in (SpeechMode.ZH_TO_EN, SpeechMode.EN_TO_ZH)

    @property
    def source_language_code(self) -> str:
        return "zh" if self in (SpeechMode.ZH_TO_ZH, SpeechMode.ZH_TO_EN) else "en"

    @property
    def target_language_code(self) -> str:
        return "zh" if self in (SpeechMode.ZH_TO_ZH, SpeechMode.EN_TO_ZH) else "en"


class NoiseMode(str, Enum):
    OFF = "off"
    GENERAL = "general"
    PERSONAL = "personal"

    @property
    def display_name(self) -> str:
        return {
            NoiseMode.OFF: "安静直通",
            NoiseMode.GENERAL: "所有人可用",
            NoiseMode.PERSONAL: "仅限本人",
        }[self]


class ASREngineKind(str, Enum):
    SHERPA_LOCAL = "sherpa_local"
    CLOUD_OPENAI = "cloud_openai"

    @property
    def display_name(self) -> str:
        return {
            ASREngineKind.SHERPA_LOCAL: "本地 · Sherpa Paraformer int8",
            ASREngineKind.CLOUD_OPENAI: "云端 · OpenAI 兼容 ASR",
        }[self]

    @property
    def short_name(self) -> str:
        return {
            ASREngineKind.SHERPA_LOCAL: "本地 Sherpa",
            ASREngineKind.CLOUD_OPENAI: "云端 ASR",
        }[self]


class CloudASRMode(str, Enum):
    HOLD_WHOLE = "hold"
    VAD_CHUNK = "vad_chunk"

    @property
    def display_name(self) -> str:
        return {
            CloudASRMode.HOLD_WHOLE: "松手整段识别",
            CloudASRMode.VAD_CHUNK: "VAD 停顿分句半实时",
        }[self]


def get_app_data_dir(platform_name: str | None = None) -> Path:
    """Returns the per-user application data directory for Windows, Linux, or macOS."""
    plat = platform_name or sys.platform
    if plat.startswith("win"):
        appdata = os.environ.get("APPDATA")
        base = Path(appdata) if appdata else Path.home() / "AppData" / "Roaming"
        return base / "SpeakToText"
    if plat == "darwin":
        return Path.home() / "Library" / "Application Support" / "SpeakToText"
    xdg_data = os.environ.get("XDG_DATA_HOME")
    base = Path(xdg_data) if xdg_data else Path.home() / ".local" / "share"
    return base / "SpeakToText"


def get_models_dir(platform_name: str | None = None) -> Path:
    """Returns the models storage directory across Windows/Linux/macOS."""
    return get_app_data_dir(platform_name) / "models"


def get_config_dir(platform_name: str | None = None) -> Path:
    """Returns the configuration directory across Windows/Linux/macOS."""
    plat = platform_name or sys.platform
    if plat.startswith("win") or plat == "darwin":
        return get_app_data_dir(plat)
    xdg_cfg = os.environ.get("XDG_CONFIG_HOME")
    base = Path(xdg_cfg) if xdg_cfg else Path.home() / ".config"
    return base / "SpeakToText"


@dataclass
class OpenAICompatConfig:
    base_url: str = ""
    model: str = ""
    temperature: float = 0.2
    timeout_seconds: float = 15.0
    disable_thinking: bool = True
    extra_json_string: str = '{"enable_thinking": false}'


@dataclass
class CloudASRConfig:
    base_url: str = ""
    model: str = ""
    language: str = "zh"
    prompt: str = ""
    timeout_seconds: float = 15.0
    mode: str = CloudASRMode.HOLD_WHOLE.value
    vad_rms_threshold: float = 0.015
    vad_silence_ms: int = 350
    vad_min_speech_ms: int = 1000
    vad_max_chunk_ms: int = 6000


@dataclass
class AppConfig:
    tcp_port: int = 19876
    pairing_token: str = ""
    speech_mode: str = SpeechMode.ZH_TO_ZH.value
    noise_mode: str = NoiseMode.OFF.value
    live_inject: bool = True
    ai_enabled: bool = False
    active_preset_id: str = "typo"
    asr_engine: str = ASREngineKind.SHERPA_LOCAL.value
    theme: str = "light"
    ai: OpenAICompatConfig = field(default_factory=OpenAICompatConfig)
    cloud_asr: CloudASRConfig = field(default_factory=CloudASRConfig)

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> AppConfig:
        ai_raw = raw.get("ai") if isinstance(raw.get("ai"), dict) else {}
        cloud_raw = raw.get("cloud_asr") if isinstance(raw.get("cloud_asr"), dict) else {}
        ai_cfg = OpenAICompatConfig(
            base_url=str(ai_raw.get("base_url", "")),
            model=str(ai_raw.get("model", "")),
            temperature=float(ai_raw.get("temperature", 0.2)),
            timeout_seconds=float(ai_raw.get("timeout_seconds", 15.0)),
            disable_thinking=bool(ai_raw.get("disable_thinking", True)),
            extra_json_string=str(ai_raw.get("extra_json_string", '{"enable_thinking": false}')),
        )
        cloud_cfg = CloudASRConfig(
            base_url=str(cloud_raw.get("base_url", "")),
            model=str(cloud_raw.get("model", "")),
            language=str(cloud_raw.get("language", "zh")),
            prompt=str(cloud_raw.get("prompt", "")),
            timeout_seconds=float(cloud_raw.get("timeout_seconds", 15.0)),
            mode=str(cloud_raw.get("mode", CloudASRMode.HOLD_WHOLE.value)),
            vad_rms_threshold=float(cloud_raw.get("vad_rms_threshold", 0.015)),
            vad_silence_ms=int(cloud_raw.get("vad_silence_ms", 350)),
            vad_min_speech_ms=int(cloud_raw.get("vad_min_speech_ms", 1000)),
            vad_max_chunk_ms=int(cloud_raw.get("vad_max_chunk_ms", 6000)),
        )
        return cls(
            tcp_port=int(raw.get("tcp_port", 19876)),
            pairing_token=str(raw.get("pairing_token", "")),
            speech_mode=str(raw.get("speech_mode", SpeechMode.ZH_TO_ZH.value)),
            noise_mode=str(raw.get("noise_mode", NoiseMode.OFF.value)),
            live_inject=bool(raw.get("live_inject", True)),
            ai_enabled=bool(raw.get("ai_enabled", False)),
            active_preset_id=str(raw.get("active_preset_id", "typo")),
            asr_engine=str(raw.get("asr_engine", ASREngineKind.SHERPA_LOCAL.value)),
            theme=str(raw.get("theme", "light")),
            ai=ai_cfg,
            cloud_asr=cloud_cfg,
        )


class ConfigStore:
    """Persists AppConfig as JSON in the user config directory."""

    def __init__(self, path: Path | None = None) -> None:
        self.path = path or (get_config_dir() / "config.json")

    def load(self) -> AppConfig:
        if not self.path.exists():
            return AppConfig()
        try:
            data = json.loads(self.path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return AppConfig.from_dict(data)
        except Exception:
            pass
        return AppConfig()

    def save(self, config: AppConfig) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text(
            json.dumps(config.to_dict(), ensure_ascii=False, indent=2),
            encoding="utf-8",
        )
