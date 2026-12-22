import SwiftUI
import VoidDisplayDesignSystem

struct StudioCreateDeckView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayTheme) private var theme

    @Binding var draft: StudioCreateDraft
    let state: DisplayDraftEvaluation
    let isCreating: Bool
    let onCancel: () -> Void
    let onCreate: (_ enableImmediately: Bool) -> Void

    var body: some View {
        let tokens = theme.palette(for: colorScheme)
        StudioEditorLayout(
            title: String(localized: "New Virtual Display"), name: draft.name,
            target: draft.rendering.targetPixels, state: state, isSaving: isCreating,
            formID: "virtual_display_create_form", cancelID: "virtual_display_create_cancel_button",
            onCancel: onCancel
        ) {
            StudioPresetPicker(draft: $draft)
            StudioPanelFields(
                name: Binding(get: { draft.name }, set: {
                    draft.name = $0
                    draft.nameEdited = true
                }),
                inches: $draft.inches, target: $draft.rendering.targetPixels,
                state: state, serial: nil, apply: selectMode
            )
            StudioFieldGroup {
                HStack(spacing: 8) {
                    Text(String(localized: "Workspace"))
                    StudioDimensions(
                        width: $draft.width, height: $draft.height,
                        widthID: "studio_create_width_field", heightID: "studio_create_height_field"
                    )
                    Spacer(minLength: 4)
                    Toggle("HiDPI", isOn: draft.rendering.automaticHiDPI ? .constant(state.effectiveHiDPI) : $draft.enableHiDPI)
                        .disabled(draft.rendering.automaticHiDPI)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityIdentifier("studio_create_hidpi_toggle")
                }
                HStack(spacing: 8) {
                    Text(String(localized: "Refresh Rate"))
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        ForEach([30.0, 60.0, 120.0], id: \.self) { hz in
                            let active = draft.refreshRateHz == hz
                            Button {
                                draft.refreshRateHz = hz
                            } label: {
                                Text(hz.formatted())
                                    .monospacedDigit()
                                    .frame(width: 44, height: 21)
                                    .contentShape(.rect)
                                    .background(active ? tokens.railThumbFill : .clear, in: .rect(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: "\(hz.formatted()) Hz"))
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                    .padding(2)
                    .background(tokens.softButtonFill, in: .rect(cornerRadius: 8))
                    rateField($draft.refreshRateHz)
                        .accessibilityIdentifier("studio_create_hz_field")
                    Text("Hz")
                }
                Divider()
                StudioRenderingControls(rendering: $draft.rendering, portrait: draft.isPortrait) {
                    draft.transpose()
                }
            }
        } actions: {
            Toggle(String(localized: "Auto-Restore on Login"), isOn: $draft.restoreOnLogin)
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("studio_create_restore_on_login")
            Button(String(localized: "Create Only")) { onCreate(false) }
                .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens))
                .disabled(state.validationMessage != nil)
                .accessibilityIdentifier("studio_create_only_button")
            Button(String(localized: "Create & Enable")) { onCreate(true) }
                .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens))
                .disabled(state.validationMessage != nil)
                .accessibilityIdentifier("studio_create_enable_button")
        }
    }

    private func selectMode(_ mode: DisplayMode) {
        draft.width = mode.width
        draft.height = mode.height
        draft.refreshRateHz = mode.refreshRate
        draft.enableHiDPI = mode.enableHiDPI
    }
}

