package com.speaktotext.android.transport

import android.os.Build
import android.os.SystemClock
import com.speaktotext.android.protocol.Frame
import com.speaktotext.android.protocol.FrameCodec
import com.speaktotext.android.protocol.FrameDecoder
import com.speaktotext.android.protocol.MsgType
import com.speaktotext.android.protocol.ProtocolMessages
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.atomic.AtomicReference

enum class TransportType(val wireValue: String, val displayName: String) {
    WIFI("wifi", "Wi-Fi"),
    BLUETOOTH("bt", "蓝牙")
}

sealed class ConnectionTarget {
    abstract val displayName: String
    abstract val transport: TransportType

    data class Wifi(
        val host: String,
        val port: Int,
        override val displayName: String = host
    ) : ConnectionTarget() {
        override val transport: TransportType = TransportType.WIFI
    }

    data class Bluetooth(
        val address: String,
        override val displayName: String
    ) : ConnectionTarget() {
        override val transport: TransportType = TransportType.BLUETOOTH
    }
}

sealed class ConnectionState {
    data class Disconnected(val reason: String? = null) : ConnectionState()
    data class Connecting(val target: ConnectionTarget) : ConnectionState()
    data class Connected(
        val target: ConnectionTarget,
        val rttMs: Int? = null
    ) : ConnectionState()
}

interface TransportClient {
    val connectionState: StateFlow<ConnectionState>
    val incomingFrames: SharedFlow<Frame>
    val rttMs: StateFlow<Int?>

    suspend fun connect(target: ConnectionTarget, token: String): Result<Unit>
    suspend fun reconnect(): Result<Unit>
    fun sendFrame(type: MsgType, payload: ByteArray = ByteArray(0)): Boolean
    fun probeForegroundHealth(onZombieTimeout: () -> Unit = {})
    fun disconnect(reason: String? = null)
}

/**
 * Shared transport session engine handling binary framing, AUTH handshake,
 * ordered single-writer output, and 5-second HEARTBEAT RTT measurement.
 */
