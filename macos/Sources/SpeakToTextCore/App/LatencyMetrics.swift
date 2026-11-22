import Foundation

public struct LatencyStage: Sendable, Equatable {
    public let name: String
    public let ms: Int

    public init(name: String, ms: Int) {
        self.name = name
        self.ms = max(0, ms)
    }
}

/// Per-utterance end-to-end latency breakdown (all durations in non-negative milliseconds).
public struct LatencyMetrics: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let engineModeName: String

    public let networkRttMs: Int?
    public let asrStartMs: Int
    public let firstPcmMs: Int?
    public let firstSpeechPcmToFirstCharMs: Int?
    public let avgTranslationMs: Int?
    public let finalizeMs: Int
    public let injectMs: Int
    public let aiFirstTokenMs: Int?
    public let aiTotalMs: Int?
    public let totalEndToEndMs: Int

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        engineModeName: String,
        networkRttMs: Int? = nil,
        asrStartMs: Int,
        firstPcmMs: Int? = nil,
        firstSpeechPcmToFirstCharMs: Int? = nil,
        avgTranslationMs: Int? = nil,
        finalizeMs: Int,
        injectMs: Int,
        aiFirstTokenMs: Int? = nil,
        aiTotalMs: Int? = nil,
        totalEndToEndMs: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.engineModeName = engineModeName
        self.networkRttMs = networkRttMs.map { max(0, $0) }
        self.asrStartMs = max(0, asrStartMs)
        self.firstPcmMs = firstPcmMs.map { max(0, $0) }
        self.firstSpeechPcmToFirstCharMs = firstSpeechPcmToFirstCharMs.map { max(0, $0) }
        self.avgTranslationMs = avgTranslationMs.map { max(0, $0) }
        self.finalizeMs = max(0, finalizeMs)
        self.injectMs = max(0, injectMs)
        self.aiFirstTokenMs = aiFirstTokenMs.map { max(0, $0) }
        self.aiTotalMs = aiTotalMs.map { max(0, $0) }
        self.totalEndToEndMs = max(0, totalEndToEndMs)
    }

    /// Safely computes elapsed milliseconds between two `uptimeNanoseconds` timestamps (clamped >= 0).
    public static func elapsedMs(from startNs: UInt64, to endNs: UInt64) -> Int {
        guard endNs >= startNs else { return 0 }
        let delta = endNs - startNs
        let ms = delta / 1_000_000
        return ms > UInt64(Int.max) ? Int.max : Int(ms)
    }

    /// Returns the single slowest measurable stage in this round.
    public var bottleneckStage: LatencyStage {
        var candidates: [LatencyStage] = [
            LatencyStage(name: "ASR 启动", ms: asrStartMs),
            LatencyStage(name: "收尾定稿", ms: finalizeMs),
            LatencyStage(name: "上屏写入", ms: injectMs)
        ]
        if let networkRttMs {
            candidates.append(LatencyStage(name: "网络 RTT", ms: networkRttMs))
        }
        if let firstSpeechPcmToFirstCharMs {
            candidates.append(LatencyStage(name: "人声→首字", ms: firstSpeechPcmToFirstCharMs))
        }
        if let avgTranslationMs {
            candidates.append(LatencyStage(name: "平均翻译", ms: avgTranslationMs))
        }
        if let aiFirstTokenMs {
            candidates.append(LatencyStage(name: "AI 首字", ms: aiFirstTokenMs))
        }
        if let aiTotalMs {
            candidates.append(LatencyStage(name: "AI 总耗时", ms: aiTotalMs))
        }
        return candidates.max(by: { $0.ms < $1.ms }) ?? LatencyStage(name: "收尾定稿", ms: finalizeMs)
    }

    public var bottleneckSummary: String {
        let top = bottleneckStage
        return "\(top.name) \(top.ms)ms"
    }

    public var consoleLogLine: String {
        let rttStr = networkRttMs.map { "\($0)ms" } ?? "--"
        let firstPcmStr = firstPcmMs.map { "\($0)ms" } ?? "--"
        let firstCharStr = firstSpeechPcmToFirstCharMs.map { "\($0)ms" } ?? "--"
        let transStr = avgTranslationMs.map { "\($0)ms" } ?? "--"
        let aiStr = aiTotalMs.map { "\(aiFirstTokenMs ?? 0)/\($0)ms" } ?? "--"
        return "[Latency][\(engineModeName)] RTT=\(rttStr) ASR启动=\(asrStartMs)ms 首PCM=\(firstPcmStr) 人声→首字=\(firstCharStr) 翻译=\(transStr) 定稿=\(finalizeMs)ms 上屏=\(injectMs)ms AI=\(aiStr) 瓶颈=[\(bottleneckSummary)]"
    }
}

/// Rolling tracker keeping the last `capacity` rounds (default 5) and computing stage averages.
public struct LatencyHistoryTracker: Sendable, Equatable {
    public let capacity: Int
    public private(set) var samples: [LatencyMetrics] = []

    public init(capacity: Int = 5) {
        self.capacity = max(1, capacity)
    }

    public mutating func append(_ metrics: LatencyMetrics) {
        samples.insert(metrics, at: 0)
        if samples.count > capacity {
            samples = Array(samples.prefix(capacity))
        }
    }

    public var latest: LatencyMetrics? { samples.first }

    public var avgAsrStartMs: Int? { average(samples.map(\.asrStartMs)) }
    public var avgFirstCharMs: Int? { average(samples.compactMap(\.firstSpeechPcmToFirstCharMs)) }
    public var avgFinalizeMs: Int? { average(samples.map(\.finalizeMs)) }
    public var avgInjectMs: Int? { average(samples.map(\.injectMs)) }
    public var avgTranslationMs: Int? { average(samples.compactMap(\.avgTranslationMs)) }
    public var avgRttMs: Int? { average(samples.compactMap(\.networkRttMs)) }

    private func average(_ values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        let sum = values.reduce(0, +)
        return sum / values.count
    }
}
