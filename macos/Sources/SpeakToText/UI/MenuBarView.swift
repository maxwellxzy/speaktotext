import AppKit
import SpeakToTextCore
import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    @State private var qrExpanded = false
    @State private var copiedAddress = false
    @State private var copiedHistoryID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            connectionCard
            timingSection
            speechModeSection
            engineSection
            noiseModeSection
            aiPresetSection
            qrDisclosureSection
            historySection
            footerSection
        }
        .padding(12)
        .frame(width: 320)
        .onAppear {
            appState.refreshLANIP()
        }
    }

    // MARK: - 1. Connection Card
    private var connectionCard: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    Text(channelTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                }
                Text(deviceSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(statusBadgeText)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(statusColor.opacity(0.14), in: Capsule())
                .foregroundStyle(statusColor)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 2. Injection Timing
    private var timingSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("输入时机")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("即时生效")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Picker("输入时机", selection: $appState.liveInject) {
                Text("边说边进输入框").tag(true)
                Text("松手后上屏").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    // MARK: - 3. Language & Live Translation 4-in-1
    private var speechModeSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("语言与实时互译")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            Picker("语言与实时互译", selection: $appState.speechMode) {
                ForEach(SpeechMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    // MARK: - 3b. ASR Engine Switch
    private var engineSection: some View {
        HStack(spacing: 8) {
            Text("识别引擎")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Picker("识别引擎", selection: $appState.asrEngineKind) {
                ForEach(ASREngineKind.allCases) { kind in
                    Text(kind.shortName).tag(kind)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
        }
    }

    // MARK: - 3c. Denoiser & Voiceprint Isolation
    private var noiseModeSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("降噪与声纹")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if appState.noiseMode == .personal {
                    Text(appState.voiceprintEnrolled ? "强防旁人 · 高 CPU 占用" : "强防旁人 · 未录声纹")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(appState.voiceprintEnrolled ? Color.green : Color.orange)
                }
            }

            Picker("降噪与声纹", selection: $appState.noiseMode) {
                ForEach(NoiseMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    // MARK: - 4. AI Toggle + Presets
    private var aiPresetSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("AI 后处理")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("", isOn: $appState.aiEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            }

            FlowLayout(spacing: 5) {
                ForEach(appState.presetStore.presets) { preset in
                    let isSelected = appState.presetStore.activePresetId == preset.id
                    Button {
                        appState.setActivePreset(preset.id)
                    } label: {
                        Text(preset.pillLabel)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    isSelected ? Color.accentColor : Color.primary.opacity(0.10),
                                    lineWidth: 1
                                )
                            )
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .opacity(!appState.aiEnabled && !isSelected ? 0.55 : 1.0)
                }
            }
        }
    }

    // MARK: - 5. Collapsible QR Pairing
    private var qrDisclosureSection: some View {
        DisclosureGroup(isExpanded: $qrExpanded) {
            HStack(spacing: 10) {
                let pairingText = PairingQRCode.pairingJSONString(
                    host: appState.localIPv4,
                    port: appState.wifiListeningPort,
                    token: appState.pairingToken
                )
                if let qrImage = PairingQRCode.generateQRCodeImage(from: pairingText, size: 144) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 74, height: 74)
                        .padding(4)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("\(appState.localIPv4):\(appState.wifiListeningPort)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    Text("Bonjour: \(ProtocolConstants.bonjourServiceType)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button(copiedAddress ? "已复制" : "复制地址") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("\(appState.localIPv4):\(appState.wifiListeningPort)", forType: .string)
                        copiedAddress = true
                        Task {
                            try? await Task.sleep(for: .milliseconds(1400))
                            copiedAddress = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
        } label: {
            Label("扫码配对 / 局域网地址", systemImage: "qrcode")
                .font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 6. Recent 3 History Items
    private var historySection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("最近语音历史（点击复制）")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            if appState.history.isEmpty {
                Text("暂无语音记录")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 9)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            } else {
                VStack(spacing: 4) {
                    ForEach(appState.history.prefix(3)) { item in
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(item.text, forType: .string)
                            copiedHistoryID = item.id
                            Task {
                                try? await Task.sleep(for: .milliseconds(1500))
                                if copiedHistoryID == item.id {
                                    copiedHistoryID = nil
                                }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text(item.text)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(copiedHistoryID == item.id ? "已复制" : "复制")
                                    .font(.system(size: 11, weight: copiedHistoryID == item.id ? .semibold : .regular))
                                    .foregroundStyle(copiedHistoryID == item.id ? Color.green : Color.secondary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - 7. Footer
    private var footerSection: some View {
        HStack {
            Button {
                appState.selectedMainTab = .console
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            } label: {
                Label("打开主窗口", systemImage: "macwindow")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Button {
                appState.selectedMainTab = .connection
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            } label: {
                Label("偏好设置…", systemImage: "gearshape")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Spacer()

            Button {
                appState.shutdown()
                NSApplication.shared.terminate(nil)
            } label: {
                HStack(spacing: 4) {
                    Text("退出")
                    Text("⌘Q")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.top, 5)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private var statusColor: Color {
        switch appState.activeTransport {
        case .wifi: return .green
        case .bluetooth: return .cyan
        case .none: return .orange
        }
    }

    private var channelTitle: String {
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

    private var deviceSubtitle: String {
        if let name = appState.connectedDeviceName, appState.activeTransport != nil {
            return "已连接手机：\(name)"
        }
        return "未连接手机 · 等待手机端发起握手"
    }

    private var statusBadgeText: String {
        switch appState.activeTransport {
        case .wifi: return "Wi-Fi"
        case .bluetooth: return "蓝牙"
        case .none: return "待机"
        }
    }
}

private struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 296
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
