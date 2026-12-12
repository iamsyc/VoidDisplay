import VoidDisplayCapabilities
import SwiftUI
import VoidDisplayDesignSystem
import VoidDisplayVirtualDisplay

private struct StudioRenderingControls: View {
    @Binding var rendering: VirtualDisplayRendering
    let portrait: Bool
    let transpose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: transpose) {
                Label(
                    portrait ? String(localized: "Portrait") : String(localized: "Landscape"),
                    systemImage: portrait ? "rectangle.portrait" : "rectangle"
                )
            }
            .help(String(localized: "Swap the width and height of all modes."))
            .accessibilityIdentifier("studio_orientation_button")

            Spacer(minLength: 0)

            Picker(String(localized: "Color"), selection: $rendering.colorMode) {
                Text(verbatim: "sRGB").tag(VirtualDisplayColorMode.sRGB)
                Text(verbatim: "Display P3").tag(VirtualDisplayColorMode.displayP3)
                Text(verbatim: "HDR").tag(VirtualDisplayColorMode.hdr)
                Text(String(localized: "Reference HDR")).tag(VirtualDisplayColorMode.referenceHDR)
            }
            .frame(maxWidth: 182)
            .help(String(localized: "HDR sharing requires HEVC Main 10 playback and an HDR screen."))
            .accessibilityIdentifier("studio_color_mode_picker")

            Spacer(minLength: 0)

            Toggle(String(localized: "Auto HiDPI"), isOn: $rendering.automaticHiDPI)
                .toggleStyle(.switch)
                .help(String(localized: "Use 2× above 160 PPI when the mode fits within 8192 pixels per side."))
                .accessibilityIdentifier("studio_automatic_hidpi_toggle")
        }
        .font(.system(size: 12))
        .controlSize(.small)
    }
}

