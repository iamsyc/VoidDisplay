import AppKit
import SwiftUI
import VoidDisplayCapture
import VoidDisplayDesignSystem
import VoidDisplayRuntime
import VoidDisplaySharing
import VoidDisplayVirtualDisplay

@MainActor
package struct MenuBarQuickActionsView: View {
    private static let panelWidth: CGFloat = 340
    private static let visibleRowLimit = 3
    private static let scrollViewportHeight: CGFloat = 240

    @Environment(\.openWindow) private var openWindow
    @Environment(AppNavigationController.self) private var navigation

    private let virtualDisplay: VirtualDisplayController
    private let displayRuntime: DisplayRuntime
    @State private var controller: HomeVirtualDisplaySurfaceController
    @State private var expandedQRConfigID: UUID?

    package init(
        capture: CaptureController,
        sharing: SharingController,
        virtualDisplay: VirtualDisplayController,
        capturePerformancePreferences: CapturePerformancePreferences,
        displayRuntime: DisplayRuntime,
        sharingAdapter: DisplayRuntimeSharingAdapter
    ) {
        self.virtualDisplay = virtualDisplay
        self.displayRuntime = displayRuntime
        _controller = State(
            initialValue: HomeVirtualDisplaySurfaceController(
                capture: capture,
                sharing: sharing,
                virtualDisplay: virtualDisplay,
                capturePerformancePreferences: capturePerformancePreferences,
                displayRuntime: displayRuntime,
                sharingAdapter: sharingAdapter
            )
        )
    }

    package var body: some View {
        @Bindable var bindableController = controller
        @Bindable var bindableViewModel = controller.viewModel

        let render = controller.makeRenderState()
        let presentation = render.presentation
        let itemStates = render.itemStates

        VStack(alignment: .leading, spacing: 0) {
            MenuBarQuickActionsHeader(
                summary: presentation.summary,
                openMainWindow: openMainWindow
            )
            .padding(.horizontal, AppUI.Spacing.large)
            .padding(.vertical, AppUI.Spacing.small)

            Divider()

            if itemStates.isEmpty {
                ContentUnavailableView(
                    "No Virtual Displays",
                    systemImage: "display.2",
                    description: Text("Create a virtual display in VoidDisplay to use quick actions here.")
                )
                .frame(maxWidth: .infinity, minHeight: 120)
                .accessibilityIdentifier("menu_bar_virtual_display_empty_state")
            } else if itemStates.count > Self.visibleRowLimit {
                ScrollView {
                    displayRows(itemStates)
                        .padding(.horizontal, AppUI.Spacing.large)
                }
                .frame(height: Self.scrollViewportHeight)
            } else {
                displayRows(itemStates)
                    .padding(.horizontal, AppUI.Spacing.large)
            }
        }
        .frame(width: Self.panelWidth)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu_bar_quick_actions_panel")
        .alert(item: $bindableViewModel.userFacingAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK")) {
                    controller.viewModel.dismissAlert()
                }
            )
        }
        .alert(item: $bindableController.actionAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK")) {
                    controller.dismissActionAlert()
                }
            )
        }
        .modifier(HomeVirtualDisplayLifecycle(controller: controller, virtualDisplay: virtualDisplay))
    }

    private func openMainWindow() {
        openWindow(id: AppWindowID.main)
        navigation.showHome()
    }

    private func displayRows(
        _ itemStates: [HomeVirtualDisplayItemRenderState]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(itemStates) { state in
                VStack(alignment: .leading, spacing: 6) {
                    MenuBarVirtualDisplayRow(
                        state: state,
                        performAction: { action in
                            perform(action, for: state.item)
                        }
                    )

                    if expandedQRConfigID == state.item.id,
                       state.item.isSharing,
                       let address = state.item.shareAddress {
                        HStack(spacing: 10) {
                            LocalQRCodeView(content: address, size: 52)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(String(localized: "Link copied · Scan to view"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.green)
                                HStack(spacing: 6) {
                                    Button(String(localized: "Copy Again")) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(address, forType: .string)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.mini)
                                    Button(String(localized: "Stop"), role: .destructive) {
                                        expandedQRConfigID = nil
                                        perform(.toggleWebView, for: state.item)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

                if !state.isLast {
                    Divider()
                }
            }
        }
    }

    private func perform(
        _ action: MenuBarVirtualDisplayAction,
        for item: HomeVirtualDisplayItemPresentation
    ) {
        if action == .shareDetails {
            expandedQRConfigID = expandedQRConfigID == item.id ? nil : item.id
            return
        }
        if action == .toggle,
           item.isRunning || item.desiredEnabled,
           displayRuntime.requiresHeadlessLockoutConfirmation(for: item.id) {
            openWindow(id: AppWindowID.main)
            navigation.requestHeadlessDisableConfirmation(for: item.id)
            return
        }
        if (action == .toggleWebView && !item.isSharing) || action == .openPreview {
            if displayRuntime.currentCatalogSnapshot().hasScreenCapturePermission == false {
                openWindow(id: AppWindowID.main)
                navigation.redirectToPermissionGuide(forDisplayID: "virtual-\(item.id.uuidString)")
                return
            }
        }
        controller.performMenuBarAction(
            action,
            for: item,
            openPreviewWindow: { previewID in
                openWindow(value: previewID)
            },
            openShareWindow: { configID in
                expandedQRConfigID = configID
            }
        )
    }
}
