"""Central application controller coordinating TCP transport, ASR engines, live injection, AI, and UI."""

from __future__ import annotations

import asyncio
import logging
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any

from .ai.keyring_store import AI_API_KEY_ACCOUNT, CLOUD_ASR_KEY_ACCOUNT, KeyringStore
from .ai.openai_client import OpenAICompatClient, OpenAITestResult
from .ai.presets import PromptPresetStore
from .asr.base import ASREngine, ASRPartialResult, compute_pcm16_rms
from .asr.cloud_asr_engine import CloudASREngine, CloudASRTestResult, build_wav_bytes
from .asr.model_manager import SherpaModelManager, SherpaModelStatus
from .asr.sherpa_engine import SherpaParaformerEngine
from .config import (
    AppConfig,
    ASREngineKind,
    CloudASRMode,
    ConfigStore,
    NoiseMode,
    SpeechMode,
)
from .input.linux_injector import diagnose_linux_environment
from .input.live_differ import LiveTextDiffer
from .input.text_injector import TextInjector, create_text_injector
from .latency import LatencyHistoryTracker, LatencyMetrics
from .protocol.messages import (
    AudioStartPayload,
    AuthOKPayload,
    ClientTextFinalPayload,
    ClientTextPartialPayload,
    ClientTextStartPayload,
    ProtocolConstants,
    SyncConfigPayload,
    TextAIDeltaPayload,
    TextFinalPayload,
    TextPartialPayload,
)
from .transport.mdns import MdnsBroadcaster, MdnsStatus
from .transport.pairing_qr import pairing_json_string, primary_lan_ipv4
from .transport.tcp_server import ClientSessionInfo, ServerCallbacks, SpeakToTextTCPServer

logger = logging.getLogger(__name__)

SPEECH_RMS_THRESHOLD = 0.015


@dataclass(frozen=True)
class HUDViewState:
    kind: str  # "hidden" | "compact" | "preview" | "bilingual" | "ai_processing" | "done" | "ai_error"
    speech_mode_label: str = "中文"
    transport_label: str = "Wi-Fi"
    rtt_ms: int | None = None
    live_inject: bool = True
    audio_level: float = 0.0
    source_text: str = ""
    translated_text: str = ""
    preset_name: str = ""
    streamed_text: str = ""
    done_title: str = "已输入"
    done_subtitle: str = ""
    error_message: str = ""
    raw_text: str = ""
    preset_id: str = ""


@dataclass
class HistoryItem:
    id: str
    timestamp: str
    mode_display: str
    text: str


@dataclass
class AppSnapshot:
    connected: bool = False
    device_name: str = ""
    transport: str = "wifi"
    rtt_ms: int | None = None
    local_ip: str = "127.0.0.1"
    tcp_port: int = ProtocolConstants.DEFAULT_TCP_PORT
    mdns_status: MdnsStatus = field(default_factory=lambda: MdnsStatus(False, False, "未启动"))
    model_status: SherpaModelStatus | None = None
    injector_ready: bool = True
    injector_summary: str = ""
    injector_hint: str = ""
    keyring_warning: str | None = None
    enrolling_voiceprint: bool = False
    voiceprint_progress_sec: float = 0.0
    last_error: str | None = None
    hud: HUDViewState = field(default_factory=lambda: HUDViewState(kind="hidden"))
    history: list[HistoryItem] = field(default_factory=list)