@MainActor
package struct StudioCreateDeckView: View {
    @Environment(\.colorScheme) private var colorScheme

    @Binding package var draft: StudioCreateDraft
    package let isCreating: Bool
    package let onCancel: () -> Void
    package let onCreate: (_ enableImmediately: Bool) -> Void

    package var body: some View {
        let tokens = StudioMaterialTokens.resolve(for: colorScheme)
        let mm = draft.physicalSizeMillimeters

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "New Virtual Display"))
                    .font(.system(size: 17, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(tokens.inkPrimary)
                Spacer()
                Button(String(localized: "Cancel"), action: onCancel)
                    .buttonStyle(StudioPillButtonStyle(variant: .soft, tokens: tokens, compact: true))
                    .accessibilityIdentifier("virtual_display_create_cancel_button")
            }

            // 6 Device Inch Tiles
            HStack(spacing: 7) {
                ForEach(StudioDevicePreset.all) { preset in
                    let isSelected = draft.presetID == preset.id
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            draft.applyPreset(preset)
                        }
                    } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .fill(isSelected ? tokens.accentSoft : .clear)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                        .stroke(isSelected ? tokens.accent : tokens.inkTertiary.opacity(0.65), lineWidth: 1.2)
                                )
                                .frame(
                                    width: preset.isCustom ? 26 : (preset.width == 1440 || preset.width == 1728 ? 20 : 24),
                                    height: 13
                                )

                            VStack(spacing: 1) {
                                Text(preset.shortLabel)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(tokens.inkPrimary)
                                Text(preset.isCustom ? String(localized: "Custom") : "\(preset.width)")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(tokens.inkTertiary)
                            }
                        }
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity)
                        .background(
                            isSelected
                                ? AnyShapeStyle(LinearGradient(colors: [tokens.tileActiveTop, tokens.tileActiveBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                                : AnyShapeStyle(tokens.tileIdleFill),
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(isSelected ? tokens.tileActiveBorder : tokens.tileIdleBorder, lineWidth: 1)
                        )
                        .shadow(color: isSelected ? tokens.tileActiveShadow : .clear, radius: isSelected ? 8 : 0, y: isSelected ? 4 : 0)
                    }
                    .buttonStyle(StudioPressScaleButtonStyle())
                    .focusEffectDisabled()
                    .accessibilityIdentifier("studio_create_preset_\(preset.id)")
                }
            }

            // Row 1: Editable Display Name + Physical Inches with Live mm
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text(String(localized: "Name"))
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.inkTertiary)
                    TextField(
                        String(localized: "Display Name"),
                        text: Binding(
                            get: { draft.name },
                            set: { newValue in
                                draft.name = newValue
                                draft.nameEdited = true
                            }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimary)
                    .accessibilityIdentifier("studio_create_name_field")
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 5) {
                    Text(String(localized: "Screen Size"))
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.inkTertiary)
                    satinNumberField(
                        value: $draft.inches,
                        format: .number.precision(.fractionLength(0 ... 1)),
                        width: 48,
                        tokens: tokens
                    )
                    .accessibilityIdentifier("studio_create_inches_field")
                    Text("\"")
                        .font(.system(size: 11.5))
                        .foregroundStyle(tokens.inkSecondary)
                    Text("(\(mm.width)×\(mm.height)mm)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(tokens.inkTertiary)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(tokens.tileIdleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tokens.tileIdleBorder, lineWidth: 1))

            // Row 2: Direct W × H + 30/60/120 + Custom Hz + Real HiDPI Switch
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    satinNumberField(value: $draft.width, format: .number.grouping(.never), width: 58, tokens: tokens)
                        .accessibilityIdentifier("studio_create_width_field")
                    Text("×")
                        .foregroundStyle(tokens.inkTertiary)
                    satinNumberField(value: $draft.height, format: .number.grouping(.never), width: 58, tokens: tokens)
                        .accessibilityIdentifier("studio_create_height_field")
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    HStack(spacing: 2) {
                        ForEach([30, 60, 120], id: \.self) { hz in
                            Button("\(hz)") {
                                draft.refreshRateHz = hz
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(draft.refreshRateHz == hz ? tokens.inkPrimary : tokens.inkSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(
                                draft.refreshRateHz == hz ? tokens.railThumbFill : .clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .shadow(color: draft.refreshRateHz == hz ? tokens.railThumbShadow : .clear, radius: 3, y: 1)
                        }
                    }
                    .padding(2)
                    .background(tokens.softButtonFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    satinNumberField(value: $draft.refreshRateHz, format: .number.grouping(.never), width: 42, tokens: tokens)
                        .accessibilityIdentifier("studio_create_hz_field")
                    Text("Hz")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.inkTertiary)
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Text("HiDPI")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(tokens.inkPrimary)
                    Toggle("HiDPI", isOn: draft.rendering.automaticHiDPI ? .constant(draft.effectiveHiDPI) : $draft.enableHiDPI)
                        .disabled(draft.rendering.automaticHiDPI)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityIdentifier("studio_create_hidpi_toggle")
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(tokens.tileIdleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tokens.tileIdleBorder, lineWidth: 1))

            StudioRenderingControls(rendering: $draft.rendering, portrait: draft.height > draft.width) {
                draft.transpose()
            }

            // Footer: Render Readout + Create Only / Create & Enable
            HStack {
                Text(
                    draft.effectiveHiDPI
                        ? String(format: String(localized: "Render %@ (2×)"), draft.renderResolutionText)
                        : String(format: String(localized: "Native %@ (1×)"), draft.renderResolutionText)
                )
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(tokens.inkTertiary)

                Spacer()

                HStack(spacing: 8) {
                    Button(String(localized: "Create Only")) {
                        onCreate(false)
                    }
                    .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens))
                    .disabled(isCreating)
                    .accessibilityIdentifier("studio_create_only_button")

                    Button(String(localized: "Create & Enable")) {
                        onCreate(true)
                    }
                    .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens))
                    .disabled(isCreating)
                    .accessibilityIdentifier("studio_create_enable_button")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("virtual_display_create_form")
    }
}

