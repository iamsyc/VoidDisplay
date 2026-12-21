import SwiftUI
import VoidDisplayDesignSystem

@MainActor
package struct MenuBarQuickActionsView: View {
    private static let panelWidth: CGFloat = 340
    private static let visibleRowLimit = 3
    private static let scrollViewportHeight: CGFloat = 240

    let source: any DisplayInterfaceSource
    @State private var expandedQRTarget: DisplayTarget?
    @State private var failure: String?

    package init(source: any DisplayInterfaceSource) {
        self.source = source
    }

    package var body: some View {
        let presentation = source.presentation
        let items = presentation.items.filter { $0.kind.isVirtual }

        VStack(alignment: .leading, spacing: 0) {
            MenuBarQuickActionsHeader(
                summary: MenuBarSummary(items),
                openMainWindow: openMainWindow
            )
            .padding(.horizontal, AppUI.Spacing.large)
            .padding(.vertical, AppUI.Spacing.small)

            Divider()

            if let trial = presentation.trial {
                VStack(alignment: .leading, spacing: 6) {
                    if let name = presentation.trialDisplayName { Text(name).font(.subheadline).lineLimit(1) }
                    Text(trial.prompt).font(.headline)
                    if trial.phase == .awaitingTrial {
                        HStack {
                            Text("\(trial.remainingSeconds)").monospacedDigit()
                            Spacer()
                            Button(String(localized: "Revert Now")) {
                                submit(.decideTrial(trial.id, keep: false))
                            }
                            Button(String(localized: "Keep Settings")) {
                                submit(.decideTrial(trial.id, keep: true))
                            }
                        }
                        .controlSize(.small)
                    }
                }
                .padding(AppUI.Spacing.large)
                Divider()
            } else if presentation.removal != nil {
                Button(String(localized: "Review Display Warning"), action: openMainWindow)
                    .padding(AppUI.Spacing.large)
                Divider()
            }

            if items.isEmpty {
                ContentUnavailableView(
                    "No Virtual Displays",
                    systemImage: "display.2",
                    description: Text("Create a virtual display in VoidDisplay to use quick actions here.")
                )
                .frame(maxWidth: .infinity, minHeight: 120)
                .accessibilityIdentifier("menu_bar_virtual_display_empty_state")
            } else if items.count > Self.visibleRowLimit {
                ScrollView {
                    displayRows(items)
                        .padding(.horizontal, AppUI.Spacing.large)
                }
                .frame(height: Self.scrollViewportHeight)
            } else {
                displayRows(items)
                    .padding(.horizontal, AppUI.Spacing.large)
            }
        }
        .frame(width: Self.panelWidth)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu_bar_quick_actions_panel")
        .alert("Display Change", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private func openMainWindow() {
        Task { await source.perform(.home, from: .menuBar) }
    }

    private func displayRows(
        _ items: [DisplayItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                let address = item.hasShareLink ? source.shareAddress(for: item.reference) : nil
                VStack(alignment: .leading, spacing: 6) {
                    MenuBarVirtualDisplayRow(
                        item: item, address: address,
                        perform: perform,
                        showDetails: {
                            let target = item.reference.target
                            expandedQRTarget = expandedQRTarget == target ? nil : target
                        }
                    )

                    if expandedQRTarget == item.reference.target, item.isSharing, let address {
                        HStack(spacing: 10) {
                            LocalQRCodeView(content: address, size: 52)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(String(localized: "Sharing Details"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.green)
                                HStack(spacing: 6) {
                                    Button(String(localized: "Copy Again")) {
                                        submit(.copyLink(item.reference))
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.mini)
                                    Button(String(localized: "Stop"), role: .destructive) {
                                        submit(.share(item.reference, enabled: false))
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

                if item.id != items.last?.id {
                    Divider()
                }
            }
        }
        .disabled(source.presentation.trial != nil || source.presentation.removal != nil)
    }

    private func perform(_ intent: DisplayIntent) async -> DisplayOutcome {
        let result = await source.perform(intent, from: .menuBar)
        if result.status == .failed || result.status == .recoveryFailed {
            failure = result.message ?? String(localized: "Failed")
        } else if result.status == .applied, case .share(let target, let enabled) = intent {
            expandedQRTarget = enabled ? target.target : nil
        }
        return result
    }

    private func submit(_ intent: DisplayIntent) {
        Task { _ = await perform(intent) }
    }
}
