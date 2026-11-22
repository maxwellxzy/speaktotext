import AppKit
import SpeakToTextCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $appState.selectedMainTab) {
                ForEach(MainTab.allCases) { tab in
                    Label(tab.rawValue, systemImage: tab.systemImage).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 500)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            Group {
                switch appState.selectedMainTab {
                case .console:
                    ConsoleOverviewTab()
                case .connection:
                    ConnectionPermissionsTab()
                case .ai:
                    AIManualInterfaceTab()
                case .prompts:
                    PromptPresetsTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 740, minHeight: 580)
        .onAppear {
            appState.refreshLANIP()
            Task { await appState.refreshDiagnostics() }
        }
    }
}

// MARK: - Tab 0: Console Overview (Always-visible Main Window Home)
private struct ConsoleOverviewTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var copiedAddress = false
    @State private var copiedAdb = false
    @State private var copiedHistoryID: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Connection + QR Pairing Card
                HStack(alignment: .top, spacing: 14) {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(statusColor)
                                    .frame(width: 8, height: 8)
                                Text(channelTitle)
                                    .font(.system(size: 14, weight: .semibold))
                                    .monospacedDigit()
                                Spacer()
                                Text(statusBadgeText)
                                    .font(.system(size: 11, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(statusColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(statusColor)
                            }

                            Text(deviceSubtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)

                            Divider()

                            VStack(alignment: .leading, spacing: 4) {
                                Text("局域网 TCP：\(appState.localIPv4):\(appState.wifiListeningPort)（Bonjour: \(ProtocolConstants.bonjourServiceType)）")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .textSelection(.enabled)

                                Text("USB 极速直连：adb reverse tcp:\(appState.wifiListeningPort) tcp:\(appState.wifiListeningPort)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }

                            HStack(spacing: 8) {
                                Button(copiedAddress ? "已复制地址" : "复制局域网地址") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString("\(appState.localIPv4):\(appState.wifiListeningPort)", forType: .string)
                                    copiedAddress = true
                                    Task {
                                        try? await Task.sleep(for: .milliseconds(1500))
                                        copiedAddress = false
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button(copiedAdb ? "已复制命令" : "复制 adb 命令") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(
                                        "adb reverse tcp:\(appState.wifiListeningPort) tcp:\(appState.wifiListeningPort)",
                                        forType: .string
                                    )
                                    copiedAdb = true
                                    Task {
                                        try? await Task.sleep(for: .milliseconds(1500))
                                        copiedAdb = false
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Spacer()

                                Button {
                                    appState.triggerDemoHUD()
                                } label: {
                                    Label("测试悬浮框", systemImage: "rectangle.bottomthird.inset.filled")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .padding(8)
                    }

                    GroupBox {
                        VStack(spacing: 6) {
                            let pairingText = PairingQRCode.pairingJSONString(
                                host: appState.localIPv4,
                                port: appState.wifiListeningPort,
                                token: appState.pairingToken
                            )
                            if let qrImage = PairingQRCode.generateQRCodeImage(from: pairingText, size: 176) {
                                Image(nsImage: qrImage)
                                    .interpolation(.none)
                                    .resizable()
                                    .frame(width: 96, height: 96)
                                    .padding(5)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                            }
                            Text("手机扫码配对")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .padding(8)
                    }
                    .frame(width: 142)
                }

                // Quick Controls: Timing + Language + AI Presets
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 18) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("输入时机")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Picker("输入时机", selection: $appState.liveInject) {
                                    Text("边说边进输入框").tag(true)
                                    Text("松手后上屏").tag(false)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 240)
                            }

                            VStack(alignment: .leading, spacing: 5) {
                                Text("语言与实时互译")
                                    .font(.system(size: 12, weight: .semibold))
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

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("端侧识别引擎")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(appState.asrEngineKind == .sherpaParaformer ? "Silero VAD + Paraformer int8 + 标点" : "Standby 热待命常驻")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.green)
                            }
                            Picker("端侧识别引擎", selection: $appState.asrEngineKind) {
                                ForEach(ASREngineKind.allCases) { kind in
                                    Text(kind.displayName).tag(kind)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("AI 后处理快捷切换")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Toggle("启用 AI 后处理", isOn: $appState.aiEnabled)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                            }

                            HStack(spacing: 6) {
                                ForEach(appState.presetStore.presets) { preset in
                                    let isSelected = appState.presetStore.activePresetId == preset.id
                                    Button {
                                        appState.setActivePreset(preset.id)
                                    } label: {
                                        Text(preset.pillLabel)
                                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(
                                                isSelected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor),
                                                in: Capsule()
                                            )
                                            .overlay(
                                                Capsule().strokeBorder(
                                                    isSelected ? Color.accentColor : Color.primary.opacity(0.12),
                                                    lineWidth: 1
                                                )
                                            )
                                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .opacity(!appState.aiEnabled && !isSelected ? 0.55 : 1.0)
                                }
                                Spacer()
                            }
                        }
                    }
                    .padding(10)
                }

                // Real-time Latency Diagnostics Card
                LatencyDiagnosticsCard(tracker: appState.latencyTracker, currentKind: appState.asrEngineKind)

                // Recent History
                VStack(alignment: .leading, spacing: 6) {
                    Text("最近语音历史（点击复制）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    if appState.history.isEmpty {
                        GroupBox {
                            Text("暂无语音记录。连接手机后按住说话，文字将实时进入 Mac 当前光标；关闭本窗口后应用仍会在后台与菜单栏继续运行。")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                        }
                    } else {
                        GroupBox {
                            VStack(spacing: 0) {
                                ForEach(Array(appState.history.prefix(5).enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 { Divider() }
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
                                        HStack(spacing: 10) {
                                            Text(item.modeDisplay)
                                                .font(.system(size: 10.5, weight: .medium))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                                            Text(item.text)
                                                .font(.system(size: 12.5))
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            Text(copiedHistoryID == item.id ? "已复制" : "复制")
                                                .font(.system(size: 11.5, weight: copiedHistoryID == item.id ? .semibold : .regular))
                                                .foregroundStyle(copiedHistoryID == item.id ? Color.green : Color.secondary)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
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
            return "等待手机连接"
        }
    }

    private var deviceSubtitle: String {
        if let name = appState.connectedDeviceName, appState.activeTransport != nil {
            return "已连接设备：\(name)"
        }
        return "Wi-Fi TCP 与经典蓝牙 RFCOMM 监听已就绪，请在 Android 端发起连接"
    }

    private var statusBadgeText: String {
        switch appState.activeTransport {
        case .wifi: return "Wi-Fi"
        case .bluetooth: return "蓝牙"
        case .none: return "待机监听"
        }
    }
}

private struct LatencyDiagnosticsCard: View {
    let tracker: LatencyHistoryTracker
    let currentKind: ASREngineKind

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("实时延迟监测（全链路毫秒级埋点）", systemImage: "speedometer")
                        .font(.system(size: 12.5, weight: .semibold))

                    Spacer()

                    if let latest = tracker.latest {
                        Text("瓶颈：\(latest.bottleneckSummary)")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(bottleneckColor(latest.bottleneckStage.ms).opacity(0.14), in: Capsule())
                            .foregroundStyle(bottleneckColor(latest.bottleneckStage.ms))
                    } else {
                        Text("引擎：\(currentKind.shortName)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                if let m = tracker.latest {
                    LazyVGrid(columns: [
                        GridItem(.flexible()),
                        GridItem(.flexible()),
                        GridItem(.flexible()),
                        GridItem(.flexible())
                    ], spacing: 8) {
                        metricCell("网络 RTT", value: m.networkRttMs.map { "\($0)ms" } ?? "--", isHot: m.bottleneckStage.name == "网络 RTT")
                        metricCell("ASR 启动", value: "\(m.asrStartMs)ms", isHot: m.bottleneckStage.name == "ASR 启动")
                        metricCell("首帧 PCM", value: m.firstPcmMs.map { "\($0)ms" } ?? "--", isHot: false)
                        metricCell("人声→首字", value: m.firstSpeechPcmToFirstCharMs.map { "\($0)ms" } ?? "--", isHot: m.bottleneckStage.name == "人声→首字")
                        metricCell("翻译均值", value: m.avgTranslationMs.map { "\($0)ms" } ?? "--", isHot: m.bottleneckStage.name == "平均翻译")
                        metricCell("收尾定稿", value: "\(m.finalizeMs)ms", isHot: m.bottleneckStage.name == "收尾定稿")
                        metricCell("上屏写入", value: "\(m.injectMs)ms", isHot: m.bottleneckStage.name == "上屏写入")
                        metricCell("AI 首/总", value: m.aiTotalMs.map { "\(m.aiFirstTokenMs ?? 0)/\($0)ms" } ?? "--", isHot: m.bottleneckStage.name.hasPrefix("AI"))
                    }

                    HStack {
                        Text("近 \(tracker.samples.count) 轮均值：ASR启动 \(tracker.avgAsrStartMs ?? 0)ms · 人声→首字 \(tracker.avgFirstCharMs.map { "\($0)ms" } ?? "--") · 定稿 \(tracker.avgFinalizeMs ?? 0)ms · 上屏 \(tracker.avgInjectMs ?? 0)ms")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(m.engineModeName)
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                    }
                } else {
                    Text("完成任意一次语音输入后，将在此实时展示各阶段耗时与最慢瓶颈，并保留最近 5 轮均值。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
        }
    }

    private func metricCell(_ title: String, value: String, isHot: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(isHot ? Color.red : Color.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isHot ? Color.red.opacity(0.08) : Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 7)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(isHot ? Color.red.opacity(0.30) : Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private func bottleneckColor(_ ms: Int) -> Color {
        if ms >= 200 { return .red }
        if ms >= 90 { return .orange }
        return .green
    }
}

// MARK: - Tab 1: Connection & Permissions
private struct ConnectionPermissionsTab: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sectionHeader("双通道监听服务")

                GroupBox {
                    VStack(spacing: 0) {
                        serviceRow(
                            title: "局域网 Wi-Fi TCP 服务",
                            subtitle: "启用 TCP_NODELAY 禁用 Nagle 攒包 + Bonjour (_speaktotext._tcp) 端口 \(appState.wifiListeningPort)",
                            isOn: $appState.wifiEnabled
                        )
                        Divider()
                        serviceRow(
                            title: "经典蓝牙 RFCOMM (SPP) 服务",
                            subtitle: "IOBluetooth 串口协议，脱离 Wi-Fi 或公司隔离网络时可直连已配对手机",
                            isOn: $appState.btEnabled
                        )
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("可选 Wi-Fi 配对码 (Token)")
                                    .font(.system(size: 13, weight: .medium))
                                Text("留空则局域网设备直接握手；填写后手机需匹配相同配对码（蓝牙免校验）")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            TextField("留空为免密", text: $appState.pairingToken)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(width: 150)
                        }
                        .padding(12)
                    }
                }

                if let err = appState.lastTransportError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }

                HStack {
                    sectionHeader("系统权限与离线资源诊断")
                    Spacer()
                    Button("刷新诊断") {
                        Task { await appState.refreshDiagnostics() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                GroupBox {
                    VStack(spacing: 0) {
                        diagnosticRow(
                            title: "辅助功能 (Accessibility)",
                            subtitle: appState.diagnostics.accessibility == .granted
                                ? "用于 CGEvent 毫秒直输当前光标及 LCP 差量退格修正"
                                : "用于 CGEvent 毫秒直输。开发重编后若已勾选仍显示未授权，请在系统设置辅助功能列表选中 SpeakToText 点 - 删除后重新 + 添加",
                            state: appState.diagnostics.accessibility,
                            actionTitle: "前往设置"
                        ) {
                            PermissionChecker.openAccessibilitySettings()
                        }
                        Divider()
                        diagnosticRow(
                            title: "语音识别 (Speech Recognition)",
                            subtitle: "macOS 26 端侧 SpeechAnalyzer 常驻神经网络引擎",
                            state: appState.diagnostics.speechRecognition,
                            actionTitle: "前往设置"
                        ) {
                            Task {
                                _ = await AppleSpeechEngine.requestAuthorization()
                                await appState.refreshDiagnostics()
                                PermissionChecker.openSpeechSettings()
                            }
                        }
                        Divider()
                        diagnosticRow(
                            title: "蓝牙 (Bluetooth)",
                            subtitle: "用于经典蓝牙 RFCOMM 频道监听与手机直连",
                            state: appState.diagnostics.bluetooth,
                            actionTitle: "前往设置"
                        ) {
                            PermissionChecker.openBluetoothSettings()
                        }
                        Divider()
                        diagnosticRow(
                            title: "本地网络 (Local Network)",
                            subtitle: "用于 Bonjour mDNS 自动发现与局域网低延迟传输",
                            state: appState.diagnostics.localNetwork,
                            actionTitle: "前往设置"
                        ) {
                            PermissionChecker.openLocalNetworkSettings()
                        }
                        Divider()
                        diagnosticRow(
                            title: "中 ↔ 英 离线翻译语言包",
                            subtitle: "端侧 TranslationSession 离线实时翻译资源（macOS 26.4+）",
                            state: appState.diagnostics.translationPack,
                            actionTitle: "下载/校验"
                        ) {
                            appState.triggerTranslationPackDownload = true
                        }
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("本地 Sherpa Paraformer 模型包")
                                    .font(.system(size: 13, weight: .medium))
                                Text("Silero VAD + Streaming Paraformer int8 + CT-Transformer 标点（~\(max(298, SherpaModelManager.shared.installedSizeMB())) MB）")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(appState.sherpaModelStatus.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(pillColor(appState.diagnostics.sherpaModels).opacity(0.14), in: Capsule())
                                .foregroundStyle(pillColor(appState.diagnostics.sherpaModels))
                            if !appState.sherpaModelStatus.isInstalled {
                                Button("下载模型") {
                                    appState.downloadSherpaModels()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            Button("打开模型目录") {
                                appState.openSherpaModelsDirectory()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(12)
                    }
                }
            }
            .padding(20)
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func serviceRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(12)
    }

    private func diagnosticRow(
        title: String,
        subtitle: String,
        state: PermissionState,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(state.label)
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(pillColor(state).opacity(0.14), in: Capsule())
                .foregroundStyle(pillColor(state))
            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(12)
    }

    private func pillColor(_ state: PermissionState) -> Color {
        switch state {
        case .granted: return .green
        case .notDetermined, .downloading: return .orange
        case .denied, .unavailable: return .red
        }
    }
}

// MARK: - Tab 2: Pure Manual OpenAI-Compatible AI Interface
private struct AIManualInterfaceTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var showAPIKey = false
    @State private var isTesting = false
    @State private var testStatusText: String?
    @State private var testStatusSuccess = false

    private var extraJSONValidation: (valid: Bool, message: String) {
        let raw = appState.aiConfig.extraJSONString.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            return (true, "✓ 为空（不附加额外 JSON 字段）")
        }
        switch OpenAICompatClient.parseExtraJSON(raw) {
        case .success:
            return (true, "✓ JSON 格式有效（将浅合并至请求体）")
        case .failure(let err):
            return (false, "✕ \(err.localizedDescription)")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("启用可选 AI 后处理")
                                .font(.system(size: 13, weight: .medium))
                            Text("纯手动 OpenAI 兼容模式，所有连接参数由您自行填写")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: $appState.aiEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                    .padding(10)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Base URL（OpenAI 兼容接口地址）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("自动规范化 /chat/completions")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    TextField("https://your-endpoint.example/v1", text: $appState.aiConfig.baseURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, design: .monospaced))
                }

                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("API Key")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Group {
                                if showAPIKey {
                                    TextField("输入您的 API Key", text: $appState.apiKey)
                                } else {
                                    SecureField("输入您的 API Key", text: $appState.apiKey)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 13, design: .monospaced))

                            Button(showAPIKey ? "隐藏" : "显示") {
                                showAPIKey.toggle()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Label("加密存储于 macOS Keychain 钥匙串", systemImage: "lock")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Model 名称")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        TextField("手动输入模型 ID", text: $appState.aiConfig.model)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 13, design: .monospaced))
                        Text("支持任意 OpenAI 兼容模型标识")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("Temperature")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.1f", appState.aiConfig.temperature))
                                .font(.system(size: 12, design: .monospaced))
                        }
                        Slider(value: $appState.aiConfig.temperature, in: 0...2, step: 0.1)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Timeout 超时时间（秒）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        TextField("15", value: $appState.aiConfig.timeoutSeconds, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 13, design: .monospaced))
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("关闭思考模式（默认开启）")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("将下方附加 JSON 参数浅合并至请求体，并自动忽略 reasoning_content 与剥离 <think> 标签")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: $appState.aiConfig.disableThinking)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }

                    Text("关闭思考附加 JSON 参数（可手动编辑）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    TextEditor(text: $appState.aiConfig.extraJSONString)
                        .font(.system(size: 12.5, design: .monospaced))
                        .frame(height: 68)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))

                    Text(extraJSONValidation.message)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(extraJSONValidation.valid ? Color.green : Color.red)
                }

                HStack {
                    Text("采用 SSE 流式请求 + HTTP/2 Keep-Alive 复用")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button(isTesting ? "测试连接中…" : "测试连接") {
                        runConnectionTest()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isTesting)
                }

                if let resultText = testStatusText {
                    Text(resultText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(testStatusSuccess ? Color.green : Color.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
                        .textSelection(.enabled)
                }
            }
            .padding(20)
        }
        .onAppear {
            appState.ensureAPIKeyLoaded()
        }
    }

    private func runConnectionTest() {
        if appState.aiConfig.disableThinking && !extraJSONValidation.valid {
            testStatusSuccess = false
            testStatusText = "✕ 附加 JSON 参数格式无效，请修正后再测试"
            return
        }
        isTesting = true
        testStatusText = nil
        Task {
            do {
                let res = try await appState.testAIConnection()
                testStatusSuccess = true
                testStatusText = "✓ 连接成功 · 耗时 \(res.latencyMs)ms\nPOST \(res.endpointURL)\n返回预览：「\(res.previewText)」"
            } catch {
                testStatusSuccess = false
                testStatusText = "✕ 连接失败：\(error.localizedDescription)"
            }
            isTesting = false
        }
    }
}

// MARK: - Tab 3: Prompt Presets Master-Detail
private struct PromptPresetsTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedID: String = PromptPreset.builtinDefaults[0].id
    @State private var draftName: String = ""
    @State private var draftPrompt: String = ""

    private var selectedPreset: PromptPreset {
        appState.presetStore.presets.first(where: { $0.id == selectedID }) ?? appState.presetStore.presets[0]
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 8) {
                List(appState.presetStore.presets, selection: $selectedID) { preset in
                    HStack {
                        Text(preset.name.isEmpty ? "未命名预设" : preset.name)
                            .lineLimit(1)
                        Spacer()
                        Text(preset.isBuiltin ? "内置" : "自定义")
                            .font(.system(size: 10))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .tag(preset.id)
                }
                .listStyle(.inset)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))

                Button {
                    let created = appState.presetStore.addCustomPreset()
                    selectedID = created.id
                    syncDraftFromSelected()
                    appState.notifyPresetsChanged()
                } label: {
                    Label("新建预设", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .frame(width: 210)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(selectedPreset.isBuiltin ? "内置预设" : "自定义预设")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (selectedPreset.isBuiltin ? Color.green : Color.cyan).opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(selectedPreset.isBuiltin ? Color.green : Color.cyan)

                    Spacer()

                    if selectedPreset.isBuiltin {
                        Button("恢复默认") {
                            appState.presetStore.resetBuiltinPreset(id: selectedPreset.id)
                            syncDraftFromSelected()
                            appState.notifyPresetsChanged()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("删除预设", role: .destructive) {
                            let idToDelete = selectedPreset.id
                            if appState.presetStore.deletePreset(id: idToDelete) {
                                selectedID = appState.presetStore.presets[0].id
                                syncDraftFromSelected()
                                appState.notifyPresetsChanged()
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.small)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("预设名称")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("预设名称", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: draftName) { _, newValue in
                            guard newValue != selectedPreset.name else { return }
                            appState.presetStore.updatePreset(id: selectedPreset.id, name: newValue, systemPrompt: draftPrompt)
                            appState.notifyPresetsChanged()
                        }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("System Prompt 正文")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(draftPrompt.count) 字")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    TextEditor(text: $draftPrompt)
                        .font(.system(size: 13))
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
                        .onChange(of: draftPrompt) { _, newValue in
                            guard newValue != selectedPreset.systemPrompt else { return }
                            appState.presetStore.updatePreset(id: selectedPreset.id, name: draftName, systemPrompt: newValue)
                        }
                }

                Text("修改后自动保存，并同步更新菜单栏胶囊与 Android 端预设列表。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
        }
        .padding(18)
        .onAppear {
            selectedID = appState.presetStore.activePresetId
            syncDraftFromSelected()
        }
        .onChange(of: selectedID) { _, _ in
            syncDraftFromSelected()
        }
    }

    private func syncDraftFromSelected() {
        draftName = selectedPreset.name
        draftPrompt = selectedPreset.systemPrompt
    }
}
