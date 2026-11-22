import SpeakToTextiOSCore
import SwiftUI
import UIKit

public struct FeedbackSheet: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @State private var category: FeedbackCategory
    @State private var summary: String
    @State private var includeDiagnostics: Bool = true
    @State private var isPreviewExpanded: Bool = false

    private let diagnostics: FeedbackDiagnostics
    private let onCopyToast: (String) -> Void

    public init(
        initialCategory: FeedbackCategory = .bug,
        initialSummary: String = "",
        diagnostics: FeedbackDiagnostics,
        onCopyToast: @escaping (String) -> Void
    ) {
        _category = State(initialValue: initialCategory)
        _summary = State(initialValue: initialSummary)
        self.diagnostics = diagnostics
        self.onCopyToast = onCopyToast
    }

    private var markdownReport: String {
        FeedbackReportBuilder.buildMarkdown(
            category: category,
            summary: summary,
            includeDiagnostics: includeDiagnostics,
            diagnostics: diagnostics
        )
    }

    private var issueTitle: String {
        FeedbackReportBuilder.buildTitle(
            category: category,
            summary: summary,
            platform: diagnostics.platform
        )
    }

    private var githubIssueURL: URL? {
        FeedbackReportBuilder.buildGitHubIssueURL(
            category: category,
            summary: summary,
            includeDiagnostics: includeDiagnostics,
            diagnostics: diagnostics
        )
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("反馈类型") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(FeedbackCategory.allCases) { item in
                            let isSelected = category == item
                            Button {
                                category = item
                            } label: {
                                Text(item.displayName)
                                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(isSelected ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemFill))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.2)
                                    )
                                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("问题描述或建议") {
                    ZStack(alignment: .topLeading) {
                        if summary.isEmpty {
                            Text("请简述遇到的异常现象、延迟场景或功能建议…")
                                .font(.body)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                        }
                        TextEditor(text: $summary)
                            .frame(minHeight: 110)
                    }
                }

                Section {
                    Toggle("附带脱敏诊断信息", isOn: $includeDiagnostics)

                    Text("仅包含版本、机型、连接通道与开关状态，绝不包含您的语音内容、识别文字、配对码或 API Key。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if includeDiagnostics {
                        DisclosureGroup("查看脱敏诊断预览", isExpanded: $isPreviewExpanded) {
                            let previewText: String = {
                                var lines = diagnostics.toMarkdownLines()
                                if !diagnostics.recentEvents.isEmpty {
                                    lines.append("")
                                    lines.append("最近事件时间线（脱敏）：")
                                    lines.append(contentsOf: diagnostics.recentEvents)
                                }
                                return lines.joined(separator: "\n")
                            }()
                            Text(previewText)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .padding(.vertical, 4)
                        }
                    }
                } header: {
                    Text("诊断快照")
                }

                Section {
                    Button {
                        if let url = githubIssueURL {
                            openURL(url)
                        }
                    } label: {
                        Label("提交到 GitHub Issue", systemImage: "safari")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))

                    Button {
                        UIPasteboard.general.string = markdownReport
                        let impact = UIImpactFeedbackGenerator(style: .light)
                        impact.impactOccurred()
                        onCopyToast("已复制 Markdown 反馈报告")
                    } label: {
                        Label("复制报告", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }

                    ShareLink(
                        item: markdownReport,
                        subject: Text(issueTitle)
                    ) {
                        Label("系统分享", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle("意见反馈")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
    }
}