@MainActor
package struct StudioEditDeckView: View {
    @Environment(\.colorScheme) private var colorScheme

    @Binding package var draft: StudioEditDraft
    package let isRunning: Bool
    package let isSaving: Bool
    package let onCancel: () -> Void
    package let onSave: (_ applyImmediately: Bool) -> Void

    package var body: some View {
        let tokens = StudioMaterialTokens.resolve(for: colorScheme)
        let mm = draft.physicalSizeMillimeters

        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(String(localized: "Full Specifications"))
                    .font(.system(size: 17, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(tokens.inkPrimary)
                Spacer()
                Button(String(localized: "Cancel"), action: onCancel)
                    .buttonStyle(StudioPillButtonStyle(variant: .soft, tokens: tokens, compact: true))
                    .accessibilityIdentifier("virtual_display_edit_cancel_button")
            }

            // Name + Physical Inches + EDID Serial Number
            HStack(spacing: 10) {
                TextField(String(localized: "Display Name"), text: $draft.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimary)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("studio_edit_name_field")

                HStack(spacing: 4) {
                    Text(String(localized: "Screen Size"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.inkTertiary)
                    satinNumberField(
                        value: $draft.inches,
                        format: .number.precision(.fractionLength(0 ... 1)),
                        width: 46,
                        tokens: tokens
                    )
                    Text("\" (\(mm.width)×\(mm.height)mm)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(tokens.inkTertiary)
                }

                HStack(spacing: 4) {
                    Text(String(localized: "Serial Number"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.inkTertiary)
                    satinNumberField(value: $draft.serialNumber, format: .number.grouping(.never), width: 46, tokens: tokens)
                        .accessibilityIdentifier("studio_edit_serial_field")
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(tokens.tileIdleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tokens.tileIdleBorder, lineWidth: 1))

            StudioRenderingControls(rendering: $draft.rendering, portrait: mm.height > mm.width) {
                draft.transpose()
            }

            // Multi-Resolution Modes List + Inline Add Mode
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(String(localized: "Registered Resolution Modes"))
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.inkTertiary)
                    Spacer()
                    Text(String(format: String(localized: "%lld modes"), Int64(draft.modes.count)))
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.inkTertiary)
                }

                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(Array(draft.effectiveModes.enumerated()), id: \.offset) { index, mode in
                            HStack {
                                Text("\(mode.width) × \(mode.height) · \(Int(mode.refreshRate.rounded()))Hz")
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(tokens.inkPrimary)
                                Spacer()
                                Toggle(
                                    mode.enableHiDPI ? "HiDPI 2×" : "1×",
                                    isOn: draft.rendering.automaticHiDPI
                                        ? .constant(mode.enableHiDPI) : $draft.modes[index].enableHiDPI
                                )
                                .disabled(draft.rendering.automaticHiDPI)
                                .toggleStyle(.button)
                                .controlSize(.mini)
                                .accessibilityIdentifier(
                                    index == 0
                                        ? "virtual_display_edit_mode_hidpi_toggle"
                                        : "virtual_display_edit_mode_hidpi_toggle_\(index)"
                                )

                                if draft.modes.count > 1 {
                                    Button {
                                        draft.modes.remove(at: index)
                                    } label: {
                                        Image(systemName: "minus")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(tokens.dangerRed)
                                            .frame(width: 20, height: 20)
                                            .background(tokens.dangerRedSoft, in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(tokens.railThumbFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tokens.railThumbStroke, lineWidth: 0.6))
                        }
                    }
                }
                .frame(maxHeight: 96)

                Divider()

                HStack(spacing: 6) {
                    satinNumberField(value: $draft.addWidth, format: .number.grouping(.never), width: 54, tokens: tokens)
                    Text("×").foregroundStyle(tokens.inkTertiary)
                    satinNumberField(value: $draft.addHeight, format: .number.grouping(.never), width: 54, tokens: tokens)
                    Text("@").foregroundStyle(tokens.inkTertiary)
                    satinNumberField(value: $draft.addRefreshRateHz, format: .number.grouping(.never), width: 42, tokens: tokens)
                    Text("Hz").font(.system(size: 11)).foregroundStyle(tokens.inkTertiary)

                    if !draft.rendering.automaticHiDPI {
                        Button(draft.addEnableHiDPI ? "HiDPI 2×" : "1×") {
                            draft.addEnableHiDPI.toggle()
                        }
                        .buttonStyle(StudioPillButtonStyle(variant: .soft, tokens: tokens, compact: true))
                    }

                    Spacer()

                    Button(String(localized: "+ Add Mode")) {
                        draft.modes.append(draft.newMode)
                    }
                    .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true))
                    .disabled(!draft.canAddMode)
                    .accessibilityIdentifier("studio_edit_add_mode_button")
                }
            }
            .padding(12)
            .background(tokens.tileIdleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tokens.tileIdleBorder, lineWidth: 1))

            // Smart Footer: Save Only vs Save & Apply Immediately
            HStack {
                Text(isRunning ? String(localized: "Save Only takes effect next time this display is enabled") : String(localized: "Save configuration"))
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.inkTertiary)

                Spacer()

                HStack(spacing: 8) {
                    Button(isRunning ? String(localized: "Save Only") : String(localized: "Save")) {
                        onSave(false)
                    }
                    .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens))
                    .disabled(isSaving || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.modes.isEmpty)
                    .accessibilityIdentifier("virtual_display_edit_save_only_button")

                    if isRunning {
                        Button(String(localized: "Save & Apply")) {
                            onSave(true)
                        }
                        .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens))
                        .disabled(isSaving || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.modes.isEmpty)
                        .accessibilityIdentifier("virtual_display_edit_save_and_rebuild_button")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edit_virtual_display_form")
    }
}

private func satinNumberField<Value, Format: ParseableFormatStyle>(
    value: Binding<Value>,
    format: Format,
    width: CGFloat,
    tokens: StudioMaterialTokens
) -> some View where Format.FormatInput == Value, Format.FormatOutput == String {
    TextField("", value: value, format: format)
        .textFieldStyle(.plain)
        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
        .foregroundStyle(tokens.inkPrimary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(width: width)
        .background(tokens.railThumbFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tokens.railThumbStroke, lineWidth: 0.7)
        )
        .shadow(color: tokens.railThumbShadow.opacity(0.6), radius: 3, y: 1)
}
