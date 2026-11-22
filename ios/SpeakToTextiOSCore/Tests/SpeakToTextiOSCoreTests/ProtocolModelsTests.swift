import Foundation
import Testing
@testable import SpeakToTextiOSCore

@Suite("ProtocolModels Tests")
struct ProtocolModelsTests {
    @Test("AuthOKPayload decodes legacy JSON without noiseMode or voiceprintEnrolled")
    func authOKLegacyWithoutNoiseFields() throws {
        let json = """
        {
          "speechMode": "zh_to_zh",
          "liveInject": true,
          "aiEnabled": false,
          "activePresetId": "typo",
          "presets": [
            { "id": "typo", "name": "仅查错字", "isBuiltin": true }
          ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AuthOKPayload.self, from: json)
        #expect(decoded.speechMode == "zh_to_zh")
        #expect(decoded.liveInject == true)
        #expect(decoded.aiEnabled == false)
        #expect(decoded.activePresetId == "typo")
        #expect(decoded.presets.count == 1)
        #expect(decoded.noiseMode == nil)
        #expect(decoded.voiceprintEnrolled == nil)
    }

    @Test("AuthOKPayload decodes extended JSON with noiseMode and voiceprintEnrolled")
    func authOKWithNoiseFields() throws {
        let json = """
        {
          "speechMode": "zh_to_en",
          "liveInject": false,
          "aiEnabled": true,
          "activePresetId": "bullets",
          "presets": [],
          "noiseMode": "personal",
          "voiceprintEnrolled": true
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AuthOKPayload.self, from: json)
        #expect(decoded.speechMode == "zh_to_en")
        #expect(decoded.noiseMode == "personal")
        #expect(decoded.voiceprintEnrolled == true)
        #expect(NoiseMode(rawValue: decoded.noiseMode ?? "") == .personal)
    }

    @Test("SyncConfigPayload handles partial and noiseMode updates")
    func syncConfigCompatibility() throws {
        let minimal = """
        { "speechMode": "en_to_zh" }
        """.data(using: .utf8)!
        let decodedMinimal = try JSONDecoder().decode(SyncConfigPayload.self, from: minimal)
        #expect(decodedMinimal.speechMode == "en_to_zh")
        #expect(decodedMinimal.noiseMode == nil)
        #expect(decodedMinimal.voiceprintEnrolled == nil)

        let extended = SyncConfigPayload(
            speechMode: "zh_to_zh",
            liveInject: true,
            aiEnabled: true,
            activePresetId: "clean",
            presets: nil,
            noiseMode: NoiseMode.general.rawValue,
            voiceprintEnrolled: false
        )
        let encoded = try JSONEncoder().encode(extended)
        let roundTripped = try JSONDecoder().decode(SyncConfigPayload.self, from: encoded)
        #expect(roundTripped == extended)
    }

    @Test("SpeechMode and NoiseMode raw values and labels")
    func speechAndNoiseModes() {
        #expect(SpeechMode.zhToZh.rawValue == "zh_to_zh")
        #expect(SpeechMode.enToEn.rawValue == "en_to_en")
        #expect(SpeechMode.zhToEn.rawValue == "zh_to_en")
        #expect(SpeechMode.enToZh.rawValue == "en_to_zh")
        #expect(SpeechMode.zhToEn.requiresTranslation == true)
        #expect(SpeechMode.zhToZh.requiresTranslation == false)

        #expect(NoiseMode.off.rawValue == "off")
        #expect(NoiseMode.general.rawValue == "general")
        #expect(NoiseMode.personal.rawValue == "personal")
        #expect(NoiseMode.off.displayName == "安静直通")
        #expect(NoiseMode.general.displayName == "所有人可用")
        #expect(NoiseMode.personal.displayName == "仅限本人")
        #expect(NoiseMode.off.prefersVoiceChatAudioSession == false)
        #expect(NoiseMode.general.prefersVoiceChatAudioSession == true)
        #expect(NoiseMode.personal.requiresVoiceprint == true)
    }
}
