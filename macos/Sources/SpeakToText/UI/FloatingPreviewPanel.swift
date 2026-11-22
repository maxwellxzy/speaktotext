import AppKit
import Combine
import SpeakToTextCore
import SwiftUI

/// Non-activating floating `NSPanel` controller that shows live speech status without stealing editor focus.
@MainActor
public final class FloatingPreviewPanelController {
    private let panel: NSPanel
    private let hostingView: NSHostingView<AnyView>
    private var cancellable: AnyCancellable?

    public init(appState: AppState) {
        let rootView = AnyView(FloatingPreviewHUDView().environmentObject(appState))
        self.hostingView = NSHostingView(rootView: rootView)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 140),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.contentView = hostingView
        self.panel = panel

        self.cancellable = appState.$hudState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.updateVisibility(for: state)
            }
    }

    private func updateVisibility(for state: FloatingHUDState) {
        if case .hidden = state {
            panel.orderOut(nil)
            return
        }

        resizeAndPositionPanel()
        panel.orderFrontRegardless()

        // Re-measure on the next runloop turn after SwiftUI finishes multi-line layout passes.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.resizeAndPositionPanel()
        }
    }

    private func resizeAndPositionPanel() {
        hostingView.invalidateIntrinsicContentSize()
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        let width = max(240, min(580, fittingSize.width))
        let height = max(44, min(420, fittingSize.height))

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let x = vf.midX - width / 2
            let y = vf.minY + 72
            panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        }
    }
}

private struct FloatingPreviewHUDView: View {
    @EnvironmentObject private var appState: AppState
    @State private var rawExpanded = false

    var body: some View {
        Group {
            switch appState.hudState {
            case .hidden:
                EmptyView()
            case .listeningCompact:
                compactListeningPill
            case .listeningPreview(let sourceText):
                listeningPreviewCard(sourceText: sourceText)
            case .listeningBilingual(let sourceText, let translatedText):
                bilingualCard(sourceText: sourceText, translatedText: translatedText)
            case .aiProcessing(let presetName, let rawText, let streamedText):
                aiProcessingCard(presetName: presetName, rawText: rawText, streamedText: streamedText)
            case .done(let title, let subtitle):
                donePill(title: title, subtitle: subtitle)
            case .aiError(let message, let rawText, let presetId):
                aiErrorCard(message: message, rawText: rawText, presetId: presetId)
            }
        }
        .padding(10)
    }

    // State 1a: Compact Pill (Live Typing without AI)
    private var compactListeningPill: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.green)
                .frame(width: 7, height: 7)

            WaveformBarsView(level: appState.audioLevel)

            Text(appState.speechMode.displayName)
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))

            Text(connectionStatusLabel)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(appState.activeTransport == .bluetooth ? Color.cyan : Color.green)

            Text("边说边直输中")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
    }

    // State 1b: Live Preview Card (AI enabled or batch-on-release mode)
    private func listeningPreviewCard(sourceText: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                WaveformBarsView(level: appState.audioLevel)
                Text(appState.speechMode.displayName)
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))

                Spacer()

                Text(connectionStatusLabel)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(appState.activeTransport == .bluetooth ? Color.cyan : Color.green)

                Text(appState.aiEnabled ? "AI 待处理 · 松手触发" : "松手后上屏")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Text(sourceText.isEmpty ? "正在聆听，请说话…" : sourceText)
                .font(.system(size: 13.5))
                .foregroundStyle(sourceText.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(5)
        }
        .padding(14)
        .frame(width: 520)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
    }

    // State 2: Bilingual Live Translation Card
    private func bilingualCard(sourceText: String, translatedText: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text("\(appState.speechMode.displayName) 实时互译 · 原文对照")
                        .font(.system(size: 12, weight: .semibold))
                }
                Spacer()
                Text("\(connectionStatusLabel) · TranslationSession")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.green)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(appState.speechMode == .zhToEn ? "中文原文（实时核对）" : "英文原文（实时核对）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(sourceText.isEmpty ? "正在聆听…" : sourceText)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                Text(appState.liveInject ? "实时译文（同步直输光标）" : "实时译文（松手后上屏）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(translatedText.isEmpty ? "正在生成实时译文…" : translatedText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(4)
            }
        }
        .padding(14)
        .frame(width: 520)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
    }

    // State 3: AI Post-processing Card
    private func aiProcessingCard(presetName: String, rawText: String, streamedText: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text("AI 后处理中 · \(presetName)")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                Spacer()
                Text(appState.aiConfig.disableThinking ? "关闭思考 · SSE 流式" : "SSE 流式")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            DisclosureGroup(isExpanded: $rawExpanded) {
                Text(rawText)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            } label: {
                Text("语音原文（点击展开/折叠 · 已保留防丢失）")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

            Text(streamedText.isEmpty ? "正在生成…" : streamedText)
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(8)

            HStack {
                Text("多行内容将以剪贴板保护 ⌘V 安全落入（防聊天框误发）")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("上屏原文") {
                    appState.injectRawFallbackFromHUD(rawText)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("取消") {
                    appState.cancelAIFromHUD()
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 520)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
    }

    // State 4: Done Pill
    private func donePill(title: String, subtitle: String) -> some View {
        let isWarning = title.contains("未获")
        return HStack(spacing: 8) {
            Image(systemName: isWarning ? "exclamationmark.triangle" : "checkmark")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(isWarning ? .orange : .green)
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Text(subtitle)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
    }

    // State 5: AI Error Fallback Card
    private func aiErrorCard(message: String, rawText: String, presetId: String?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.red)
                Text("AI 后处理异常（\(message)）— 已保留本次语音原文")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }

            Text(rawText)
                .font(.system(size: 12.5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.22), lineWidth: 1))

            HStack {
                Spacer()
                Button("关闭") {
                    appState.dismissHUD()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("重试") {
                    appState.retryAIFromHUD(rawText: rawText, presetId: presetId)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("直接上屏原文") {
                    appState.injectRawFallbackFromHUD(rawText)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 520)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.red.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
    }

    private var connectionStatusLabel: String {
        switch appState.activeTransport {
        case .wifi:
            if let rtt = appState.rttMs { return "Wi-Fi · \(rtt)ms" }
            return "Wi-Fi · 已连接"
        case .bluetooth:
            if let rtt = appState.rttMs { return "蓝牙 · \(rtt)ms" }
            return "蓝牙 · 已连接"
        case .none:
            return "等待连接"
        }
    }
}

private struct WaveformBarsView: View {
    let level: Float
    private let multipliers: [CGFloat] = [0.45, 0.85, 1.0, 0.65, 0.9]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<5, id: \.self) { index in
                let h = max(4, min(16, CGFloat(4 + Double(level) * 14 * Double(multipliers[index]))))
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.accentColor)
                    .frame(width: 2.5, height: h)
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 16)
    }
}
