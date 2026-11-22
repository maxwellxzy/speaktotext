import SpeakToTextiOSCore
import SwiftUI
import UIKit

public struct VoiceInputView: View {
    @ObservedObject var viewModel: SpeakViewModel

    private let swipeCancelThreshold: CGFloat = -56

    public init(viewModel: SpeakViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            topBar

            Divider()

            VStack(spacing: 10) {
                recognitionLocationSegment
                speechModeSegment
                timingAndNoiseControls
                presetChipsStrip
                echoCard
                thumbZone
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .defersSystemGestures(on: .bottom)
        .onAppear {
            viewModel.prewarmActiveEngine()
        }
        .alert("提示", isPresented: Binding(
            get: { viewModel.errorBanner != nil },
            set: { if !$0 { viewModel.errorBanner = nil } }
        )) {
            Button("反馈此问题") {
                let err = viewModel.errorBanner
                viewModel.errorBanner = nil
                viewModel.presentFeedback(category: .bug, prefillError: err, afterAlertDismiss: true)
            }
            Button("知道了", role: .cancel) {
                viewModel.errorBanner = nil
            }
        } message: {
            Text(viewModel.errorBanner ?? "")
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            connectionPill

            Text(viewModel.connectedMacName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                viewModel.keepScreenAwake.toggle()
                viewModel.showToast(viewModel.keepScreenAwake ? "已开启常亮防熄屏" : "已关闭常亮防熄屏")
            } label: {
                Image(systemName: viewModel.keepScreenAwake ? "sun.max.fill" : "sun.max")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(viewModel.keepScreenAwake ? Color.orange : Color.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color(.secondarySystemFill))
                    .clipShape(Circle())
            }
            .accessibilityLabel("屏幕常亮开关")

            Button {
                viewModel.presentFeedback(category: .feature)
            } label: {
                Image(systemName: "exclamationmark.bubble")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color(.secondarySystemFill))
                    .clipShape(Circle())
            }
            .accessibilityLabel("意见反馈")

            Button("切设备") {
                viewModel.selectedTab = .connect
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemFill))
            .foregroundStyle(.primary)
            .clipShape(Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    private var connectionPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 7, height: 7)
            Text(viewModel.channelStatusText)
                .font(.caption.weight(.semibold).monospacedDigit())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(statusPillBackground)
        .foregroundStyle(statusPillForeground)
        .clipShape(Capsule())
    }

    private var statusDotColor: Color {
        switch viewModel.connectionState {
        case .connected: return Color(red: 0.13, green: 0.77, blue: 0.37)
        case .connecting, .authenticating: return Color.orange
        case .disconnected: return Color.orange
        }
    }

    private var statusPillBackground: Color {
        switch viewModel.connectionState {
        case .connected: return Color.green.opacity(0.14)
        case .connecting, .authenticating, .disconnected: return Color.orange.opacity(0.14)
        }
    }

    private var statusPillForeground: Color {
        switch viewModel.connectionState {
        case .connected: return Color(red: 0.08, green: 0.50, blue: 0.24)
        case .connecting, .authenticating, .disconnected: return Color(red: 0.71, green: 0.33, blue: 0.04)
        }
    }

    // MARK: - Recognition Location Switcher (iOS 26+ On-Device vs Desktop Audio)

