import SwiftUI
import VoidDisplayDesignSystem

extension DisplayItem {
    var menuMediaTarget: DisplayReference? {
        isEnabled && generation != nil ? reference : nil
    }
}

package struct MenuBarVirtualDisplayRow: View {
    private static let copyConfirmationDuration: Duration = .seconds(2)

    @Environment(\.displayTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let item: DisplayItem
    let address: String?
    let perform: @MainActor (DisplayIntent) async -> DisplayOutcome
    let showDetails: @MainActor () -> Void
    @State private var copyFeedback = CopyShareAddressFeedbackState()

    private var colors: DisplayPalette { theme.palette(for: colorScheme) }

    package var body: some View {
        VStack(alignment: .leading, spacing: AppUI.Spacing.xSmall + 2) {
            HStack(spacing: 4) {
                identity
                if item.primary.canSelect || item.primary.isPreferred {
                    Button {
                        submit(.setPrimary(item.reference))
                    } label: {
                        Image(systemName: item.primary.isPreferred ? "star.fill" : "star")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!item.primary.canSelect || item.isTransitionBusy)
                    .help(String(localized: "Set as Primary Display"))
                    .accessibilityLabel(Text("Set as Primary Display"))
                    .accessibilityIdentifier("menu_bar_set_primary_button")
                }
            }

            HStack(alignment: .center, spacing: AppUI.Spacing.small) {
                toggleButton

                if let target = item.menuMediaTarget {
                    previewButton(target)
                    webViewButton(target)

                    if address != nil {
                        copyButton
                        Button("Sharing Details", systemImage: "qrcode") { showDetails() }
                            .labelStyle(.iconOnly)
                            .controlSize(.small)
                            .help(Text("Sharing Details"))
                            .accessibilityIdentifier("menu_bar_sharing_details_button")
                    }
                }

                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, AppUI.Spacing.xSmall + 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu_bar_virtual_display_row")
        .onChange(of: address) { _, _ in
            copyFeedback.cancelConfirmation()
        }
        .task(id: copyFeedback.revision) {
            await hideCopyConfirmationAfterDelay(revision: copyFeedback.revision)
        }
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: AppUI.Spacing.small) {
            StudioPulsingDot(
                color: item.isSharing ? colors.sharingGreen : (item.isEnabled ? colors.accent : colors.inkTertiary),
                isPulsing: item.isSharing && item.isEnabled,
                size: 8
            )
            .frame(width: AppUI.Spacing.large)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                Text(item.isSharing ? SharingConnectionText.status(item.viewerCount) : item.specSummaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)

            if item.primary.isCurrent {
                Text(String(localized: "Primary"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(item.statusLabel)
                .font(.caption.weight(.medium))
                .foregroundStyle(item.unavailableReason != nil ? colors.dangerRed : (item.isEnabled ? colors.sharingGreen : colors.inkSecondary))
                .lineLimit(1)
                .multilineTextAlignment(.trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(item.name), \(item.accessibilitySummary)"))
    }

    private var toggleButton: some View {
        Button(action: toggleDisplay) {
            MenuBarQuickActionLabel(
                title: item.isEnabled ? String(localized: "Disable") : String(localized: "Enable"),
                systemImage: item.isEnabled ? "pause.fill" : "play.fill",
                isWorking: item.isToggling || item.isRebuilding
            )
        }
        .buttonStyle(.bordered)
        .tint(item.isEnabled ? .secondary : .green)
        .controlSize(.small)
        .disabled(item.powerIntent == nil)
        .accessibilityValue(item.isToggling ? Text("Working") : Text(verbatim: ""))
        .accessibilityIdentifier("menu_bar_virtual_display_toggle_button")
    }

    private func previewButton(_ target: DisplayReference) -> some View {
        Button { submit(.preview(target, enabled: true)) } label: {
            MenuBarQuickActionLabel(
                title: String(localized: "Preview"),
                systemImage: "dot.scope.display",
                isWorking: item.isPreviewStarting
            )
        }
        .appActionButtonStyle(variant: .default)
        .controlSize(.small)
        .disabled(item.isPreviewStarting || item.isTransitionBusy)
        .help(Text("Preview"))
        .accessibilityLabel(Text("Preview"))
        .accessibilityValue(item.isPreviewStarting ? Text("Working") : Text(verbatim: ""))
        .accessibilityIdentifier("menu_bar_open_preview_button")
    }

    private func webViewButton(_ target: DisplayReference) -> some View {
        Button { submit(.share(target, enabled: !item.isSharing)) } label: {
            MenuBarQuickActionLabel(
                title: String(localized: "Web Sharing"),
                systemImage: item.isSharing ? "stop.circle" : "network",
                isWorking: item.isWebViewStarting
            )
        }
        .appActionButtonStyle(variant: .default)
        .controlSize(.small)
        .disabled(item.isWebViewStarting || item.isTransitionBusy)
        .help(Text(item.isSharing ? "Stop LAN Web View" : "Open LAN Web View"))
        .accessibilityLabel(Text(item.isSharing ? "Stop LAN Web View" : "Open LAN Web View"))
        .accessibilityValue(item.isWebViewStarting ? Text("Working") : Text(verbatim: ""))
        .accessibilityIdentifier("menu_bar_web_view_button")
    }

    private var copyButton: some View {
        Button(action: copyShareAddress) {
            MenuBarCopyLabel(confirmed: copyFeedback.isShowingConfirmation)
        }
        .appActionButtonStyle(variant: .default)
        .controlSize(.small)
        .disabled(address == nil)
        .help(Text("Copy Access Link"))
        .accessibilityLabel(Text("Copy Access Link"))
        .accessibilityValue(
            copyFeedback.isShowingConfirmation
                ? Text("Copied")
                : Text(verbatim: "")
        )
        .accessibilityIdentifier("menu_bar_copy_access_link_button")
    }

    private func submit(_ intent: DisplayIntent) {
        Task { _ = await perform(intent) }
    }

    private func toggleDisplay() {
        if let power = item.powerIntent { submit(power) }
    }

    private func copyShareAddress() {
        guard address != nil else { return }
        Task {
            let result = await perform(.copyLink(item.reference))
            if result.status == .applied { copyFeedback.beginConfirmation() }
        }
    }

    private func hideCopyConfirmationAfterDelay(revision: UInt64) async {
        guard copyFeedback.isShowingConfirmation else { return }
        do {
            try await Task.sleep(for: Self.copyConfirmationDuration)
        } catch {
            return
        }
        copyFeedback.endConfirmation(ifCurrent: revision)
    }
}

struct MenuBarCopyLabel: View {
    let confirmed: Bool

    var body: some View {
        Label(
            confirmed
                ? String(localized: "Copied")
                : String(localized: "Copy Access Link"),
            systemImage: confirmed ? "checkmark" : "doc.on.doc"
        )
        .labelStyle(.iconOnly)
        .frame(width: AppUI.Spacing.large, height: AppUI.Spacing.large)
    }
}
