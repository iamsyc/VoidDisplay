import AppKit
import SwiftUI
import VoidDisplayCapture
import VoidDisplayDesignSystem
import VoidDisplayFoundation
import VoidDisplayObservability
import VoidDisplayRuntime
import VoidDisplaySupport
import VoidDisplayVirtualDisplay

@MainActor
package struct StudioDiagnosticsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppNavigationController.self) private var navigation
    private let observability: ObservabilityCenter
    private let feedbackController: AppSettingsFeedbackController
    private let displayRuntime: DisplayRuntime
    @State private var showFullDiagnostics = false
    @FocusState private var defaultFocusTarget: Bool

    package init(
        observability: ObservabilityCenter,
        feedbackController: AppSettingsFeedbackController,
        displayRuntime: DisplayRuntime
    ) {
        self.observability = observability
        self.feedbackController = feedbackController
        self.displayRuntime = displayRuntime
    }

    package var body: some View {
        let tokens = theme.palette(for: colorScheme)
        let snapshot = displayRuntime.makeSnapshot()
        let hasAlert = snapshot.hasDiagnosticAlert
        let activeHostCount = snapshot.virtualDisplay.runningConfigIDs.count

        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(hasAlert ? Color.orange : Color.green)
                    Text(String(localized: "Runtime Diagnostics & Support"))
                        .font(.system(size: 15, weight: .semibold))
                }
                Spacer()
                Button(String(localized: "Close")) {
                    dismiss()
                }
                .buttonStyle(StudioPillButtonStyle(variant: .soft, tokens: tokens, compact: true))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("studio_diagnostics_close_button")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            if showFullDiagnostics {
                DiagnosticsView(
                    observability: observability,
                    feedbackController: feedbackController
                )
                .accessibilityIdentifier("detail_diagnostics")
                .frame(minWidth: 660, minHeight: 460)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "Startup Restore"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text(hasAlert ? String(localized: "Issues Detected") : String(localized: "All Normal"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(hasAlert ? Color.orange : Color.green)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "Isolated Hosts"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text(String(format: String(localized: "%lld Running"), Int64(activeHostCount)))
                                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    SettingsSupportSectionView(
                        controller: feedbackController,
                        onOpenDiagnostics: { showFullDiagnostics = true }
                    )
                }
                .padding(18)
                .frame(width: 440)
            }
        }
        .task {
            await feedbackController.prepare(observability: observability)
            if let fixture = UITestRuntime.feedbackFixture {
                feedbackController.applyFixture(fixture)
            }
            if navigation.prefersExpandedDiagnostics
                || (UITestRuntime.isEnabled && UITestRuntime.scenario == .diagnosticsTransactionTimeline) {
                showFullDiagnostics = true
                navigation.prefersExpandedDiagnostics = false
            }
        }
        .background(.ultraThinMaterial)
        .background(tokens.windowVeil)
        .focusable()
        .focused($defaultFocusTarget)
        .focusEffectDisabled()
        .defaultFocus($defaultFocusTarget, true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_diagnostics_sheet")
    }
}

package enum SystemDisplaysPreferencesLauncher {
    @MainActor
    package static func openDisplaysArrangement() {
        guard !UITestRuntime.isEnabled else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
