"""Real local loopback TCP_NODELAY server integration tests (AUTH, RTT HEARTBEAT, AUDIO session)."""

from __future__ import annotations

import asyncio
import socket
import struct
import time

import pytest

from speak_to_text.ai.presets import PromptPresetStore
from speak_to_text.app_controller import AppController
from speak_to_text.config import ConfigStore
from speak_to_text.input.text_injector import DryRunTextInjector
from speak_to_text.protocol import (
    AudioStartPayload,
    AuthOKPayload,
    AuthPayload,
    ClientTextFinalPayload,
    ClientTextPartialPayload,
    ClientTextStartPayload,
    FrameCodec,
    MsgType,
    SyncConfigPayload,
    TextFinalPayload,
    decode_json_payload,
)


async def _read_frames_until(
    reader: asyncio.StreamReader,
    codec: FrameCodec,
    predicate,
    timeout: float = 3.0,
):
    collected = []
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        remaining = max(0.05, deadline - time.monotonic())
        chunk = await asyncio.wait_for(reader.read(4096), timeout=remaining)
        if not chunk:
            break
        frames = codec.append(chunk)
        collected.extend(frames)
        if predicate(collected):
            return collected
    return collected


@pytest.mark.asyncio
async def test_loopback_tcp_handshake_heartbeat_and_audio_session(tmp_path) -> None:
    cfg_store = ConfigStore(tmp_path / "config.json")
    cfg = cfg_store.load()
    cfg.tcp_port = 0  # ephemeral port
    cfg.pairing_token = "pair-42"
    cfg_store.save(cfg)

    injector = DryRunTextInjector(pre_existing_text="已有前缀：")
    ctrl = AppController(
        config_store=cfg_store,
        preset_store=PromptPresetStore(tmp_path / "presets.json"),
        text_injector=injector,
        dry_run=True,
    )

    # Inject a deterministic lightweight fake ASR engine on sherpa_engine slot for integration test
    class _FakeStreamingASR:
        engine_name = "FakeASR"

        def __init__(self) -> None:
            self._cb = None
            self._chunks = 0

        async def warm_up(self, speech_mode, noise_mode=None):
            return None

        async def start_session(self, speech_mode, on_partial, noise_mode=None):
            self._cb = on_partial
            self._chunks = 0

        async def feed_pcm16(self, pcm_bytes: bytes):
            from speak_to_text.asr.base import ASRPartialResult

            self._chunks += 1
            if self._chunks == 1:
                await self._cb(ASRPartialResult(committed="", volatile="今天言辞"))
            elif self._chunks == 2:
                await self._cb(ASRPartialResult(committed="", volatile="今天延迟很低"))

        async def finish_session(self) -> str:
            return "今天延迟很低。"

        async def cancel_session(self) -> None:
            self._chunks = 0

    ctrl.sherpa_engine = _FakeStreamingASR()  # type: ignore[assignment]
    port = await ctrl.server.start()
    assert port > 0

    try:
        reader, writer = await asyncio.open_connection("127.0.0.1", port)
        sock = writer.get_extra_info("socket")
        assert sock.getsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY) != 0

        client_codec = FrameCodec()

        # 1. AUTH handshake
        writer.write(FrameCodec.encode_json(MsgType.AUTH, AuthPayload(token="pair-42", device="TestPhone", transport="wifi")))
        await writer.drain()

        frames = await _read_frames_until(
            reader, client_codec, lambda fs: any(f.msg_type == MsgType.AUTH_OK for f in fs)
        )
        auth_ok_frame = next(f for f in frames if f.msg_type == MsgType.AUTH_OK)
        auth_ok = decode_json_payload(auth_ok_frame.payload, AuthOKPayload)
        assert auth_ok.speechMode == "zh_to_zh"
        assert auth_ok.noiseMode == "off"
        assert len(auth_ok.presets) == 4

        # 2. Client-initiated 8-byte HEARTBEAT RTT echo
        ts_bytes = struct.pack(">Q", time.monotonic_ns())
        writer.write(FrameCodec.encode(MsgType.HEARTBEAT, ts_bytes))
        await writer.drain()
        hb_frames = await _read_frames_until(
            reader, client_codec, lambda fs: any(f.msg_type == MsgType.HEARTBEAT for f in fs)
        )
        assert any(f.payload == ts_bytes for f in hb_frames if f.msg_type == MsgType.HEARTBEAT)

        # 3. Server-initiated HEARTBEAT ping & RTT calculation
        await ctrl.server.send_heartbeat_ping()
        srv_pings = await _read_frames_until(
            reader, client_codec, lambda fs: any(f.msg_type == MsgType.HEARTBEAT for f in fs)
        )
        ping_payload = next(f.payload for f in srv_pings if f.msg_type == MsgType.HEARTBEAT)
        writer.write(FrameCodec.encode(MsgType.HEARTBEAT, ping_payload))
        await writer.drain()
        await asyncio.sleep(0.05)
        assert ctrl.snapshot.rtt_ms is not None
        assert ctrl.snapshot.rtt_ms >= 0

        # 4. SYNC_CONFIG noiseMode update
        writer.write(FrameCodec.encode_json(MsgType.SYNC_CONFIG, SyncConfigPayload(noiseMode="general")))
        await writer.drain()
        await asyncio.sleep(0.05)
        assert ctrl.config.noise_mode == "general"

        # 5. Live injection AUDIO_START -> AUDIO_PCM x2 -> AUDIO_END
        writer.write(
            FrameCodec.encode_json(
                MsgType.AUDIO_START,
                AudioStartPayload(speechMode="zh_to_zh", liveInject=True, aiEnabled=False, presetId="typo"),
            )
        )
        pcm_chunk = b"\x10\x00" * 320
        writer.write(FrameCodec.encode(MsgType.AUDIO_PCM, pcm_chunk))
        writer.write(FrameCodec.encode(MsgType.AUDIO_PCM, pcm_chunk))
        writer.write(FrameCodec.encode(MsgType.AUDIO_END))
        await writer.drain()

        end_frames = await _read_frames_until(
            reader, client_codec, lambda fs: any(f.msg_type == MsgType.TEXT_FINAL for f in fs)
        )
        final_frame = next(f for f in end_frames if f.msg_type == MsgType.TEXT_FINAL)
        final_payload = decode_json_payload(final_frame.payload, TextFinalPayload)
        assert final_payload.final == "今天延迟很低。"
        assert final_payload.injected is True
        assert injector.buffer == "已有前缀：今天延迟很低。"

        # 6. AUDIO_CANCEL rollback preserves pre-existing buffer 100%
        writer.write(
            FrameCodec.encode_json(
                MsgType.AUDIO_START,
                AudioStartPayload(speechMode="zh_to_zh", liveInject=True, aiEnabled=False, presetId="typo"),
            )
        )
        writer.write(FrameCodec.encode(MsgType.AUDIO_PCM, pcm_chunk))
        await writer.drain()
        await asyncio.sleep(0.05)
        assert injector.buffer == "已有前缀：今天延迟很低。今天言辞"

        writer.write(FrameCodec.encode(MsgType.AUDIO_CANCEL))
        await writer.drain()
        await asyncio.sleep(0.05)
        assert injector.buffer == "已有前缀：今天延迟很低。"

        writer.close()
        await writer.wait_closed()
    finally:
        await ctrl.stop_services()


