import Foundation
import Testing
@testable import SpeakToTextCore

@Suite("LatencyMetrics Tests")
struct LatencyMetricsTests {
    @Test("Elapsed ms is clamped >= 0 and handles reverse timestamps safely")
    func elapsedMsNeverNegativeOrOverflow() {
        #expect(LatencyMetrics.elapsedMs(from: 1_000_000, to: 45_500_000) == 44)
        #expect(LatencyMetrics.elapsedMs(from: 50_000_000, to: 10_000_000) == 0)
        #expect(LatencyMetrics.elapsedMs(from: 0, to: UInt64.max) == Int(UInt64.max / 1_000_000))
    }

    @Test("Bottleneck summary identifies slowest stage accurately")
    func bottleneckSummaryHighlightsSlowestStage() {
        let m1 = LatencyMetrics(
            engineModeName: "极速流式",
            networkRttMs: 2,
            asrStartMs: 1,
            firstPcmMs: 18,
            firstSpeechPcmToFirstCharMs: 74,
            avgTranslationMs: nil,
            finalizeMs: 42,
            injectMs: 3,
            totalEndToEndMs: 45
        )
        #expect(m1.bottleneckStage == LatencyStage(name: "人声→首字", ms: 74))
        #expect(m1.bottleneckSummary == "人声→首字 74ms")

        let m2 = LatencyMetrics(
            engineModeName: "极速流式",
            networkRttMs: 3,
            asrStartMs: 2,
            firstPcmMs: 20,
            firstSpeechPcmToFirstCharMs: 65,
            avgTranslationMs: 31,
            finalizeMs: 48,
            injectMs: 2,
            aiFirstTokenMs: 180,
            aiTotalMs: 420,
            totalEndToEndMs: 470
        )
        #expect(m2.bottleneckStage == LatencyStage(name: "AI 总耗时", ms: 420))
        #expect(m2.bottleneckSummary == "AI 总耗时 420ms")
    }

    @Test("History tracker keeps last 5 samples and computes averages")
    func historyTrackerRollingAverages() {
        var tracker = LatencyHistoryTracker(capacity: 5)
        for i in 1...7 {
            tracker.append(LatencyMetrics(
                engineModeName: "极速流式",
                networkRttMs: i,
                asrStartMs: i * 2,
                firstPcmMs: 20,
                firstSpeechPcmToFirstCharMs: i * 10,
                avgTranslationMs: nil,
                finalizeMs: i * 5,
                injectMs: 2,
                totalEndToEndMs: i * 15
            ))
        }
        // Keeps latest 5: i = 3, 4, 5, 6, 7 -> mean = 5
        #expect(tracker.samples.count == 5)
        #expect(tracker.latest?.networkRttMs == 7)
        #expect(tracker.avgRttMs == 5)
        #expect(tracker.avgAsrStartMs == 10)
        #expect(tracker.avgFirstCharMs == 50)
        #expect(tracker.avgFinalizeMs == 25)
        #expect(tracker.avgInjectMs == 2)
        #expect(tracker.avgTranslationMs == nil)
    }

    @Test("Silence PCM frames do not trigger speech onset while voice frames do, and pending buffer flushes FIFO")
    func silenceGateAndPendingStartFIFO() async {
        let bridge = PCMPipelineBridge()
        let tStart: UInt64 = 10_000_000
        let tSilence: UInt64 = 20_000_000
        let tVoice: UInt64 = 120_000_000
        let tChar: UInt64 = 185_000_000

        bridge.armPendingStart(at: tStart)

        // 1. Pure silence frame (all 0s): buffered FIFO, rawRMS == 0, must NOT set firstSpeechPcmNs
        let silencePCM = Data(count: 640)
        #expect(PCMPipelineBridge.computeRawRMS(silencePCM) == 0)
        bridge.pushPCM(silencePCM, at: tSilence)
        var timings = bridge.snapshotTimings()
        #expect(timings.firstPcmNs == tSilence)
        #expect(timings.firstSpeechPcmNs == nil)

        // 2. Voice-energy frame (Int16 amplitude = 4000, ~0.122 RMS > 0.015): sets firstSpeechPcmNs
        var voiceSamples = [Int16](repeating: 4000, count: 320)
        let voicePCM = Data(bytes: &voiceSamples, count: 640)
        #expect(PCMPipelineBridge.computeRawRMS(voicePCM) > PCMPipelineBridge.speechRmsThreshold)
        bridge.pushPCM(voicePCM, at: tVoice)
        timings = bridge.snapshotTimings()
        #expect(timings.firstSpeechPcmNs == tVoice)

        // 3. Bind continuation AFTER coalesced PCM arrived -> both frames flush in strict FIFO order
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        let boundStart = bridge.beginSession(continuation: continuation)
        #expect(boundStart == tStart)
        bridge.endInputStream()

        var received: [Data] = []
        for await chunk in stream {
            received.append(chunk)
        }
        #expect(received.count == 2)
        #expect(received[0] == silencePCM)
        #expect(received[1] == voicePCM)

        // 4. First non-empty char latency is measured from tVoice (120ms), NOT tStart (10ms) or tSilence (20ms)
        let speechToCharMs = bridge.markFirstCharIfNeeded(at: tChar)
        #expect(speechToCharMs == 65)
    }
}
