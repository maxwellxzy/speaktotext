"""Optional system keyring credential storage with clear fallback warning."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path

from ..config import get_config_dir

SERVICE_NAME = "com.speaktotext.desktop"
AI_API_KEY_ACCOUNT = "openai-compat-api-key"
CLOUD_ASR_KEY_ACCOUNT = "cloud-asr-api-key"


@dataclass(frozen=True)
class KeyringResult:
    available: bool
    backend_name: str
    warning: str | None = None


class KeyringStore:
    """Stores API keys in the OS keyring when available, falling back to local config file."""

    def __init__(self, fallback_path: Path | None = None) -> None:
        self.fallback_path = fallback_path or (get_config_dir() / "secrets.fallback.json")

    @staticmethod
    def probe() -> KeyringResult:
        try:
            import keyring
            backend = keyring.get_keyring()
            backend_name = type(backend).__name__
            if "Fail" in backend_name or "Null" in backend_name:
                return KeyringResult(
                    available=False,
                    backend_name=backend_name,
                    warning="系统密钥环不可用（无可用 SecretService/Keyring 后端），已降级为本地配置文件存储",
                )
            return KeyringResult(available=True, backend_name=backend_name, warning=None)
        except Exception as exc:
            return KeyringResult(
                available=False,
                backend_name="unavailable",
                warning=f"未安装或无法访问 keyring（{exc}），已降级为本地配置文件存储",
            )

    def load_secret(self, account: str) -> str:
        probe = self.probe()
        if probe.available:
            try:
                import keyring

                val = keyring.get_password(SERVICE_NAME, account)
                if val is not None:
                    return val
            except Exception:
                pass
        return self._load_fallback().get(account, "")

    def save_secret(self, account: str, value: str) -> KeyringResult:
        probe = self.probe()
        if probe.available:
            try:
                import keyring

                if value:
                    keyring.set_password(SERVICE_NAME, account, value)
                else:
                    try:
                        keyring.delete_password(SERVICE_NAME, account)
                    except Exception:
                        pass
                return probe
            except Exception as exc:
                probe = KeyringResult(
                    available=False,
                    backend_name=probe.backend_name,
                    warning=f"写入系统密钥环失败（{exc}），已降级为本地配置文件存储",
                )

        data = self._load_fallback()
        if value:
            data[account] = value
        else:
            data.pop(account, None)
        self._save_fallback(data)
        return probe

    def _load_fallback(self) -> dict[str, str]:
        if not self.fallback_path.exists():
            return {}
        try:
            raw = json.loads(self.fallback_path.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                return {str(k): str(v) for k, v in raw.items()}
        except Exception:
            pass
        return {}

    def _save_fallback(self, data: dict[str, str]) -> None:
        self.fallback_path.parent.mkdir(parents=True, exist_ok=True)
        self.fallback_path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
