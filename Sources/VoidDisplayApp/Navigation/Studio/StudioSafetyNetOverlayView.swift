import SwiftUI
import VoidDisplayDesignSystem
import VoidDisplayRuntime

@MainActor
package struct StudioSafetyNetOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme

    package let state: DisplayRuntimeSafetyNetState
    package let onKeep: () -> Void
    package let onRevert: () -> Void

    private var progress: Double {
        guard state.totalSeconds > 0 else { return 0 }
        return Double(state.remainingSeconds) / Double(state.totalSeconds)
    }

    package var body: some View {
        let tokens = StudioMaterialTokens.resolve(for: colorScheme)

        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(0.92)

            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .stroke(Color.secondary.opacity(0.22), lineWidth: 3)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(tokens.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.9), value: state.remainingSeconds)
                        Text("\(state.remainingSeconds)")
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    }
                    .frame(width: 46, height: 46)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(state.title)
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
                    .buttonStyle(StudioPillButtonStyle(variant: .soft, tokens: tokens, compact: true))
                    .accessibilityIdentifier("safety_net_revert_button")

                    Button(String(localized: "Keep Settings")) {
                        onKeep()
                    }
                    .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens, compact: true))
                    .accessibilityIdentifier("safety_net_keep_button")
                }
            }
            .padding(18)
            .frame(maxWidth: 368)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(tokens.hairline, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.22), radius: 24, y: 12)
        }
        .accessibilityIdentifier("studio_safety_net_overlay")
    }
}