private struct StudioPresetPicker: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayTheme) private var theme
    @Binding var draft: StudioCreateDraft

    var body: some View {
        let tokens = theme.palette(for: colorScheme)
        HStack(spacing: 7) {
            ForEach(StudioDevicePreset.all) { preset in
                let selected = draft.selectedPresetID == preset.id
                let portrait = draft.isPortrait
                let resolution = portrait ? "\(preset.height)×\(preset.width)" : "\(preset.width)×\(preset.height)"
                Button {
                    draft.applyPreset(preset)
                } label: {
                    VStack(spacing: 4) {
                        HStack(spacing: 4) {
                            Image(systemName: preset.isCustom ? "slider.horizontal.3" : portrait ? "rectangle.portrait" : "rectangle")
                                .font(.caption)
                                .foregroundStyle(selected ? tokens.accent : tokens.inkSecondary)
                            Text(preset.shortLabel)
                                .font(.callout.weight(.semibold))
                        }
                        Text(preset.isCustom ? String(localized: "Manual") : resolution)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(tokens.inkSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(selected ? tokens.accentSoft : tokens.tileIdleFill, in: .rect(cornerRadius: 11))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11)
                            .strokeBorder(selected ? tokens.accent : tokens.tileIdleBorder, lineWidth: selected ? 1.5 : 1)
                    )
                    .contentShape(.rect(cornerRadius: 11))
                }
                .buttonStyle(StudioPressScaleButtonStyle())
                .accessibilityLabel(Text(preset.isCustom ? preset.shortLabel : "\(preset.shortLabel) · \(resolution)"))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("studio_create_preset_\(preset.id)")
            }
        }
    }
}

