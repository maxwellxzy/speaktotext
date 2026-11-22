import Foundation
import Testing
@testable import SpeakToTextCore

private final class MockTranslationBackend: TranslationBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(text: String, highFidelity: Bool)] = []

    func translate(
        _ text: String,
        source: Locale.Language,
        target: Locale.Language,
        highFidelity: Bool
    ) async throws -> String {
        lock.withLock {
            calls.append((text, highFidelity))
        }
        return highFidelity ? "[HF:\(text)]" : "[LL:\(text)]"
    }

    func recordedCalls() -> [(text: String, highFidelity: Bool)] {
        lock.withLock { calls }
    }
}

@Suite("IncrementalTranslator Tests")
struct IncrementalTranslatorTests {
    @Test("Splits completed sentences from trailing fragment")
    func sentenceSplitting() {
        let (completed, tail) = IncrementalTranslator.splitSentences("第一句完成了。Second sentence! 还有半句")
        #expect(completed == ["第一句完成了。", "Second sentence!"])
        #expect(tail == "还有半句")
    }

    @Test("Caches completed sentences, debounces tail, and finalizes with highFidelity")
    func completedSentenceCacheHitsAndHighFidelityFinalize() async throws {
        let mock = MockTranslationBackend()
        let translator = IncrementalTranslator(backend: mock, debounceMs: 500)

        let p1 = try await translator.translatePartial("今天天气不错。我们等下", mode: .zhToEn, forceImmediate: true)
        #expect(p1 == "[LL:今天天气不错。] [LL:我们等下]")

        let p2 = try await translator.translatePartial("今天天气不错。我们等下发测试包", mode: .zhToEn, forceImmediate: false)
        #expect(p2 == "[LL:今天天气不错。] [LL:我们等下]")

        let p3 = try await translator.translatePartial("今天天气不错。我们等下发测试包", mode: .zhToEn, forceImmediate: true)
        #expect(p3 == "[LL:今天天气不错。] [LL:我们等下发测试包]")

        let finalOut = try await translator.finalize("今天天气不错。我们等下发测试包", mode: .zhToEn)
        #expect(finalOut == "[LL:今天天气不错。] [HF:我们等下发测试包]")

        let calls = mock.recordedCalls()
        #expect(calls.count == 4)
        #expect(calls[0].text == "今天天气不错。")
        #expect(calls[0].highFidelity == false)
        #expect(calls[3].text == "我们等下发测试包")
        #expect(calls[3].highFidelity == true)
    }
}
