import Foundation

public struct PromptPreset: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var pillLabel: String
    public let isBuiltin: Bool
    public var systemPrompt: String

    public init(
        id: String,
        name: String,
        pillLabel: String? = nil,
        isBuiltin: Bool,
        systemPrompt: String
    ) {
        self.id = id
        self.name = name
        self.pillLabel = pillLabel ?? name
        self.isBuiltin = isBuiltin
        self.systemPrompt = systemPrompt
    }

    public var summary: PresetSummary {
        PresetSummary(id: id, name: name, isBuiltin: isBuiltin)
    }

    public static let builtinDefaults: [PromptPreset] = [
        PromptPreset(
            id: "typo",
            name: "仅查错字",
            pillLabel: "仅查错字",
            isBuiltin: true,
            systemPrompt: "你是一个高精度中文语音校对助手。仅修正同音错别字、明显漏字与基础标点，严格保持原句语气、语序和口语表达，不要改写句式或增删信息。仅输出修正后的纯文本。"
        ),
        PromptPreset(
            id: "clean",
            name: "去口语废话",
            pillLabel: "去废话",
            isBuiltin: true,
            systemPrompt: "请去除口语中的语气词、重复卡顿与无意义垫词（如“嗯、那个、就是说、然后呢”），保留完整原意并输出通顺自然的单段文字，不添加多余解释。"
        ),
        PromptPreset(
            id: "bullets",
            name: "总结为 1、2、3 点",
            pillLabel: "1·2·3要点",
            isBuiltin: true,
            systemPrompt: "请将口述内容提炼为清晰有序的条目清单，使用 1. 2. 3. 编号分点列出核心结论与待办，每点简洁明确，避免空话。"
        ),
        PromptPreset(
            id: "formal",
            name: "润色为书面语",
            pillLabel: "书面语",
            isBuiltin: true,
            systemPrompt: "请将这段语音内容润色为得体、简洁、结构清晰的正式书面表达，适合发送工作邮件或文档记录，保留全部关键事实与数字。"
        )
    ]
}

@MainActor
public final class PromptPresetStore: ObservableObject {
    @Published public private(set) var presets: [PromptPreset]
    @Published public var activePresetId: String {
        didSet {
            defaults.set(activePresetId, forKey: activeKey)
        }
    }

    private let defaults: UserDefaults
    private let storageKey: String
    private let activeKey: String

    public init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = "SpeakToText.promptPresets",
        activeKey: String = "SpeakToText.activePresetId"
    ) {
        self.defaults = userDefaults
        self.storageKey = storageKey
        self.activeKey = activeKey

        let loadedPresets: [PromptPreset]
        if let data = userDefaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([PromptPreset].self, from: data),
           !decoded.isEmpty {
            loadedPresets = Self.ensureBuiltinsPresent(decoded)
        } else {
            loadedPresets = PromptPreset.builtinDefaults
        }

        self.presets = loadedPresets
        let savedActive = userDefaults.string(forKey: activeKey)
        if let savedActive, loadedPresets.contains(where: { $0.id == savedActive }) {
            self.activePresetId = savedActive
        } else {
            self.activePresetId = loadedPresets[0].id
        }
    }

    public var activePreset: PromptPreset {
        presets.first(where: { $0.id == activePresetId }) ?? presets[0]
    }

    public func preset(for id: String?) -> PromptPreset {
        if let id, let found = presets.first(where: { $0.id == id }) {
            return found
        }
        return activePreset
    }

    @discardableResult
    public func addCustomPreset(
        name: String? = nil,
        systemPrompt: String = "请按照以下要求整理用户语音转写内容："
    ) -> PromptPreset {
        let customCount = presets.filter { !$0.isBuiltin }.count + 1
        let resolvedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (resolvedName?.isEmpty == false) ? resolvedName! : "自定义预设 \(customCount)"
        let newPreset = PromptPreset(
            id: "custom_\(UUID().uuidString.prefix(8).lowercased())",
            name: finalName,
            pillLabel: finalName,
            isBuiltin: false,
            systemPrompt: systemPrompt
        )
        presets.append(newPreset)
        activePresetId = newPreset.id
        save()
        return newPreset
    }

    public func updatePreset(id: String, name: String, systemPrompt: String) {
        guard let idx = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[idx].name = name
        if !presets[idx].isBuiltin {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            presets[idx].pillLabel = trimmed.isEmpty ? "自定义" : trimmed
        }
        presets[idx].systemPrompt = systemPrompt
        save()
    }

    public func resetBuiltinPreset(id: String) {
        guard let idx = presets.firstIndex(where: { $0.id == id }),
              presets[idx].isBuiltin,
              let def = PromptPreset.builtinDefaults.first(where: { $0.id == id }) else {
            return
        }
        presets[idx] = def
        save()
    }

    @discardableResult
    public func deletePreset(id: String) -> Bool {
        guard let idx = presets.firstIndex(where: { $0.id == id }),
              !presets[idx].isBuiltin else {
            return false
        }
        presets.remove(at: idx)
        if activePresetId == id {
            activePresetId = presets[0].id
        }
        save()
        return true
    }

    private func save() {
        if let data = try? JSONEncoder().encode(presets) {
            defaults.set(data, forKey: storageKey)
        }
    }

    private static func ensureBuiltinsPresent(_ loaded: [PromptPreset]) -> [PromptPreset] {
        var result = loaded
        for builtin in PromptPreset.builtinDefaults {
            if !result.contains(where: { $0.id == builtin.id }) {
                result.insert(builtin, at: 0)
            }
        }
        return result
    }
}
