"""Prompt presets matching macOS PromptPreset.swift 1:1 with JSON persistence."""

from __future__ import annotations

import json
import uuid
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any

from ..config import get_config_dir
from ..protocol.messages import PresetSummary


@dataclass
class PromptPreset:
    id: str
    name: str
    pill_label: str
    is_builtin: bool
    system_prompt: str

    @property
    def summary(self) -> PresetSummary:
        return PresetSummary(id=self.id, name=self.name, isBuiltin=self.is_builtin)

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> PromptPreset:
        name = str(raw.get("name", ""))
        return cls(
            id=str(raw["id"]),
            name=name,
            pill_label=str(raw.get("pill_label") or name),
            is_builtin=bool(raw.get("is_builtin", False)),
            system_prompt=str(raw.get("system_prompt", "")),
        )


BUILTIN_PRESETS: list[PromptPreset] = [
    PromptPreset(
        id="typo",
        name="仅查错字",
        pill_label="仅查错字",
        is_builtin=True,
        system_prompt=(
            "你是一个高精度中文语音校对助手。仅修正同音错别字、明显漏字与基础标点，"
            "严格保持原句语气、语序和口语表达，不要改写句式或增删信息。仅输出修正后的纯文本。"
        ),
    ),
    PromptPreset(
        id="clean",
        name="去口语废话",
        pill_label="去废话",
        is_builtin=True,
        system_prompt=(
            "请去除口语中的语气词、重复卡顿与无意义垫词（如“嗯、那个、就是说、然后呢”），"
            "保留完整原意并输出通顺自然的单段文字，不添加多余解释。"
        ),
    ),
    PromptPreset(
        id="bullets",
        name="总结为 1、2、3 点",
        pill_label="1·2·3要点",
        is_builtin=True,
        system_prompt=(
            "请将口述内容提炼为清晰有序的条目清单，使用 1. 2. 3. 编号分点列出核心结论与待办，"
            "每点简洁明确，避免空话。"
        ),
    ),
    PromptPreset(
        id="formal",
        name="润色为书面语",
        pill_label="书面语",
        is_builtin=True,
        system_prompt=(
            "请将这段语音内容润色为得体、简洁、结构清晰的正式书面表达，适合发送工作邮件或文档记录，"
            "保留全部关键事实与数字。"
        ),
    ),
]


def _clone_builtin(preset: PromptPreset) -> PromptPreset:
    return PromptPreset(
        id=preset.id,
        name=preset.name,
        pill_label=preset.pill_label,
        is_builtin=preset.is_builtin,
        system_prompt=preset.system_prompt,
    )


class PromptPresetStore:
    """Manages built-in and custom AI post-processing presets with JSON persistence."""

    def __init__(self, path: Path | None = None, active_preset_id: str = "typo") -> None:
        self.path = path or (get_config_dir() / "presets.json")
        self.presets: list[PromptPreset] = self._load_or_default()
        if any(p.id == active_preset_id for p in self.presets):
            self.active_preset_id = active_preset_id
        else:
            self.active_preset_id = self.presets[0].id

    @property
    def active_preset(self) -> PromptPreset:
        for p in self.presets:
            if p.id == self.active_preset_id:
                return p
        return self.presets[0]

    def get(self, preset_id: str | None) -> PromptPreset:
        if preset_id:
            for p in self.presets:
                if p.id == preset_id:
                    return p
        return self.active_preset

    def add_custom(
        self,
        name: str | None = None,
        system_prompt: str = "请按照以下要求整理用户语音转写内容：",
    ) -> PromptPreset:
        custom_count = sum(1 for p in self.presets if not p.is_builtin) + 1
        final_name = (name or "").strip() or f"自定义预设 {custom_count}"
        created = PromptPreset(
            id=f"custom_{uuid.uuid4().hex[:8]}",
            name=final_name,
            pill_label=final_name,
            is_builtin=False,
            system_prompt=system_prompt,
        )
        self.presets.append(created)
        self.active_preset_id = created.id
        self.save()
        return created

    def update(self, preset_id: str, name: str, system_prompt: str) -> None:
        for p in self.presets:
            if p.id == preset_id:
                p.name = name
                if not p.is_builtin:
                    p.pill_label = name.strip() or "自定义"
                p.system_prompt = system_prompt
                self.save()
                return

    def reset_builtin(self, preset_id: str) -> None:
        default_map = {p.id: p for p in BUILTIN_PRESETS}
        if preset_id not in default_map:
            return
        for idx, p in enumerate(self.presets):
            if p.id == preset_id and p.is_builtin:
                self.presets[idx] = _clone_builtin(default_map[preset_id])
                self.save()
                return

    def delete_custom(self, preset_id: str) -> bool:
        for idx, p in enumerate(self.presets):
            if p.id == preset_id and not p.is_builtin:
                self.presets.pop(idx)
                if self.active_preset_id == preset_id:
                    self.active_preset_id = self.presets[0].id
                self.save()
                return True
        return False

    def summaries(self) -> list[PresetSummary]:
        return [p.summary for p in self.presets]

    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        payload = [p.to_dict() for p in self.presets]
        self.path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")

    def _load_or_default(self) -> list[PromptPreset]:
        if not self.path.exists():
            return [_clone_builtin(p) for p in BUILTIN_PRESETS]
        try:
            raw = json.loads(self.path.read_text(encoding="utf-8"))
            if isinstance(raw, list) and raw:
                loaded = [PromptPreset.from_dict(item) for item in raw if isinstance(item, dict)]
                return self._ensure_builtins(loaded)
        except Exception:
            pass
        return [_clone_builtin(p) for p in BUILTIN_PRESETS]

    @staticmethod
    def _ensure_builtins(loaded: list[PromptPreset]) -> list[PromptPreset]:
        existing_ids = {p.id for p in loaded}
        result = list(loaded)
        for builtin in reversed(BUILTIN_PRESETS):
            if builtin.id not in existing_ids:
                result.insert(0, _clone_builtin(builtin))
        return result
