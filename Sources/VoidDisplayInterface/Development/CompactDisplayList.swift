import SwiftUI
import VoidDisplayDesignSystem

/// A development-only alternative layout that uses exactly the same intentions as Studio.
@MainActor
package struct CompactDisplayList: View {
    @Environment(\.displayTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let source: any DisplayInterfaceSource

    package init(source: any DisplayInterfaceSource) {
        self.source = source
    }

    package var body: some View {
        let model = source.presentation
        let colors = theme.palette(for: colorScheme)
        ScrollView {
            VStack(alignment: .leading, spacing: AppUI.Spacing.large) {
                if let trial = model.trial {
                    if let name = model.trialDisplayName { Text(name).font(.headline) }
                    Text(trial.prompt)
                    if trial.phase == .awaitingTrial {
                        Text("\(trial.remainingSeconds)").monospacedDigit()
                        Button("Revert Now") { submit(.decideTrial(trial.id, keep: false)) }
                        Button("Keep Settings") { submit(.decideTrial(trial.id, keep: true)) }
                    }
                }
                if let removal = model.removal {
                    Text("Review Display Warning")
                    Button("Cancel") { submit(.resolveRemoval(removal.id, allow: false)) }
                    Button(role: .destructive) {
                        submit(.resolveRemoval(removal.id, allow: true))
                    } label: {
                        Text(removal.isDeletion ? String(localized: "Delete") : String(localized: "Disable"))
                    }
                }
                if let retry = model.retry {
                    Button("Retry") { submit(.retry(retry.id)) }
                    Button("Cancel") { submit(.cancelRetry(retry.id)) }
                }
                if let failure = model.failureMessage { Text(failure).foregroundStyle(colors.dangerRed) }
                if model.items.isEmpty { Text("No Virtual Displays") }
                ForEach(model.items) { item in
                    VStack(alignment: .leading, spacing: AppUI.Spacing.small) {
                        Text(item.name).font(.headline).foregroundStyle(colors.inkPrimary)
                        Text(item.specSummaryText).foregroundStyle(colors.inkSecondary)
                        Text(item.statusLabel)
                        ViewThatFits(in: .horizontal) {
                            HStack { actions(item) }
                            VStack(alignment: .leading) { actions(item) }
                        }
                    }
                    .disabled(model.trial != nil || model.removal != nil || item.isTransitionBusy)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("compact_display_\(item.id)")
                    Divider()
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("compact_display_list")
    }

    @ViewBuilder private func actions(_ item: DisplayItem) -> some View {
        if let power = item.powerIntent {
            Button {
                submit(power)
            } label: {
                switch power {
                case .disableEnhancement: Text("Disable")
                case .enhance: Text("Enable")
                default: Text(item.isEnabled ? String(localized: "Disable") : String(localized: "Enable"))
                }
            }
        }
        if item.primary.canSelect {
            Button("Set as Primary Display") { submit(.setPrimary(item.reference)) }
        }
        if item.kind.isVirtual {
            Button("Preview") { submit(.preview(item.reference, enabled: !item.isPreviewing)) }
        }
        Button("Web Sharing") { if let action = item.shareIntent { submit(action) } }
            .disabled(item.shareIntent == nil)
        if item.hasShareLink { Button("Copy Access Link") { submit(.copyLink(item.reference)) } }
    }

    func submit(_ intent: DisplayIntent) {
        Task { await source.perform(intent, from: .compact) }
    }
}

#Preview {
    CompactDisplayList(source: InMemoryDisplaySource(.reconnected))
}
