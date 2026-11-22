import Foundation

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

    public var shortName: String {
        switch self {
        case .off: return "直通"
        case .general: return "降噪"
        case .personal: return "仅本人"
        }
    }

    public var subtitle: String {
        switch self {
        case .off: return "原音直通，零额外延迟与算力"
        case .general: return "GTCRN 通用环境降噪 (0.5MB · <1ms)"
        case .personal: return "VoxLock 声纹锁人声 (压制旁人同时说话)"
        }
    }
}
