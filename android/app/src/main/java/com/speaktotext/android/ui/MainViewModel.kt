package com.speaktotext.android.ui

import android.app.Application
import android.content.Context
import android.os.Build
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.speaktotext.android.audio.LowLatencyAudioRecorder
import com.speaktotext.android.feedback.FeedbackCategory
import com.speaktotext.android.feedback.FeedbackDiagnostics
import com.speaktotext.android.feedback.SanitizedEventLog
import com.speaktotext.android.protocol.MsgType
import com.speaktotext.android.protocol.NoiseMode
import com.speaktotext.android.protocol.PresetItem
import com.speaktotext.android.protocol.ProtocolMessages
import com.speaktotext.android.protocol.SpeechMode
import com.speaktotext.android.transport.BluetoothRfcommConnector
import com.speaktotext.android.transport.ConnectionState
import com.speaktotext.android.transport.ConnectionTarget
import com.speaktotext.android.transport.DiscoveredMac
import com.speaktotext.android.transport.NsdDiscoveryManager
import com.speaktotext.android.transport.PairedBluetoothDevice
import com.speaktotext.android.transport.UnifiedTransportClient
import com.speaktotext.android.transport.WiFiTcpConnector
import com.speaktotext.android.util.AppPreferences
import com.speaktotext.android.util.PermissionHelper
import com.speaktotext.android.util.RecentWifiConnection
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

enum class AppPage {
    VOICE,
    CONNECT
}

enum class ConnectChannelTab {
    WIFI,
    BLUETOOTH
}

enum class TalkMode {
    HOLD,
    TAP
}

enum class RecordingPhase {
    IDLE,
    RECORDING,
    CANCELLING,
    AI_PROCESSING,
    FINALIZED,
    CANCELLED,
    ERROR
}

data class MainUiState(
    val currentPage: AppPage = AppPage.VOICE,
    val connectChannelTab: ConnectChannelTab = ConnectChannelTab.WIFI,
    val connectionState: ConnectionState = ConnectionState.Disconnected(),
    val rttMs: Int? = null,
    val canReconnect: Boolean = false,
    val speechMode: SpeechMode = SpeechMode.ZH_TO_ZH,
    val noiseMode: NoiseMode = NoiseMode.OFF,
    val voiceprintEnrolled: Boolean = false,
    val liveInject: Boolean = true,
    val aiEnabled: Boolean = false,
    val activePresetId: String = "typo",
    val presets: List<PresetItem> = ProtocolMessages.DEFAULT_PRESETS,
    val talkMode: TalkMode = TalkMode.HOLD,
    val recordingPhase: RecordingPhase = RecordingPhase.IDLE,
    val committedText: String = "",
    val volatileText: String = "",
    val translatedText: String = "",
    val aiStreamText: String = "",
    val aiPresetName: String = "",
    val finalText: String = "",
    val echoLatencyMs: Int? = null,
    val errorMessage: String? = null,
    val audioAmplitude: Float = 0f,
    val discoveredMacs: List<DiscoveredMac> = emptyList(),
    val isNsdScanning: Boolean = false,
    val nsdError: String? = null,
    val pairedBluetoothDevices: List<PairedBluetoothDevice> = emptyList(),
    val hasBluetoothPermission: Boolean = false,
    val isBluetoothEnabled: Boolean = false,
    val manualHost: String = "",
    val manualPort: String = WiFiTcpConnector.DEFAULT_PORT.toString(),
    val authToken: String = "",
    val recentWifi: RecentWifiConnection? = null,
    val snackbarMessage: String? = null,
    val lastErrorMessage: String? = null,
    val showFeedbackSheet: Boolean = false,
    val feedbackInitialCategory: FeedbackCategory = FeedbackCategory.FEATURE
)

class MainViewModel(application: Application) : AndroidViewModel(application) {

    private val prefs = AppPreferences(application)
    private val nsdManager = NsdDiscoveryManager(application)
    private val audioRecorder = LowLatencyAudioRecorder()
    private val eventLog = SanitizedEventLog()
    private val transportClient = UnifiedTransportClient(
        wifiConnector = { target -> WiFiTcpConnector.open(target) },
        bluetoothConnector = { target -> BluetoothRfcommConnector.open(application, target) }
    )

