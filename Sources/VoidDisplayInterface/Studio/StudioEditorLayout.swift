import SwiftUI
import VoidDisplayDesignSystem

struct StudioEditorLayout<Fields: View, Actions: View>: View {
    @Environment(\.displayTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let name: String
    let target: DisplayTargetPixels?
    let state: DisplayDraftEvaluation
    let isSaving: Bool
    let formID: String
    let cancelID: String
    let onCancel: () -> Void
    @ViewBuilder let fields: Fields
    @ViewBuilder let actions: Actions

    var body: some View {
        let tokens = theme.palette(for: colorScheme)

        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summary(tokens)
                    fields
                }
                .frame(maxWidth: 700)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier(formID)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let message = state.validationMessage {
                    Label(message, systemImage: "exclamationmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(tokens.dangerRed)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("studio_draft_error")
                }
                if let name = state.interruptedDisplayName {
                    Label(String(localized: "Applying these changes will briefly interrupt \(name)."), systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(tokens.warningAmber)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .help(name)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("studio_host_interruption_warning")
                }
                HStack(spacing: 8) {
                    Button(String(localized: "Cancel"), action: onCancel)
                        .buttonStyle(StudioPillButtonStyle(variant: .soft, tokens: tokens))
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier(cancelID)
                    Spacer(minLength: 6)
                    if isSaving { ProgressView().controlSize(.small) }
                    actions
                }
            }
            .frame(maxWidth: 700)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    private func summary(_ tokens: DisplayPalette) -> some View {
        let mode = state.effectiveModes.first
        let width = target?.width ?? mode?.width ?? 0
        let height = target?.height ?? mode?.height ?? 0
        let ratio = StudioStageGeometry.formatAspectRatio(width: width, height: height)
        let aspect = CGFloat(max(width, 1)) / CGFloat(max(height, 1))

        return HStack(spacing: 20) {
            ZStack {
                StudioDisplayArtwork(tone: .ocean)
                    .clipShape(.rect(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.4)))
                    .padding(3)
                    .background(tokens.railThumbFill, in: .rect(cornerRadius: 8))
                    .shadow(color: tokens.accentGlow.opacity(0.45), radius: 9, y: 4)
                    .aspectRatio(min(4, max(0.25, aspect)), contentMode: .fit)
            }
            .frame(width: 126, height: 74)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.system(size: 17, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize()
                    Text(name)
                        .foregroundStyle(tokens.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let mode {
                    HStack(spacing: 6) {
                        Text(String(localized: "Workspace"))
                        Text(mode.displayString).monospacedDigit()
                        if width > 0 && height > 0 {
                            Text("·")
                            Text(ratio)
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(tokens.inkSecondary)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("studio_workspace_summary")
                    HStack(spacing: 6) {
                        Text(String(localized: "Rendered pixels"))
                        Text(state.renderResolutionText).monospacedDigit()
                        Text(verbatim: mode.enableHiDPI ? "HiDPI 2×" : "1×")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tokens.accentSoft, in: Capsule())
                    }
                    .font(.callout.weight(.medium))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("studio_render_summary")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_hero_stage")
    }
}

struct StudioFieldGroup<Content: View>: View {
    @Environment(\.displayTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let content: Content

    var body: some View {
        let tokens = theme.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 9) {
            content
        }
        .font(.callout)
        .controlSize(.regular)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
        .background(tokens.tileIdleFill, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(tokens.tileIdleBorder))
    }
}
