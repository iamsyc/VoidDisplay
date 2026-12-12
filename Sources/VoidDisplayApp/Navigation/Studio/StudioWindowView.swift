import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import VoidDisplayCapture
import VoidDisplayDesignSystem
import VoidDisplayFoundation
import VoidDisplayObservability
import VoidDisplayRuntime
import VoidDisplaySharing
import VoidDisplaySupport
import VoidDisplayVirtualDisplay

@MainActor
package struct StudioWindowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) var openURL
    @Environment(\.openWindow) var openWindow
    @Environment(AppNavigationController.self) private var navigation
    @Environment(CaptureController.self) var capture
    @Environment(SharingController.self) var sharing
    @Environment(VirtualDisplayController.self) var virtualDisplay
    @Environment(CapturePerformancePreferences.self) private var capturePerformancePreferences

    private let observability: ObservabilityCenter
    private let feedbackController: AppSettingsFeedbackController
    let displayRuntime: DisplayRuntime
    let sharingAdapter: DisplayRuntimeSharingAdapter
    private let launchAtLogin: any LaunchAtLoginServing
    private let wallpaperProvider: any DisplayWallpaperProviding
    let physicalCatalogProvider: any PhysicalDisplayCatalogProviding
    let openScreenCapturePrivacySettings: @MainActor (@escaping (URL) -> Void) -> Void

    @State var physicalDisplays: [PhysicalDisplaySnapshot] = []
    @State var selectedDisplayID: String?
    @State var mode: StudioWindowMode = .inspect
    @State var createDraft = StudioCreateDraft()
    @State var editDraft: StudioEditDraft?
    @State var isCreating = false
    @State var isSavingEdit = false
    @State var focusBeamTrigger = 0
    @State var permissionStripDisplayID: String?
    @State var pendingPermissionAction: PendingPermissionAction?
    @State var headlessGuardRequest: HeadlessGuardRequest?
    @State var deleteCandidate: VirtualDisplayConfig?
    @State var actionAlert: UserFacingAlertState?
    @State var toastMessage: String?
    @State var toastTask: Task<Void, Never>?
    @FocusState private var stageHasFocus: Bool

    enum PendingPermissionAction {
        case preview(StudioDisplayItem)
        case share(StudioDisplayItem)
    }

    enum HeadlessGuardRequest: Identifiable {
        case disable(VirtualDisplayConfig)
        case delete(VirtualDisplayConfig)

        var id: UUID {
            switch self {
            case .disable(let config), .delete(let config):
                config.id
            }
        }

        var config: VirtualDisplayConfig {
            switch self {
            case .disable(let config), .delete(let config):
                config
            }
        }
    }

    package init(
        observability: ObservabilityCenter,
        feedbackController: AppSettingsFeedbackController,
        displayRuntime: DisplayRuntime,
        sharingAdapter: DisplayRuntimeSharingAdapter,
        launchAtLogin: any LaunchAtLoginServing,
        wallpaperProvider: any DisplayWallpaperProviding,
        physicalCatalogProvider: any PhysicalDisplayCatalogProviding,
        openScreenCapturePrivacySettings: @escaping @MainActor (@escaping (URL) -> Void) -> Void
    ) {
        self.observability = observability
        self.feedbackController = feedbackController
        self.displayRuntime = displayRuntime
        self.sharingAdapter = sharingAdapter
        self.launchAtLogin = launchAtLogin
        self.wallpaperProvider = wallpaperProvider
        self.physicalCatalogProvider = physicalCatalogProvider
        self.openScreenCapturePrivacySettings = openScreenCapturePrivacySettings
    }

    var previewActions: CapturePreviewActions {
        CaptureUIComposition.previewActions(
            capture: capture,
            displayRuntime: displayRuntime,
            capturePerformancePreferences: capturePerformancePreferences
        )
    }

    package var body: some View {
        @Bindable var bindableNavigation = navigation
        @Bindable var bindableVirtualDisplay = virtualDisplay

        let tokens = StudioMaterialTokens.resolve(for: colorScheme)
        let snapshot = displayRuntime.makeSnapshot()
        let items = StudioDisplayMapper.buildItems(
            snapshot: snapshot,
            physicalDisplays: physicalDisplays,
            virtualDisplay: virtualDisplay,
            sharing: sharing,
            capture: capture,
            displayRuntime: displayRuntime
        )
        let selectedItem = resolveSelectedItem(from: items)
        let shouldShowPermissionStrip = resolveShowPermissionStrip(selectedItem: selectedItem)

        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                // Upper Living Stage Well
                ZStack {
                    VStack(spacing: 14) {
                        StudioHeroStageView(
                            mode: mode,
                            selectedItem: selectedItem,
                            createDraft: createDraft,
                            editDraft: editDraft,
                            isHeadless: snapshot.isHeadlessEnvironment,
                            focusBeamTrigger: focusBeamTrigger,
                            wallpaperProvider: wallpaperProvider
                        )

                        if mode == .inspect && !items.isEmpty {
                            StudioSwitcherRailView(
                                items: items,
                                selectedID: selectedItem?.id,
                                onSelect: { newID in
                                    selectedDisplayID = newID
                                    mode = .inspect
                                    permissionStripDisplayID = nil
                                    pendingPermissionAction = nil
                                },
                                onReorderVirtualDisplays: { orderedIDs in
                                    reorderVirtualDisplays(orderedIDs)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                    .padding(.bottom, 18)

                    if let safetyNet = displayRuntime.activeSafetyNet {
                        StudioSafetyNetOverlayView(
                            state: safetyNet,
                            onKeep: {
                                displayRuntime.confirmSafetyNet()
                            },
                            onRevert: {
                                Task { await displayRuntime.revertSafetyNet() }
                            }
                        )
                    }
                }
                .background(
                    RadialGradient(
                        stops: [
                            .init(color: tokens.stageSpotCenter, location: 0.0),
                            .init(color: tokens.stageSpotMid, location: 0.64),
                            .init(color: tokens.stageSpotEdge, location: 1.0)
                        ],
                        center: UnitPoint(x: 0.5, y: 0.30),
                        startRadius: 10,
                        endRadius: 340
                    )
                )
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(tokens.hairline)
                        .frame(height: 1)
                }

                // Lower Sculptural Bento Deck / Inline Create / Inline Full Edit
                let lowerDeckContent = Group {
                    switch mode {
                    case .inspect:
                        StudioDeckView(
                            item: selectedItem,
                            showPermissionStrip: shouldShowPermissionStrip,
                            actions: deckActions
                        )
                    case .create:
                        StudioCreateDeckView(
                            draft: $createDraft,
                            isCreating: isCreating,
                            onCancel: { mode = .inspect },
                            onCreate: { enableNow in
                                Task { await commitCreate(enableImmediately: enableNow) }
                            }
                        )
                    case .edit:
                        if let binding = editDraftBinding {
                            let isRunning = editDraft.map { virtualDisplay.isVirtualDisplayRunning(configId: $0.configID) } ?? false
                            StudioEditDeckView(
                                draft: binding,
                                isRunning: isRunning,
                                isSaving: isSavingEdit,
                                onCancel: {
                                    mode = .inspect
                                    editDraft = nil
                                },
                                onSave: { applyImmediately in
                                    Task { await commitEdit(applyImmediately: applyImmediately) }
                                }
                            )
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 20)

                ViewThatFits(in: .vertical) {
                    lowerDeckContent
                    ScrollView(.vertical, showsIndicators: false) {
                        lowerDeckContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .disabled(displayRuntime.activeSafetyNet != nil)
            }
            .background(tokens.windowBackground)

            if let toastMessage {
                Text(toastMessage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tokens.ctaForeground)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(tokens.ctaBackground.opacity(0.94), in: Capsule())
                    .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 472)
        .background(tokens.windowBackground.ignoresSafeArea())
        .focusable()
        .focused($stageHasFocus)
        .focusEffectDisabled()
        .defaultFocus($stageHasFocus, true)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail_home")
        .toolbar {
            brandToolbarItem(tokens: tokens)
            actionToolbarGroup(tokens: tokens, hasDiagnosticAlert: snapshot.hasDiagnosticAlert)
        }
        .onAppear {
            stageHasFocus = true
            refreshPhysicalDisplaysZeroPermission()
            Task { await displayRuntime.refreshCatalogPermission(source: .capturePage) }
            if UITestRuntime.isEnabled && UITestRuntime.scenario == .permissionDenied {
                permissionStripDisplayID = selectedItem?.id ?? "permission_denied"
            }
            if let pendingID = navigation.pendingPermissionRedirectDisplayID {
                selectedDisplayID = pendingID
                permissionStripDisplayID = pendingID
                navigation.pendingPermissionRedirectDisplayID = nil
            }
            if let pendingDisableID = navigation.pendingHeadlessDisableConfigID,
               let config = virtualDisplay.getConfig(pendingDisableID) {
                selectedDisplayID = "virtual-\(pendingDisableID.uuidString)"
                mode = .inspect
                headlessGuardRequest = .disable(config)
                navigation.pendingHeadlessDisableConfigID = nil
            }
        }
        .onChange(of: navigation.pendingPermissionRedirectDisplayID) { _, pendingID in
            guard let pendingID else { return }
            selectedDisplayID = pendingID
            mode = .inspect
            permissionStripDisplayID = pendingID
            navigation.pendingPermissionRedirectDisplayID = nil
        }
        .onChange(of: navigation.pendingHeadlessDisableConfigID) { _, pendingDisableID in
            guard let pendingDisableID,
                  let config = virtualDisplay.getConfig(pendingDisableID)
            else { return }
            selectedDisplayID = "virtual-\(pendingDisableID.uuidString)"
            mode = .inspect
            headlessGuardRequest = .disable(config)
            navigation.pendingHeadlessDisableConfigID = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refreshPhysicalDisplaysZeroPermission()
            Task { await displayRuntime.handleCatalogTopologyChanged() }
        }
        .onKeyPress(.escape) {
            if displayRuntime.activeSafetyNet != nil {
                Task { await displayRuntime.revertSafetyNet() }
                return .handled
            }
            if mode != .inspect {
                mode = .inspect
                editDraft = nil
                return .handled
            }
            return .ignored
        }
        .onKeyPress { press in
            handleInspectKeyPress(press, items: items, selectedItem: selectedItem)
        }
        .sheet(isPresented: $bindableNavigation.isDiagnosticsSheetPresented) {
            StudioDiagnosticsSheetView(
                observability: observability,
                feedbackController: feedbackController,
                displayRuntime: displayRuntime
            )
            .environment(navigation)
        }
        .sheet(isPresented: $bindableNavigation.isSettingsSheetPresented) {
            AppSettingsView(
                observability: observability,
                feedbackController: feedbackController,
                displayRuntime: displayRuntime,
                launchAtLogin: launchAtLogin,
                onRescanTopology: {
                    refreshPhysicalDisplaysZeroPermission()
                    Task {
                        _ = await displayRuntime.forceRefreshCatalog(source: .capturePage)
                        showToast(String(localized: "Rescanned all displays"))
                    }
                }
            )
            .environment(capture)
            .environment(sharing)
            .environment(virtualDisplay)
            .environment(capturePerformancePreferences)
            .environment(navigation)
        }
        .confirmationDialog(
            String(localized: "Disabling may disconnect remote desktop"),
            isPresented: Binding(
                get: { headlessGuardRequest != nil },
                set: { if !$0 { headlessGuardRequest = nil } }
            ),
            presenting: headlessGuardRequest
        ) { request in
            Button(String(localized: "Keep Enabled"), role: .cancel) {
                headlessGuardRequest = nil
            }
            Button(String(localized: "Continue Anyway"), role: .destructive) {
                let pending = request
                headlessGuardRequest = nil
                Task { await executeAfterHeadlessConfirmation(pending) }
            }
        } message: { _ in
            Text(String(localized: "No physical display is connected. Turning off or deleting the last running virtual display may leave remote desktop sessions unusable."))
        }
        .confirmationDialog(
            String(localized: "Delete Virtual Display"),
            isPresented: Binding(
                get: { deleteCandidate != nil },
                set: { if !$0 { deleteCandidate = nil } }
            ),
            presenting: deleteCandidate
        ) { config in
            Button(String(localized: "Delete"), role: .destructive) {
                deleteCandidate = nil
                Task { await performDelete(config: config) }
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                deleteCandidate = nil
            }
        } message: { config in
            Text("\(config.displayName) (SN #\(config.serialNum))")
        }
        .alert(item: $actionAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text(String(localized: "OK"))) {
                    actionAlert = nil
                }
            )
        }
        .alert(item: $bindableVirtualDisplay.persistenceAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text(String(localized: "OK"))) {
                    virtualDisplay.dismissPersistenceAlert()
                }
            )
        }
    }

    @ToolbarContentBuilder
    private func brandToolbarItem(tokens: StudioMaterialTokens) -> some ToolbarContent {
        let item = ToolbarItem(placement: .principal) {
            HStack(spacing: 6) {
                StudioBrandMark(size: 16)
                Text("VoidDisplay")
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(tokens.inkPrimary)
            }
        }
        if #available(macOS 26.0, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    @ToolbarContentBuilder
    private func actionToolbarGroup(
        tokens: StudioMaterialTokens,
        hasDiagnosticAlert: Bool
    ) -> some ToolbarContent {
        let group = ToolbarItemGroup(placement: .primaryAction) {
            StudioCircleIconButton(
                systemImage: "waveform.path.ecg",
                tokens: tokens,
                badgeColor: hasDiagnosticAlert ? tokens.warningAmber : nil,
                size: 28
            ) {
                navigation.isDiagnosticsSheetPresented = true
            }
            .help(String(localized: "Runtime Diagnostics & Support"))
            .accessibilityIdentifier("studio_diagnostics_button")

            StudioCircleIconButton(
                systemImage: "gearshape",
                tokens: tokens,
                size: 28
            ) {
                navigation.isSettingsSheetPresented = true
            }
            .help(String(localized: "Global Settings"))
            .accessibilityIdentifier("home_sharing_settings_popover_button")

            StudioCircleIconButton(
                systemImage: "plus",
                tokens: tokens,
                isHighlighted: mode == .create,
                size: 28
            ) {
                if mode == .create {
                    mode = .inspect
                } else {
                    createDraft = StudioCreateDraft()
                    mode = .create
                }
            }
            .help(String(localized: "New Virtual Display"))
            .accessibilityIdentifier("home_add_virtual_display_button")
            .disabled(displayRuntime.activeSafetyNet != nil)
        }
        if #available(macOS 26.0, *) {
            group.sharedBackgroundVisibility(.hidden)
        } else {
            group
        }
    }

    private var editDraftBinding: Binding<StudioEditDraft>? {
        guard editDraft != nil else { return nil }
        return Binding(
            get: {
                editDraft ?? StudioEditDraft(
                    config: virtualDisplay.displayConfigs.first ?? VirtualDisplayConfig(
                        displayName: "",
                        serialNum: 1,
                        physicalWidth: 300,
                        physicalHeight: 190,
                        modes: [.init(width: 1440, height: 900, refreshRate: 60, enableHiDPI: true)]
                    )
                )
            },
            set: { editDraft = $0 }
        )
    }

    private func resolveSelectedItem(from items: [StudioDisplayItem]) -> StudioDisplayItem? {
        if let selectedDisplayID, let match = items.first(where: { $0.id == selectedDisplayID }) {
            return match
        }
        return items.first
    }

    private func resolveShowPermissionStrip(selectedItem: StudioDisplayItem?) -> Bool {
        if UITestRuntime.isEnabled && UITestRuntime.scenario == .permissionDenied {
            return true
        }
        guard let permissionStripDisplayID else { return false }
        return selectedItem?.id == permissionStripDisplayID || selectedItem == nil
    }
}
