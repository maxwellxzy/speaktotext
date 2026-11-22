"""Pure-manual OpenAI-compatible Cloud ASR engine (`/v1/audio/transcriptions`).

Supports two working modes:
  1. `hold`: buffers 16kHz 16-bit LE Mono PCM and uploads one WAV on finish.
  2. `vad_chunk`: lightweight RMS VAD pause-detection slices utterances into ordered
     segments and uploads them semi-realtime during speech.
"""

from __future__ import annotations

import asyncio
import struct
import time
from collections.abc import Callable
from dataclasses import dataclass

import httpx

from ..config import CloudASRConfig, CloudASRMode, NoiseMode, SpeechMode
from .base import ASREngine, ASRError, ASRPartialResult, PartialCallback, compute_pcm16_rms


def normalize_transcriptions_url(raw_url: str) -> str:
    """Normalizes a user-entered Base URL into `.../audio/transcriptions`."""
    trimmed = raw_url.strip().rstrip("/")
    if not trimmed:
        raise ASRError("Cloud ASR Base URL 不能为空")
    if not trimmed.endswith("/audio/transcriptions"):
        trimmed += "/audio/transcriptions"
    if not (trimmed.startswith("http://") or trimmed.startswith("https://")):
        raise ASRError("Cloud ASR Base URL 必须以 http:// 或 https:// 开头")
    return trimmed


