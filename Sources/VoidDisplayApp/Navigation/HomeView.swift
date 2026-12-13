import SwiftUI
import VoidDisplayFoundation
import VoidDisplayInterface
import VoidDisplayRuntime

/// Scene effects live outside interchangeable display layouts.
struct HomeView: View {
    let workspace: DisplayWorkspace

    var body: some View {
        let environment = workspace.environment
        @Bindable var navigation = workspace.navigation
        StudioWindowView(source: workspace)
            .environment(\.displayDraftEvaluator, AppDisplayDraftEvaluator(controller: workspace.displays))
            .modifier(DisplayWindowRouting(workspace: workspace))
            .onDisappear {
                if let request = workspace.runtime.pendingRemovalConfirmation {
                    Task { await workspace.perform(.resolveRemoval(request.id, allow: false), from: .studio) }
                }
            }
            .sheet(isPresented: $navigation.isDiagnosticsSheetPresented) {
                StudioDiagnosticsSheetView(
                    observability: environment.observability,
                    feedbackController: environment.feedbackController,
                    displayRuntime: workspace.runtime
                )
            }
            .sheet(isPresented: $navigation.isSettingsSheetPresented) {
                AppSettingsView(
                    observability: environment.observability, feedbackController: environment.feedbackController,
                    workspace: workspace, launchAtLogin: environment.launchAtLogin
                )
            }
    }
}

struct DisplayWindowRouting: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let workspace: DisplayWorkspace

    func body(content: Content) -> some View {
        content
            .onAppear {
                workspace.openMain = { [openWindow] in
                    openWindow(id: AppWindowID.main)
                    NSApp.activate()
                }
                workspace.openPreview = { [openWindow] id in openWindow(value: id) }
            }
    }
}
