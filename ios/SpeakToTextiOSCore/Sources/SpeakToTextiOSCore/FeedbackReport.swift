import Foundation

public enum FeedbackCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case bug
    case latency
    case accuracy
    case feature

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bug: return "异常 / 报错"
        case .latency: return "延迟 / 卡顿"
        case .accuracy: return "识别准确度"
        case .feature: return "功能建议"
        }
    }

    public var githubLabel: String {
        switch self {
        case .bug: return "bug"
        case .latency: return "performance"
        case .accuracy: return "asr"
        case .feature: return "enhancement"
        }
    }
}

/// Fixed-capacity ring buffer storing sanitized technical state transitions (max 20 entries).
/// Strictly never stores user speech text, recognized/translated text, IPs, ports, tokens, or API keys.
public struct FeedbackEventRingBuffer: Sendable {
    public let capacity: Int
    private var entries: [String] = []

    public init(capacity: Int = 20) {
        self.capacity = max(1, capacity)
    }

    public mutating func record(_ event: String, at date: Date = Date()) {
        let sanitized = event
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "`", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.isEmpty else { return }

        let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let hh = comps.hour ?? 0
        let mm = comps.minute ?? 0
        let ss = comps.second ?? 0
        let stamp = String(format: "%02d:%02d:%02d", hh, mm, ss)

        entries.append("[\(stamp)] \(sanitized)")
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
    }

    public func snapshot() -> [String] {
        entries
    }
}

/// Strictly sanitized diagnostics snapshot: never includes user speech text,
/// recognized/translated echo, pairing tokens, raw IPs/ports, or AI Base URL / API Key.
public struct FeedbackDiagnostics: Codable, Sendable, Equatable {
    public let appVersion: String
    public let platform: String
    public let osVersion: String
    public let deviceModel: String
    public let connectionStatus: String
    public let recognitionMode: String
    public let speechMode: String
    public let noiseMode: String
    public let liveInject: Bool
    public let aiEnabled: Bool
    public let lastError: String?
    public let recentEvents: [String]

    public init(
        appVersion: String,
        platform: String,
        osVersion: String,
        deviceModel: String,
        connectionStatus: String,
        recognitionMode: String,
        speechMode: String,
        noiseMode: String,
        liveInject: Bool,
        aiEnabled: Bool,
        lastError: String? = nil,
        recentEvents: [String] = []
    ) {
        self.appVersion = appVersion
        self.platform = platform
        self.osVersion = osVersion
        self.deviceModel = deviceModel
        self.connectionStatus = connectionStatus
        self.recognitionMode = recognitionMode
        self.speechMode = speechMode
        self.noiseMode = noiseMode
        self.liveInject = liveInject
        self.aiEnabled = aiEnabled
        self.lastError = lastError
        self.recentEvents = recentEvents
    }

    public func toMarkdownLines() -> [String] {
        var lines = [
            "- **App 版本**: \(appVersion)",
            "- **平台 / 系统**: \(platform) \(osVersion)",
            "- **设备型号**: \(deviceModel)",
            "- **连接状态**: \(connectionStatus)",
            "- **识别模式**: \(recognitionMode)",
            "- **语言方向**: \(speechMode)",
            "- **降噪模式**: \(noiseMode)",
            "- **边说边进输入框**: \(liveInject ? "开启" : "关闭")",
            "- **AI 后处理**: \(aiEnabled ? "开启" : "关闭")"
        ]
        if let lastError {
            let trimmed = lastError.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lines.append("- **最近报错**: `\(trimmed.replacingOccurrences(of: "`", with: "'"))`")
            }
        }
        return lines
    }
}

public enum FeedbackReportBuilder {
    public static let githubNewIssueEndpoint = "https://github.com/maxwellxzy/speaktotext/issues/new"
    public static let maxIssueBodyLength = 3500

    private static let truncationNotice = "\n\n...(内容过长已截断，完整报告请使用 App 内「复制报告」粘贴)"

    public static func buildTitle(category: FeedbackCategory, summary: String, platform: String = "iOS") -> String {
        let firstLine = summary
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "问题反馈"
        let clipped = firstLine.count > 60 ? String(firstLine.prefix(60)) + "…" : firstLine
        return "[\(platform)][\(category.displayName)] \(clipped)"
    }

    public static func buildMarkdown(
        category: FeedbackCategory,
        summary: String,
        includeDiagnostics: Bool,
        diagnostics: FeedbackDiagnostics
    ) -> String {
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let bodySummary = trimmedSummary.isEmpty ? "（未填写具体描述，请在此补充复现步骤或期望表现）" : trimmedSummary

        var sections: [String] = [
            "### 反馈分类\n\(category.displayName) (`\(category.githubLabel)`)",
            "### 问题描述\n\(bodySummary)"
        ]

        if includeDiagnostics {
            let diagBlock = diagnostics.toMarkdownLines().joined(separator: "\n")
            sections.append("### 脱敏诊断快照\n\(diagBlock)")

            if !diagnostics.recentEvents.isEmpty {
                let timelineBlock = diagnostics.recentEvents
                    .map { "- `\($0)`" }
                    .joined(separator: "\n")
                sections.append("### 最近事件时间线（脱敏）\n\(timelineBlock)")
            }
        }

        return sections.joined(separator: "\n\n")
    }

    public static func buildGitHubIssueURL(
        category: FeedbackCategory,
        summary: String,
        includeDiagnostics: Bool,
        diagnostics: FeedbackDiagnostics
    ) -> URL? {
        let fullMarkdown = buildMarkdown(
            category: category,
            summary: summary,
            includeDiagnostics: includeDiagnostics,
            diagnostics: diagnostics
        )

        let body: String
        if fullMarkdown.count <= maxIssueBodyLength {
            body = fullMarkdown
        } else {
            let keepCount = max(0, maxIssueBodyLength - truncationNotice.count)
            body = String(fullMarkdown.prefix(keepCount)) + truncationNotice
        }

        var components = URLComponents(string: githubNewIssueEndpoint)
        components?.queryItems = [
            URLQueryItem(name: "title", value: buildTitle(category: category, summary: summary, platform: diagnostics.platform)),
            URLQueryItem(name: "labels", value: category.githubLabel),
            URLQueryItem(name: "body", value: body)
        ]
        return components?.url
    }
}
