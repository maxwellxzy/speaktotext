"""Unified async ASR engine interface and PCM audio helpers."""

from __future__ import annotations

import math
import struct
from abc import ABC, abstractmethod
from collections.abc import Awaitable, Callable
from dataclasses import dataclass

from ..config import NoiseMode, SpeechMode


class ASRError(Exception):
    """Error raised by local or cloud ASR engines."""


@dataclass(frozen=True)
class ASRPartialResult:
    committed: str
    volatile: str

    @property
    def full_text(self) -> str:
        return self.committed + self.volatile


PartialCallback = Callable[[ASRPartialResult], Awaitable[None] | None]


def compute_pcm16_rms(pcm16_le: bytes) -> float:
    """Computes normalized [0.0, 1.0] un-clamped RMS of 16-bit signed LE PCM bytes."""
    n = len(pcm16_le) // 2
    if n == 0:
        return 0.0
    samples = struct.unpack(f"<{n}h", pcm16_le[: n * 2])
    sq_sum = sum(s * s for s in samples)
    return math.sqrt(sq_sum / n) / 32768.0


class ASREngine(ABC):
    """Abstract async streaming ASR engine."""

    @property
    @abstractmethod
    def engine_name(self) -> str:
        ...

    async def warm_up(self, speech_mode: SpeechMode, noise_mode: NoiseMode = NoiseMode.OFF) -> None:
        return None

    @abstractmethod
    async def start_session(
        self,
        speech_mode: SpeechMode,
        on_partial: PartialCallback,
        noise_mode: NoiseMode = NoiseMode.OFF,
    ) -> None:
        ...

    @abstractmethod
    async def feed_pcm16(self, pcm_bytes: bytes) -> None:
        ...

    @abstractmethod
    async def finish_session(self) -> str:
        ...

    @abstractmethod
    async def cancel_session(self) -> None:
        ...