    private var recognitionLocationSegment: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                ForEach(RecognitionLocation.allCases) { location in
                    let isSelected = viewModel.recognitionLocation == location
                    Button {
                        viewModel.setRecognitionLocation(location)
                    } label: {
                        Text(location.displayName)
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected ? Color(.systemBackground) : Color.clear)
                                    .shadow(color: isSelected ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
                            )
                            .foregroundStyle(isSelected ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(viewModel.onDeviceCapabilityLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    // MARK: - 4 Speech Modes

    private var speechModeSegment: some View {
        HStack(spacing: 3) {
            ForEach(SpeechMode.allCases) { mode in
                let isSelected = viewModel.speechMode == mode
                Button {
                    viewModel.setSpeechMode(mode)
                } label: {
                    Text(mode.displayName)
                        .font(.caption.weight(isSelected ? .semibold : .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color(.systemBackground) : Color.clear)
                                .shadow(color: isSelected ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
                        )
                        .foregroundStyle(isSelected ? .primary : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color(.tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Noise 3 Modes + Timing Toggle

    private var timingAndNoiseControls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(NoiseMode.allCases) { mode in
                    let isSelected = viewModel.noiseMode == mode
                    Button {
                        viewModel.setNoiseMode(mode)
                    } label: {
                        HStack(spacing: 4) {
                            Text(mode.displayName)
                            if mode == .personal && !viewModel.voiceprintEnrolled {
                                Image(systemName: "person.wave.2")
                                    .font(.caption2)
                            }
                        }
                        .font(.caption.weight(isSelected ? .semibold : .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color(.systemBackground) : Color.clear)
                                .shadow(color: isSelected ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
                        )
                        .foregroundStyle(isSelected ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            if viewModel.noiseMode == .personal && !viewModel.voiceprintEnrolled {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.caption2)
                    Text("请先在电脑端录 4 秒本人声纹")
                        .font(.caption2)
                    Spacer()
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 4)
            }

            HStack(spacing: 6) {
                Text("输入时机")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 2) {
                    timingButton(title: "边说边进输入框", isLive: true)
                    timingButton(title: "松手后上屏", isLive: false)
                }
                .padding(2)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private func timingButton(title: String, isLive: Bool) -> some View {
        let isSelected = viewModel.liveInject == isLive
        return Button {
            viewModel.setLiveInject(isLive)
        } label: {
            Text(title)
                .font(.caption2.weight(isSelected ? .semibold : .medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? Color(.systemBackground) : Color.clear)
                )
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - AI Preset Horizontal Strip

    private var presetChipsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    viewModel.setAIEnabled(!viewModel.aiEnabled)
                } label: {
                    Text(viewModel.aiEnabled ? "AI 开" : "AI 关")
                        .font(.caption.weight(viewModel.aiEnabled ? .semibold : .medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(viewModel.aiEnabled ? Color.accentColor.opacity(0.16) : Color.clear)
                        .foregroundStyle(viewModel.aiEnabled ? Color.accentColor : .secondary)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(viewModel.aiEnabled ? Color.clear : Color(.separator), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                ForEach(viewModel.presets) { preset in
                    let isSelected = viewModel.aiEnabled && viewModel.activePresetId == preset.id
                    Button {
                        viewModel.selectPreset(preset.id)
                    } label: {
                        Text(preset.name)
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isSelected ? Color.clear : Color(.separator), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Real-time Echo Card

    private var echoCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(viewModel.isRecording
                     ? String(format: "%@ · %.1fs", viewModel.echoStatus, viewModel.recordingElapsedSec)
                     : viewModel.echoStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Button("复制") {
                    viewModel.copyEchoText()
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color(.systemBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(.separator), lineWidth: 0.8)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .disabled(!viewModel.hasCopyableEcho)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if viewModel.speechMode.requiresTranslation && !viewModel.displaySourceText.isEmpty && !viewModel.translatedText.isEmpty {
                        Text(viewModel.displaySourceText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Divider()
                        Text(viewModel.translatedText)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                    } else {
                        Text(viewModel.displayEchoText)
                            .font(.body)
                            .foregroundStyle(viewModel.hasCopyableEcho ? .primary : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Text(viewModel.recognitionLocation == .onDevice
                     ? "端侧直传文字 (0x30~0x32 · 语音突显)"
                     : "16kHz · 16bit · Mono (640B/帧)")
                Spacer()
                Text(viewModel.liveInject ? "实时直输" : "松手上屏")
            }
            .font(.caption2.monospaced())
            .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
        )
    }

    // MARK: - Bottom Ergonomic Thumb Zone

    private var thumbZone: some View {
        VStack(spacing: 8) {
            HStack {
                HStack(spacing: 2) {
                    ForEach(TalkMode.allCases, id: \.self) { mode in
                        let isSelected = viewModel.talkMode == mode
                        Button {
                            viewModel.setTalkMode(mode)
                        } label: {
                            Text(mode.displayName)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isSelected ? Color(.systemBackground) : Color.clear)
                                )
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                Spacer()

                if viewModel.isRecording {
                    Button("取消") {
                        viewModel.cancelActiveRecording()
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.12))
                    .foregroundStyle(Color.red)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            Text(cancelHintText)
                .font(.caption.weight(viewModel.isCancellingSwipe ? .semibold : .regular))
                .foregroundStyle(viewModel.isCancellingSwipe ? Color.red : Color.secondary)
                .frame(height: 18)

            pttButton
        }
    }

    private var cancelHintText: String {
        if viewModel.talkMode == .tap {
            return viewModel.isRecording ? "正在连续录音 · 再次点击结束并上屏" : "点按一次开始连续说话 · 再次点按结束"
        }
        if viewModel.isCancellingSwipe {
            return "松开手指，取消本次输入并撤回 Mac 文字"
        }
        return viewModel.isRecording ? "正在说话 · 向上滑动取消，松手立即定稿" : "按住讲话 · 向上滑动可取消本次输入"
    }

    @ViewBuilder
    private var pttButton: some View {
        let buttonContent = HStack(spacing: 10) {
            if viewModel.isRecording && !viewModel.isCancellingSwipe {
                LiveWaveformView(level: viewModel.audioLevel)
            } else {
                Image(systemName: viewModel.isCancellingSwipe ? "arrow.uturn.backward.circle.fill" : "mic.fill")
                    .font(.title3.weight(.semibold))
            }

            Text(pttButtonLabel)
                .font(.headline.weight(.semibold))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 68)
        .background(pttButtonColor)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .scaleEffect(viewModel.isRecording ? 0.985 : 1.0)
        .offset(y: viewModel.isCancellingSwipe ? -6 : 0)
        .animation(.spring(response: 0.22, dampingFraction: 0.78), value: viewModel.isRecording)
        .animation(.spring(response: 0.22, dampingFraction: 0.78), value: viewModel.isCancellingSwipe)

        if viewModel.talkMode == .hold {
            buttonContent
                .overlay(
                    InstantPTTTouchOverlay(
                        swipeCancelThreshold: swipeCancelThreshold,
                        onPressDown: {
                            viewModel.beginHoldRecording()
                        },
                        onSwipeCancelChanged: { cancelling in
                            viewModel.updateHoldSwipeCancel(cancelling)
                        },
                        onPressUp: {
                            viewModel.endHoldRecording()
                        }
                    )
                )
        } else {
            Button {
                viewModel.toggleTapRecording()
            } label: {
                buttonContent
            }
            .buttonStyle(.plain)
        }
    }

    private var pttButtonLabel: String {
        if viewModel.isCancellingSwipe {
            return "松开 取消本次输入"
        }
        if viewModel.isRecording {
            return viewModel.talkMode == .hold ? "松手 完成发送" : "点击 结束说话"
        }
        return viewModel.talkMode == .hold ? "按住 说话" : "点按 开始说话"
    }

    private var pttButtonColor: Color {
        if viewModel.isCancellingSwipe {
            return Color(red: 0.86, green: 0.15, blue: 0.15)
        }
        if viewModel.isRecording {
            return Color(red: 0.08, green: 0.50, blue: 0.24)
        }
        return Color(red: 0.04, green: 0.40, blue: 1.0)
    }
}

private struct LiveWaveformView: View {
    let level: Float
    private let multipliers: [CGFloat] = [0.55, 0.85, 1.0, 0.78, 0.60]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(multipliers.enumerated()), id: \.offset) { _, mul in
                let height = max(5, CGFloat(level) * 20 * mul + 5)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 3, height: height)
            }
        }
        .frame(height: 22)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}

/// Zero-delay raw UIKit touch responder for the bottom "按住说话" button.
/// Fires `onPressDown` on the very first `touchesBegan` frame (~8ms on 120Hz ProMotion)
/// without SwiftUI `DragGesture` / `TabView` / system edge-gesture disambiguation lag.
private struct InstantPTTTouchOverlay: UIViewRepresentable {
    let swipeCancelThreshold: CGFloat
    let onPressDown: () -> Void
    let onSwipeCancelChanged: (Bool) -> Void
    let onPressUp: () -> Void

    func makeUIView(context: Context) -> TouchCaptureView {
        let view = TouchCaptureView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = false
        view.isExclusiveTouch = true
        updateCallbacks(on: view)
        return view
    }

    func updateUIView(_ uiView: TouchCaptureView, context: Context) {
        updateCallbacks(on: uiView)
    }

    private func updateCallbacks(on view: TouchCaptureView) {
        view.swipeCancelThreshold = swipeCancelThreshold
        view.onPressDown = onPressDown
        view.onSwipeCancelChanged = onSwipeCancelChanged
        view.onPressUp = onPressUp
    }

    final class TouchCaptureView: UIView {
        var swipeCancelThreshold: CGFloat = -56
        var onPressDown: (() -> Void)?
        var onSwipeCancelChanged: ((Bool) -> Void)?
        var onPressUp: (() -> Void)?

        private var activeTouch: UITouch?
        private var startY: CGFloat = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            registerLifecycleObservers()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            registerLifecycleObservers()
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil {
                activeTouch = nil
            }
        }

        private func registerLifecycleObservers() {
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(clearActiveTouch),
                name: UIApplication.willResignActiveNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(clearActiveTouch),
                name: UIApplication.didEnterBackgroundNotification,
                object: nil
            )
        }

        @objc private func clearActiveTouch() {
            activeTouch = nil
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            if let stale = activeTouch,
               (stale.phase != .began && stale.phase != .moved && stale.phase != .stationary) || stale.window == nil {
                activeTouch = nil
            }
            guard activeTouch == nil, let touch = touches.first else { return }
            activeTouch = touch
            startY = touch.location(in: self).y
            onPressDown?()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let activeTouch, touches.contains(activeTouch) else { return }
            let dy = activeTouch.location(in: self).y - startY
            onSwipeCancelChanged?(dy < swipeCancelThreshold)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let existing = activeTouch else { return }
            if touches.contains(existing) || existing.phase == .ended || existing.phase == .cancelled {
                self.activeTouch = nil
                onPressUp?()
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let existing = activeTouch else { return }
            if touches.contains(existing) || existing.phase == .ended || existing.phase == .cancelled {
                self.activeTouch = nil
                onPressUp?()
            }
        }
    }
}