    private val _uiState = MutableStateFlow(
        MainUiState(
            talkMode = if (prefs.useTapToTalk) TalkMode.TAP else TalkMode.HOLD,
            manualHost = prefs.lastWifiHost,
            manualPort = prefs.lastWifiPort.toString(),
            authToken = prefs.authToken,
            recentWifi = prefs.getRecentWifiConnection(),
            hasBluetoothPermission = PermissionHelper.hasBluetoothConnectPermission(application),
            isBluetoothEnabled = BluetoothRfcommConnector.isBluetoothEnabled(application)
        )
    )
    val uiState: StateFlow<MainUiState> = _uiState.asStateFlow()

    init {
        observeTransport()
        observeDiscovery()
        observeAudioAmplitude()
        refreshBluetoothState(application)
    }

    private fun observeTransport() {
        viewModelScope.launch {
            var prevState: ConnectionState = ConnectionState.Disconnected()
            transportClient.connectionState.collect { state ->
                if (state != prevState) {
                    when (state) {
                        is ConnectionState.Connecting -> {
                            eventLog.record("tcp=connecting(${state.target.transport.displayName})")
                        }
                        is ConnectionState.Connected -> {
                            if (prevState !is ConnectionState.Connected) {
                                eventLog.record("tcp=connected(${state.target.transport.displayName})")
                            }
                        }
                        is ConnectionState.Disconnected -> {
                            if (prevState !is ConnectionState.Disconnected) {
                                val tag = classifyDisconnectTag(state.reason)
                                if (tag != "zombie_timeout") {
                                    eventLog.record("tcp=dropped($tag)")
                                }
                            }
                        }
                    }
                    prevState = state
                }
                _uiState.update { prev ->
                    val disconnectedReason = (state as? ConnectionState.Disconnected)?.reason
                        ?.takeIf { it.isNotBlank() && it != MANUAL_DISCONNECT_REASON }
                    prev.copy(
                        connectionState = state,
                        rttMs = (state as? ConnectionState.Connected)?.rttMs,
                        lastErrorMessage = disconnectedReason ?: prev.lastErrorMessage
                    )
                }
                if (state !is ConnectionState.Connected && audioRecorder.isRecording) {
                    audioRecorder.stop()
                    eventLog.record("audio=stop(disconnected)")
                    _uiState.update { it.copy(recordingPhase = RecordingPhase.IDLE) }
                }
            }
        }

        viewModelScope.launch {
            transportClient.rttMs.collect { rtt ->
                _uiState.update { it.copy(rttMs = rtt) }
            }
        }

        viewModelScope.launch {
            transportClient.incomingFrames.collect { frame ->
                when (frame.type) {
                    MsgType.AUTH_OK -> {
                        val payload = ProtocolMessages.decodeAuthOk(frame.payload) ?: return@collect
                        _uiState.update {
                            it.copy(
                                speechMode = payload.speechMode,
                                noiseMode = payload.noiseMode?.let { mode -> NoiseMode.fromWire(mode) } ?: it.noiseMode,
                                voiceprintEnrolled = payload.voiceprintEnrolled ?: it.voiceprintEnrolled,
                                liveInject = payload.liveInject,
                                aiEnabled = payload.aiEnabled,
                                activePresetId = payload.activePresetId,
                                presets = payload.presets,
                                errorMessage = null
                            )
                        }
                    }

                    MsgType.SYNC_CONFIG -> {
                        val sync = ProtocolMessages.decodeSyncConfig(frame.payload) ?: return@collect
                        _uiState.update { state ->
                            state.copy(
                                speechMode = sync.speechMode ?: state.speechMode,
                                noiseMode = sync.noiseMode?.let { mode -> NoiseMode.fromWire(mode) } ?: state.noiseMode,
                                voiceprintEnrolled = sync.voiceprintEnrolled ?: state.voiceprintEnrolled,
                                liveInject = sync.liveInject ?: state.liveInject,
                                aiEnabled = sync.aiEnabled ?: state.aiEnabled,
                                activePresetId = sync.activePresetId ?: state.activePresetId,
                                presets = sync.presets?.takeIf { it.isNotEmpty() } ?: state.presets
                            )
                        }
                    }

                    MsgType.TEXT_PARTIAL -> {
                        val partial = ProtocolMessages.decodeTextPartial(frame.payload) ?: return@collect
                        _uiState.update {
                            it.copy(
                                committedText = partial.committed,
                                volatileText = partial.volatile,
                                translatedText = partial.translated,
                                echoLatencyMs = partial.latencyMs.takeIf { ms -> ms > 0 },
                                errorMessage = null
                            )
                        }
                    }

                    MsgType.TEXT_AI_DELTA -> {
                        val delta = ProtocolMessages.decodeTextAiDelta(frame.payload) ?: return@collect
                        _uiState.update {
                            it.copy(
                                recordingPhase = RecordingPhase.AI_PROCESSING,
                                aiPresetName = delta.presetName.ifBlank { it.aiPresetName },
                                aiStreamText = it.aiStreamText + delta.text
                            )
                        }
                    }

                    MsgType.TEXT_FINAL -> {
                        val fin = ProtocolMessages.decodeTextFinal(frame.payload) ?: return@collect
                        _uiState.update {
                            it.copy(
                                recordingPhase = RecordingPhase.FINALIZED,
                                committedText = fin.raw,
                                volatileText = "",
                                translatedText = fin.translated,
                                finalText = fin.final,
                                echoLatencyMs = fin.totalMs.takeIf { ms -> ms > 0 } ?: it.echoLatencyMs,
                                errorMessage = null
                            )
                        }
                    }

                    MsgType.ERROR -> {
                        val err = ProtocolMessages.decodeError(frame.payload) ?: return@collect
                        val errText = "${err.code}: ${err.message}"
                        _uiState.update {
                            it.copy(
                                recordingPhase = if (it.recordingPhase == RecordingPhase.AI_PROCESSING) {
                                    RecordingPhase.ERROR
                                } else {
                                    it.recordingPhase
                                },
                                errorMessage = errText,
                                lastErrorMessage = errText,
                                snackbarMessage = err.message
                            )
                        }
                    }

                    else -> Unit
                }
            }
        }
    }

