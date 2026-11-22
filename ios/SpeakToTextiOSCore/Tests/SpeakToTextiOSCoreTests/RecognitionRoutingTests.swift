import Foundation
import Testing
@testable import SpeakToTextiOSCore

@Suite("RecognitionRouting & ClientText Tests")
struct RecognitionRoutingTests {
    @Test("Default recognition location routes iOS 26+ to onDevice and older to desktopAudio")
    func defaultLocationByOSVersion() {
        #expect(RecognitionRouting.defaultLocation(isIOS26OrLater: true) == .onDevice)
        #expect(RecognitionRouting.defaultLocation(isIOS26OrLater: false) == .desktopAudio)
    }

    @Test("resolveBestChineseLocale prioritizes Simplified Chinese and excludes Traditional locales")
    func simplifiedChineseExcludesTraditional() {
        let shuffled = [
            Locale(identifier: "zh_HK"),
            Locale(identifier: "zh_TW"),
            Locale(identifier: "zh-Hant_TW"),
            Locale(identifier: "zh_MO"),
            Locale(identifier: "en_US"),
            Locale(identifier: "zh_CN"),
            Locale(identifier: "zh-Hans_CN")
        ]

        let resolved = RecognitionRouting.resolveBestChineseLocale(
            requested: SpeechMode.zhToZh.sourceLocale,
            supported: shuffled
        )
        #expect(resolved != nil)
        #expect(resolved?.language.region?.identifier.uppercased() == "CN")
        #expect(resolved?.language.script?.identifier != "Hant")

        // When only zh_HK / zh_TW / zh-Hans exist, must choose zh-Hans rather than HK/TW
        let hansFallback = ["zh_HK", "zh_TW", "zh-Hans", "en_US"].map(Locale.init(identifier:))
        let resolvedHans = RecognitionRouting.resolveBestChineseLocale(
            requested: SpeechMode.zhToZh.sourceLocale,
            supported: hansFallback
        )
        #expect(resolvedHans?.identifier == "zh-Hans")

        // When only Traditional Chinese candidates exist, must return nil (never fall back to Traditional!)
        let traditionalOnly = [
            Locale(identifier: "zh_TW"),
            Locale(identifier: "zh_HK"),
            Locale(identifier: "zh-Hant_TW"),
            Locale(identifier: "zh_MO"),
            Locale(identifier: "en_US")
        ]
        #expect(RecognitionRouting.resolveBestChineseLocale(
            requested: SpeechMode.zhToZh.sourceLocale,
            supported: traditionalOnly
        ) == nil)

        // Fallback to zh_CN when zh-Hans-CN isn't explicitly listed
        let zhCNOnly = [Locale(identifier: "zh_TW"), Locale(identifier: "zh_CN"), Locale(identifier: "en_US")]
        let resolvedCN = RecognitionRouting.resolveBestChineseLocale(
            requested: SpeechMode.zhToZh.sourceLocale,
            supported: zhCNOnly
        )
        #expect(resolvedCN?.language.region?.identifier.lowercased() == "cn")

        // English locale resolution
        let resolvedEn = RecognitionRouting.resolveBestChineseLocale(
            requested: SpeechMode.enToEn.sourceLocale,
            supported: shuffled
        )
        #expect(resolvedEn?.language.languageCode?.identifier.lowercased() == "en")
    }

    @Test("Encodes and decodes 0x30 / 0x31 / 0x32 client text frames")
    func clientTextFrameRoundTrips() throws {
        let start = ClientTextStartPayload(
            speechMode: SpeechMode.zhToEn.rawValue,
            liveInject: true,
            aiEnabled: false,
            presetId: "typo",
            source: "ios_speech_analyzer"
        )
        let partial = ClientTextPartialPayload(committed: "今天天气", volatile: "真不错")
        let final = ClientTextFinalPayload(text: "今天天气真不错。")

        let startBytes = try FrameCodec.encodeJSON(type: .clientTextStart, value: start)
        let partialBytes = try FrameCodec.encodeJSON(type: .clientTextPartial, value: partial)
        let finalBytes = try FrameCodec.encodeJSON(type: .clientTextFinal, value: final)

        var codec = FrameCodec()
        let frames = try codec.append(startBytes + partialBytes + finalBytes)
        #expect(frames.count == 3)

        #expect(frames[0].type == .clientTextStart)
        #expect(frames[1].type == .clientTextPartial)
        #expect(frames[2].type == .clientTextFinal)

        let decoder = JSONDecoder()
        let decodedStart = try decoder.decode(ClientTextStartPayload.self, from: frames[0].payload)
        let decodedPartial = try decoder.decode(ClientTextPartialPayload.self, from: frames[1].payload)
        let decodedFinal = try decoder.decode(ClientTextFinalPayload.self, from: frames[2].payload)

        #expect(decodedStart == start)
        #expect(decodedPartial == partial)
        #expect(decodedFinal == final)
    }
}
