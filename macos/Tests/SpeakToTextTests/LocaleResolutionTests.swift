import Foundation
import Testing
@testable import SpeakToTextCore

@Suite("LocaleResolution Tests")
struct LocaleResolutionTests {
    @Test("SpeechMode uses zh-Hans-CN for Simplified Chinese modes")
    func speechModeUsesZhHansCN() {
        #expect(SpeechMode.zhToZh.sourceLocale.identifier == "zh-Hans-CN")
        #expect(SpeechMode.zhToZh.targetLocale.identifier == "zh-Hans-CN")
        #expect(SpeechMode.zhToEn.sourceLocale.identifier == "zh-Hans-CN")
        #expect(SpeechMode.enToZh.targetLocale.identifier == "zh-Hans-CN")
    }

    @Test("Simplified Chinese requests resolve to Hans/CN even when HK/TW precede in supported list")
    func resolvesSimplifiedChineseNeverFallingBackToTraditional() {
        let shuffled1 = [
            "zh_HK", "zh_TW", "zh-Hant_TW", "zh_CN", "zh-Hans_CN", "en_US"
        ].map(Locale.init(identifier:))

        let r1 = AppleSpeechEngine.resolveBestLocale(
            requested: Locale(identifier: "zh-Hans-CN"),
            supported: shuffled1
        )
        #expect(r1 != nil)
        #expect(r1?.language.region?.identifier.uppercased() == "CN")
        #expect(r1?.language.script?.identifier != "Hant")

        let r2 = AppleSpeechEngine.resolveBestLocale(
            requested: Locale(identifier: "zh-CN"),
            supported: shuffled1
        )
        #expect(r2 != nil)
        #expect(r2?.language.region?.identifier.uppercased() == "CN")
        #expect(r2?.language.script?.identifier != "Hant")

        // When only zh_HK / zh_TW / zh-Hans exist, must choose zh-Hans rather than HK/TW
        let shuffled2 = ["zh_HK", "zh_TW", "zh-Hans", "en_US"].map(Locale.init(identifier:))
        let r3 = AppleSpeechEngine.resolveBestLocale(
            requested: Locale(identifier: "zh-Hans-CN"),
            supported: shuffled2
        )
        #expect(r3?.identifier == "zh-Hans")

        // When ONLY Traditional Chinese exists, must NOT silently pick zh_TW or zh_HK
        let onlyTraditional = ["zh_HK", "zh_TW", "zh-Hant_TW", "en_US"].map(Locale.init(identifier:))
        let r4 = AppleSpeechEngine.resolveBestLocale(
            requested: Locale(identifier: "zh-Hans-CN"),
            supported: onlyTraditional
        )
        #expect(r4 == nil)
    }

    @Test("English requests resolve cleanly to en_US")
    func resolvesEnglishLocale() {
        let supported = ["zh_HK", "en_GB", "en_US", "zh_CN"].map(Locale.init(identifier:))
        let resolved = AppleSpeechEngine.resolveBestLocale(
            requested: Locale(identifier: "en-US"),
            supported: supported
        )
        #expect(resolved?.identifier == "en_US")
    }

    @Test("AppleSpeechEngine fastStreaming SpeechTranscriber uses Simplified Chinese locale cleanly")
    func speechTranscriberDefaultsToFastStreamingAndResolvesSimplifiedZh() async {
        let engine = AppleSpeechEngine()
        let kind = await engine.currentTranscriberKind()
        #expect(kind == .fastStreaming)

        // Simulate SpeechTranscriber.supportedLocales ordering where HK/TW come before CN/Hans
        let simulatedSpeechTranscriberLocales = [
            "zh_HK", "zh_TW", "zh_CN", "zh-Hans_CN", "en_US"
        ].map(Locale.init(identifier:))
        let resolved = AppleSpeechEngine.resolveBestLocale(
            requested: SpeechMode.zhToZh.sourceLocale,
            supported: simulatedSpeechTranscriberLocales
        )
        #expect(resolved?.language.region?.identifier.uppercased() == "CN")
        #expect(resolved?.language.script?.identifier != "Hant")
    }
}