struct StudioEditDeckView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayTheme) private var theme
    @Binding var draft: StudioEditDraft
    let state: DisplayDraftEvaluation
    let isRunning: Bool
    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: (_ applyImmediately: Bool) -> Void

    var body: some View {
        let tokens = theme.palette(for: colorScheme)
        StudioEditorLayout(
            title: String(localized: "Full Specifications"), name: draft.name,
            target: draft.rendering.targetPixels, state: state, isSaving: isSaving,
            formID: "edit_virtual_display_form", cancelID: "virtual_display_edit_cancel_button",
            onCancel: onCancel
        ) {
            StudioPanelFields(
                name: $draft.name, inches: $draft.inches, target: $draft.rendering.targetPixels,
                state: state, serial: $draft.serialNumber, apply: selectMode
            )
            StudioFieldGroup {
                StudioRenderingControls(rendering: $draft.rendering, portrait: draft.originalSize.height > draft.originalSize.width) {
                    draft.transpose()
                }
                Divider()
                HStack {
                    Text(String(localized: "Resolution Modes")).fontWeight(.medium)
                    Spacer()
                    Text(String(format: String(localized: "%lld modes"), Int64(draft.modes.count)))
                        .foregroundStyle(tokens.inkSecondary)
                }
                ForEach(Array(state.effectiveModes.enumerated()), id: \.offset) { index, mode in
                    modeRow(index: index, mode: mode, tokens: tokens)
                }
                Divider()
                addModeRow(tokens: tokens)
                if let message = state.addModeMessage {
                    Label(message, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(tokens.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("studio_add_mode_hint")
                }
            }
        } actions: {
            if isRunning {
                Text(String(localized: "Save Only takes effect next time this display is enabled"))
                    .font(.caption)
                    .foregroundStyle(tokens.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(isRunning ? String(localized: "Save Only") : String(localized: "Save")) {
                onSave(false)
            }
            .buttonStyle(StudioPillButtonStyle(variant: isRunning ? .elevated : .primaryInk, tokens: tokens))
            .fixedSize()
            .disabled(state.validationMessage != nil)
            .accessibilityIdentifier("virtual_display_edit_save_only_button")
            if isRunning {
                Button(String(localized: "Save & Apply")) { onSave(true) }
                    .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens))
                    .fixedSize()
                    .disabled(state.validationMessage != nil)
                    .accessibilityIdentifier("virtual_display_edit_save_and_rebuild_button")
            }
        }
    }

    private func selectMode(_ mode: DisplayMode) {
        draft.addWidth = mode.width
        draft.addHeight = mode.height
        draft.addRefreshRateHz = mode.refreshRate
        draft.addEnableHiDPI = mode.enableHiDPI
    }

    private func modeRow(index: Int, mode: DisplayMode, tokens: DisplayPalette) -> some View {
        HStack {
            Text(mode.displayString)
                .monospacedDigit()
            Spacer()
            Toggle(
                mode.enableHiDPI ? "HiDPI 2×" : "1×",
                isOn: draft.rendering.automaticHiDPI
                    ? .constant(mode.enableHiDPI) : Binding(
                        get: { mode.enableHiDPI },
                        set: { enabled in
                            guard draft.modes.indices.contains(index), draft.modes[index] == mode else { return }
                            draft.modes[index].enableHiDPI = enabled
                        }
                    )
            )
            .disabled(draft.rendering.automaticHiDPI)
            .toggleStyle(.button)
            .controlSize(.small)
            .accessibilityLabel(Text("HiDPI · \(mode.displayString)"))
            .accessibilityIdentifier(
                index == 0 ? "virtual_display_edit_mode_hidpi_toggle" : "virtual_display_edit_mode_hidpi_toggle_\(index)"
            )
            if draft.modes.count > 1 {
                Button(role: .destructive) {
                    guard draft.modes.indices.contains(index), draft.modes.count > 1 else { return }
                    draft.modes.remove(at: index)
                } label: {
                    Label(String(localized: "Remove mode \(mode.displayString)"), systemImage: "minus.circle")
                        .labelStyle(.iconOnly)
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(tokens.dangerRed)
                .accessibilityIdentifier("studio_remove_mode_\(index)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tokens.railThumbFill, in: .rect(cornerRadius: 9))
    }

    private func addModeRow(tokens: DisplayPalette) -> some View {
        HStack(spacing: 6) {
            StudioDimensions(
                width: $draft.addWidth, height: $draft.addHeight,
                widthID: "studio_edit_add_width", heightID: "studio_edit_add_height"
            )
            Text(verbatim: "@").foregroundStyle(tokens.inkSecondary)
            rateField($draft.addRefreshRateHz)
                .accessibilityIdentifier("studio_edit_add_hz")
            Text("Hz")
            if !draft.rendering.automaticHiDPI {
                Toggle("HiDPI", isOn: $draft.addEnableHiDPI)
                    .toggleStyle(.button)
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
            Button(String(localized: "+ Add Mode")) {
                draft.modes.append(draft.newMode)
            }
            .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true, useGlass: false))
            .disabled(!state.canAddMode)
            .accessibilityIdentifier("studio_edit_add_mode_button")
        }
    }
}

private struct StudioPanelFields: View {
    @Binding var name: String
    @Binding var inches: Double
    @Binding var target: DisplayTargetPixels?
    let state: DisplayDraftEvaluation
    let serial: Binding<Int>?
    let apply: (DisplayMode) -> Void

    var body: some View {
        StudioFieldGroup {
            HStack(spacing: 8) {
                Text(String(localized: "Name"))
                TextField(String(localized: "Display Name"), text: $name)
                    .accessibilityIdentifier(serial == nil ? "studio_create_name_field" : "studio_edit_name_field")
                if let serial {
                    Text(String(localized: "Serial Number"))
                    TextField("—", value: serial.numericInput, format: .number.grouping(.never))
                        .monospacedDigit()
                        .frame(width: 100)
                        .accessibilityLabel(Text("Serial Number"))
                        .accessibilityIdentifier("studio_edit_serial_field")
                }
            }

            HStack(spacing: 6) {
                Text(String(localized: "Screen Size"))
                TextField("—", value: $inches.numericInput, format: .number.grouping(.never).precision(.fractionLength(0 ... 1)))
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
                    .frame(width: 54)
                    .accessibilityLabel(Text("Screen Size"))
                    .accessibilityIdentifier(serial == nil ? "studio_create_inches_field" : "studio_edit_inches_field")
                Text(verbatim: "″")
                if let size = state.physicalSizeMillimeters {
                    Text(verbatim: "\(size.width) × \(size.height) mm")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(String(localized: "Target Pixels"))
                field(\.width, title: String(localized: "Panel width"), id: "studio_target_width")
                Text(verbatim: "×")
                field(\.height, title: String(localized: "Panel height"), id: "studio_target_height")
            }
            HStack(spacing: 4) {
                if let reason = state.unavailableReason {
                    Text(reason)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(serial == nil ? String(localized: "Choose a workspace or enter your own size.")
                         : String(localized: "Choose a workspace, then add the mode below."))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Menu(String(localized: "Recommended Workspaces")) {
                        ForEach(state.suggestions, id: \.self) { mode in
                            Button(mode.displayString) { apply(mode) }
                                .accessibilityIdentifier("studio_workspace_option_\(mode.width)_\(mode.height)")
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityIdentifier("studio_recommended_workspaces")
                }
            }
        }
    }

    private func field(
        _ keyPath: WritableKeyPath<DisplayTargetPixels, Int> & Sendable, title: String, id: String
    ) -> some View {
        let value = Binding<Int?>(
            get: { target.map { $0[keyPath: keyPath] }.flatMap { $0 == 0 ? nil : $0 } },
            set: { next in
                var pixels = target ?? .init(width: 0, height: 0)
                pixels[keyPath: keyPath] = next ?? 0
                target = pixels.width == 0 && pixels.height == 0 ? nil : pixels
            }
        )
        return TextField("—", value: value, format: .number.grouping(.never))
            .multilineTextAlignment(.center)
            .monospacedDigit()
            .frame(width: 58)
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier(id)
    }
}

private struct StudioRenderingControls: View {
    @Binding var rendering: DisplayRendering
    let portrait: Bool
    let transpose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: transpose) {
                Label(
                    portrait ? String(localized: "Portrait") : String(localized: "Landscape"),
                    systemImage: "rotate.right"
                )
            }
            .help(String(localized: "Swap the width and height of all modes."))
            .accessibilityIdentifier("studio_orientation_button")
            Spacer(minLength: 0)
            Picker(String(localized: "Color"), selection: $rendering.colorMode) {
                Text(verbatim: "sRGB").tag(DisplayColorMode.sRGB)
                Text(verbatim: "Display P3").tag(DisplayColorMode.displayP3)
                Text(verbatim: "HDR").tag(DisplayColorMode.hdr)
                Text(String(localized: "Reference HDR")).tag(DisplayColorMode.referenceHDR)
            }
            .frame(maxWidth: 182)
            .help(String(localized: "HDR sharing requires HEVC Main 10 playback and an HDR screen."))
            .accessibilityIdentifier("studio_color_mode_picker")
            Spacer(minLength: 0)
            Toggle(String(localized: "Auto HiDPI"), isOn: $rendering.automaticHiDPI)
                .toggleStyle(.switch)
                .help(String(localized: "Use 2× above 160 PPI when the mode fits within 8192 pixels per side."))
                .accessibilityLabel(Text("Auto HiDPI"))
                .accessibilityIdentifier("studio_automatic_hidpi_toggle")
        }
        .controlSize(.small)
    }
}

private struct StudioDimensions: View {
    @Binding var width: Int
    @Binding var height: Int
    let widthID: String
    let heightID: String

    var body: some View {
        HStack(spacing: 5) {
            TextField("—", value: $width.numericInput, format: .number.grouping(.never))
                .frame(width: 58)
                .accessibilityLabel(Text("Workspace width"))
                .accessibilityIdentifier(widthID)
            Text(verbatim: "×")
            TextField("—", value: $height.numericInput, format: .number.grouping(.never))
                .frame(width: 58)
                .accessibilityLabel(Text("Workspace height"))
                .accessibilityIdentifier(heightID)
        }
        .multilineTextAlignment(.center)
        .monospacedDigit()
    }
}

private func rateField(_ value: Binding<Double>) -> some View {
    TextField("—", value: value.numericInput, format: .number.grouping(.never))
        .multilineTextAlignment(.center)
        .monospacedDigit()
        .frame(width: 66)
        .accessibilityLabel(Text("Refresh Rate"))
}

private extension Binding where Value: Numeric & Sendable {
    // Optional format bindings report cleared input. All required quantities here are positive.
    var numericInput: Binding<Value?> {
        Binding<Value?>(
            get: { wrappedValue == .zero ? nil : wrappedValue },
            set: { wrappedValue = $0 ?? .zero }
        )
    }
}
