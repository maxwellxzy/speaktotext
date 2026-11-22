"""Built-in prompts must stay identical to macOS PromptPreset.swift."""

import json
import re
from pathlib import Path

from speak_to_text.ai.presets import BUILTIN_PRESETS

SWIFT_FILE = Path(__file__).resolve().parents[2] / "macos/Sources/SpeakToTextCore/AI/PromptPreset.swift"


def test_builtin_prompts_match_macos():
    swift = SWIFT_FILE.read_text(encoding="utf-8")
    swift_prompts = {
        pid: json.loads(raw)
        for pid, raw in re.findall(r'id: "(\w+)",.*?systemPrompt: ("(?:[^"\\]|\\.)*")', swift, re.S)
    }
    assert swift_prompts == {p.id: p.system_prompt for p in BUILTIN_PRESETS}