    private fun observeDiscovery() {
        viewModelScope.launch {
            nsdManager.discoveredMacs.collect { macs ->
                _uiState.update { it.copy(discoveredMacs = macs) }
            }
        }
        viewModelScope.launch {
            nsdManager.isScanning.collect { scanning ->
                _uiState.update { it.copy(isNsdScanning = scanning) }
            }
        }
        viewModelScope.launch {
            nsdManager.errorMessage.collect { err ->
                _uiState.update {
                    it.copy(
                        nsdError = err,
                        lastErrorMessage = err ?: it.lastErrorMessage
                    )
                }
            }
        }
    }

    private fun observeAudioAmplitude() {
        viewModelScope.launch {
            audioRecorder.amplitude.collect { amp ->
                _uiState.update { it.copy(audioAmplitude = amp) }
            }
        }
    }

    fun setCurrentPage(page: AppPage) {
        _uiState.update { it.copy(currentPage = page) }
        if (page == AppPage.CONNECT) {
            if (_uiState.value.connectChannelTab == ConnectChannelTab.WIFI) {
                startNsdDiscovery()
            } else {
                refreshBluetoothState(getApplication())
            }
        } else {
            stopNsdDiscovery()
        }
    }

    fun setConnectChannelTab(tab: ConnectChannelTab) {
        _uiState.update { it.copy(connectChannelTab = tab) }
        if (tab == ConnectChannelTab.WIFI) {
            startNsdDiscovery()
        } else {
            stopNsdDiscovery()
            refreshBluetoothState(getApplication())
        }
    }

    fun startNsdDiscovery() {
        nsdManager.startDiscovery()
    }

    fun stopNsdDiscovery() {
        nsdManager.stopDiscovery()
    }

    fun refreshBluetoothState(context: Context) {
        val hasPerm = PermissionHelper.hasBluetoothConnectPermission(context)
        val enabled = BluetoothRfcommConnector.isBluetoothEnabled(context)
        val devices = if (hasPerm && enabled) {
            BluetoothRfcommConnector.getPairedDevices(context)
        } else {
            emptyList()
        }
        _uiState.update {
            it.copy(
                hasBluetoothPermission = hasPerm,
                isBluetoothEnabled = enabled,
                pairedBluetoothDevices = devices
            )
        }
    }

