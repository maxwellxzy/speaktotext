import Foundation

public enum AppleTranscriberKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case fastStreaming = "fast_streaming"
    case dictation = "dictation"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fastStreaming: return "极速流式 (SpeechTranscriber)"
        case .dictation: return "自动标点听写 (DictationTranscriber)"
        }
    }

    public var shortName: String {
        switch self {
        case .fastStreaming: return "极速流式"
        case .dictation: return "自动标点"
        }
    }
}

public struct ASRPartialResult: Sendable, Equatable {
    public let committed: String
    public let volatile: String

    public var fullText: String {
        committed + volatile
    }

    public init(committed: String, volatile: String) {
        self.committed = committed
        self.volatile = volatile
    }
}

public enum ASRError: Error, LocalizedError, Sendable {
    case unsupportedOS
    case permissionDenied
    case localeUnsupported(String)
    case assetDownloadFailed(String)
    case audioFormatError(String)
    case engineFailure(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "端侧语音识别需要 macOS 26.0 或更高版本"
        case .permissionDenied:
            return "未获得语音识别权限"
        case .localeUnsupported(let id):
            return "不支持的识别语言: \(id)"
        case .assetDownloadFailed(let msg):
            return "语音识别离线模型准备失败: \(msg)"
        case .audioFormatError(let msg):
            return "音频格式转换失败: \(msg)"
        case .engineFailure(let msg):
            return "语音识别引擎异常: \(msg)"
        }
    }
}

/// Pluggable ASR engine protocol (Phase 1: Apple SpeechAnalyzer; Phase 2: SenseVoice / Whisper).
public protocol ASREngine: AnyObject, Sendable {
    func warmUp(locale: Locale) async throws
    func startSession(
        locale: Locale,
        onPartial: @escaping @Sendable (ASRPartialResult) -> Void
    ) async throws
    func feedPCM16(_ data: Data) async
    func finishSession() async throws -> String
    func cancelSession() async
}
