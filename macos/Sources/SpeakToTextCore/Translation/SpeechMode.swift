import Foundation

public enum SpeechMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case zhToZh = "zh_to_zh"
    case enToEn = "en_to_en"
    case zhToEn = "zh_to_en"
    case enToZh = "en_to_zh"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zhToZh: return "中文"
        case .enToEn: return "英文"
        case .zhToEn: return "中 → 英"
        case .enToZh: return "英 → 中"
        }
    }

    public var sourceLocale: Locale {
        switch self {
        case .zhToZh, .zhToEn:
            return Locale(identifier: "zh-Hans-CN")
        case .enToEn, .enToZh:
            return Locale(identifier: "en-US")
        }
    }

    public var targetLocale: Locale {
        switch self {
        case .zhToZh, .enToZh:
            return Locale(identifier: "zh-Hans-CN")
        case .enToEn, .zhToEn:
            return Locale(identifier: "en-US")
        }
    }

    public var sourceLanguage: Locale.Language {
        switch self {
        case .zhToZh, .zhToEn:
            return Locale.Language(identifier: "zh-Hans")
        case .enToEn, .enToZh:
            return Locale.Language(identifier: "en")
        }
    }

    public var targetLanguage: Locale.Language {
        switch self {
        case .zhToZh, .enToZh:
            return Locale.Language(identifier: "zh-Hans")
        case .enToEn, .zhToEn:
            return Locale.Language(identifier: "en")
        }
    }

    public var requiresTranslation: Bool {
        self == .zhToEn || self == .enToZh
    }
}
