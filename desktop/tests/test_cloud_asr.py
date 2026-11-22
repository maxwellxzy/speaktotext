"""Cloud OpenAI-compatible ASR tests: WAV header, multipart fields, and RMS VAD chunking."""

from __future__ import annotations

import asyncio
import json
import struct

import httpx
import pytest

from speak_to_text.asr.cloud_asr_engine import (
    CloudASREngine,
    build_multipart_fields,
    build_wav_bytes,
    normalize_transcriptions_url,
)
from speak_to_text.config import CloudASRConfig, CloudASRMode, SpeechMode


def test_build_wav_header_44_bytes() -> None:
    pcm = b"\x01\x00" * 160  # 10ms @ 16kHz mono 16-bit
    wav = build_wav_bytes(pcm)
    assert len(wav) == 44 + len(pcm)
    assert wav[:4] == b"RIFF"
    assert wav[8:16] == b"WAVEfmt "
    assert wav[36:40] == b"data"
    data_size = struct.unpack("<I", wav[40:44])[0]
    assert data_size == len(pcm)


def test_normalize_transcriptions_url_and_multipart() -> None:
    assert (
        normalize_transcriptions_url("https://asr.example.com/v1/")
        == "https://asr.example.com/v1/audio/transcriptions"
    )
    cfg = CloudASRConfig(
        base_url="https://asr.example.com/v1",
        model="paraformer",
        language="",
        prompt="GitHub, DeepSeek",
    )
    fields = build_multipart_fields(cfg, speech_mode=SpeechMode.ZH_TO_ZH)
    assert fields == {
        "model": "paraformer",
        "response_format": "json",
        "language": "zh",
        "prompt": "GitHub, DeepSeek",
    }


def _make_pcm_frame(amplitude: int, samples: int = 320) -> bytes:
    return struct.pack(f"<{samples}h", *([amplitude] * samples))


@pytest.mark.asyncio
async def test_cloud_asr_vad_chunk_ordered_emission() -> None:
    call_count = 0

    def handler(request: httpx.Request) -> httpx.Response:
        nonlocal call_count
        call_count += 1
        assert str(request.url) == "https://asr.local/v1/audio/transcriptions"
        text = "第一句，" if call_count == 1 else "第二句。"
        return httpx.Response(200, json={"text": text})

    cfg = CloudASRConfig(
        base_url="https://asr.local/v1",
        model="paraformer",
        mode=CloudASRMode.VAD_CHUNK.value,
        vad_rms_threshold=0.015,
        vad_silence_ms=200,
        vad_min_speech_ms=200,
        vad_max_chunk_ms=6000,
    )
    engine = CloudASREngine(
        config_getter=lambda: (cfg, "sk-cloud"),
        transport_factory=lambda: httpx.MockTransport(handler),
    )

    partials: list[str] = []
    await engine.start_session(SpeechMode.ZH_TO_ZH, lambda res: partials.append(res.full_text))

    # 300ms voiced (15 frames * 20ms) + 220ms silence (11 frames * 20ms) -> triggers chunk 1
    loud = _make_pcm_frame(4000)
    quiet = _make_pcm_frame(0)
    for _ in range(15):
        await engine.feed_pcm16(loud)
    for _ in range(11):
        await engine.feed_pcm16(quiet)
    await asyncio.sleep(0.02)  # let background chunk 1 task emit partial before tail speech

    # Tail speech 240ms -> flushed on finish_session
    for _ in range(12):
        await engine.feed_pcm16(loud)

    final_text = await engine.finish_session()
    assert call_count == 2
    assert final_text == "第一句，第二句。"
    assert "第一句，" in partials
