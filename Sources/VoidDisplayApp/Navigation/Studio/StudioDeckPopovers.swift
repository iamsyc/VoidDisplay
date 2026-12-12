import SwiftUI
import VoidDisplayDesignSystem
import VoidDisplayVirtualDisplay

extension StudioDeckView {
    func externalScalePopover(item: StudioDisplayItem, tokens: StudioMaterialTokens) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(String(localized: "Logical Workspace"))
                Spacer()
                Text(String(localized: "2× Supersampled"))
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 8)

            ForEach(ExternalHiDPILogicalScale.recommendedScales, id: \.self) { scale in
                let isSelected = scale.logicalWidth == item.logicalWidth && scale.logicalHeight == item.logicalHeight
                Button {
                    showResolutionPopover = false
                    actions.onSelectExternalScale(item, scale)
                } label: {
                    HStack {
                        Image(systemName: isSelected ? "checkmark" : "")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .frame(width: 14)
                        Text(scale.label)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(isSelected ? tokens.accent : Color.primary)
                        Spacer()
                        Text(scale.backingLabel)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(isSelected ? tokens.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 8)
        .padding(.horizontal, 6)
        .frame(width: 248)
    }

    func registeredModesPopover(item: StudioDisplayItem, tokens: StudioMaterialTokens) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(String(localized: "Registered Modes"))
                Spacer()
                Text("\(item.registeredModes.count)")
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 8)

            ForEach(Array(item.registeredModes.enumerated()), id: \.offset) { index, mode in
                let isSelected = mode.width == item.logicalWidth
                    && mode.height == item.logicalHeight
                    && Int(mode.refreshRate.rounded()) == item.refreshRateHz
                    && mode.enableHiDPI == item.isHiDPI
                Button {
                    showResolutionPopover = false
                    actions.onSelectRegisteredMode(item, index)
                } label: {
                    HStack {
                        Image(systemName: isSelected ? "checkmark" : "")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .frame(width: 14)
                        Text("\(mode.width) × \(mode.height)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(isSelected ? tokens.accent : Color.primary)
                        Spacer()
                        Text("\(Int(mode.refreshRate.rounded()))Hz · \(mode.enableHiDPI ? "2×" : "1×")")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(isSelected ? tokens.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(item.isTransitionBusy || !item.isEnabled)
            }

            Divider()

            Button {
                showResolutionPopover = false
                actions.onOpenFullEdit(item)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                    Text(String(localized: "Manage Modes & Specs…"))
                    Spacer()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        }
        .padding(.bottom, 8)
        .padding(.horizontal, 6)
        .frame(width: 248)
    }

    @ViewBuilder
    func moreMenuContent(item: StudioDisplayItem) -> some View {
        if item.kind == .externalEnhanceable {
            Section(String(localized: "External Physical Display · Companion HiDPI Mirror")) {
                Toggle(
                    String(localized: "Remember on Reconnect"),
                    isOn: Binding(
                        get: { item.rememberOnReconnect },
                        set: { actions.onToggleRememberOnReconnect(item, $0) }
                    )
                )
            }

            if !item.isPrimary {
                Button {
                    actions.onSetAsMain(item)
                } label: {
                    Label(String(localized: "Set as Primary Display"), systemImage: "star")
                }
            }

            Divider()

            Button(String(localized: "Never modifies monitor firmware. Always reversible.")) {}
                .disabled(true)
        } else {
            let header = item.virtualConfig.map { "\(item.name) · SN #\($0.serialNum)" } ?? item.name
            Section(header) {
                Toggle(
                    String(localized: "Auto-Restore on Login"),
                    isOn: Binding(
                        get: { item.virtualConfig?.desiredEnabled ?? false },
                        set: { actions.onToggleAutoRestore(item, $0) }
                    )
                )
            }

            if item.isEnabled && !item.isPrimary {
                Button {
                    actions.onSetAsMain(item)
                } label: {
                    Label(String(localized: "Set as Primary Display"), systemImage: "star")
                }
            }

            Button {
                actions.onOpenFullEdit(item)
            } label: {
                Label(String(localized: "Edit Full Specifications…"), systemImage: "slider.horizontal.3")
            }
            .accessibilityIdentifier("virtual_display_edit_button")

            Divider()

            Button(role: .destructive) {
                actions.onRequestDelete(item)
            } label: {
                Label(String(localized: "Delete Virtual Display"), systemImage: "trash")
            }
            .accessibilityIdentifier("virtual_display_delete_button")
        }
    }
}

@MainActor
package struct StudioQRLightboxSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var defaultFocusTarget: Bool
    package let displayName: String
    package let address: String

    package var body: some View {
        let tokens = StudioMaterialTokens.resolve(for: colorScheme)
        VStack(spacing: 16) {
            VStack(spacing: 3) {
                Text(String(localized: "Scan to Watch in Browser"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimary)
                Text("\(displayName) · \(String(localized: "Read-only LAN View"))")
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkSecondary)
            }

            LocalQRCodeView(content: address, size: 192)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)

            Text(address)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(tokens.inkSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Button(String(localized: "Done")) {
                dismiss()
            }
            .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens))
            .keyboardShortcut(.cancelAction)
            .frame(maxWidth: .infinity)
        }
        .padding(24)
        .frame(width: 320)
        .background(tokens.windowBackground)
        .focusable()
        .focused($defaultFocusTarget)
        .focusEffectDisabled()
        .defaultFocus($defaultFocusTarget, true)
    }
}
