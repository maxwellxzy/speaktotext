package com.speaktotext.android.audio

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.NoiseSuppressor
import android.os.Process
import com.speaktotext.android.util.PermissionHelper
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.sqrt

/**
 * Low-latency 16kHz / 16-bit Signed LE / Mono PCM audio recorder.
 * Captures strictly 640-byte (20ms) frames on a dedicated URGENT_AUDIO thread
 * and optionally engages hardware VOICE_COMMUNICATION + NoiseSuppressor beamforming.
 */
class LowLatencyAudioRecorder {

    private val recording = AtomicBoolean(false)
    private var captureThread: Thread? = null

    private val _amplitude = MutableStateFlow(0f)
    val amplitude: StateFlow<Float> = _amplitude.asStateFlow()

    val isRecording: Boolean
        get() = recording.get()

    @SuppressLint("MissingPermission")
    fun start(
        context: Context,
        useHardwareNoiseSuppression: Boolean = false,
        onFrame: (ByteArray) -> Unit,
        onError: (String) -> Unit
    ): Boolean {
        if (!PermissionHelper.hasRecordAudioPermission(context)) {
            onError("缺少麦克风录音权限")
            return false
        }
        if (!recording.compareAndSet(false, true)) {
            return true
        }

        val minBufSize = AudioRecord.getMinBufferSize(SAMPLE_RATE, CHANNEL_CONFIG, AUDIO_FORMAT)
        if (minBufSize == AudioRecord.ERROR || minBufSize == AudioRecord.ERROR_BAD_VALUE) {
            recording.set(false)
            onError("无法初始化音频采样率 (16kHz Mono)")
            return false
        }

        val bufferSize = maxOf(minBufSize * 2, FRAME_BYTES * 8)
        val record = createAudioRecord(bufferSize, useHardwareNoiseSuppression)
        if (record == null || record.state != AudioRecord.STATE_INITIALIZED) {
            try {
                record?.release()
            } catch (_: Throwable) {
            }
            recording.set(false)
            onError("麦克风初始化失败，可能正被其他应用占用")
            return false
        }

        val suppressor = if (useHardwareNoiseSuppression) {
            attachNoiseSuppressor(record.audioSessionId)
        } else {
            null
        }

        val thread = Thread({
            try {
                Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            } catch (_: Throwable) {
            }

            val frameBuffer = ByteArray(FRAME_BYTES)
            try {
                record.startRecording()
                if (record.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                    recording.set(false)
                    onError("无法启动录音采集")
                    return@Thread
                }

                while (recording.get()) {
                    var offset = 0
                    while (offset < FRAME_BYTES && recording.get()) {
                        val read = record.read(
                            frameBuffer,
                            offset,
                            FRAME_BYTES - offset,
                            AudioRecord.READ_BLOCKING
                        )
                        if (read < 0) {
                            if (recording.get()) {
                                onError("录音读取异常 (code=$read)")
                            }
                            recording.set(false)
                            break
                        }
                        offset += read
                    }

                    if (offset == FRAME_BYTES && recording.get()) {
                        _amplitude.value = computeNormalizedRms(frameBuffer)
                        onFrame(frameBuffer.copyOf())
                    }
                }
            } catch (t: Throwable) {
                if (recording.get()) {
                    onError(t.message ?: "音频采集发生异常")
                }
            } finally {
                recording.set(false)
                _amplitude.value = 0f
                try {
                    suppressor?.release()
                } catch (_: Throwable) {
                }
                try {
                    if (record.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                        record.stop()
                    }
                } catch (_: Throwable) {
                }
                try {
                    record.release()
                } catch (_: Throwable) {
                }
            }
        }, "SpeakToText-AudioCapture")

        captureThread = thread
        try {
            thread.start()
        } catch (t: Throwable) {
            captureThread = null
            recording.set(false)
            try {
                suppressor?.release()
            } catch (_: Throwable) {
            }
            try {
                record.release()
            } catch (_: Throwable) {
            }
            onError(t.message ?: "无法启动音频采集线程")
            return false
        }
        return true
    }

    fun stop() {
        recording.set(false)
        _amplitude.value = 0f
        val thread = captureThread
        captureThread = null
        if (thread != null && thread !== Thread.currentThread()) {
            try {
                thread.join(350)
            } catch (_: InterruptedException) {
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun createAudioRecord(
        bufferSize: Int,
        useHardwareNoiseSuppression: Boolean
    ): AudioRecord? {
        val sources = if (useHardwareNoiseSuppression) {
            intArrayOf(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                MediaRecorder.AudioSource.MIC
            )
        } else {
            intArrayOf(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                MediaRecorder.AudioSource.MIC
            )
        }

        for (source in sources) {
            val candidate = try {
                AudioRecord(
                    source,
                    SAMPLE_RATE,
                    CHANNEL_CONFIG,
                    AUDIO_FORMAT,
                    bufferSize
                )
            } catch (_: Throwable) {
                null
            }
            if (candidate != null && candidate.state == AudioRecord.STATE_INITIALIZED) {
                return candidate
            }
            try {
                candidate?.release()
            } catch (_: Throwable) {
            }
        }
        return null
    }

    private fun attachNoiseSuppressor(audioSessionId: Int): NoiseSuppressor? {
        return try {
            if (!NoiseSuppressor.isAvailable()) {
                return null
            }
            NoiseSuppressor.create(audioSessionId)?.apply {
                try {
                    enabled = true
                } catch (t: Throwable) {
                    release()
                    throw t
                }
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun computeNormalizedRms(pcm: ByteArray): Float {
        var sumSq = 0.0
        val sampleCount = pcm.size / 2
        var i = 0
        while (i + 1 < pcm.size) {
            val lo = pcm[i].toInt() and 0xFF
            val hi = pcm[i + 1].toInt()
            val sample = (hi shl 8) or lo
            sumSq += sample.toDouble() * sample.toDouble()
            i += 2
        }
        val rms = sqrt(sumSq / sampleCount)
        // Map typical speech RMS (~300..8000) smoothly into 0.0..1.0
        return (rms / 6500.0).toFloat().coerceIn(0f, 1f)
    }

    companion object {
        const val SAMPLE_RATE = 16000
        const val CHANNEL_CONFIG = AudioFormat.CHANNEL_IN_MONO
        const val AUDIO_FORMAT = AudioFormat.ENCODING_PCM_16BIT
        const val FRAME_BYTES = 640 // 20ms @ 16kHz 16-bit mono
    }
}