    fun updateManualHost(host: String) {
        _uiState.update { it.copy(manualHost = host) }
    }

    fun updateManualPort(port: String) {
        _uiState.update { it.copy(manualPort = port.filter { ch -> ch.isDigit() }.take(5)) }
    }

    fun updateAuthToken(token: String) {
        prefs.authToken = token
        _uiState.update { it.copy(authToken = token) }
    }

    fun connectWifi(host: String, port: Int, displayName: String) {
        val trimmedHost = host.trim()
        if (trimmedHost.isBlank() || port !in 1..65535) {
            showSnackbar("请输入有效的 IP 地址和端口 (1–65535)")
            return
        }
        val token = _uiState.value.authToken.trim()
        prefs.saveWifiConnection(trimmedHost, port, displayName)
        _uiState.update {
            it.copy(
                manualHost = trimmedHost,
                manualPort = port.toString(),
                recentWifi = prefs.getRecentWifiConnection(),
                canReconnect = true,
                errorMessage = null
            )
        }

        viewModelScope.launch {
            val target = ConnectionTarget.Wifi(
                host = trimmedHost,
                port = port,
                displayName = displayName.ifBlank { trimmedHost }
            )
            val result = transportClient.connect(target, token)
            result.onSuccess {
                _uiState.update { state ->
                    state.copy(
                        currentPage = AppPage.VOICE,
                        snackbarMessage = "已通过 Wi-Fi 连接 ${target.displayName}"
                    )
                }
            }.onFailure { err ->
                val msg = err.message ?: "Wi-Fi 连接失败"
                _uiState.update { it.copy(lastErrorMessage = msg, snackbarMessage = msg) }
            }
        }
    }

    fun connectUsbDirect() {
        connectWifi(
            host = WiFiTcpConnector.USB_LOCALHOST,
            port = WiFiTcpConnector.DEFAULT_PORT,
            displayName = "USB 直连 (127.0.0.1)"
        )
    }

    fun connectBluetooth(device: PairedBluetoothDevice) {
        val token = _uiState.value.authToken.trim()
        prefs.saveBluetoothConnection(device.address, device.name)
        _uiState.update { it.copy(canReconnect = true, errorMessage = null) }

        viewModelScope.launch {
            val target = ConnectionTarget.Bluetooth(
                address = device.address,
                displayName = device.name
            )
            val result = transportClient.connect(target, token)
            result.onSuccess {
                _uiState.update { state ->
                    state.copy(
                        currentPage = AppPage.VOICE,
                        snackbarMessage = "已通过经典蓝牙连接 ${device.name}"
                    )
                }
            }.onFailure { err ->
                val msg = err.message ?: "蓝牙连接失败"
                _uiState.update { it.copy(lastErrorMessage = msg, snackbarMessage = msg) }
            }
        }
    }

    fun reconnect() {
        viewModelScope.launch {
            val result = transportClient.reconnect()
            if (result.isFailure) {
                val recent = prefs.getRecentWifiConnection()
                if (recent != null && !_uiState.value.canReconnect) {
                    connectWifi(recent.host, recent.port, recent.name)
                } else {
                    showSnackbar(result.exceptionOrNull()?.message ?: "重连失败")
                }
            } else {
                showSnackbar("已重新连接")
            }
        }
    }

    fun disconnect() {
        if (audioRecorder.isRecording) {
            finishRecording(cancelled = true)
        }
        transportClient.disconnect(MANUAL_DISCONNECT_REASON)
    }

    fun selectSpeechMode(mode: SpeechMode) {
        eventLog.record("mode=speech(${mode.wireValue})")
        _uiState.update { it.copy(speechMode = mode) }
        sendSyncConfig()
    }

    fun selectNoiseMode(mode: NoiseMode) {
        eventLog.record("mode=noise(${mode.wireValue})")
        _uiState.update { it.copy(noiseMode = mode) }
        sendSyncConfig()
    }

    fun toggleAiEnabled() {
        _uiState.update { it.copy(aiEnabled = !it.aiEnabled) }
        sendSyncConfig()
    }