class UnifiedTransportClient(
    private val wifiConnector: suspend (ConnectionTarget.Wifi) -> StreamConnection,
    private val bluetoothConnector: suspend (ConnectionTarget.Bluetooth) -> StreamConnection
) : TransportClient {

    data class StreamConnection(
        val input: InputStream,
        val output: OutputStream,
        val resource: Closeable
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _connectionState = MutableStateFlow<ConnectionState>(ConnectionState.Disconnected())
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()

    private val _incomingFrames = MutableSharedFlow<Frame>(
        extraBufferCapacity = 64,
        onBufferOverflow = BufferOverflow.DROP_OLDEST
    )
    override val incomingFrames: SharedFlow<Frame> = _incomingFrames.asSharedFlow()

    private val _rttMs = MutableStateFlow<Int?>(null)
    override val rttMs: StateFlow<Int?> = _rttMs.asStateFlow()

    private var activeResource: Closeable? = null
    private var outboundChannel: Channel<ByteArray>? = null
    private var readerJob: Job? = null
    private var writerJob: Job? = null
    private var heartbeatJob: Job? = null
    private var zombieProbeJob: Job? = null

    private val lastPingSentNanos = AtomicReference<Long?>(null)
    private var lastTarget: ConnectionTarget? = null
    private var lastToken: String = ""

    private val connectLock = Any()

    override suspend fun connect(target: ConnectionTarget, token: String): Result<Unit> {
        lastTarget = target
        lastToken = token

        disconnectInternal(reason = null, updateToConnecting = target)

        return withContext(Dispatchers.IO) {
            try {
                val conn = when (target) {
                    is ConnectionTarget.Wifi -> wifiConnector(target)
                    is ConnectionTarget.Bluetooth -> bluetoothConnector(target)
                }

                synchronized(connectLock) {
                    activeResource = conn.resource
                }

                val channel = Channel<ByteArray>(capacity = 256)
                outboundChannel = channel

                // Send AUTH first and wait for AUTH_OK or ERROR before starting normal session loops
                val authPayload = ProtocolMessages.encodeAuth(
                    token = token,
                    device = Build.MODEL ?: "Android",
                    transport = target.transport.wireValue
                )
                val authFrame = FrameCodec.encode(MsgType.AUTH, authPayload)
                conn.output.write(authFrame)
                conn.output.flush()

                val decoder = FrameDecoder()
                val handshakeDeadline = SystemClock.elapsedRealtime() + HANDSHAKE_TIMEOUT_MS
                val readBuf = ByteArray(4096)
                var handshakeFrame: Frame? = null
                val trailingFrames = mutableListOf<Frame>()

                while (handshakeFrame == null && SystemClock.elapsedRealtime() < handshakeDeadline) {
                    val bytesRead = conn.input.read(readBuf)
                    if (bytesRead < 0) {
                        throw IOException("Mac 端关闭了连接")
                    }
                    if (bytesRead > 0) {
                        val decoded = decoder.feed(readBuf, 0, bytesRead)
                        for (frame in decoded) {
                            if (handshakeFrame == null && (frame.type == MsgType.AUTH_OK || frame.type == MsgType.ERROR)) {
                                handshakeFrame = frame
                            } else {
                                trailingFrames.add(frame)
                            }
                        }
                    }
                }

                val firstFrame = handshakeFrame
                    ?: throw IOException("等待 Mac 握手响应超时")

                if (firstFrame.type == MsgType.ERROR) {
                    val err = ProtocolMessages.decodeError(firstFrame.payload)
                    throw IOException(err?.message ?: "Mac 拒绝连接 (${err?.code ?: "AUTH_ERROR"})")
                }

                _rttMs.value = null
                _connectionState.value = ConnectionState.Connected(target, rttMs = null)

                // Emit AUTH_OK and any trailing frames after state transitions to Connected
                _incomingFrames.tryEmit(firstFrame)
                for (extra in trailingFrames) {
                    handleDecodedFrame(extra)
                }

                startWriterLoop(conn.output, channel)
                startReaderLoop(conn.input, decoder, target)
                startHeartbeatLoop()

                Result.success(Unit)
            } catch (e: CancellationException) {
                disconnectInternal(null, null)
                throw e
            } catch (e: Throwable) {
                val msg = e.message?.takeIf { it.isNotBlank() } ?: "连接失败"
                disconnectInternal(reason = msg, updateToConnecting = null)
                Result.failure(e)
            }
        }
    }

    override suspend fun reconnect(): Result<Unit> {
        val target = lastTarget ?: return Result.failure(IllegalStateException("暂无历史连接设备"))
        return connect(target, lastToken)
    }

    override fun sendFrame(type: MsgType, payload: ByteArray): Boolean {
        val ch = outboundChannel ?: return false
        val encoded = try {
            FrameCodec.encode(type, payload)
        } catch (_: IllegalArgumentException) {
            return false
        }
        return ch.trySend(encoded).isSuccess
    }

    override fun probeForegroundHealth(onZombieTimeout: () -> Unit) {
        if (_connectionState.value !is ConnectionState.Connected) return
        val probeTs = System.nanoTime()
        lastPingSentNanos.set(probeTs)
        if (!sendFrame(MsgType.HEARTBEAT, FrameCodec.encodeHeartbeatPayload(probeTs))) {
            disconnectInternal(reason = ZOMBIE_TIMEOUT_REASON, updateToConnecting = null)
            onZombieTimeout()
            return
        }
        zombieProbeJob?.cancel()
        zombieProbeJob = scope.launch {
            delay(ZOMBIE_WATCHDOG_MS)
            if (_connectionState.value is ConnectionState.Connected && lastPingSentNanos.get() == probeTs) {
                disconnectInternal(reason = ZOMBIE_TIMEOUT_REASON, updateToConnecting = null)
                onZombieTimeout()
            }
        }
    }

    override fun disconnect(reason: String?) {
        disconnectInternal(reason = reason, updateToConnecting = null)
    }

    private fun startWriterLoop(output: OutputStream, channel: Channel<ByteArray>) {
        writerJob = scope.launch {
            try {
                for (packet in channel) {
                    output.write(packet)
                    // Flush immediately to avoid buffering delay on 20ms PCM & control frames
                    output.flush()
                }
            } catch (_: CancellationException) {
                // Normal shutdown
            } catch (e: Throwable) {
                disconnectInternal(reason = e.message ?: "发送通道已断开", updateToConnecting = null)
            }
        }
    }

    private fun startReaderLoop(
        input: InputStream,
        decoder: FrameDecoder,
        target: ConnectionTarget
    ) {
        readerJob = scope.launch {
            val buf = ByteArray(8192)
            try {
                while (isActive) {
                    val count = input.read(buf)
                    if (count < 0) {
                        disconnectInternal(reason = "${target.displayName} 已断开连接", updateToConnecting = null)
                        break
                    }
                    if (count > 0) {
                        val frames = decoder.feed(buf, 0, count)
                        for (frame in frames) {
                            handleDecodedFrame(frame)
                        }
                    }
                }
            } catch (_: CancellationException) {
                // Normal shutdown
            } catch (e: Throwable) {
                // Only report error if we haven't intentionally disconnected
                if (_connectionState.value is ConnectionState.Connected) {
                    disconnectInternal(
                        reason = e.message?.takeIf { it.isNotBlank() } ?: "连接已中断",
                        updateToConnecting = null
                    )
                }
            }
        }
    }

    private fun handleDecodedFrame(frame: Frame) {
        zombieProbeJob?.cancel()
        zombieProbeJob = null
        if (frame.type == MsgType.HEARTBEAT) {
            val ts = FrameCodec.decodeHeartbeatPayload(frame.payload)
            val pending = lastPingSentNanos.get()
            if (ts != null && pending != null && pending == ts) {
                lastPingSentNanos.compareAndSet(pending, null)
                val elapsedMs = ((System.nanoTime() - ts) / 1_000_000.0)
                    .toInt()
                    .coerceAtLeast(1)
                _rttMs.value = elapsedMs
                val current = _connectionState.value
                if (current is ConnectionState.Connected) {
                    _connectionState.value = current.copy(rttMs = elapsedMs)
                }
            } else {
                // Echo identical payload (including 0-byte heartbeat) back to Mac immediately
                sendFrame(MsgType.HEARTBEAT, frame.payload)
            }
            return
        }
        _incomingFrames.tryEmit(frame)
    }

    private fun startHeartbeatLoop() {
        heartbeatJob = scope.launch {
            // Send an initial ping shortly after connect so RTT shows up immediately
            delay(300)
            while (isActive) {
                val now = System.nanoTime()
                lastPingSentNanos.set(now)
                sendFrame(MsgType.HEARTBEAT, FrameCodec.encodeHeartbeatPayload(now))
                delay(HEARTBEAT_INTERVAL_MS)
            }
        }
    }

    private fun disconnectInternal(reason: String?, updateToConnecting: ConnectionTarget?) {
        zombieProbeJob?.cancel()
        zombieProbeJob = null
        heartbeatJob?.cancel()
        heartbeatJob = null
        readerJob?.cancel()
        readerJob = null
        writerJob?.cancel()
        writerJob = null
        outboundChannel?.close()
        outboundChannel = null
        lastPingSentNanos.set(null)

        synchronized(connectLock) {
            try {
                activeResource?.close()
            } catch (_: Throwable) {
            }
            activeResource = null
        }

        _rttMs.value = null
        _connectionState.value = if (updateToConnecting != null) {
            ConnectionState.Connecting(updateToConnecting)
        } else {
            ConnectionState.Disconnected(reason)
        }
    }

    companion object {
        const val HEARTBEAT_INTERVAL_MS = 5_000L
        const val HANDSHAKE_TIMEOUT_MS = 5_000L
        const val ZOMBIE_WATCHDOG_MS = 2_000L
        const val ZOMBIE_TIMEOUT_REASON = "后台切回连接超时，请重连"
    }
}