class AppController:
    """Thread-safe / asyncio-native coordinator for SpeakToText Desktop."""

    def __init__(
        self,
        config_store: ConfigStore | None = None,
        preset_store: PromptPresetStore | None = None,
        keyring_store: KeyringStore | None = None,
        model_manager: SherpaModelManager | None = None,
        text_injector: TextInjector | None = None,
        openai_client: OpenAICompatClient | None = None,
        dry_run: bool = False,
    ) -> None:
        self.config_store = config_store or ConfigStore()
        self.config: AppConfig = self.config_store.load()
        self.preset_store = preset_store or PromptPresetStore(active_preset_id=self.config.active_preset_id)
        self.keyring_store = keyring_store or KeyringStore()
        self.model_manager = model_manager or SherpaModelManager()
        self.text_injector = text_injector or create_text_injector(dry_run=dry_run)
        self.openai_client = openai_client or OpenAICompatClient()

        self.sherpa_engine = SherpaParaformerEngine(self.model_manager)
        self.cloud_asr_engine = CloudASREngine(lambda: (self.config.cloud_asr, self.cloud_asr_api_key))

        self.ai_api_key: str = ""
        self.cloud_asr_api_key: str = ""
        self._keys_loaded = False

        self.latency_tracker = LatencyHistoryTracker(capacity=5)
        self.snapshot = AppSnapshot(
            local_ip=primary_lan_ipv4(),
            tcp_port=self.config.tcp_port,
        )
        self.mdns = MdnsBroadcaster()

        self._listeners: list[Callable[[AppSnapshot], None]] = []
        self._differ = LiveTextDiffer()
        self._active_engine: ASREngine | None = None
        self._session_active = False
        self._client_text_mode = False
        self._client_text_source = ""
        self._session_speech_mode = SpeechMode.ZH_TO_ZH
        self._session_noise_mode = NoiseMode.OFF
        self._session_live_inject = True
        self._session_ai_enabled = False
        self._session_preset_id = self.preset_store.active_preset_id
        self._session_start_ns = 0
        self._asr_start_ms = 0
        self._first_pcm_ns: int | None = None
        self._first_speech_pcm_ns: int | None = None
        self._first_char_ns: int | None = None
        self._latest_partial_text = ""

        # Voiceprint enrollment buffer (4 seconds @ 16kHz mono 16-bit = 128000 bytes)
        self._enroll_mode_armed = False
        self._enroll_pcm = bytearray()
        self._enroll_target_bytes = 16000 * 2 * 4

        self._ai_task: asyncio.Task[None] | None = None
        self._hud_hide_task: asyncio.Task[None] | None = None

        self.server = SpeakToTextTCPServer(
            callbacks=ServerCallbacks(
                build_auth_ok=self.build_auth_ok_payload,
                on_client_connected=self._on_client_connected,
                on_client_disconnected=self._on_client_disconnected,
                on_rtt_updated=self._on_rtt_updated,
                on_sync_config=self._on_sync_config,
                on_audio_start=self._on_audio_start,
                on_audio_pcm=self._on_audio_pcm,
                on_audio_end=self._on_audio_end,
                on_audio_cancel=self._on_audio_cancel,
                on_client_text_start=self._on_client_text_start,
                on_client_text_partial=self._on_client_text_partial,
                on_client_text_final=self._on_client_text_final,
                on_error=self._on_server_error,
            ),
            port=self.config.tcp_port,
            pairing_token=self.config.pairing_token,
        )

        self.refresh_diagnostics()

    def subscribe(self, listener: Callable[[AppSnapshot], None]) -> None:
        self._listeners.append(listener)

    def _notify(self) -> None:
        for cb in list(self._listeners):
            try:
                cb(self.snapshot)
            except Exception:
                logger.exception("UI listener error")

    def ensure_keys_loaded(self) -> None:
        if self._keys_loaded:
            return
        self.ai_api_key = self.keyring_store.load_secret(AI_API_KEY_ACCOUNT)
        self.cloud_asr_api_key = self.keyring_store.load_secret(CLOUD_ASR_KEY_ACCOUNT)
        probe = self.keyring_store.probe()
        self.snapshot.keyring_warning = probe.warning
        self._keys_loaded = True

    def save_ai_api_key(self, key: str) -> None:
        self.ai_api_key = key
        res = self.keyring_store.save_secret(AI_API_KEY_ACCOUNT, key)
        self.snapshot.keyring_warning = res.warning
        self._notify()

    def save_cloud_asr_api_key(self, key: str) -> None:
        self.cloud_asr_api_key = key
        res = self.keyring_store.save_secret(CLOUD_ASR_KEY_ACCOUNT, key)
        self.snapshot.keyring_warning = res.warning
        self._notify()

    def refresh_diagnostics(self) -> None:
        self.snapshot.local_ip = primary_lan_ipv4()
        self.snapshot.model_status = self.model_manager.status()
        ok, summary = self.text_injector.diagnose()
        self.snapshot.injector_ready = ok
        self.snapshot.injector_summary = summary
        if hasattr(self.text_injector, "diagnostics"):
            self.snapshot.injector_hint = getattr(self.text_injector.diagnostics, "install_hint", "")
        probe = self.keyring_store.probe()
        self.snapshot.keyring_warning = probe.warning
        self._notify()

    def pairing_qr_text(self) -> str:
        return pairing_json_string(
            host=self.snapshot.local_ip,
            port=self.server.bound_port if self.server.is_running else self.config.tcp_port,
            token=self.config.pairing_token,
        )

    async def start_services(self) -> None:
        bound_port = await self.server.start()
        self.snapshot.tcp_port = bound_port
        self.snapshot.local_ip = primary_lan_ipv4()
        self.snapshot.mdns_status = self.mdns.start(self.snapshot.local_ip, bound_port)
        self._notify()

        # Warm up local Sherpa engine in background if selected & models exist
        if (
            self.config.asr_engine == ASREngineKind.SHERPA_LOCAL.value
            and self.model_manager.status().asr_installed
        ):
            try:
                await self.sherpa_engine.warm_up(
                    SpeechMode(self.config.speech_mode),
                    NoiseMode(self.config.noise_mode),
                )
            except Exception as exc:
                logger.warning("Sherpa warmup skipped: %s", exc)

    async def stop_services(self) -> None:
        self.mdns.stop()
        await self.server.stop()
        self._notify()

    def build_auth_ok_payload(self) -> AuthOKPayload:
        status = self.model_manager.status()
        return AuthOKPayload(
            speechMode=self.config.speech_mode,
            liveInject=self.config.live_inject,
            aiEnabled=self.config.ai_enabled,
            activePresetId=self.preset_store.active_preset_id,
            presets=self.preset_store.summaries(),
            noiseMode=self.config.noise_mode,
            voiceprintEnrolled=status.voiceprint_enrolled,
        )

    async def update_config_from_desktop(
        self,
        *,
        speech_mode: str | None = None,
        noise_mode: str | None = None,
        live_inject: bool | None = None,
        ai_enabled: bool | None = None,
        active_preset_id: str | None = None,
        sync_presets: bool = False,
    ) -> None:
        if speech_mode is not None:
            self.config.speech_mode = speech_mode
        if noise_mode is not None:
            self.config.noise_mode = noise_mode
        if live_inject is not None:
            self.config.live_inject = live_inject
        if ai_enabled is not None:
            self.config.ai_enabled = ai_enabled
        if active_preset_id is not None:
            self.config.active_preset_id = active_preset_id
            self.preset_store.active_preset_id = active_preset_id
        self.config_store.save(self.config)

        status = self.model_manager.status()
        sync_payload = SyncConfigPayload(
            speechMode=speech_mode,
            liveInject=live_inject,
            aiEnabled=ai_enabled,
            activePresetId=active_preset_id,
            presets=self.preset_store.summaries() if sync_presets else None,
            noiseMode=noise_mode,
            voiceprintEnrolled=status.voiceprint_enrolled if sync_presets or noise_mode is not None else None,
        )
        await self.server.send_sync_config(sync_payload)
        self._notify()

    def arm_voiceprint_enrollment(self, armed: bool = True) -> None:
        self._enroll_mode_armed = armed
        self._enroll_pcm.clear()
        self.snapshot.enrolling_voiceprint = armed
        self.snapshot.voiceprint_progress_sec = 0.0
        self._notify()

    def save_config(self) -> None:
        self.server.set_pairing_token(self.config.pairing_token)
        self.config_store.save(self.config)

    async def test_ai_connection(self) -> OpenAITestResult:
        self.ensure_keys_loaded()
        return await self.openai_client.test_connection(self.config.ai, self.ai_api_key)

    async def test_cloud_asr_connection(self) -> CloudASRTestResult:
        self.ensure_keys_loaded()
        return await self.cloud_asr_engine.test_connection(self.config.cloud_asr, self.cloud_asr_api_key)

    def trigger_demo_hud(self, kind: str = "compact") -> None:
        if kind == "hidden":
            self.snapshot.hud = HUDViewState(kind="hidden")
        elif kind == "compact":
            self.snapshot.hud = HUDViewState(
                kind="compact",
                speech_mode_label=SpeechMode(self.config.speech_mode).display_name,
                transport_label="Wi-Fi",
                rtt_ms=self.snapshot.rtt_ms or 2,
                live_inject=True,
                audio_level=0.55,
            )
        elif kind == "preview":
            self.snapshot.hud = HUDViewState(
                kind="preview",
                speech_mode_label=SpeechMode(self.config.speech_mode).display_name,
                transport_label="Wi-Fi",
                rtt_ms=self.snapshot.rtt_ms or 2,
                live_inject=False,
                source_text="今天下午三点在会议室讨论项目进度，顺便测试桌面端无焦点悬浮框。",
            )
        elif kind == "bilingual":
            self.snapshot.hud = HUDViewState(
                kind="bilingual",
                speech_mode_label="中 → 英",
                transport_label="Wi-Fi",
                rtt_ms=self.snapshot.rtt_ms or 2,
                source_text="我们把跨平台桌面端的通信延迟压到了三毫秒以内。",
                translated_text="We reduced the cross-platform desktop latency under 3 ms.",
            )
        elif kind == "ai_processing":
            self.snapshot.hud = HUDViewState(
                kind="ai_processing",
                preset_name=self.preset_store.active_preset.name,
                raw_text="嗯那个我们今天把桌面端和手机端全链路打通了然后接下来发测试包",
                streamed_text="1. 已打通桌面端与手机端全链路低延迟通信\n2. 即将发布测试构建包",
            )
        elif kind == "done":
            self.snapshot.hud = HUDViewState(kind="done", done_title="已输入", done_subtitle="85ms · 定稿完成")
        elif kind == "ai_error":
            self.snapshot.hud = HUDViewState(
                kind="ai_error",
                error_message="HTTP 401: Unauthorized (请检查 AI 接口 API Key)",
                raw_text="我们今天把桌面端和手机端全链路打通了。",
                preset_id=self.preset_store.active_preset_id,
            )
        self._notify()

    # --- HUD interactive actions ---

    def hud_use_raw_text(self) -> None:
        raw = self.snapshot.hud.raw_text.strip()
        if self._ai_task and not self._ai_task.done():
            self._ai_task.cancel()
        if raw:
            self.text_injector.inject_text(raw)
            self._record_history(raw, self._session_speech_mode)
            self.snapshot.hud = HUDViewState(kind="done", done_title="已直接上屏原文", done_subtitle="保护原文零丢失")
            self._schedule_hud_hide(1.5)
        else:
            self.snapshot.hud = HUDViewState(kind="hidden")
        self._notify()

    def hud_cancel_ai(self) -> None:
        if self._ai_task and not self._ai_task.done():
            self._ai_task.cancel()
        self.snapshot.hud = HUDViewState(kind="hidden")
        self._notify()

    def hud_retry_ai(self) -> None:
        raw = self.snapshot.hud.raw_text.strip()
        preset_id = self.snapshot.hud.preset_id or self.preset_store.active_preset_id
        if not raw:
            return
        self._ai_task = asyncio.create_task(self._run_ai_postprocess(raw, preset_id, send_to_client=True))

    # --- Server callbacks ---

    def _on_client_connected(self, info: ClientSessionInfo) -> None:
        self.snapshot.connected = True
        self.snapshot.device_name = info.device_name
        self.snapshot.transport = info.transport
        self.snapshot.last_error = None
        self._notify()

    def _on_client_disconnected(self, reason: str) -> None:
        self.snapshot.connected = False
        self.snapshot.device_name = ""
        self.snapshot.rtt_ms = None
        self._notify()

    def _on_rtt_updated(self, rtt_ms: int) -> None:
        self.snapshot.rtt_ms = rtt_ms
        self._notify()

    def _on_server_error(self, message: str) -> None:
        self.snapshot.last_error = message
        self._notify()

    async def _on_sync_config(self, sync: SyncConfigPayload) -> None:
        changed = False
        if sync.speechMode is not None:
            self.config.speech_mode = sync.speechMode
            changed = True
        if sync.noiseMode is not None:
            self.config.noise_mode = sync.noiseMode
            changed = True
        if sync.liveInject is not None:
            self.config.live_inject = sync.liveInject
            changed = True
        if sync.aiEnabled is not None:
            self.config.ai_enabled = sync.aiEnabled
            changed = True
        if sync.activePresetId is not None:
            self.config.active_preset_id = sync.activePresetId
            self.preset_store.active_preset_id = sync.activePresetId
            changed = True
        if changed:
            self.config_store.save(self.config)
            self._notify()

    async def _on_audio_start(self, start: AudioStartPayload) -> None:
        if self._hud_hide_task and not self._hud_hide_task.done():
            self._hud_hide_task.cancel()

        if self._enroll_mode_armed:
            self._enroll_pcm.clear()
            self.snapshot.voiceprint_progress_sec = 0.0
            self._notify()
            return

        self._session_active = True
        self._differ.reset()
        self._latest_partial_text = ""
        self._session_start_ns = time.monotonic_ns()
        self._first_pcm_ns = None
        self._first_speech_pcm_ns = None
        self._first_char_ns = None

        try:
            self._session_speech_mode = SpeechMode(start.speechMode)
        except ValueError:
            self._session_speech_mode = SpeechMode.ZH_TO_ZH

        noise_raw = start.noiseMode or self.config.noise_mode
        try:
            self._session_noise_mode = NoiseMode(noise_raw)
        except ValueError:
            self._session_noise_mode = NoiseMode.OFF

        self._session_live_inject = start.liveInject
        self._session_ai_enabled = start.aiEnabled
        self._session_preset_id = start.presetId or self.preset_store.active_preset_id

        if self.config.asr_engine == ASREngineKind.CLOUD_OPENAI.value:
            self.ensure_keys_loaded()
            engine: ASREngine = self.cloud_asr_engine
        else:
            engine = self.sherpa_engine

        self._active_engine = engine
        try:
            await engine.start_session(
                self._session_speech_mode,
                on_partial=self._handle_asr_partial,
                noise_mode=self._session_noise_mode,
            )
            self._asr_start_ms = LatencyMetrics.elapsed_ms(self._session_start_ns, time.monotonic_ns())
            self._update_listening_hud(source_text="", level=0.0)
        except Exception as exc:
            self._session_active = False
            self._active_engine = None
            self.snapshot.last_error = str(exc)
            await self.server.send_error("ASR_UNAVAILABLE", str(exc))
            self._notify()

    async def _on_audio_pcm(self, pcm_bytes: bytes) -> None:
        if self._enroll_mode_armed:
            self._enroll_pcm.extend(pcm_bytes)
            self.snapshot.voiceprint_progress_sec = min(4.0, len(self._enroll_pcm) / (16000.0 * 2.0))
            if len(self._enroll_pcm) >= self._enroll_target_bytes:
                wav_bytes = build_wav_bytes(bytes(self._enroll_pcm[: self._enroll_target_bytes]))
                self.model_manager.ensure_dirs()
                self.model_manager.paths.voiceprint_wav.write_bytes(wav_bytes)
                self.sherpa_engine.invalidate_voxlock_cache()
                self._enroll_mode_armed = False
                self._enroll_pcm.clear()
                self.snapshot.enrolling_voiceprint = False
                self.refresh_diagnostics()
                await self.server.send_sync_config(SyncConfigPayload(voiceprintEnrolled=True))
            else:
                self._notify()
            return

        if not self._session_active or self._active_engine is None:
            return

        now_ns = time.monotonic_ns()
        if self._first_pcm_ns is None:
            self._first_pcm_ns = now_ns

        rms = compute_pcm16_rms(pcm_bytes)
        if self._first_speech_pcm_ns is None and rms >= SPEECH_RMS_THRESHOLD:
            self._first_speech_pcm_ns = now_ns

        await self._active_engine.feed_pcm16(pcm_bytes)

        # Update live waveform level
        self.snapshot.hud = HUDViewState(
            kind=self.snapshot.hud.kind,
            speech_mode_label=self.snapshot.hud.speech_mode_label,
            transport_label=self.snapshot.hud.transport_label,
            rtt_ms=self.snapshot.rtt_ms,
            live_inject=self._session_live_inject,
            audio_level=min(1.0, rms * 8.0),
            source_text=self.snapshot.hud.source_text,
            translated_text=self.snapshot.hud.translated_text,
        )
        self._notify()

    async def _handle_asr_partial(self, partial: ASRPartialResult) -> None:
        if not self._session_active:
            return
        full_text = partial.full_text.strip()
        if not full_text:
            return

        now_ns = time.monotonic_ns()
        if self._first_char_ns is None:
            self._first_char_ns = now_ns

        self._latest_partial_text = full_text

        # Only live-inject when live_inject=True and AI post-processing is off
        if self._session_live_inject and not self._session_ai_enabled:
            diff = self._differ.diff(full_text)
            if diff.backspace_count > 0 or diff.append_text:
                self.text_injector.apply_diff(diff.backspace_count, diff.append_text)

        self._update_listening_hud(source_text=full_text, level=self.snapshot.hud.audio_level)
        speech_anchor = self._first_speech_pcm_ns or self._first_pcm_ns or self._session_start_ns
        latency_ms = max(1, LatencyMetrics.elapsed_ms(speech_anchor, now_ns))
        await self.server.send_partial(
            TextPartialPayload(
                committed=partial.committed,
                volatile=partial.volatile,
                translated="",
                latencyMs=latency_ms,
            )
        )

    async def _on_audio_end(self) -> None:
        if self._enroll_mode_armed:
            # Save partial enrollment if >= 1.5s recorded
            if len(self._enroll_pcm) >= 16000 * 2 * 1.5:
                wav_bytes = build_wav_bytes(bytes(self._enroll_pcm))
                self.model_manager.ensure_dirs()
                self.model_manager.paths.voiceprint_wav.write_bytes(wav_bytes)
                self.sherpa_engine.invalidate_voxlock_cache()
                self._enroll_mode_armed = False
                self._enroll_pcm.clear()
                self.snapshot.enrolling_voiceprint = False
                self.refresh_diagnostics()
                await self.server.send_sync_config(SyncConfigPayload(voiceprintEnrolled=True))
            return

        if not self._session_active or self._active_engine is None:
            return

        engine = self._active_engine
        self._session_active = False
        self._active_engine = None

        end_ns = time.monotonic_ns()
        try:
            final_raw = (await engine.finish_session()).strip()
        except Exception as exc:
            self.snapshot.last_error = str(exc)
            await self.server.send_error("ASR_UNAVAILABLE", str(exc))
            self.snapshot.hud = HUDViewState(kind="hidden")
            self._notify()
            return

        finalize_ms = LatencyMetrics.elapsed_ms(end_ns, time.monotonic_ns())
        if not final_raw:
            final_raw = self._latest_partial_text

        if not final_raw:
            self.snapshot.hud = HUDViewState(kind="hidden")
            await self.server.send_final(
                TextFinalPayload(raw="", translated="", final="", injected=False, totalMs=finalize_ms)
            )
            self._notify()
            return

        if self._session_ai_enabled:
            self._record_metrics(
                engine_name=engine.engine_name,
                finalize_ms=finalize_ms,
                inject_ms=0,
                total_ms=LatencyMetrics.elapsed_ms(end_ns, time.monotonic_ns()),
            )
            await self._run_ai_postprocess(final_raw, self._session_preset_id, send_to_client=True)
            return

        inject_start = time.monotonic_ns()
        if self._session_live_inject:
            diff = self._differ.diff(final_raw)
            if diff.backspace_count > 0 or diff.append_text:
                self.text_injector.apply_diff(diff.backspace_count, diff.append_text)
        else:
            self.text_injector.inject_text(final_raw)
        inject_ms = LatencyMetrics.elapsed_ms(inject_start, time.monotonic_ns())
        total_ms = LatencyMetrics.elapsed_ms(end_ns, time.monotonic_ns())

        self._record_metrics(
            engine_name=engine.engine_name,
            finalize_ms=finalize_ms,
            inject_ms=inject_ms,
            total_ms=total_ms,
        )
        self._record_history(final_raw, self._session_speech_mode)

        await self.server.send_final(
            TextFinalPayload(
                raw=final_raw,
                translated="",
                final=final_raw,
                injected=True,
                totalMs=total_ms,
            )
        )
        self.snapshot.hud = HUDViewState(
            kind="done",
            done_title="已输入",
            done_subtitle=f"{total_ms}ms · 定稿完成",
        )
        self._notify()
        self._schedule_hud_hide(1.5)

    async def _on_audio_cancel(self) -> None:
        if self._enroll_mode_armed:
            self.arm_voiceprint_enrollment(False)
            return

        self._session_active = False
        self._client_text_mode = False
        engine = self._active_engine
        self._active_engine = None
        if engine is not None:
            await engine.cancel_session()

        if self._session_live_inject and not self._session_ai_enabled:
            diff = self._differ.cancel_all()
            if diff.backspace_count > 0:
                self.text_injector.apply_diff(diff.backspace_count, "")
        else:
            self._differ.reset()

        self.snapshot.hud = HUDViewState(kind="hidden")
        self._notify()

    async def _on_client_text_start(self, start: ClientTextStartPayload) -> None:
        if self._hud_hide_task and not self._hud_hide_task.done():
            self._hud_hide_task.cancel()

        # Skip local/cloud ASR & denoiser initialization completely for on-device client text mode.
        self._active_engine = None
        self._session_active = True
        self._client_text_mode = True
        self._client_text_source = start.source
        self._differ.reset()
        self._latest_partial_text = ""
        self._session_start_ns = time.monotonic_ns()
        self._asr_start_ms = 0
        self._first_pcm_ns = None
        self._first_speech_pcm_ns = None
        self._first_char_ns = None

        try:
            self._session_speech_mode = SpeechMode(start.speechMode)
        except ValueError:
            self._session_speech_mode = SpeechMode.ZH_TO_ZH

        self._session_live_inject = start.liveInject
        self._session_ai_enabled = start.aiEnabled
        self._session_preset_id = start.presetId or self.preset_store.active_preset_id
        self._update_listening_hud(source_text="", level=0.25)

    async def _on_client_text_partial(self, partial: ClientTextPartialPayload) -> None:
        if not self._session_active or not self._client_text_mode:
            return
        full_text = partial.full_text.strip()
        if not full_text:
            return

        if self._first_char_ns is None:
            self._first_char_ns = time.monotonic_ns()
        self._latest_partial_text = full_text

        if self._session_live_inject and not self._session_ai_enabled:
            diff = self._differ.diff(full_text)
            if diff.backspace_count > 0 or diff.append_text:
                self.text_injector.apply_diff(diff.backspace_count, diff.append_text)

        self._update_listening_hud(source_text=full_text, level=0.45)

    async def _on_client_text_final(self, final_msg: ClientTextFinalPayload) -> None:
        if not self._session_active or not self._client_text_mode:
            return

        self._session_active = False
        self._client_text_mode = False
        end_ns = time.monotonic_ns()
        final_raw = final_msg.text.strip() or self._latest_partial_text

        if not final_raw:
            self.snapshot.hud = HUDViewState(kind="hidden")
            await self.server.send_final(
                TextFinalPayload(raw="", translated="", final="", injected=False, totalMs=0)
            )
            self._notify()
            return

        if self._session_ai_enabled:
            self._record_metrics(
                engine_name="手机端转写",
                finalize_ms=0,
                inject_ms=0,
                total_ms=LatencyMetrics.elapsed_ms(self._session_start_ns, end_ns),
            )
            await self._run_ai_postprocess(final_raw, self._session_preset_id, send_to_client=True)
            return

        inject_start = time.monotonic_ns()
        if self._session_live_inject:
            diff = self._differ.diff(final_raw)
            if diff.backspace_count > 0 or diff.append_text:
                self.text_injector.apply_diff(diff.backspace_count, diff.append_text)
        else:
            self.text_injector.inject_text(final_raw)
        inject_ms = LatencyMetrics.elapsed_ms(inject_start, time.monotonic_ns())
        total_ms = LatencyMetrics.elapsed_ms(end_ns, time.monotonic_ns())

        self._record_metrics(
            engine_name="手机端转写",
            finalize_ms=0,
            inject_ms=inject_ms,
            total_ms=total_ms,
        )
        self._record_history(final_raw, self._session_speech_mode)

        await self.server.send_final(
            TextFinalPayload(
                raw=final_raw,
                translated="",
                final=final_raw,
                injected=True,
                totalMs=total_ms,
            )
        )
        self.snapshot.hud = HUDViewState(
            kind="done",
            done_title="已输入",
            done_subtitle=f"手机端转写 · {total_ms}ms",
        )
        self._notify()
        self._schedule_hud_hide(1.5)

    async def _run_ai_postprocess(self, raw_text: str, preset_id: str, send_to_client: bool) -> None:
        self.ensure_keys_loaded()
        preset = self.preset_store.get(preset_id)
        self.snapshot.hud = HUDViewState(
            kind="ai_processing",
            preset_name=preset.name,
            raw_text=raw_text,
            streamed_text="",
            preset_id=preset.id,
        )
        self._notify()

        start_ns = time.monotonic_ns()
        accumulated: list[str] = []
        try:
            async for delta in self.openai_client.stream_chat(
                config=self.config.ai,
                api_key=self.ai_api_key,
                system_prompt=preset.system_prompt,
                user_text=raw_text,
            ):
                accumulated.append(delta)
                joined = "".join(accumulated)
                self.snapshot.hud = HUDViewState(
                    kind="ai_processing",
                    preset_name=preset.name,
                    raw_text=raw_text,
                    streamed_text=joined,
                    preset_id=preset.id,
                )
                self._notify()
                if send_to_client:
                    await self.server.send_ai_delta(
                        TextAIDeltaPayload(text=delta, presetName=preset.name)
                    )

            final_text = "".join(accumulated).strip() or raw_text
            self.text_injector.inject_text(final_text)
            total_ms = LatencyMetrics.elapsed_ms(start_ns, time.monotonic_ns())
            self._record_history(final_text, self._session_speech_mode)
            if send_to_client:
                await self.server.send_final(
                    TextFinalPayload(
                        raw=raw_text,
                        translated="",
                        final=final_text,
                        injected=True,
                        totalMs=total_ms,
                    )
                )
            self.snapshot.hud = HUDViewState(
                kind="done",
                done_title="AI 已上屏",
                done_subtitle=f"{preset.pill_label} · {total_ms}ms",
            )
            self._notify()
            self._schedule_hud_hide(1.8)
        except asyncio.CancelledError:
            pass
        except Exception as exc:
            err_msg = str(exc)
            self.snapshot.hud = HUDViewState(
                kind="ai_error",
                error_message=err_msg,
                raw_text=raw_text,
                preset_id=preset.id,
            )
            self._notify()
            if send_to_client:
                await self.server.send_error("AI_FAILED", err_msg)

    def _update_listening_hud(self, source_text: str, level: float) -> None:
        mode_label = self._session_speech_mode.display_name
        tr_label = "蓝牙" if self.snapshot.transport == "bt" else "Wi-Fi"
        if self._session_live_inject and not self._session_ai_enabled:
            self.snapshot.hud = HUDViewState(
                kind="compact",
                speech_mode_label=mode_label,
                transport_label=tr_label,
                rtt_ms=self.snapshot.rtt_ms,
                live_inject=True,
                audio_level=level,
                source_text=source_text,
            )
        else:
            self.snapshot.hud = HUDViewState(
                kind="preview",
                speech_mode_label=mode_label,
                transport_label=tr_label,
                rtt_ms=self.snapshot.rtt_ms,
                live_inject=False,
                audio_level=level,
                source_text=source_text,
            )
        self._notify()

    def _record_metrics(self, engine_name: str, finalize_ms: int, inject_ms: int, total_ms: int) -> None:
        first_pcm_ms = (
            LatencyMetrics.elapsed_ms(self._session_start_ns, self._first_pcm_ns)
            if self._first_pcm_ns is not None
            else None
        )
        speech_anchor = self._first_speech_pcm_ns or self._first_pcm_ns
        first_char_ms = (
            LatencyMetrics.elapsed_ms(speech_anchor, self._first_char_ns)
            if (speech_anchor is not None and self._first_char_ns is not None)
            else None
        )
        m = LatencyMetrics(
            engine_mode_name=engine_name,
            network_rtt_ms=self.snapshot.rtt_ms,
            asr_start_ms=self._asr_start_ms,
            first_pcm_ms=first_pcm_ms,
            first_speech_pcm_to_first_char_ms=first_char_ms,
            finalize_ms=finalize_ms,
            inject_ms=inject_ms,
            total_end_to_end_ms=total_ms,
        )
        self.latency_tracker.append(m)

    def _record_history(self, text: str, mode: SpeechMode) -> None:
        item = HistoryItem(
            id=f"{time.time_ns()}",
            timestamp=datetime.now().strftime("%H:%M:%S"),
            mode_display=mode.display_name,
            text=text,
        )
        self.snapshot.history.insert(0, item)
        self.snapshot.history = self.snapshot.history[:10]

    def _schedule_hud_hide(self, delay_sec: float) -> None:
        if self._hud_hide_task and not self._hud_hide_task.done():
            self._hud_hide_task.cancel()

        async def _hide_later() -> None:
            try:
                await asyncio.sleep(delay_sec)
                self.snapshot.hud = HUDViewState(kind="hidden")
                self._notify()
            except asyncio.CancelledError:
                pass

        self._hud_hide_task = asyncio.create_task(_hide_later())


def format_headless_diagnostics(controller: AppController) -> str:
    """Formats a concise human-readable diagnostic report for `--headless` mode."""
    snap = controller.snapshot
    ms = snap.model_status or controller.model_manager.status()
    linux_diag = diagnose_linux_environment()
    lines = [
        "=== SpeakToText Desktop Headless Diagnostics ===",
        f"Local IPv4       : {snap.local_ip}",
        f"TCP Port         : {snap.tcp_port} (TCP_NODELAY=1)",
        f"mDNS             : {snap.mdns_status.message}",
        f"Text Injector    : {controller.text_injector.backend_name} | ready={snap.injector_ready} | {snap.injector_summary}",
        f"Linux Env Probe  : session={linux_diag.session_type} | {linux_diag.summary}",
        f"Sherpa Models    : {ms.label} ({ms.installed_size_mb} MB) @ {controller.model_manager.paths.root_dir}",
        f"GTCRN / VoxLock  : gtcrn={ms.gtcrn_installed} | voxlock={ms.voxlock_installed} | voiceprint={ms.voiceprint_enrolled}",
        f"Keyring          : {snap.keyring_warning or '可用'}",
        f"Pairing QR JSON  : {controller.pairing_qr_text()}",
    ]
    return "\n".join(lines)
