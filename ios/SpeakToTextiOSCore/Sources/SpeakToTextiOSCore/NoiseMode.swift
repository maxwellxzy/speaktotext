import Foundation

/// Noise suppression & speaker lock mode synchronized with Mac/Desktop.
public enum NoiseMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case off = "off"
    case general = "general"
    case personal = "personal"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "安静直通"
        case .general: return "所有人可用"
        case .personal: return "仅限本人"
        }
    }

    public var shortDescription: String {
        switch self {
        case .off: return "关闭降噪，最低延迟原音直传"
        case .general: return "通用环境降噪，多人说话均可识别"
        case .personal: return "声纹锁人声降噪，仅识别本人声音"
        }
    }

    /// Whether the mode benefits from iOS `.voiceChat` audio session processing.
    public var prefersVoiceChatAudioSession: Bool {
        self != .off
    }

    /// Whether speaker enrollment is expected for best results.
    public var requiresVoiceprint: Bool {
        self == .personal
    }
}
