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

package struct AppSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppNavigationController.self) private var navigation
    @Environment(SharingController.self) private var sharing
    @Environment(VirtualDisplayController.self) private var virtualDisplay
    @Environment(CapturePerformancePreferences.self) private var capturePerformancePreferences

    @State private var launchAtLoginEnabled = false
    @State private var portInput = ""
    @State private var portError: String?
    @State private var showResetConfirmation = false
    @State private var resetCompleted = false
    @State private var localErrorMessage: String?
    @FocusState private var defaultFocusTarget: Bool

    private let observability: ObservabilityCenter
    private let feedbackController: AppSettingsFeedbackController
    private let displayRuntime: DisplayRuntime?
    private let launchAtLogin: any LaunchAtLoginServing
    private let onRescanTopology: (@MainActor () -> Void)?

    package init(
        observability: ObservabilityCenter,
        feedbackController: AppSettingsFeedbackController,
        displayRuntime: DisplayRuntime? = nil,
        launchAtLogin: any LaunchAtLoginServing = LaunchAtLoginServiceFactory.makeDefault(),
        onRescanTopology: (@MainActor () -> Void)? = nil
    ) {
        self.observability = observability
        self.feedbackController = feedbackController
        self.displayRuntime = displayRuntime
        self.launchAtLogin = launchAtLogin
        self.onRescanTopology = onRescanTopology
    }

    package var body: some View {
        @Bindable var bindableVirtualDisplay = virtualDisplay
        let tokens = StudioMaterialTokens.resolve(for: colorScheme)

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
                        Button(String(localized: "Rescan Displays")) {
                            if let onRescanTopology {
                                onRescanTopology()
                            } else if let displayRuntime {
                                Task { _ = await displayRuntime.forceRefreshCatalog(source: .capturePage) }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("home_rescan_displays_button")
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
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.07), lineWidth: 1))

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
                                TextField("8089", text: $portInput)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 74)
                                    .accessibilityIdentifier("sharing_port_input")
                                Button(String(localized: "Apply")) {
                                    applyPortInput()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("sharing_port_apply_button")
                            }
                        }
                        if let portError {
                            Text(portError)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(12)
                }
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.07), lineWidth: 1))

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
                        Text(resetCompleted ? String(localized: "Reset completed.") : String(localized: "Removes all saved virtual display configurations."))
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
                    .accessibilityIdentifier("settings_reset_all_button")
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(18)
        }
        .frame(width: 480, height: 520, alignment: .topLeading)
        .background(tokens.windowBackground)
        .focusable()
        .focused($defaultFocusTarget)
        .focusEffectDisabled()
        .defaultFocus($defaultFocusTarget, true)
        .onAppear {
            launchAtLoginEnabled = launchAtLogin.isEnabled
            portInput = String(sharing.preferredWebServicePort)
        }
        .task {
            await feedbackController.prepare(observability: observability)
            if let fixture = UITestRuntime.feedbackFixture {
                feedbackController.applyFixture(fixture)
            }
        }
        .confirmationDialog(
            String(localized: "Reset Virtual Display Configurations?"),
            isPresented: $showResetConfirmation
        ) {
            Button(String(localized: "Reset"), role: .destructive) {
                do {
                    _ = try virtualDisplay.resetVirtualDisplayData()
                    resetCompleted = true
                } catch {}
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "This action cannot be undone."))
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

    private var performanceModeBinding: Binding<CapturePerformanceMode> {
        Binding(
            get: { capturePerformancePreferences.mode },
            set: { capturePerformancePreferences.saveMode($0) }
        )
    }

    private func applyPortInput() {
        switch SharePortValidationError.parse(portInput) {
        case .success(let port):
            sharing.savePreferredWebServicePort(port)
            portInput = String(port)
            portError = nil
        case .failure(let error):
            portError = error.userMessage
        }
    }

    private func openDiagnostics() {
        dismiss()
        Task { @MainActor in
            navigation.showDiagnostics(expanded: true)
        }
    }
}
