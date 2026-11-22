import AppKit
import AVFoundation
import CoreBluetooth
import Foundation
import Speech
import Translation

public enum PermissionState: Sendable, Equatable {
    case granted
    case denied
    case notDetermined
    case downloading
    case unavailable

    public var label: String {
        switch self {
        case .granted: return "已授权"
        case .denied: return "未授权"
        case .notDetermined: return "待授权"
        case .downloading: return "下载中"
        case .unavailable: return "不可用"
        }
    }
}

public struct SystemDiagnostics: Sendable, Equatable {
    public var accessibility: PermissionState = .notDetermined
    public var speechRecognition: PermissionState = .notDetermined
    public var microphone: PermissionState = .notDetermined
    public var bluetooth: PermissionState = .notDetermined
    public var localNetwork: PermissionState = .granted
    public var translationPack: PermissionState = .notDetermined
    public var sherpaModels: PermissionState = .notDetermined
    public var denoiserModels: PermissionState = .notDetermined

    public init() {}
}

@MainActor
public enum PermissionChecker {
    public static func collectDiagnostics() async -> SystemDiagnostics {
        var diag = SystemDiagnostics()
        diag.accessibility = TextInjector.hasAccessibilityPermission() ? .granted : .denied

        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            diag.speechRecognition = .granted
        case .denied, .restricted:
            diag.speechRecognition = .denied
        case .notDetermined:
            diag.speechRecognition = .notDetermined
        @unknown default:
            diag.speechRecognition = .notDetermined
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            diag.microphone = .granted
        case .denied, .restricted:
            diag.microphone = .denied
        case .notDetermined:
            diag.microphone = .notDetermined
        @unknown default:
            diag.microphone = .notDetermined
        }

        switch CBManager.authorization {
        case .allowedAlways:
            diag.bluetooth = .granted
        case .denied, .restricted:
            diag.bluetooth = .denied
        case .notDetermined:
            diag.bluetooth = .notDetermined
        @unknown default:
            diag.bluetooth = .notDetermined
        }

        // Local network permission on macOS is prompted by OS when NWListener/Bonjour binds.
        diag.localNetwork = .granted

        let transStatus = await AppleTranslationBackend.checkZhEnPackStatus()
        switch transStatus {
        case .installed:
            diag.translationPack = .granted
        case .supported:
            diag.translationPack = .notDetermined
        case .unsupported:
            diag.translationPack = .unavailable
        @unknown default:
            diag.translationPack = .notDetermined
        }

        switch SherpaModelManager.shared.status() {
        case .installed:
            diag.sherpaModels = .granted
        case .missing:
            diag.sherpaModels = .notDetermined
        case .downloading:
            diag.sherpaModels = .downloading
        }

        switch SherpaModelManager.shared.denoiserStatus(for: .personal) {
        case .installed:
            diag.denoiserModels = .granted
        case .missing:
            diag.denoiserModels = .notDetermined
        case .downloading:
            diag.denoiserModels = .downloading
        }

        return diag
    }

    public static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openAccessibilitySettings() {
        _ = TextInjector.hasAccessibilityPermission(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openSpeechSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }
}
