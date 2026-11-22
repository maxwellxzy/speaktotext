"""Abstract text injector, DryRun test injector, and platform factory."""

from __future__ import annotations

import sys
from abc import ABC, abstractmethod
from dataclasses import dataclass


@dataclass(frozen=True)
class InjectionOp:
    kind: str  # "backspace" | "type_singleline" | "paste_multiline"
    backspace_count: int = 0
    text: str = ""


class TextInjector(ABC):
    """Cross-platform active-window text injection interface."""

    @property
    @abstractmethod
    def backend_name(self) -> str:
        ...

    @abstractmethod
    def apply_diff(self, backspace_count: int, append_text: str) -> None:
        """Applies `backspace_count` backspaces followed by typing/pasting `append_text`."""
        ...

    def inject_text(self, text: str) -> None:
        self.apply_diff(0, text)

    def diagnose(self) -> tuple[bool, str]:
        return True, f"{self.backend_name} 就绪"


class DryRunTextInjector(TextInjector):
    """In-memory simulated editor buffer for deterministic cross-platform tests & headless mode."""

    def __init__(self, pre_existing_text: str = "") -> None:
        self._pre_existing = pre_existing_text
        self.buffer = pre_existing_text
        self.operations: list[InjectionOp] = []

    @property
    def backend_name(self) -> str:
        return "dry-run"

    def apply_diff(self, backspace_count: int, append_text: str) -> None:
        if backspace_count > 0:
            self.operations.append(InjectionOp(kind="backspace", backspace_count=backspace_count))
            # Respect editor buffer boundary
            del_n = min(backspace_count, len(self.buffer))
            if del_n > 0:
                self.buffer = self.buffer[:-del_n]
        if append_text:
            kind = "paste_multiline" if ("\n" in append_text or "\r" in append_text) else "type_singleline"
            self.operations.append(InjectionOp(kind=kind, text=append_text))
            self.buffer += append_text


def create_text_injector(dry_run: bool = False) -> TextInjector:
    if dry_run:
        return DryRunTextInjector()
    if sys.platform.startswith("win"):
        from .win32_injector import Win32TextInjector

        return Win32TextInjector()
    if sys.platform.startswith("linux"):
        from .linux_injector import LinuxTextInjector

        return LinuxTextInjector()
    return DryRunTextInjector()
