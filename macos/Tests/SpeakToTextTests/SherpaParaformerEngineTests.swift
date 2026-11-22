import Foundation
import Testing
@testable import SpeakToTextCore

private final class PartialCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func append(_ text: String) {
        lock.withLock { items.append(text) }
    }

    func snapshot() -> [String] {
        lock.withLock { items }
    }
}

@Suite("SherpaParaformerEngine Tests")
struct SherpaParaformerEngineTests {
    private static let scratchAudioDir = URL(
        fileURLWithPath: "/Users/maxwell/.gemini/antigravity-cli/brain/69dd2416-6181-4b6a-9c36-8cadababcabf/scratch/sherpa-bench/audio"
    )

    @Test("SherpaModelManager reports missing for empty directory and installed for local setup")
    func modelManagerDetection() throws {
        let emptyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sherpa-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }

        let emptyManager = SherpaModelManager(modelsDirectory: emptyDir)
        if case .missing(let missing) = emptyManager.status() {
            #expect(missing.count == 6)
        } else {
            Issue.record("Empty directory must report missing models")
        }

        // Verify local setup_sherpa.sh models are installed
        #expect(SherpaModelManager.shared.status().isInstalled)
    }

    @Test("End-to-end streaming recognition on real 16kHz WAVs with Silero VAD, +0.8s tail flush, punctuation, and cancel safety")
    func endToEndStreamingAndCancelSafety() async throws {
        let wav1 = Self.scratchAudioDir.appendingPathComponent("1_zh.wav")
        let wav2 = Self.scratchAudioDir.appendingPathComponent("2_zh_en_daily.wav")
        try #require(FileManager.default.fileExists(atPath: wav1.path), "Missing test WAV 1_zh.wav")
        try #require(FileManager.default.fileExists(atPath: wav2.path), "Missing test WAV 2_zh_en_daily.wav")
        try #require(SherpaModelManager.shared.status().isInstalled, "Sherpa models must be installed via setup_sherpa.sh")

        let engine = SherpaParaformerEngine()
        try await engine.warmUp(locale: Locale(identifier: "zh-Hans-CN"))

        // Round 1: 1_zh.wav ("你好，测试一下本地流式语音识别的速度和准确率。")
        let pcm1 = try Self.extractPCM16Data(fromWavURL: wav1)
        let collector1 = PartialCollector()
        try await engine.startSession(locale: Locale(identifier: "zh-Hans-CN")) { partial in
            collector1.append(partial.fullText)
        }
        await Self.feedIn20msChunks(pcm1, to: engine)
        let final1 = try await engine.finishSession()

        let partials1 = collector1.snapshot()
        #expect(!partials1.isEmpty)
        #expect(final1.contains("速度"))
        #expect(final1.contains("准确率")) // +0.8s tail padding must preserve trailing word
        #expect(Self.containsPunctuation(final1)) // ct-transformer punctuation applied

        // Round 2: partial feed followed by cancelSession() must reset cleanly without crashing
        let collectorCancel = PartialCollector()
        try await engine.startSession(locale: Locale(identifier: "zh-Hans-CN")) { partial in
            collectorCancel.append(partial.fullText)
        }
        await Self.feedIn20msChunks(Data(pcm1.prefix(640 * 40)), to: engine)
        await engine.cancelSession()

        // Round 3: 2_zh_en_daily.wav ("今天下午三点开会，顺便把 Mac 和 Android 的蓝牙连接测试一下。")
        let pcm2 = try Self.extractPCM16Data(fromWavURL: wav2)
        let collector2 = PartialCollector()
        try await engine.startSession(locale: Locale(identifier: "zh-Hans-CN")) { partial in
            collector2.append(partial.fullText)
        }
        await Self.feedIn20msChunks(pcm2, to: engine)
        let final2 = try await engine.finishSession()

        #expect(!collector2.snapshot().isEmpty)
        #expect(final2.contains("开会"))
        #expect(final2.contains("一下")) // trailing word preserved
        #expect(final2.lowercased().contains("mac"))
        #expect(final2.lowercased().contains("android"))
        #expect(Self.containsPunctuation(final2))
        // Ensure zero state leak from Round 1 / cancelled Round 2
        #expect(!final2.contains("准确率"))
    }

    private static func feedIn20msChunks(_ pcm: Data, to engine: SherpaParaformerEngine) async {
        let chunkSize = 640 // 20ms @ 16kHz 16-bit mono
        var offset = 0
        while offset < pcm.count {
            let end = min(offset + chunkSize, pcm.count)
            await engine.feedPCM16(Data(pcm[offset..<end]))
            offset = end
        }
    }

    private static func containsPunctuation(_ text: String) -> Bool {
        let puncts: Set<Character> = ["，", "。", "？", "！", "、", ",", ".", "?", "!"]
        return text.contains(where: { puncts.contains($0) })
    }

    private static func extractPCM16Data(fromWavURL url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        guard data.count > 44 else {
            throw NSError(domain: "WavReader", code: -1)
        }
        // Locate "data" subchunk cleanly (handles non-44-byte RIFF headers)
        var cursor = 12
        while cursor + 8 <= data.count {
            let chunkID = String(decoding: data[cursor..<(cursor + 4)], as: UTF8.self)
            let size = data.subdata(in: (cursor + 4)..<(cursor + 8)).withUnsafeBytes {
                $0.load(as: UInt32.self).littleEndian
            }
            let payloadStart = cursor + 8
            if chunkID == "data" {
                let payloadEnd = min(data.count, payloadStart + Int(size))
                return Data(data[payloadStart..<payloadEnd])
            }
            cursor = payloadStart + Int(size)
            if cursor % 2 != 0 { cursor += 1 }
        }
        return Data(data.dropFirst(44))
    }
}