def build_wav_bytes(
    pcm16_le: bytes,
    sample_rate: int = 16000,
    channels: int = 1,
    bits_per_sample: int = 16,
) -> bytes:
    """Prepends a standard 44-byte RIFF/WAVE header to raw 16kHz PCM bytes."""
    byte_rate = sample_rate * channels * (bits_per_sample // 8)
    block_align = channels * (bits_per_sample // 8)
    data_size = len(pcm16_le)
    riff_size = 36 + data_size
    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        riff_size,
        b"WAVE",
        b"fmt ",
        16,
        1,  # PCM
        channels,
        sample_rate,
        byte_rate,
        block_align,
        bits_per_sample,
        b"data",
        data_size,
    )
    return header + pcm16_le


def build_multipart_fields(config: CloudASRConfig, speech_mode: SpeechMode | None = None) -> dict[str, str]:
    """Builds multipart form fields for OpenAI `/v1/audio/transcriptions`."""
    model = config.model.strip()
    if not model:
        raise ASRError("Cloud ASR Model 名称不能为空")
    fields: dict[str, str] = {
        "model": model,
        "response_format": "json",
    }
    lang = config.language.strip()
    if not lang and speech_mode is not None:
        lang = speech_mode.source_language_code
    if lang:
        fields["language"] = lang
    prompt = config.prompt.strip()
    if prompt:
        fields["prompt"] = prompt
    return fields


@dataclass(frozen=True)
class CloudASRTestResult:
    endpoint_url: str
    status_code: int
    latency_ms: int
    preview_text: str


TransportFactory = Callable[[], httpx.AsyncBaseTransport | None]


class CloudASREngine(ASREngine):
    """Pure-manual OpenAI-compatible HTTP ASR engine with hold & VAD-chunk modes."""

    def __init__(
        self,
        config_getter: Callable[[], tuple[CloudASRConfig, str]],
        transport_factory: TransportFactory | None = None,
    ) -> None:
        self._config_getter = config_getter
        self._transport_factory = transport_factory

        self._session_active = False
        self._finishing = False
        self._speech_mode = SpeechMode.ZH_TO_ZH
        self._on_partial: PartialCallback | None = None

        self._pcm_buffer = bytearray()
        self._chunk_buffer = bytearray()
        self._speech_ms_in_chunk = 0.0
        self._silence_ms_in_chunk = 0.0
        self._saw_speech_in_chunk = False

        self._pending_tasks: list[asyncio.Task[str]] = []
        self._committed_segments: dict[int, str] = {}
        self._next_chunk_idx = 0
        self._next_emit_idx = 0

    @property
    def engine_name(self) -> str:
        return "云端 OpenAI 兼容 ASR"

    async def start_session(
        self,
        speech_mode: SpeechMode,
        on_partial: PartialCallback,
        noise_mode: NoiseMode = NoiseMode.OFF,
    ) -> None:
        await self.cancel_session()
        self._session_active = True
        self._finishing = False
        self._speech_mode = speech_mode
        self._on_partial = on_partial
        self._pcm_buffer.clear()
        self._chunk_buffer.clear()
        self._speech_ms_in_chunk = 0.0
        self._silence_ms_in_chunk = 0.0
        self._saw_speech_in_chunk = False
        self._pending_tasks.clear()
        self._committed_segments.clear()
        self._next_chunk_idx = 0
        self._next_emit_idx = 0

    async def feed_pcm16(self, pcm_bytes: bytes) -> None:
        if not self._session_active or not pcm_bytes:
            return

        cfg, api_key = self._config_getter()
        if cfg.mode != CloudASRMode.VAD_CHUNK.value:
            self._pcm_buffer.extend(pcm_bytes)
            return

        self._chunk_buffer.extend(pcm_bytes)
        frame_ms = (len(pcm_bytes) / 2.0) / 16.0  # 16kHz mono 16-bit
        rms = compute_pcm16_rms(pcm_bytes)

        if rms >= cfg.vad_rms_threshold:
            self._saw_speech_in_chunk = True
            self._speech_ms_in_chunk += frame_ms
            self._silence_ms_in_chunk = 0.0
        else:
            if self._saw_speech_in_chunk:
                self._silence_ms_in_chunk += frame_ms

        total_chunk_ms = (len(self._chunk_buffer) / 2.0) / 16.0
        pause_reached = (
            self._saw_speech_in_chunk
            and self._speech_ms_in_chunk >= cfg.vad_min_speech_ms
            and self._silence_ms_in_chunk >= cfg.vad_silence_ms
        )
        max_len_reached = self._saw_speech_in_chunk and total_chunk_ms >= cfg.vad_max_chunk_ms

        if pause_reached or max_len_reached:
            chunk_pcm = bytes(self._chunk_buffer)
            self._chunk_buffer.clear()
            self._speech_ms_in_chunk = 0.0
            self._silence_ms_in_chunk = 0.0
            self._saw_speech_in_chunk = False
            self._submit_chunk(chunk_pcm, cfg, api_key)

    async def finish_session(self) -> str:
        if not self._session_active:
            return ""
        self._session_active = False
        self._finishing = True

        cfg, api_key = self._config_getter()
        if cfg.mode != CloudASRMode.VAD_CHUNK.value:
            self._finishing = False
            pcm = bytes(self._pcm_buffer)
            self._pcm_buffer.clear()
            if not pcm:
                return ""
            return await self._transcribe_pcm(pcm, cfg, api_key, self._speech_mode)

        # VAD chunk mode: flush any trailing audio containing speech (or non-empty remainder)
        if self._chunk_buffer and (self._saw_speech_in_chunk or len(self._chunk_buffer) >= 3200):
            tail_pcm = bytes(self._chunk_buffer)
            self._chunk_buffer.clear()
            self._submit_chunk(tail_pcm, cfg, api_key)
        else:
            self._chunk_buffer.clear()

        if self._pending_tasks:
            await asyncio.gather(*self._pending_tasks, return_exceptions=False)
            self._pending_tasks.clear()
        self._finishing = False

        parts = [self._committed_segments[i] for i in sorted(self._committed_segments) if self._committed_segments[i]]
        return self._join_segments(parts)

    async def cancel_session(self) -> None:
        self._session_active = False
        self._finishing = False
        self._on_partial = None
        self._pcm_buffer.clear()
        self._chunk_buffer.clear()
        for task in self._pending_tasks:
            task.cancel()
        self._pending_tasks.clear()
        self._committed_segments.clear()

    def _submit_chunk(self, pcm_bytes: bytes, cfg: CloudASRConfig, api_key: str) -> None:
        idx = self._next_chunk_idx
        self._next_chunk_idx += 1

        async def _worker() -> str:
            text = await self._transcribe_pcm(pcm_bytes, cfg, api_key, self._speech_mode)
            self._committed_segments[idx] = text
            await self._emit_ordered_committed()
            return text

        task = asyncio.create_task(_worker())
        self._pending_tasks.append(task)

    async def _emit_ordered_committed(self) -> None:
        if self._on_partial is None or (not self._session_active and not self._finishing):
            return
        advanced = False
        while self._next_emit_idx in self._committed_segments:
            self._next_emit_idx += 1
            advanced = True
        if not advanced:
            return
        parts = [
            self._committed_segments[i]
            for i in range(self._next_emit_idx)
            if self._committed_segments.get(i)
        ]
        committed_text = self._join_segments(parts)
        if committed_text:
            res = self._on_partial(ASRPartialResult(committed=committed_text, volatile=""))
            if asyncio.iscoroutine(res):
                await res

    @staticmethod
    def _join_segments(parts: list[str]) -> str:
        clean = [p.strip() for p in parts if p and p.strip()]
        if not clean:
            return ""
        # Use space between English ASCII boundaries, direct join for CJK
        out = clean[0]
        for seg in clean[1:]:
            if out and seg and out[-1].isascii() and out[-1].isalnum() and seg[0].isascii() and seg[0].isalnum():
                out += " " + seg
            else:
                out += seg
        return out

    async def _transcribe_pcm(
        self,
        pcm_bytes: bytes,
        cfg: CloudASRConfig,
        api_key: str,
        speech_mode: SpeechMode | None,
    ) -> str:
        url = normalize_transcriptions_url(cfg.base_url)
        fields = build_multipart_fields(cfg, speech_mode=speech_mode)
        wav_bytes = build_wav_bytes(pcm_bytes)

        headers: dict[str, str] = {}
        key = api_key.strip()
        if key:
            headers["Authorization"] = f"Bearer {key}"

        client_kwargs: dict[str, object] = {"timeout": max(3.0, cfg.timeout_seconds)}
        if self._transport_factory is not None:
            transport = self._transport_factory()
            if transport is not None:
                client_kwargs["transport"] = transport

        async with httpx.AsyncClient(**client_kwargs) as client:  # type: ignore[arg-type]
            resp = await client.post(
                url,
                headers=headers,
                data=fields,
                files={"file": ("audio.wav", wav_bytes, "audio/wav")},
            )
            if resp.status_code < 200 or resp.status_code >= 300:
                raise ASRError(f"Cloud ASR HTTP {resp.status_code}: {resp.text[:240]}")
            try:
                payload = resp.json()
                return str(payload.get("text", "")).strip()
            except Exception:
                return resp.text.strip()

    async def test_connection(self, cfg: CloudASRConfig, api_key: str) -> CloudASRTestResult:
        url = normalize_transcriptions_url(cfg.base_url)
        # 0.8s silent 16kHz Mono PCM16 WAV
        silent_pcm = b"\x00" * (16000 * 2 * 8 // 10)
        start_ns = time.monotonic_ns()
        text = await self._transcribe_pcm(silent_pcm, cfg, api_key, None)
        elapsed_ms = max(1, (time.monotonic_ns() - start_ns) // 1_000_000)
        return CloudASRTestResult(
            endpoint_url=url,
            status_code=200,
            latency_ms=elapsed_ms,
            preview_text=text or "(空静音响应正常)",
        )
