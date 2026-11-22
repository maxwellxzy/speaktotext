"""Local Sherpa-ONNX streaming ASR engine:
Silero VAD v4 + Streaming Paraformer bilingual-zh-en int8 + CT-Transformer int8 punctuation
+ optional OnlineSpeechDenoiser (GTCRN general denoise / VoxLock personal speaker lock).
"""

from __future__ import annotations

import asyncio
import logging
from concurrent.futures import ThreadPoolExecutor
from typing import Any

import numpy as np

from ..config import NoiseMode, SpeechMode
from .base import ASREngine, ASRError, ASRPartialResult, PartialCallback
from .model_manager import SherpaModelManager

logger = logging.getLogger(__name__)

SAMPLE_RATE = 16000
VAD_WINDOW_SIZE = 512
PRE_SPEECH_MAX_SAMPLES = 6400   # 0.4s lookback ring buffer to preserve syllable onset
TAIL_SILENCE_SAMPLES = 12800    # 0.8s zero padding to flush Paraformer lookahead tail


class SherpaParaformerEngine(ASREngine):
    """Cross-platform offline streaming ASR powered by `sherpa-onnx`."""

    def __init__(self, model_manager: SherpaModelManager | None = None) -> None:
        self.model_manager = model_manager or SherpaModelManager()
        self._executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="sherpa-asr")

        self._vad: Any = None
        self._recognizer: Any = None
        self._punct: Any = None
        self._gtcrn_denoiser: Any = None
        self._voxlock_denoiser: Any = None

        self._active_stream: Any = None
        self._active_denoiser: Any = None
        self._vad_window_buffer = np.zeros(0, dtype=np.float32)
        self._pre_speech_ring = np.zeros(0, dtype=np.float32)
        self._speech_detected_in_session = False
        self._last_emitted_text = ""
        self._on_partial: PartialCallback | None = None
        self._loop: asyncio.AbstractEventLoop | None = None

    @property
    def engine_name(self) -> str:
        return "Sherpa-ONNX 本地流式"

    async def warm_up(self, speech_mode: SpeechMode, noise_mode: NoiseMode = NoiseMode.OFF) -> None:
        loop = asyncio.get_running_loop()
        await loop.run_in_executor(self._executor, self._ensure_models_loaded_sync, noise_mode)

    async def start_session(
        self,
        speech_mode: SpeechMode,
        on_partial: PartialCallback,
        noise_mode: NoiseMode = NoiseMode.OFF,
    ) -> None:
        self._loop = asyncio.get_running_loop()
        self._on_partial = on_partial
        await self._loop.run_in_executor(self._executor, self._start_session_sync, noise_mode)

    async def feed_pcm16(self, pcm_bytes: bytes) -> None:
        if len(pcm_bytes) < 2:
            return
        loop = asyncio.get_running_loop()
        partial_text = await loop.run_in_executor(self._executor, self._feed_pcm16_sync, pcm_bytes)
        if partial_text and self._on_partial is not None:
            res = self._on_partial(ASRPartialResult(committed="", volatile=partial_text))
            if asyncio.iscoroutine(res):
                await res

    async def finish_session(self) -> str:
        loop = asyncio.get_running_loop()
        try:
            return await loop.run_in_executor(self._executor, self._finish_session_sync)
        finally:
            self._on_partial = None

    async def cancel_session(self) -> None:
        loop = asyncio.get_running_loop()
        self._on_partial = None
        await loop.run_in_executor(self._executor, self._cancel_session_sync)

    def invalidate_voxlock_cache(self) -> None:
        """Forces VoxLock denoiser reload after re-enrolling the user's voiceprint."""
        self._voxlock_denoiser = None

    # --- Synchronous thread-confined Sherpa-ONNX execution ---

    def _import_sherpa(self) -> Any:
        try:
            import sherpa_onnx
            return sherpa_onnx
        except ImportError as exc:
            raise ASRError("未安装 `sherpa-onnx`，请先执行 pip install sherpa-onnx") from exc

    def _ensure_models_loaded_sync(self, noise_mode: NoiseMode) -> None:
        sherpa = self._import_sherpa()
        status = self.model_manager.status()
        if not status.asr_installed:
            missing = ", ".join(status.missing_asr_files)
            raise ASRError(f"缺少本地 Sherpa 模型文件: {missing}")

        paths = self.model_manager.paths

        if self._vad is None:
            vad_cfg = sherpa.VadModelConfig(
                silero_vad=sherpa.SileroVadModelConfig(
                    model=str(paths.silero_vad),
                    threshold=0.35,
                    min_silence_duration=0.5,
                    min_speech_duration=0.25,
                    window_size=VAD_WINDOW_SIZE,
                    max_speech_duration=30.0,
                ),
                sample_rate=SAMPLE_RATE,
                num_threads=1,
                provider="cpu",
                debug=False,
            )
            self._vad = sherpa.VoiceActivityDetector(vad_cfg, buffer_size_in_seconds=30.0)

        if self._recognizer is None:
            self._recognizer = sherpa.OnlineRecognizer.from_paraformer(
                tokens=str(paths.paraformer_tokens),
                encoder=str(paths.paraformer_encoder),
                decoder=str(paths.paraformer_decoder),
                num_threads=2,
                sample_rate=SAMPLE_RATE,
                feature_dim=80,
                decoding_method="greedy_search",
                provider="cpu",
            )

        if self._punct is None:
            punct_cfg = sherpa.OfflinePunctuationConfig(
                model=sherpa.OfflinePunctuationModelConfig(
                    ct_transformer=str(paths.punct_model),
                    num_threads=2,
                    provider="cpu",
                    debug=False,
                )
            )
            self._punct = sherpa.OfflinePunctuation(punct_cfg)

        if noise_mode == NoiseMode.GENERAL and self._gtcrn_denoiser is None:
            if not status.gtcrn_installed:
                logger.warning("GTCRN model not installed; falling back to direct audio")
            else:
                cfg = sherpa.OnlineSpeechDenoiserConfig(
                    model=sherpa.OfflineSpeechDenoiserModelConfig(
                        gtcrn=sherpa.OfflineSpeechDenoiserGtcrnModelConfig(
                            model=str(paths.gtcrn_model)
                        ),
                        num_threads=1,
                        provider="cpu",
                        debug=False,
                    )
                )
                self._gtcrn_denoiser = sherpa.OnlineSpeechDenoiser(cfg)

        if noise_mode == NoiseMode.PERSONAL and self._voxlock_denoiser is None:
            if not (status.voxlock_installed and status.voiceprint_enrolled):
                logger.warning("VoxLock model or voiceprint WAV missing; falling back to direct/GTCRN")
            else:
                cfg = sherpa.OnlineSpeechDenoiserConfig(
                    model=sherpa.OfflineSpeechDenoiserModelConfig(
                        voxlock=sherpa.OfflineSpeechDenoiserVoxLockModelConfig(
                            enroll_model=str(paths.voxlock_enroll),
                            chunk_model=str(paths.voxlock_chunk_int8),
                            voice_sample=str(paths.voiceprint_wav),
                        ),
                        num_threads=4,
                        provider="cpu",
                        debug=False,
                    )
                )
                self._voxlock_denoiser = sherpa.OnlineSpeechDenoiser(cfg)

    def _select_denoiser(self, noise_mode: NoiseMode) -> Any:
        if noise_mode == NoiseMode.PERSONAL:
            return self._voxlock_denoiser or self._gtcrn_denoiser
        if noise_mode == NoiseMode.GENERAL:
            return self._gtcrn_denoiser
        return None

    def _start_session_sync(self, noise_mode: NoiseMode) -> None:
        self._ensure_models_loaded_sync(noise_mode)
        self._vad.reset()
        while not self._vad.empty():
            self._vad.pop()

        self._active_denoiser = self._select_denoiser(noise_mode)
        if self._active_denoiser is not None:
            self._active_denoiser.reset()

        self._active_stream = self._recognizer.create_stream()
        self._vad_window_buffer = np.zeros(0, dtype=np.float32)
        self._pre_speech_ring = np.zeros(0, dtype=np.float32)
        self._speech_detected_in_session = False
        self._last_emitted_text = ""

    def _feed_pcm16_sync(self, pcm_bytes: bytes) -> str:
        if self._active_stream is None:
            return ""

        n = len(pcm_bytes) // 2
        if n == 0:
            return ""
        floats = np.frombuffer(pcm_bytes[: n * 2], dtype=np.int16).astype(np.float32) / 32768.0

        if self._active_denoiser is not None:
            out = self._active_denoiser.run(floats, SAMPLE_RATE)
            floats = np.asarray(out.samples, dtype=np.float32)
            if floats.size == 0:
                return ""

        self._vad_window_buffer = np.concatenate([self._vad_window_buffer, floats])

        while self._vad_window_buffer.size >= VAD_WINDOW_SIZE:
            window = self._vad_window_buffer[:VAD_WINDOW_SIZE]
            self._vad_window_buffer = self._vad_window_buffer[VAD_WINDOW_SIZE:]

            self._vad.accept_waveform(window)
            while not self._vad.empty():
                self._vad.pop()

            detected = bool(self._vad.is_speech_detected())
            if not self._speech_detected_in_session:
                if detected:
                    self._speech_detected_in_session = True
                    if self._pre_speech_ring.size > 0:
                        self._active_stream.accept_waveform(SAMPLE_RATE, self._pre_speech_ring)
                        self._pre_speech_ring = np.zeros(0, dtype=np.float32)
                    self._active_stream.accept_waveform(SAMPLE_RATE, window)
                else:
                    combined = np.concatenate([self._pre_speech_ring, window])
                    if combined.size > PRE_SPEECH_MAX_SAMPLES:
                        combined = combined[-PRE_SPEECH_MAX_SAMPLES:]
                    self._pre_speech_ring = combined
            else:
                self._active_stream.accept_waveform(SAMPLE_RATE, window)

        while self._recognizer.is_ready(self._active_stream):
            self._recognizer.decode_stream(self._active_stream)

        text = str(self._recognizer.get_result(self._active_stream)).strip()
        if text and text != self._last_emitted_text:
            self._last_emitted_text = text
            return text
        return ""

    def _finish_session_sync(self) -> str:
        stream = self._active_stream
        if stream is None:
            return ""

        try:
            if self._active_denoiser is not None:
                flushed = self._active_denoiser.flush()
                f_arr = np.asarray(flushed.samples, dtype=np.float32)
                if f_arr.size > 0:
                    self._vad_window_buffer = np.concatenate([self._vad_window_buffer, f_arr])

            # Preserve ultra-short (<250ms) utterances even if Silero VAD hadn't triggered yet.
            if not self._speech_detected_in_session and self._pre_speech_ring.size > 0:
                stream.accept_waveform(SAMPLE_RATE, self._pre_speech_ring)
            if self._vad_window_buffer.size > 0:
                stream.accept_waveform(SAMPLE_RATE, self._vad_window_buffer)

            # Append 0.8s trailing zero silence before input_finished so Paraformer never drops tail words.
            tail_zeros = np.zeros(TAIL_SILENCE_SAMPLES, dtype=np.float32)
            stream.accept_waveform(SAMPLE_RATE, tail_zeros)
            stream.input_finished()

            while self._recognizer.is_ready(stream):
                self._recognizer.decode_stream(stream)

            raw_text = str(self._recognizer.get_result(stream)).strip()
            if not raw_text:
                return ""
            if self._punct is not None:
                punctuated = str(self._punct.add_punctuation(raw_text)).strip()
                return punctuated or raw_text
            return raw_text
        finally:
            self._reset_session_buffers_sync()

    def _cancel_session_sync(self) -> None:
        self._reset_session_buffers_sync()

    def _reset_session_buffers_sync(self) -> None:
        self._active_stream = None
        self._active_denoiser = None
        if self._vad is not None:
            self._vad.reset()
            while not self._vad.empty():
                self._vad.pop()
        self._vad_window_buffer = np.zeros(0, dtype=np.float32)
        self._pre_speech_ring = np.zeros(0, dtype=np.float32)
        self._speech_detected_in_session = False
        self._last_emitted_text = ""
