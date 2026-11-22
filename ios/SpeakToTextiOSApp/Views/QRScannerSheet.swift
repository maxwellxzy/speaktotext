import AVFoundation
import SwiftUI
import UIKit

public struct QRScannerSheet: View {
    public let onCodeScanned: (String) -> Void
    public let onCancel: () -> Void

    @State private var authorizationStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var torchEnabled: Bool = false
    @State private var scannerError: String?

    public init(onCodeScanned: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.onCodeScanned = onCodeScanned
        self.onCancel = onCancel
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if authorizationStatus == .authorized {
                    QRPreviewRepresentable(
                        torchEnabled: torchEnabled,
                        onCodeScanned: onCodeScanned,
                        onError: { err in scannerError = err }
                    )
                    .ignoresSafeArea()

                    scannerOverlay
                } else if authorizationStatus == .denied || authorizationStatus == .restricted {
                    permissionDeniedView
                } else {
                    ProgressView("正在请求相机权限…")
                        .tint(.white)
                        .foregroundStyle(.white)
                }
            }
            .navigationTitle("扫描配对二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        onCancel()
                    }
                }
                if authorizationStatus == .authorized {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            torchEnabled.toggle()
                        } label: {
                            Image(systemName: torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                        }
                    }
                }
            }
            .task {
                if authorizationStatus == .notDetermined {
                    let granted = await AVCaptureDevice.requestAccess(for: .video)
                    authorizationStatus = granted ? .authorized : .denied
                }
            }
        }
    }

    private var scannerOverlay: some View {
        VStack(spacing: 18) {
            Spacer()
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.9), lineWidth: 2.5)
                .frame(width: 240, height: 240)
                .background(Color.clear)

            Text(scannerError ?? "请对准 Mac 端菜单栏中的「扫码配对」二维码")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.6))
                .clipShape(Capsule())
            Spacer()
        }
        .padding()
    }

    private var permissionDeniedView: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("需要相机权限以扫描 Mac 配对二维码")
                .font(.headline)
                .foregroundStyle(.white)
            Button("前往系统设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

private struct QRPreviewRepresentable: UIViewControllerRepresentable {
    let torchEnabled: Bool
    let onCodeScanned: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onCodeScanned = onCodeScanned
        vc.onError = onError
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        uiViewController.setTorch(enabled: torchEnabled)
    }
}

private final class CaptureSessionHolder: @unchecked Sendable {
    let session = AVCaptureSession()
}

private final class QRMetadataDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var didEmit = false
    private let onDetected: @Sendable (String) -> Void

    init(onDetected: @escaping @Sendable (String) -> Void) {
        self.onDetected = onDetected
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let first = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = first.stringValue,
              !value.isEmpty else {
            return
        }
        let shouldEmit = lock.withLock { () -> Bool in
            guard !didEmit else { return false }
            didEmit = true
            return true
        }
        guard shouldEmit else { return }
        onDetected(value)
    }
}

private final class QRScannerViewController: UIViewController {
    var onCodeScanned: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let sessionHolder = CaptureSessionHolder()
    private let sessionQueue = DispatchQueue(label: "com.speaktotext.ios.qr")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var metadataDelegate: QRMetadataDelegate?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let holder = sessionHolder
        sessionQueue.async {
            if holder.session.isRunning {
                holder.session.stopRunning()
            }
        }
    }

    func setTorch(enabled: Bool) {
        sessionQueue.async {
            guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
            do {
                try device.lockForConfiguration()
                device.torchMode = enabled ? .on : .off
                device.unlockForConfiguration()
            } catch {
                // Ignore torch errors
            }
        }
    }

    private func configureSession() {
        let holder = sessionHolder
        let layer = AVCaptureVideoPreviewLayer(session: holder.session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        let delegate = QRMetadataDelegate { [weak self] code in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let feedback = UINotificationFeedbackGenerator()
                feedback.notificationOccurred(.success)
                self.sessionQueue.async {
                    if holder.session.isRunning {
                        holder.session.stopRunning()
                    }
                }
                self.onCodeScanned?(code)
            }
        }
        self.metadataDelegate = delegate

        sessionQueue.async { [weak self] in
            guard let device = AVCaptureDevice.default(for: .video) else {
                Task { @MainActor [weak self] in
                    self?.onError?("未检测到可用摄像头")
                }
                return
            }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                if holder.session.canAddInput(input) {
                    holder.session.addInput(input)
                }
                let output = AVCaptureMetadataOutput()
                if holder.session.canAddOutput(output) {
                    holder.session.addOutput(output)
                    output.setMetadataObjectsDelegate(delegate, queue: DispatchQueue.main)
                    output.metadataObjectTypes = [.qr]
                }
                holder.session.startRunning()
            } catch {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.onError?("摄像头初始化失败：\(message)")
                }
            }
        }
    }
}
