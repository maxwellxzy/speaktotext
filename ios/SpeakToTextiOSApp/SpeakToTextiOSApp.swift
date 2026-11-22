import SwiftUI

@main
struct SpeakToTextiOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel = SpeakViewModel()

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottom) {
                TabView(selection: $viewModel.selectedTab) {
                    VoiceInputView(viewModel: viewModel)
                        .tabItem {
                            Label("语音输入", systemImage: "mic.fill")
                        }
                        .tag(AppTab.voice)

                    ConnectMacView(viewModel: viewModel)
                        .tabItem {
                            Label("连接 Mac", systemImage: "wifi")
                        }
                        .tag(AppTab.connect)
                }

                if let toast = viewModel.toastMessage {
                    Text(toast)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.82))
                        .clipShape(Capsule())
                        .padding(.bottom, 64)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: viewModel.toastMessage)
            .sheet(isPresented: $viewModel.isFeedbackSheetPresented) {
                FeedbackSheet(
                    initialCategory: viewModel.feedbackInitialCategory,
                    initialSummary: viewModel.feedbackDraftSummary,
                    diagnostics: viewModel.makeFeedbackDiagnostics(),
                    onCopyToast: { message in
                        viewModel.showToast(message)
                    }
                )
            }
            .onChange(of: scenePhase) { phase in
                switch phase {
                case .active:
                    viewModel.handleAppDidBecomeActive()
                case .background:
                    viewModel.handleAppDidBackground()
                default:
                    break
                }
            }
        }
    }
}
