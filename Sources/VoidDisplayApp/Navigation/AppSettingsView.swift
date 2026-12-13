import AppKit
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

struct AppSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppNavigationController.self) private var navigation
    @Environment(SharingController.self) private var sharing
    @Environment(CapturePerformancePreferences.self) private var capturePerformancePreferences

    @State private var launchAtLoginEnabled = false
    @State private var launchAtLoginLoaded = false
    @State private var port = SharingPortDraft()
    @State private var detection = DisplayDetectionState()
    @State private var showResetConfirmation = false
    @State private var resetCompleted = false
    @State private var localErrorMessage: String?
    @FocusState private var defaultFocusTarget: Bool

    private let observability: ObservabilityCenter
    private let feedbackController: AppSettingsFeedbackController
    let workspace: DisplayWorkspace
    private var displayRuntime: DisplayRuntime { workspace.runtime }
    private let launchAtLogin: any LaunchAtLoginServing

    init(
        observability: ObservabilityCenter,
        feedbackController: AppSettingsFeedbackController,
        workspace: DisplayWorkspace,
        launchAtLogin: any LaunchAtLoginServing = LaunchAtLoginServiceFactory.makeDefault()
    ) {
        self.observability = observability
        self.feedbackController = feedbackController
        self.workspace = workspace
        self.launchAtLogin = launchAtLogin
    }

    var body: some View {
        let tokens = theme.palette(for: colorScheme)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(String(localized: "Global Settings"))
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button(String(localized: "Done")) {
                        dismiss()
                    }
                    .buttonStyle(StudioPillButtonStyle(variant: .soft, tokens: tokens, compact: true))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings_done_button")
                }

                // Section 1: Startup & Display Topology
                VStack(spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Launch at macOS Login"))
                                .font(.system(size: 12.5, weight: .medium))
                            Text(String(localized: "Required for headless host & external display reconnect recovery"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { launchAtLoginEnabled },
                            set: { newValue in
                                do {
                                    try launchAtLogin.setEnabled(newValue)
                                    launchAtLoginEnabled = launchAtLogin.isEnabled
                                    localErrorMessage = nil
                                } catch {
                                    localErrorMessage = error.localizedDescription
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!launchAtLoginLoaded)
                        .accessibilityIdentifier("settings_launch_at_login_toggle")
                    }
                    .padding(12)

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Display Topology Sync"))
                                .font(.system(size: 12.5, weight: .medium))
                            Text(String(localized: "Refresh manually if a screen is missing from the list"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        let status = detection.isScanning ? DisplayDetectionPresentation.scanning : detection.outcome
                        Button(status.toolbarTitle) {
                            let id = detection.begin(previousCatalog: displayRuntime.currentCatalogSnapshot())
                            Task {
                                let result = await displayRuntime.forceRefreshCatalog(source: .capturePage)
                                detection.complete(operationID: id, refreshOutcome: result)
                            }
                        }
                        .disabled(detection.isScanning)
                        .accessibilityValue(status.toolbarAccessibilityValue)
                        .foregroundStyle(status.showsRetryAction ? tokens.dangerRed : tokens.inkPrimary)
                        .help(status.message)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("home_rescan_displays_button")
                        if status.showsStatus {
                            Text(status.message)
                                .font(.caption)
                                .foregroundStyle(tokens.inkSecondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(12)

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Display Arrangement"))
                                .font(.system(size: 12.5, weight: .medium))
                            Text(String(localized: "Adjust display positions and mirroring in macOS Settings"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            SystemDisplaysPreferencesLauncher.openDisplaysArrangement()
                        } label: {
                            HStack(spacing: 4) {
                                Text(String(localized: "Open Arrangement"))
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("settings_arrange_displays_button")
                    }
                    .padding(12)
                }
                .studioGlassSurface(
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    variant: .regular,
                    tint: nil,
                    interactive: false,
                    fallbackFill: tokens.tileIdleFill,
                    strokeColor: tokens.tileIdleBorder,
                    specularHighlight: tokens.tileSpecularHighlight
                )

                // Section 2: Capture Performance & Web Sharing Port
                VStack(spacing: 0) {
                    HStack {
                        Text(String(localized: "Capture Performance"))
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Picker("Capture Performance", selection: performanceModeBinding) {
                            Text(String(localized: "Automatic")).tag(CapturePerformanceMode.automatic)
                            Text(String(localized: "Smooth")).tag(CapturePerformanceMode.smooth)
                            Text(String(localized: "Power Efficient")).tag(CapturePerformanceMode.powerEfficient)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 210)
                    }
                    .padding(12)

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "Web Sharing Port"))
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(String(localized: "Listens on trusted LAN only"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            HStack(spacing: 6) {
                                TextField("8089", text: $port.input)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 74)
                                    .accessibilityIdentifier("sharing_port_input")
                                Button(String(localized: "Apply")) {
                                    port.apply(to: sharing)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("sharing_port_apply_button")
                            }
                        }
                        if let portError = port.errorMessage {
                            Text(portError)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(12)
                }
                .studioGlassSurface(
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    variant: .regular,
                    tint: nil,
                    interactive: false,
                    fallbackFill: tokens.tileIdleFill,
                    strokeColor: tokens.tileIdleBorder,
                    specularHighlight: tokens.tileSpecularHighlight
                )

                if let localErrorMessage {
                    Text(localErrorMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }

                SettingsSupportSectionView(
                    controller: feedbackController,
                    onOpenDiagnostics: openDiagnostics
                )

                // Section 3: Reset All Configurations
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Reset Virtual Display Configurations"))
                            .font(.system(size: 12.5, weight: .medium))
                        Text(!workspace.canResetConfigurations
                             ? String(localized: "Stop running virtual displays and finish pending changes before resetting.")
                             : resetCompleted ? String(localized: "Reset completed.") : String(localized: "Removes all saved virtual display configurations."))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(String(localized: "Reset All"), role: .destructive) {
                        showResetConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                    .disabled(!workspace.canResetConfigurations)
                    .accessibilityIdentifier("settings_reset_all_button")
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(18)
        }
        .frame(width: 480, height: 520, alignment: .topLeading)
        .background(.ultraThinMaterial)
        .background(tokens.windowVeil)
        .focusable()
        .focused($defaultFocusTarget)
        .focusEffectDisabled()
        .defaultFocus($defaultFocusTarget, true)
        .onAppear {
            if let cached = launchAtLogin.cachedStatus {
                launchAtLoginEnabled = cached
                launchAtLoginLoaded = true
            } else {
                launchAtLoginEnabled = false
                launchAtLoginLoaded = false
            }
            port = SharingPortDraft(preferredPort: sharing.preferredWebServicePort)
        }
        .onChange(of: sharing.preferredWebServicePort) { oldValue, newValue in
            port.update(from: oldValue, to: newValue)
        }
        .onChange(of: displayRuntime.currentCatalogSnapshot().isLoadingDisplays) { _, loading in
            if loading { detection.catalogRefreshDidStart() }
        }
        .onDisappear { detection.invalidate() }
        .task(id: detection.outcome) {
            let current = detection.outcome
            guard current.isTransient else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            detection.clearTransientOutcome(matching: current)
        }
        .task {
            let latestLaunchAtLogin = await launchAtLogin.refreshStatus()
            guard !Task.isCancelled else { return }
            launchAtLoginEnabled = latestLaunchAtLogin
            launchAtLoginLoaded = true
            await feedbackController.prepare(observability: observability)
            guard !Task.isCancelled else { return }
            if let fixture = UITestRuntime.feedbackFixture {
                feedbackController.applyFixture(fixture)
            }
        }
        .confirmationDialog(
            String(localized: "Reset Virtual Display Configurations?"),
            isPresented: $showResetConfirmation
        ) {
            Button(String(localized: "Reset"), role: .destructive) {
                let result = workspace.resetConfigurations()
                resetCompleted = result.status == .applied
                localErrorMessage = result.message
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "This action cannot be undone."))
        }
    }

    private var performanceModeBinding: Binding<CapturePerformanceMode> {
        Binding(
            get: { capturePerformancePreferences.mode },
            set: { capturePerformancePreferences.saveMode($0) }
        )
    }

    private func openDiagnostics() {
        dismiss()
        Task { @MainActor in
            navigation.showDiagnostics(expanded: true)
        }
    }
}

struct SharingPortDraft {
    var input: String
    private(set) var errorMessage: String?

    init(preferredPort: UInt16? = nil) {
        input = preferredPort.map(String.init) ?? ""
    }

    mutating func update(from previous: UInt16, to next: UInt16) {
        guard input == String(previous) else { return }
        input = String(next)
    }

    @MainActor mutating func apply(to sharing: SharingController) {
        switch SharePortValidationError.parse(input) {
        case .success(let port):
            sharing.savePreferredWebServicePort(port)
            input = String(port)
            errorMessage = nil
        case .failure(let error):
            errorMessage = error.userMessage
        }
    }
}
