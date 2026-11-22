"""End-to-end latency metrics & rolling history tracker aligned with Mac LatencyMetrics."""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timezone


@dataclass(frozen=True)
class LatencyStage:
    name: str
    ms: int

    def __post_init__(self) -> None:
        object.__setattr__(self, "ms", max(0, int(self.ms)))


@dataclass
class LatencyMetrics:
    engine_mode_name: str
    asr_start_ms: int
    finalize_ms: int
    inject_ms: int
    total_end_to_end_ms: int
    network_rtt_ms: int | None = None
    first_pcm_ms: int | None = None
    first_speech_pcm_to_first_char_ms: int | None = None
    avg_translation_ms: int | None = None
    ai_first_token_ms: int | None = None
    ai_total_ms: int | None = None
    timestamp: datetime = field(default_factory=lambda: datetime.now(timezone.utc))

    def __post_init__(self) -> None:
        self.asr_start_ms = max(0, self.asr_start_ms)
        self.finalize_ms = max(0, self.finalize_ms)
        self.inject_ms = max(0, self.inject_ms)
        self.total_end_to_end_ms = max(0, self.total_end_to_end_ms)
        if self.network_rtt_ms is not None:
            self.network_rtt_ms = max(0, self.network_rtt_ms)
        if self.first_pcm_ms is not None:
            self.first_pcm_ms = max(0, self.first_pcm_ms)
        if self.first_speech_pcm_to_first_char_ms is not None:
            self.first_speech_pcm_to_first_char_ms = max(0, self.first_speech_pcm_to_first_char_ms)
        if self.avg_translation_ms is not None:
            self.avg_translation_ms = max(0, self.avg_translation_ms)
        if self.ai_first_token_ms is not None:
            self.ai_first_token_ms = max(0, self.ai_first_token_ms)
        if self.ai_total_ms is not None:
            self.ai_total_ms = max(0, self.ai_total_ms)

    @staticmethod
    def elapsed_ms(start_ns: int, end_ns: int) -> int:
        if end_ns <= start_ns:
            return 0
        return (end_ns - start_ns) // 1_000_000

    @property
    def bottleneck_stage(self) -> LatencyStage:
        candidates = [
            LatencyStage("ASR 启动", self.asr_start_ms),
            LatencyStage("收尾定稿", self.finalize_ms),
            LatencyStage("上屏写入", self.inject_ms),
        ]
        if self.network_rtt_ms is not None:
            candidates.append(LatencyStage("网络 RTT", self.network_rtt_ms))
        if self.first_speech_pcm_to_first_char_ms is not None:
            candidates.append(LatencyStage("人声→首字", self.first_speech_pcm_to_first_char_ms))
        if self.avg_translation_ms is not None:
            candidates.append(LatencyStage("平均翻译", self.avg_translation_ms))
        if self.ai_first_token_ms is not None:
            candidates.append(LatencyStage("AI 首字", self.ai_first_token_ms))
        if self.ai_total_ms is not None:
            candidates.append(LatencyStage("AI 总耗时", self.ai_total_ms))
        return max(candidates, key=lambda s: s.ms)

    @property
    def bottleneck_summary(self) -> str:
        top = self.bottleneck_stage
        return f"{top.name} {top.ms}ms"


class LatencyHistoryTracker:
    """Rolling tracker keeping the last `capacity` rounds (default 5)."""

    def __init__(self, capacity: int = 5) -> None:
        self.capacity = max(1, capacity)
        self.samples: list[LatencyMetrics] = []

    def append(self, metrics: LatencyMetrics) -> None:
        self.samples.insert(0, metrics)
        if len(self.samples) > self.capacity:
            self.samples = self.samples[: self.capacity]

    @property
    def latest(self) -> LatencyMetrics | None:
        return self.samples[0] if self.samples else None

    @property
    def avg_asr_start_ms(self) -> int | None:
        return self._avg([s.asr_start_ms for s in self.samples])

    @property
    def avg_first_char_ms(self) -> int | None:
        vals = [s.first_speech_pcm_to_first_char_ms for s in self.samples if s.first_speech_pcm_to_first_char_ms is not None]
        return self._avg(vals)

    @property
    def avg_finalize_ms(self) -> int | None:
        return self._avg([s.finalize_ms for s in self.samples])

    @property
    def avg_inject_ms(self) -> int | None:
        return self._avg([s.inject_ms for s in self.samples])

    @property
    def avg_rtt_ms(self) -> int | None:
        vals = [s.network_rtt_ms for s in self.samples if s.network_rtt_ms is not None]
        return self._avg(vals)

    @staticmethod
    def _avg(values: list[int]) -> int | None:
        if not values:
            return None
        return sum(values) // len(values)
