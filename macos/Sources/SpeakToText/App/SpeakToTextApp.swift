import AppKit
import Combine
import SpeakToTextCore
import SwiftUI
@preconcurrency import Translation

@main
struct SpeakToTextApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState: AppState
    @State private var translationDownloadConfig: TranslationSession.Configuration?
    @Environment(\.openWindow) private var openWindow

    init() {
        let state = AppState()
        _appState = StateObject(wrappedValue: state)
        appDelegate.bind(appState: state)
    }

    var body: some Scene {
        Window("SpeakToText", id: "main") {
            SettingsView()
                .environmentObject(appState)
                .onAppear {
                    appDelegate.setOpenMainWindowAction {
                        openWindow(id: "main")
                    }
                }
                .background(
                    TranslationPackDownloaderBridge(
                        trigger: $appState.triggerTranslationPackDownload,
                        config: $translationDownloadConfig
                    ) {
                        Task { await appState.refreshDiagnostics() }
                    }
                )
        }
        .windowResizability(.automatic)
        .defaultSize(width: 760, height: 600)

        MenuBarExtra {
            MenuBarView()
                .environmentObject(appState)
                .onAppear {
                    appDelegate.setOpenMainWindowAction {
                        openWindow(id: "main")
                    }
                }
        } label: {
            Label {
                Text(menuBarLabelText)
            } icon: {
                Image(systemName: appState.isRecordingSession ? "waveform.circle.fill" : "waveform")
            }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarLabelText: String {
        if let rtt = appState.rttMs, appState.activeTransport != nil {
            return "\(rtt)ms"
        }
        return ""
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appState: AppState?
    private var panelController: FloatingPreviewPanelController?
    private var openMainWindowAction: (() -> Void)?

    func bind(appState: AppState) {
        self.appState = appState
        if NSApp != nil && panelController == nil {
            panelController = FloatingPreviewPanelController(appState: appState)
        }
    }

    func setOpenMainWindowAction(_ action: @escaping () -> Void) {
        self.openMainWindowAction = action
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let appState, panelController == nil {
            panelController = FloatingPreviewPanelController(appState: appState)
        }
        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            if let mainWindow = NSApp.windows.first(where: { !($0 is NSPanel) }) {
                mainWindow.makeKeyAndOrderFront(nil)
            }
            self?.appState?.startServicesIfNeeded()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        if !flag {
            if let openMainWindowAction {
                openMainWindowAction()
            } else if let existing = NSApp.windows.first(where: { !($0 is NSPanel) }) {
                existing.makeKeyAndOrderFront(nil)
            }
        } else if let existing = NSApp.windows.first(where: { !($0 is NSPanel) }) {
            existing.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.shutdown()
    }
}

/// Bridges SwiftUI's `.translationTask` modifier so Settings can trigger offline zh-Hans <-> en pack download.
private struct TranslationPackDownloaderBridge: View {
    @Binding var trigger: Bool
    @Binding var config: TranslationSession.Configuration?
    let onCompleted: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: trigger) { _, newValue in
                guard newValue else { return }
                trigger = false
                if config == nil {
                    config = TranslationSession.Configuration(
                        source: Locale.Language(identifier: "zh-Hans"),
                        target: Locale.Language(identifier: "en")
                    )
                } else {
                    config?.invalidate()
                }
            }
            .translationTask(config) { session in
                try? await session.prepareTranslation()
                onCompleted()
            }
    }
}
