import Foundation
import Testing
@testable import SpeakToTextiOSCore

@Suite("FeedbackReport Tests")
struct FeedbackReportTests {
    private let sampleDiagnostics = FeedbackDiagnostics(
        appVersion: "1.0.0 (1)",
        platform: "iOS",
        osVersion: "27.0",
        deviceModel: "iPhone14,2",
        connectionStatus: "Wi-Fi · 2ms",
        recognitionMode: "本机转写 (SpeechAnalyzer)",
        speechMode: "zh_to_zh",
        noiseMode: "off",
        liveInject: true,
        aiEnabled: false,
        lastError: "Connection reset by peer",
        recentEvents: [
            "[21:22:01] scene=active",
            "[21:22:02] tcp=connected(Wi-Fi)",
            "[21:22:05] ptt=down"
        ]
    )

    @Test("All 4 feedback categories map to expected display names and GitHub labels")
    func categoryMappings() {
        #expect(FeedbackCategory.allCases.count == 4)
        #expect(FeedbackCategory.bug.githubLabel == "bug")
        #expect(FeedbackCategory.latency.githubLabel == "performance")
        #expect(FeedbackCategory.accuracy.githubLabel == "asr")
        #expect(FeedbackCategory.feature.githubLabel == "enhancement")
    }

    @Test("FeedbackEventRingBuffer caps entries at 20 and formats HH:mm:ss timestamps")
    func ringBufferCapsAtTwenty() {
        var buffer = FeedbackEventRingBuffer(capacity: 20)
        for i in 1...25 {
            buffer.record("ptt=event_\(i)")
        }
        let snapshot = buffer.snapshot()
        #expect(snapshot.count == 20)
        #expect(snapshot.first?.contains("ptt=event_6") == true)
        #expect(snapshot.last?.contains("ptt=event_25") == true)
        #expect(snapshot.first?.hasPrefix("[") == true)
    }

    @Test("buildMarkdown includes diagnostics and recentEvents when enabled and omits them when disabled")
    func markdownDiagnosticsToggle() {
        let withDiag = FeedbackReportBuilder.buildMarkdown(
            category: .latency,
            summary: "偶发松手后延迟略高",
            includeDiagnostics: true,
            diagnostics: sampleDiagnostics
        )
        #expect(withDiag.contains("延迟 / 卡顿"))
        #expect(withDiag.contains("偶发松手后延迟略高"))
        #expect(withDiag.contains("iPhone14,2"))
        #expect(withDiag.contains("Wi-Fi · 2ms"))
        #expect(withDiag.contains("`Connection reset by peer`"))
        #expect(withDiag.contains("最近事件时间线（脱敏）"))
        #expect(withDiag.contains("[21:22:02] tcp=connected(Wi-Fi)"))

        let withoutDiag = FeedbackReportBuilder.buildMarkdown(
            category: .feature,
            summary: "希望增加快捷短语",
            includeDiagnostics: false,
            diagnostics: sampleDiagnostics
        )
        #expect(withoutDiag.contains("希望增加快捷短语"))
        #expect(!withoutDiag.contains("脱敏诊断快照"))
        #expect(!withoutDiag.contains("最近事件时间线"))
        #expect(!withoutDiag.contains("iPhone14,2"))
    }

    @Test("buildGitHubIssueURL encodes parameters and truncates body to <= 3500 characters")
    func githubIssueURLAndTruncation() {
        let url = FeedbackReportBuilder.buildGitHubIssueURL(
            category: .accuracy,
            summary: "中英混说专有名词识别建议",
            includeDiagnostics: true,
            diagnostics: sampleDiagnostics
        )
        #expect(url != nil)
        let components = URLComponents(url: url!, resolvingAgainstBaseURL: false)
        #expect(components?.host == "github.com")
        #expect(components?.path == "/maxwellxzy/speaktotext/issues/new")

        let queryMap = Dictionary(
            uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        #expect(queryMap["labels"] == "asr")
        #expect(queryMap["title"]?.contains("[iOS][识别准确度]") == true)
        #expect(queryMap["body"]?.contains("中英混说专有名词识别建议") == true)

        // Overlong body (> 5000 chars) must be clipped to <= 3500 chars with truncation notice
        let hugeSummary = String(repeating: "测试长日志ABC123", count: 500) // 5500 chars
        let longURL = FeedbackReportBuilder.buildGitHubIssueURL(
            category: .bug,
            summary: hugeSummary,
            includeDiagnostics: true,
            diagnostics: sampleDiagnostics
        )
        #expect(longURL != nil)
        let longComponents = URLComponents(url: longURL!, resolvingAgainstBaseURL: false)
        let longBody = longComponents?.queryItems?.first(where: { $0.name == "body" })?.value ?? ""
        #expect(longBody.count <= FeedbackReportBuilder.maxIssueBodyLength)
        #expect(longBody.contains("截断"))
    }
}
