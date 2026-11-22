import Foundation

/// Speech recognition and translation direction modes synchronized with Mac/Desktop.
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

    public var requiresTranslation: Bool {
        self == .zhToEn || self == .enToZh
    }
}
