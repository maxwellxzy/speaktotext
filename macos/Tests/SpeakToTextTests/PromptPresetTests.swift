import Foundation
import Testing
@testable import SpeakToTextCore

@Suite("PromptPreset Tests")
@MainActor
struct PromptPresetTests {
    @Test("Builtin presets and custom preset CRUD persist in UserDefaults")
    func builtinPresetsAndPersistenceCRUD() {
        let suiteName = "PromptPresetTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PromptPresetStore(userDefaults: defaults)
        #expect(store.presets.map(\.id) == ["typo", "clean", "bullets", "formal"])
        #expect(store.presets.allSatisfy { $0.isBuiltin })

        let custom = store.addCustomPreset(name: "会议纪要", systemPrompt: "整理会议纪要")
        #expect(custom.isBuiltin == false)
        #expect(store.activePresetId == custom.id)
        #expect(store.presets.count == 5)

        store.updatePreset(id: custom.id, name: "技术纪要", systemPrompt: "整理技术纪要")

        let reloaded = PromptPresetStore(userDefaults: defaults)
        #expect(reloaded.presets.count == 5)
        #expect(reloaded.activePresetId == custom.id)
        #expect(reloaded.preset(for: custom.id).name == "技术纪要")
        #expect(reloaded.preset(for: custom.id).systemPrompt == "整理技术纪要")

        #expect(reloaded.deletePreset(id: "typo") == false)
        reloaded.updatePreset(id: "typo", name: "改名", systemPrompt: "临时修改")
        reloaded.resetBuiltinPreset(id: "typo")
        #expect(reloaded.preset(for: "typo").name == "仅查错字")

        #expect(reloaded.deletePreset(id: custom.id) == true)
        #expect(reloaded.presets.count == 4)
        #expect(reloaded.activePresetId == "typo")
    }
}