    fun selectPreset(presetId: String) {
        _uiState.update {
            it.copy(
                activePresetId = presetId,
                aiEnabled = true
            )
        }
        sendSyncConfig()
    }

    fun setTalkMode(mode: TalkMode) {
        if (audioRecorder.isRecording) {
            finishRecording(cancelled = false)
        }
        prefs.useTapToTalk = (mode == TalkMode.TAP)
        _uiState.update { it.copy(talkMode = mode) }
    }

    fun startRecording(context: Context): Boolean {
        if (_uiState.value.connectionState !is ConnectionState.Connected) {
            eventLog.record("ptt=blocked(not_connected)")
            showSnackbar("请先连接 Mac 后再开始语音输入")
            return false
        }
        if (audioRecorder.isRecording) {
            eventLog.record("ptt=blocked(already_recording)")
            return true
        }
        eventLog.record("ptt=down")

        val state = _uiState.value
        _uiState.update {
            it.copy(
                recordingPhase = RecordingPhase.RECORDING,
                committedText = "",
                volatileText = "",
                translatedText = "",
                aiStreamText = "",
                aiPresetName = "",
                finalText = "",
                echoLatencyMs = null,
                errorMessage = null
            )
        }

        val startPayload = ProtocolMessages.encodeAudioStart(
            speechMode = state.speechMode,
            liveInject = state.liveInject,
            aiEnabled = state.aiEnabled,
            presetId = state.activePresetId,
            noiseMode = state.noiseMode.wireValue
        )
        transportClient.sendFrame(MsgType.AUDIO_START, startPayload)

        val started = audioRecorder.start(
            context = context,
            useHardwareNoiseSuppression = (state.noiseMode != NoiseMode.OFF),
            onFrame = { pcm640 ->
                transportClient.sendFrame(MsgType.AUDIO_PCM, pcm640)
            },
            onError = { errMsg ->
                eventLog.record("audio=err(${classifyAudioErrorTag(errMsg)})")
                transportClient.sendFrame(MsgType.AUDIO_CANCEL)
                _uiState.update {
                    it.copy(
                        recordingPhase = RecordingPhase.ERROR,
                        errorMessage = errMsg,
                        lastErrorMessage = errMsg,
                        snackbarMessage = errMsg
                    )
                }
            }
        )
        if (!started) {
            eventLog.record("audio=err(start_failed)")
            transportClient.sendFrame(MsgType.AUDIO_CANCEL)
            _uiState.update { it.copy(recordingPhase = RecordingPhase.IDLE) }
        } else {
            eventLog.record("audio=start")
        }
        return started
    }

    fun setCancelling(cancelling: Boolean) {
        if (!audioRecorder.isRecording) return
        _uiState.update {
            it.copy(
                recordingPhase = if (cancelling) RecordingPhase.CANCELLING else RecordingPhase.RECORDING
            )
        }
    }

    fun finishRecording(cancelled: Boolean) {
        val wasRecording = audioRecorder.isRecording ||
            _uiState.value.recordingPhase == RecordingPhase.RECORDING ||
            _uiState.value.recordingPhase == RecordingPhase.CANCELLING
        audioRecorder.stop()
        if (!wasRecording) return

        eventLog.record("audio=stop")
        if (cancelled) {
            eventLog.record("ptt=cancel")
            transportClient.sendFrame(MsgType.AUDIO_CANCEL)
            _uiState.update {
                it.copy(
                    recordingPhase = RecordingPhase.CANCELLED,
                    committedText = "",
                    volatileText = "",
                    translatedText = "",
                    aiStreamText = "",
                    finalText = ""
                )
            }
        } else {
            eventLog.record("ptt=up")
            transportClient.sendFrame(MsgType.AUDIO_END)
            _uiState.update {
                it.copy(
                    recordingPhase = if (it.aiEnabled) {
                        RecordingPhase.AI_PROCESSING
                    } else {
                        RecordingPhase.FINALIZED
                    }
                )
            }
        }
    }

    fun showSnackbar(message: String) {
        _uiState.update { it.copy(snackbarMessage = message) }
    }

    fun consumeSnackbar() {
        _uiState.update { it.copy(snackbarMessage = null) }
    }

