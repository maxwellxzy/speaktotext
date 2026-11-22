import Foundation

/// Thread-safe bridge that lets network/Bluetooth queues arm pending `AUDIO_START` and push
/// `0x04 AUDIO_PCM` frames into the active `AsyncStream<Data>` WITHOUT hopping to `@MainActor`.
/// Also measures un-clamped `rawRMS` for accurate speech-energy onset detection (`firstSpeechPcmNs`).
public final class PCMPipelineBridge: @unchecked Sendable {
    private enum SessionPhase {
        case idle
        case pendingStart
        case active(AsyncStream<Data>.Continuation)
    }

    private let lock = NSLock()
    private var phase: SessionPhase = .idle
    private var pendingBuffer: [Data] = []
    private var lastLevelEmitNs: UInt64 = 0

    // Per-session nanosecond timestamps
    private var audioStartNs: UInt64 = 0
    private var firstPcmNs: UInt64?
    private var firstSpeechPcmNs: UInt64?
    private var firstCharNs: UInt64?

    public static let levelThrottleNs: UInt64 = 80_000_000 // ~80ms (~12Hz)
    public static let speechRmsThreshold: Float = 0.015

    public init() {}

    /// Called synchronously on the network/parse queue the instant `0x03 AUDIO_START` is decoded,
    /// ensuring coalesced `0x04 AUDIO_PCM` frames are buffered FIFO before `@MainActor` binds the stream.
    public func armPendingStart(at now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        lock.withLock {
            if case .active(let cont) = self.phase {
                cont.finish()
            }
            self.phase = .pendingStart
            self.pendingBuffer.removeAll(keepingCapacity: true)
            self.lastLevelEmitNs = 0
            self.audioStartNs = now
            self.firstPcmNs = nil
            self.firstSpeechPcmNs = nil
            self.firstCharNs = nil
        }
    }

    /// Binds the `AsyncStream<Data>.Continuation`, flushes any frames buffered during `.pendingStart`
    /// in strict FIFO order, and switches to direct zero-buffer yielding. Returns the session's `audioStartNs`.
    @discardableResult
    public func beginSession(
        continuation: AsyncStream<Data>.Continuation,
        fallbackStartNs: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) -> UInt64 {
        lock.withLock {
            let startNs: UInt64
            switch self.phase {
            case .pendingStart:
                startNs = self.audioStartNs
                for buffered in self.pendingBuffer {
                    continuation.yield(buffered)
                }
                self.pendingBuffer.removeAll(keepingCapacity: false)
            case .idle:
                startNs = fallbackStartNs
                self.audioStartNs = fallbackStartNs
                self.firstPcmNs = nil
                self.firstSpeechPcmNs = nil
                self.firstCharNs = nil
                self.lastLevelEmitNs = 0
            case .active(let oldCont):
                oldCont.finish()
                startNs = fallbackStartNs
                self.audioStartNs = fallbackStartNs
                self.firstPcmNs = nil
                self.firstSpeechPcmNs = nil
                self.firstCharNs = nil
                self.lastLevelEmitNs = 0
            }
            self.phase = .active(continuation)
            return startNs
        }
    }

    public func endInputStream() {
        lock.withLock {
            if case .active(let cont) = self.phase {
                cont.finish()
            }
            self.pendingBuffer.removeAll(keepingCapacity: false)
            self.phase = .idle
        }
    }

    /// Invoked directly on Wi-Fi / Bluetooth network queue (or tests).
    /// Returns a throttled UI waveform level when due, or `nil` if throttled/inactive.
    @discardableResult
    public func pushPCM(_ pcm: Data, at now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Float? {
        guard !pcm.isEmpty else { return nil }
        let rawRms = Self.computeRawRMS(pcm)
        let uiLevel = Self.uiWaveformLevel(fromRawRMS: rawRms)

        return lock.withLock {
            switch self.phase {
            case .idle:
                return nil
            case .pendingStart:
                self.pendingBuffer.append(pcm)
            case .active(let cont):
                cont.yield(pcm)
            }

            if self.firstPcmNs == nil {
                self.firstPcmNs = now
            }
            if self.firstSpeechPcmNs == nil && rawRms > Self.speechRmsThreshold {
                self.firstSpeechPcmNs = now
            }
            if self.lastLevelEmitNs == 0 || (now >= self.lastLevelEmitNs && (now - self.lastLevelEmitNs) >= Self.levelThrottleNs) {
                self.lastLevelEmitNs = now
                return uiLevel
            }
            return nil
        }
    }

    /// Records the timestamp of the first non-empty ASR character and returns `firstSpeechPcmToFirstCharMs`.
    public func markFirstCharIfNeeded(at now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Int {
        lock.withLock {
            if self.firstCharNs == nil {
                self.firstCharNs = now
            }
            let base = self.firstSpeechPcmNs ?? self.firstPcmNs ?? self.audioStartNs
            return LatencyMetrics.elapsedMs(from: base, to: now)
        }
    }

    public func snapshotTimings() -> (
        audioStartNs: UInt64,
        firstPcmNs: UInt64?,
        firstSpeechPcmNs: UInt64?,
        firstCharNs: UInt64?
    ) {
        lock.withLock {
            (audioStartNs, firstPcmNs, firstSpeechPcmNs, firstCharNs)
        }
    }

    /// Computes un-clamped linear RMS `[0.0, 1.0]` for 16-bit signed LE PCM.
    public static func computeRawRMS(_ pcm16Data: Data) -> Float {
        let sampleCount = pcm16Data.count / 2
        guard sampleCount > 0 else { return 0 }
        var sumSq: Double = 0
        pcm16Data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                let s = Double(samples[i]) / 32768.0
                sumSq += s * s
            }
        }
        return Float(sqrt(sumSq / Double(sampleCount)))
    }

    /// Maps raw RMS into a smooth UI waveform bar height `[0.02, 1.0]`.
    public static func uiWaveformLevel(fromRawRMS rawRms: Float) -> Float {
        min(1.0, max(0.02, rawRms * 4.5))
    }
}
