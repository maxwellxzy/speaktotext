"""LCP incremental text differ with strict non-overrun backspace clamping."""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class LiveTextDiff:
    backspace_count: int
    append_text: str
    resulting_injected_text: str


class LiveTextDiffer:
    """Computes minimal backspace + append diffs against session-injected text.

    Safety invariant: `backspace_count` is ALWAYS `<= len(self.injected_text)`,
    so pre-existing text in the user's editor outside the current voice session
    can never be deleted.
    """

    def __init__(self, initial_injected_text: str = "") -> None:
        self._injected_text = initial_injected_text

    @property
    def injected_text(self) -> str:
        return self._injected_text

    def diff(self, target_text: str) -> LiveTextDiff:
        current = self._injected_text
        lcp = 0
        limit = min(len(current), len(target_text))
        while lcp < limit and current[lcp] == target_text[lcp]:
            lcp += 1

        # Strict clamp: never backspace past what this session actually injected.
        backspaces = min(len(current), len(current) - lcp)
        append_text = target_text[lcp:]
        self._injected_text = target_text
        return LiveTextDiff(
            backspace_count=backspaces,
            append_text=append_text,
            resulting_injected_text=target_text,
        )

    def cancel_all(self) -> LiveTextDiff:
        count = len(self._injected_text)
        self._injected_text = ""
        return LiveTextDiff(
            backspace_count=count,
            append_text="",
            resulting_injected_text="",
        )

    def reset(self) -> None:
        self._injected_text = ""
