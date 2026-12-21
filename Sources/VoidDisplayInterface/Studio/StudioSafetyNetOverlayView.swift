import SwiftUI
import VoidDisplayDesignSystem

@MainActor
struct StudioSafetyNetOverlayView: View {
    @Environment(\.displayTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let state: DisplayTrial
    let displayName: String?
    let onKeep: () -> Void
    let onRevert: () -> Void

    private var progress: Double {
        guard state.totalSeconds > 0 else { return 0 }
        return Double(state.remainingSeconds) / Double(state.totalSeconds)
    }

    var body: some View {
        let tokens = theme.palette(for: colorScheme)

        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(0.92)

            VStack(spacing: 14) {
                if let displayName {
                    Text(displayName)
                        .lineLimit(1)
                        .font(.headline)
                        .accessibilityIdentifier("studio_trial_target")
                }
                if state.phase == .awaitingTrial {
                    trialControls(tokens: tokens)
                } else {
                    ProgressView(state.prompt)
                }
            }
            .padding(18)
            .frame(maxWidth: 368)
            .studioGlassSurface(
                in: RoundedRectangle(cornerRadius: 20, style: .continuous),
                variant: .regular,
                tint: nil,
                interactive: false,
                fallbackFill: tokens.railThumbFill,
                strokeColor: tokens.railThumbStroke,
                specularHighlight: tokens.tileSpecularHighlight
            )
            .shadow(color: .black.opacity(0.24), radius: 26, y: 12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_safety_net_overlay")
    }

    @ViewBuilder
    private func trialControls(tokens: DisplayPalette) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.22), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(tokens.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .linear(duration: 0.9), value: state.remainingSeconds)
                Text("\(state.remainingSeconds)")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text(state.prompt)
                    .font(.system(size: 14, weight: .semibold))
                Text(String(localized: "Reverts automatically if unconfirmed or when pressing Esc"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }

        HStack(spacing: 8) {
            Spacer()
            Button(String(localized: "Revert Now")) {
                onRevert()
            }
            .buttonStyle(StudioPillButtonStyle(variant: .soft, tokens: tokens, compact: true, useGlass: false))
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("safety_net_revert_button")

            Button(String(localized: "Keep Settings")) {
                onKeep()
            }
            .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens, compact: true))
            .accessibilityIdentifier("safety_net_keep_button")
        }
    }
}

struct StudioRemovalWarning: View {
    let displayName: String?
    let isDeletion: Bool
    let decide: (Bool) -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            VStack(alignment: .leading, spacing: 14) {
                Label(String(localized: "Disabling may disconnect remote desktop"), systemImage: "exclamationmark.triangle")
                    .font(.headline)
                if let displayName {
                    Text(displayName).fontWeight(.medium)
                }
                Text(String(localized: "Turning off or deleting the last available display may leave remote desktop sessions unusable."))
                HStack {
                    Spacer()
                    Button(String(localized: "Keep Enabled")) { decide(false) }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("studio_removal_cancel")
                    Button(isDeletion ? String(localized: "Delete") : String(localized: "Disable"), role: .destructive) {
                        decide(true)
                    }
                    .accessibilityIdentifier("studio_removal_confirm")
                }
            }
            .padding(22)
            .frame(maxWidth: 400)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_removal_warning")
    }
}