    fun onAppLifecycleChanged(active: Boolean) {
        eventLog.record(if (active) "scene=active" else "scene=background")
        if (active) {
            transportClient.probeForegroundHealth {
                eventLog.record("tcp=zombie_timeout")
                viewModelScope.launch {
                    transportClient.reconnect()
                }
            }
        }
    }

    fun recordBlockedPtt(reasonTag: String) {
        eventLog.record("ptt=blocked($reasonTag)")
    }

    fun openFeedback(
        category: FeedbackCategory = FeedbackCategory.FEATURE,
        errorDetail: String? = null
    ) {
        _uiState.update {
            it.copy(
                showFeedbackSheet = true,
                feedbackInitialCategory = category,
                lastErrorMessage = errorDetail?.takeIf { msg -> msg.isNotBlank() } ?: it.lastErrorMessage
            )
        }
    }

    fun closeFeedback() {
        _uiState.update { it.copy(showFeedbackSheet = false) }
    }

    fun buildDiagnostics(): FeedbackDiagnostics {
        val s = _uiState.value
        val app = getApplication<Application>()
        val appVersion = runCatching {
            @Suppress("DEPRECATION")
            app.packageManager.getPackageInfo(app.packageName, 0).versionName ?: "1.0.0"
        }.getOrDefault("1.0.0")

        val connSummary = when (val conn = s.connectionState) {
            is ConnectionState.Connected -> {
                val rtt = s.rttMs?.let { "${it}ms" } ?: "--"
                "${conn.target.transport.displayName} 已连接 (RTT: $rtt)"
            }
            is ConnectionState.Connecting -> "${conn.target.transport.displayName} 连接中"
            is ConnectionState.Disconnected -> "未连接"
        }

        val osVer = "Android ${Build.VERSION.RELEASE ?: "?"} (API ${Build.VERSION.SDK_INT})"
        val model = listOfNotNull(
            Build.MANUFACTURER?.trim()?.takeIf { it.isNotEmpty() },
            Build.MODEL?.trim()?.takeIf { it.isNotEmpty() }
        ).joinToString(" ").ifEmpty { "Android" }

        return FeedbackDiagnostics(
            appVersion = appVersion,
            platform = "Android",
            osVersion = osVer,
            deviceModel = model,
            connectionStatus = connSummary,
            recognitionMode = "20ms 音频推流",
            speechMode = s.speechMode.label,
            noiseMode = s.noiseMode.label,
            liveInject = s.liveInject,
            aiEnabled = s.aiEnabled,
            lastError = s.lastErrorMessage,
            recentEvents = eventLog.snapshot()
        )
    }

    private fun classifyDisconnectTag(reason: String?): String {
        if (reason == null) return "closed"
        return when {
            reason == MANUAL_DISCONNECT_REASON -> "manual"
            reason == UnifiedTransportClient.ZOMBIE_TIMEOUT_REASON -> "zombie_timeout"
            reason.contains("超时") || reason.contains("timeout", ignoreCase = true) -> "timeout"
            reason.contains("拒绝") || reason.contains("鉴权") -> "auth_rejected"
            reason.contains("蓝牙") -> "bt_err"
            else -> "io_error"
        }
    }

    private fun classifyAudioErrorTag(errMsg: String): String {
        return when {
            errMsg.contains("权限") -> "no_perm"
            errMsg.contains("占用") || errMsg.contains("初始化") -> "init_failed"
            else -> "read_err"
        }
    }

    companion object {
        const val MANUAL_DISCONNECT_REASON = "已手动断开连接"
    }

    private fun sendSyncConfig() {
        if (_uiState.value.connectionState !is ConnectionState.Connected) return
        val s = _uiState.value
        val payload = ProtocolMessages.encodeSyncConfig(
            speechMode = s.speechMode,
            liveInject = s.liveInject,
            aiEnabled = s.aiEnabled,
            activePresetId = s.activePresetId,
            noiseMode = s.noiseMode.wireValue
        )
        transportClient.sendFrame(MsgType.SYNC_CONFIG, payload)
    }

    override fun onCleared() {
        super.onCleared()
        audioRecorder.stop()
        nsdManager.stopDiscovery()
        transportClient.disconnect()
    }
}
