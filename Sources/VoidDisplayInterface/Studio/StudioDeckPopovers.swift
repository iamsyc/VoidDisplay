import SwiftUI
import VoidDisplayDesignSystem

extension StudioDeckView {
    func externalScalePopover(item: DisplayItem, tokens: DisplayPalette) -> some View {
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

            modeChoices(count: item.scales.count) {
                ForEach(item.scales, id: \.self) { scale in
                    let isSelected = item.isCurrentScale(scale)
                    Button {
                        showResolutionPopover = false
                        if !isSelected { actions.submit(.enhance(item.reference, scale)) }
                    } label: {
                        HStack {
                            Image(systemName: "checkmark")
                                .opacity(isSelected ? 1 : 0)
                                .accessibilityHidden(true)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tokens.accent)
                                .frame(width: 14)
                            Text(scale.label)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(isSelected ? tokens.accent : Color.primary)
                            if scale == item.preferredScale {
                                Text(String(localized: "Preferred"))
                                    .font(.caption2)
                                    .foregroundStyle(tokens.inkSecondary)
                            }
                            Spacer()
                            Text(scale.backingLabel)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .contentShape(.rect)
                        .background(isSelected ? tokens.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(item.isTransitionBusy)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            Divider()
            Text(item.measurementDescription)
                .font(.caption)
                .foregroundStyle(tokens.inkSecondary)
                .padding(.horizontal, 10)
        }
        .padding(.bottom, 8)
        .padding(.horizontal, 6)
        .frame(width: 320)
    }

    func registeredModesPopover(item: DisplayItem, tokens: DisplayPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(String(localized: "Registered Modes"))
                Spacer()
                if item.isModeUnverified { Text(String(localized: "Unverified")) }
                Text("\(item.registeredModes.count)")
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 8)

            modeChoices(count: item.registeredModes.count) {
                ForEach(item.registeredModes, id: \.self) { mode in
                    let isSelected = item.currentMode == mode
                    let intent = item.modeChange(for: mode)
                    Button {
                        showResolutionPopover = false
                        if let intent { actions.submit(intent) }
                    } label: {
                        HStack {
                            Image(systemName: "checkmark")
                                .opacity(isSelected ? 1 : 0)
                                .accessibilityHidden(true)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tokens.accent)
                                .frame(width: 14)
                            Text(verbatim: "\(mode.width) × \(mode.height)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(isSelected ? tokens.accent : Color.primary)
                            Spacer()
                            Text(verbatim: "\(mode.refreshRate.formatted()) Hz · \(mode.enableHiDPI ? "2×" : "1×")")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .contentShape(.rect)
                        .background(isSelected ? tokens.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!isSelected && intent == nil)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            Divider()
            Text(item.measurementDescription)
                .font(.caption)
                .foregroundStyle(tokens.inkSecondary)
                .padding(.horizontal, 10)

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
            .disabled(!item.canChangeDisplay)
        }
        .padding(.bottom, 8)
        .padding(.horizontal, 6)
        .frame(width: 292)
    }

    private func modeChoices(count: Int, @ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            VStack(spacing: 4) { content() }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: max(0, CGFloat(min(count, 8)) * 34 - 4))
    }

    @ViewBuilder
    func moreMenuContent(item: DisplayItem) -> some View {
        if item.primary.canSelect {
            Button {
                actions.submit(.setPrimary(item.reference))
            } label: {
                Label(String(localized: "Set as Primary Display"), systemImage: "star")
            }
            .disabled(item.isTransitionBusy)
            .accessibilityIdentifier("studio_menu_set_primary")
        }

        if item.canCorrectPhysicalSize {
            Button {
                sizeCorrection = item
            } label: {
                Label(String(localized: "Set Screen Size…"), systemImage: "ruler")
            }
            .disabled(item.isTransitionBusy)
            .accessibilityIdentifier("studio_set_screen_size")
        }

        if item.kind == .externalEnhanceable {
            Section(String(localized: "External Physical Display · Companion HiDPI Mirror")) {
                Toggle(
                    String(localized: "Remember on Reconnect"),
                    isOn: Binding(
                        get: { item.rememberOnReconnect },
                        set: { actions.submit(.remember(item.reference, enabled: $0)) }
                    )
                )
                .disabled(!item.canRememberOnReconnect)
                if !item.canRememberOnReconnect {
                    Text(String(localized: "This display cannot be identified reliably on reconnect."))
                }
            }

            Divider()

            Text(String(localized: "Does not modify monitor firmware."))
        } else if let config = item.virtualConfig {
            let header = "\(item.name) · SN #\(config.serialNum)"
            Section(header) {
                Toggle(
                    String(localized: "Auto-Restore on Login"),
                    isOn: Binding(
                        get: { config.restoreOnLogin },
                        set: { actions.submit(.restoreOnLogin(config.id, enabled: $0)) }
                    )
                )
                .disabled(!item.canChangeDisplay)
                .accessibilityIdentifier("studio_restore_on_login")
            }

            Button {
                actions.onOpenFullEdit(item)
            } label: {
                Label(String(localized: "Edit Full Specifications…"), systemImage: "slider.horizontal.3")
            }
            .disabled(!item.canChangeDisplay)
            .accessibilityIdentifier("virtual_display_edit_button")

            Divider()

            Button(role: .destructive) {
                actions.onRequestDelete(item)
            } label: {
                Label(String(localized: "Delete virtual display"), systemImage: "trash")
            }
            .disabled(!item.canChangeDisplay)
            .accessibilityIdentifier("virtual_display_delete_button")
        }
    }
}

extension DisplayItem {
    func isCurrentScale(_ scale: DisplayScale) -> Bool {
        guard isEnhancementVerified, let currentMode else { return false }
        return currentMode.width == scale.logicalWidth && currentMode.height == scale.logicalHeight
    }

    func sizeCorrectionIntent(_ text: String, locale: Locale) -> DisplayIntent? {
        guard canCorrectPhysicalSize,
              let inches = try? Double(text, format: .number.locale(locale), lenient: false),
              inches.isFinite, inches > 0 else { return nil }
        return .setPhysicalSize(reference, diagonalInches: inches)
    }
}

@MainActor
struct StudioScreenSizeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var input = ""
    let item: DisplayItem
    let submit: (DisplayIntent) -> Void

    var body: some View {
        let intent = item.sizeCorrectionIntent(input, locale: locale)
        VStack(alignment: .leading, spacing: 12) {
            Text(item.name)
                .font(.headline)
            LabeledContent(String(localized: "Diagonal (inches)")) {
                TextField(String(localized: "Screen Size"), text: $input)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                    .accessibilityIdentifier("studio_screen_size_field")
            }
            Text(String(localized: "This size affects recommendations for this connection only. Saving it keeps the current display mode."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(String(localized: "Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Save")) {
                    guard let intent else { return }
                    dismiss()
                    submit(intent)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(intent == nil)
                .accessibilityIdentifier("studio_screen_size_save")
            }
        }
        .onAppear {
            if let inches = item.diagonalInches {
                input = inches.formatted(.number.locale(locale))
            }
        }
        .padding(24)
        .frame(width: 340)
    }
}

@MainActor
struct StudioQRLightboxSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var defaultFocusTarget: Bool
    let displayName: String
    let address: String
    let copy: () -> Void

    var body: some View {
        let tokens = theme.palette(for: colorScheme)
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

            VStack(spacing: 8) {
                Text(address)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(tokens.inkPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text(String(localized: "Anyone on this network with the link can view this display."))
                    .font(.callout)
                    .foregroundStyle(tokens.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button(String(localized: "Copy")) {
                    copy()
                    dismiss()
                }
                .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens))
                .accessibilityIdentifier("studio_qr_copy_button")
                Button(String(localized: "Done")) { dismiss() }
                    .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("studio_qr_done_button")
            }
        }
        .padding(24)
        .frame(width: 360)
        .background(.ultraThinMaterial)
        .background(tokens.windowVeil)
        .focusable()
        .focused($defaultFocusTarget)
        .focusEffectDisabled()
        .defaultFocus($defaultFocusTarget, true)
    }
}
