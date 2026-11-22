import SpeakToTextiOSCore
import SwiftUI

public struct ConnectMacView: View {
    @ObservedObject var viewModel: SpeakViewModel
    @ObservedObject private var browser: MacDiscoveryBrowser

    @State private var showQRScanner: Bool = false
    @State private var showManualForm: Bool = false

    public init(viewModel: SpeakViewModel) {
        self.viewModel = viewModel
        self.browser = viewModel.discoveryBrowser
    }

    public var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = viewModel.connectionError, !error.isEmpty {
                        errorCard(error)
                    }

                    if viewModel.isConnected {
                        connectedCard
                    } else if let recent = viewModel.recentMac {
                        recentMacCard(recent)
                    }

                    discoveredSection

                    actionButtonsRow

                    if showManualForm {
                        manualConnectForm
                    }

                    peerToPeerGuideBox
                }
                .padding(14)
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet(
                onCodeScanned: { code in
                    showQRScanner = false
                    viewModel.connectFromQRCode(code)
                },
                onCancel: {
                    showQRScanner = false
                }
            )
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Text("连接 Mac")
                .font(.headline.weight(.semibold))
            Spacer()
            Text("Wi-Fi · AWDL 直连")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            Button("反馈") {
                viewModel.presentFeedback(category: .feature)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(.secondarySystemFill))
            .foregroundStyle(.primary)
            .clipShape(Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    // MARK: - Status / Recent Cards

    private var connectedCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 8, height: 8)
                    Text(viewModel.connectedMacName)
                        .font(.subheadline.weight(.semibold))
                }
                Text(viewModel.channelStatusText)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("断开") {
                viewModel.disconnect()
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.red.opacity(0.12))
            .foregroundStyle(Color.red)
            .clipShape(Capsule())
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func recentMacCard(_ recent: RecentMacRecord) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("最近连接 · \(recent.name)")
                    .font(.subheadline.weight(.semibold))
                Text("\(recent.host):\(recent.port)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("重连") {
                viewModel.connectRecentMac()
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor)
            .foregroundStyle(.white)
            .clipShape(Capsule())
        }
        .padding(13)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Spacer()
                Button("反馈此问题") {
                    viewModel.presentFeedback(category: .bug, prefillError: message)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.red.opacity(0.14))
                .foregroundStyle(.red)
                .clipShape(Capsule())
            }
        }
        .padding(12)
        .background(Color.red.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Bonjour / AWDL Auto-Discovery List

    private var discoveredSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Bonjour / AWDL 自动发现")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    browser.restart()
                } label: {
                    HStack(spacing: 4) {
                        if browser.isScanning {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text(browser.isScanning ? "扫描中…" : "重新扫描")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .buttonStyle(.plain)
            }

            if browser.discoveredMacs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(browser.statusMessage)
                        .font(.subheadline.weight(.medium))
                    Text("请确保 Mac 端 SpeakToText 已运行并开启 Wi-Fi TCP 服务；即使未连同一路由器，只要双方打开 Wi-Fi 与蓝牙也可通过 AWDL 点对点自动发现。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                ForEach(browser.discoveredMacs) { mac in
                    let isCurrent = viewModel.isConnected && viewModel.connectedMacName == mac.name
                    Button {
                        viewModel.connect(to: mac)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(mac.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(mac.interfaceLabel)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(isCurrent ? "已连接" : "连接")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(isCurrent ? Color.green.opacity(0.15) : Color(.tertiarySystemFill))
                                .foregroundStyle(isCurrent ? Color.green : .primary)
                                .clipShape(Capsule())
                        }
                        .padding(13)
                        .background(isCurrent ? Color.accentColor.opacity(0.10) : Color(.secondarySystemGroupedBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(isCurrent ? Color.accentColor : Color.clear, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - QR & Manual IP Actions

    private var actionButtonsRow: some View {
        HStack(spacing: 10) {
            Button {
                showQRScanner = true
            } label: {
                Label("扫码配对", systemImage: "qrcode.viewfinder")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showManualForm.toggle()
                }
            } label: {
                Label("手动输入 IP", systemImage: "network")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private var manualConnectForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Mac 局域网 IP / 主机名", text: $viewModel.manualHost)
                    .font(.subheadline.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(10)
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                TextField("端口", text: $viewModel.manualPort)
                    .font(.subheadline.monospaced())
                    .keyboardType(.numberPad)
                    .frame(width: 82)
                    .padding(10)
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            SecureField("配对口令 Token（未设置则留空）", text: $viewModel.pairingToken)
                .font(.subheadline.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Button {
                viewModel.connectManual()
            } label: {
                Text("通过 TCP_NODELAY 连接")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - AWDL Guide

    private var peerToPeerGuideBox: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("AWDL 无路由器点对点直连（AirDrop 同款）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            Text("• 同局域网 Wi-Fi 下自动走局域网 TCP（noDelay=true），实测延迟 1~4ms。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("• 户外无 Wi-Fi 或公司隔离网络时，只要 iPhone 与 Mac 都开启 Wi-Fi 和蓝牙开关，无需连同一路由器即可直接点对点高速直连（~3~6ms）。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