@pytest.mark.asyncio
async def test_loopback_tcp_client_text_stream_skips_asr_and_handles_cancel(tmp_path) -> None:
    cfg_store = ConfigStore(tmp_path / "config.json")
    cfg = cfg_store.load()
    cfg.tcp_port = 0
    cfg_store.save(cfg)

    injector = DryRunTextInjector(pre_existing_text="前置保留：")
    ctrl = AppController(
        config_store=cfg_store,
        preset_store=PromptPresetStore(tmp_path / "presets.json"),
        text_injector=injector,
        dry_run=True,
    )

    class _MustNotBeCalledASR:
        engine_name = "ShouldNotStart"

        async def start_session(self, *args, **kwargs):
            raise AssertionError("Local/Cloud ASR must NOT be started for 0x30 CLIENT_TEXT_START")

    ctrl.sherpa_engine = _MustNotBeCalledASR()  # type: ignore[assignment]
    ctrl.cloud_asr_engine = _MustNotBeCalledASR()  # type: ignore[assignment]

    port = await ctrl.server.start()
    try:
        reader, writer = await asyncio.open_connection("127.0.0.1", port)
        client_codec = FrameCodec()

        writer.write(FrameCodec.encode_json(MsgType.AUTH, AuthPayload(token="", device="iPhone 13 Pro", transport="wifi")))
        await writer.drain()
        await _read_frames_until(reader, client_codec, lambda fs: any(f.msg_type == MsgType.AUTH_OK for f in fs))

        # 1. CLIENT_TEXT_START -> PARTIAL x2 -> FINAL -> TEXT_FINAL
        writer.write(
            FrameCodec.encode_json(
                MsgType.CLIENT_TEXT_START,
                ClientTextStartPayload(
                    speechMode="zh_to_zh",
                    liveInject=True,
                    aiEnabled=False,
                    presetId="typo",
                    source="ios_speech_analyzer",
                ),
            )
        )
        writer.write(
            FrameCodec.encode_json(
                MsgType.CLIENT_TEXT_PARTIAL,
                ClientTextPartialPayload(committed="手机", volatile="言辞"),
            )
        )
        writer.write(
            FrameCodec.encode_json(
                MsgType.CLIENT_TEXT_PARTIAL,
                ClientTextPartialPayload(committed="手机端", volatile="直传文字"),
            )
        )
        writer.write(
            FrameCodec.encode_json(
                MsgType.CLIENT_TEXT_FINAL,
                ClientTextFinalPayload(text="手机端直传文字。"),
            )
        )
        await writer.drain()

        end_frames = await _read_frames_until(
            reader, client_codec, lambda fs: any(f.msg_type == MsgType.TEXT_FINAL for f in fs)
        )
        final_frame = next(f for f in end_frames if f.msg_type == MsgType.TEXT_FINAL)
        final_payload = decode_json_payload(final_frame.payload, TextFinalPayload)
        assert final_payload.final == "手机端直传文字。"
        assert final_payload.injected is True
        assert injector.buffer == "前置保留：手机端直传文字。"
        assert ctrl.latency_tracker.latest is not None
        assert ctrl.latency_tracker.latest.engine_mode_name == "手机端转写"

        # 2. CLIENT_TEXT_START -> PARTIAL -> AUDIO_CANCEL rolls back cleanly
        writer.write(
            FrameCodec.encode_json(
                MsgType.CLIENT_TEXT_START,
                ClientTextStartPayload(
                    speechMode="zh_to_zh",
                    liveInject=True,
                    aiEnabled=False,
                    source="ios_speech_analyzer",
                ),
            )
        )
        writer.write(
            FrameCodec.encode_json(
                MsgType.CLIENT_TEXT_PARTIAL,
                ClientTextPartialPayload(committed="", volatile="待撤回"),
            )
        )
        await writer.drain()
        await asyncio.sleep(0.05)
        assert injector.buffer == "前置保留：手机端直传文字。待撤回"

        writer.write(FrameCodec.encode(MsgType.AUDIO_CANCEL))
        await writer.drain()
        await asyncio.sleep(0.05)
        assert injector.buffer == "前置保留：手机端直传文字。"

        writer.close()
        await writer.wait_closed()
    finally:
        await ctrl.stop_services()
