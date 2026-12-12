import SwiftUI
import VoidDisplayDesignSystem
import VoidDisplayVirtualDisplay

@MainActor
package struct StudioDeckActions {
    package let onTogglePrimary: (StudioDisplayItem) -> Void
    package let onSetAsMain: (StudioDisplayItem) -> Void
    package let onTogglePreview: (StudioDisplayItem) -> Void
    package let onToggleShare: (StudioDisplayItem) -> Void
    package let onSelectExternalScale: (StudioDisplayItem, ExternalHiDPILogicalScale) -> Void
    package let onSelectRegisteredMode: (StudioDisplayItem, Int) -> Void
    package let onToggleRememberOnReconnect: (StudioDisplayItem, Bool) -> Void
    package let onToggleAutoRestore: (StudioDisplayItem, Bool) -> Void
    package let onOpenFullEdit: (StudioDisplayItem) -> Void
    package let onRequestDelete: (StudioDisplayItem) -> Void
    package let onOpenCreate: () -> Void
    package let onRefreshLANAddress: () -> Void
    package let onRotateShareToken: (StudioDisplayItem) -> Void
    package let onCopyShareAddress: (String) -> Void
    package let onOpenShareAddressInBrowser: (String) -> Void
    package let onOpenPrivacySettings: () -> Void
    package let onRecheckPermission: () -> Void
}

@MainActor
package struct StudioDeckView: View {
    @Environment(\.colorScheme) private var colorScheme

    package let item: StudioDisplayItem?
    package let showPermissionStrip: Bool
    package let actions: StudioDeckActions

    @State var showResolutionPopover = false
    @State private var qrLightboxItem: StudioDisplayItem?
    @State private var isHoveringMoreMenu = false
    @State private var justCopiedAddress = false

    package var body: some View {
        let tokens = StudioMaterialTokens.resolve(for: colorScheme)

        Group {
            if let item {
                VStack(alignment: .leading, spacing: 14) {
                    headerRow(item: item, tokens: tokens)
                    bentoDeck(item: item, tokens: tokens)

                    if let rebuildFailure = item.rebuildFailureMessage {
                        Text(rebuildFailure)
                            .font(.system(size: 11.5))
                            .foregroundStyle(tokens.dangerRed)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(tokens.dangerRedSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if showPermissionStrip {
                        permissionStrip(tokens: tokens)
                    }

                    if item.isSharing && item.isEnabled, let address = item.shareAddress {
                        inlineShareBar(item: item, address: address, tokens: tokens)
                    }
                }
                .onChange(of: item.id) { _, _ in
                    showResolutionPopover = false
                }
                .sheet(item: $qrLightboxItem) { target in
                    if let address = target.shareAddress {
                        StudioQRLightboxSheet(displayName: target.name, address: address)
                    }
                }
            } else {
                emptyDeck(tokens: tokens)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_display_deck")
    }

    private func headerRow(item: StudioDisplayItem, tokens: StudioMaterialTokens) -> some View {
        HStack(spacing: 10) {
            Text(item.name)
                .font(.system(size: 18, weight: .semibold))
                .tracking(-0.35)
                .foregroundStyle(tokens.inkPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("studio_selected_display_title")

            if item.hasRecentApplySuccess {
                Text(String(localized: "Applied"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.sharingGreenInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(tokens.sharingGreenSoft, in: Capsule())
            }

            resolutionReadoutOrTrigger(item: item, tokens: tokens)

            Spacer(minLength: 4)

            if item.kind == .externalEnhanceable || item.kind.isVirtual {
                Menu {
                    moreMenuContent(item: item)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13.2, weight: .semibold))
                        .foregroundStyle(tokens.inkSecondary)
                        .frame(width: 30, height: 30)
                        .background(
                            isHoveringMoreMenu ? tokens.softButtonHoverFill : tokens.softButtonFill,
                            in: Circle()
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .focusEffectDisabled()
                .onHover { isHoveringMoreMenu = $0 }
                .help(String(localized: "More Settings"))
                .accessibilityIdentifier("home_virtual_display_more_button")
            }
        }
    }

    @ViewBuilder
    private func resolutionReadoutOrTrigger(item: StudioDisplayItem, tokens: StudioMaterialTokens) -> some View {
        switch item.kind {
        case .externalEnhanceable:
            Button {
                showResolutionPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(item.specSummaryText)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(showResolutionPopover ? tokens.accent : tokens.inkSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(showResolutionPopover ? tokens.accentSoft : tokens.softButtonFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .disabled(!item.isHiDPI)
            .opacity(item.isHiDPI ? 1 : 0.45)
            .popover(isPresented: $showResolutionPopover, arrowEdge: .bottom) {
                externalScalePopover(item: item, tokens: tokens)
            }

        case .virtual where item.hasMultipleRegisteredModes:
            Button {
                showResolutionPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(item.specSummaryText)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(showResolutionPopover ? tokens.accent : tokens.inkSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(showResolutionPopover ? tokens.accentSoft : tokens.softButtonFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityIdentifier("studio_registered_modes_trigger")
            .popover(isPresented: $showResolutionPopover, arrowEdge: .bottom) {
                registeredModesPopover(item: item, tokens: tokens)
            }

        default:
            Text(item.specSummaryText)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(tokens.inkTertiary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func bentoDeck(item: StudioDisplayItem, tokens: StudioMaterialTokens) -> some View {
        switch item.kind {
        case .externalEnhanceable:
            GeometryReader { proxy in
                let gap: CGFloat = 10
                let available = max(0, proxy.size.width - gap)
                let primaryWidth = (available * 1.38 / 2.38).rounded()
                let shareWidth = max(0, available - primaryWidth)

                HStack(spacing: gap) {
                    StudioBentoTileButton(
                        state: item.isHiDPI ? .active : .idle,
                        tokens: tokens,
                        action: { actions.onTogglePrimary(item) }
                    ) {
                        HStack {
                            medallion(systemImage: "sparkles", tone: item.isHiDPI ? .accent : .idle, tokens: tokens)
                            Spacer()
                            Text(item.isHiDPI ? String(localized: "Enabled") : String(localized: "Off"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(item.isHiDPI ? tokens.accent : tokens.inkSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(item.isHiDPI ? tokens.accentSoft : tokens.softButtonFill, in: Capsule())
                        }
                        Spacer(minLength: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "HiDPI Clarity Enhancement"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(tokens.inkPrimary)
                            Text(
                                item.isHiDPI
                                    ? String(format: String(localized: "2× · %@ · Reversible"), item.nativeResolutionText)
                                    : String(localized: "Enable 2× supersampled mirror enhancement")
                            )
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(tokens.inkSecondary)
                            .lineLimit(1)
                        }
                    }
                    .frame(width: primaryWidth)
                    .accessibilityIdentifier("studio_external_hidpi_tile")

                    shareTile(item: item, tokens: tokens)
                        .frame(width: shareWidth)
                }
            }
            .frame(height: 112)

        case .builtInRetina, .externalNativeRetina:
            GeometryReader { proxy in
                let gap: CGFloat = 10
                let available = max(0, proxy.size.width - gap)
                let infoWidth = (available * 1.38 / 2.38).rounded()
                let shareWidth = max(0, available - infoWidth)

                HStack(spacing: gap) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            medallion(systemImage: "checkmark", tone: .green, tokens: tokens)
                            Spacer()
                            if item.isPrimary {
                                Text(String(localized: "Primary"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tokens.accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(tokens.accentSoft, in: Capsule())
                            } else {
                                Button(String(localized: "Set Primary")) {
                                    actions.onSetAsMain(item)
                                }
                                .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true))
                                .focusEffectDisabled()
                                .accessibilityIdentifier("studio_quick_set_primary_button")
                            }
                        }
                        Spacer(minLength: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Native Retina Clarity"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(tokens.inkPrimary)
                            Text(String(localized: "Optimal display. Use Web Sharing on the right."))
                                .font(.system(size: 11.5))
                                .foregroundStyle(tokens.inkSecondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(14)
                    .frame(width: infoWidth, height: 112, alignment: .leading)
                    .background(tokens.tileIdleFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [tokens.tileSpecularHighlight, .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                ),
                                lineWidth: 0.8
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(tokens.tileIdleBorder, lineWidth: 1)
                    )

                    shareTile(item: item, tokens: tokens)
                        .frame(width: shareWidth)
                }
            }
            .frame(height: 112)

        case .virtual:
            GeometryReader { proxy in
                let gap: CGFloat = 10
                let available = max(0, proxy.size.width - gap * 2)
                let primaryWidth = (available * 1.28 / 3.28).rounded()
                let secondaryWidth = ((available - primaryWidth) / 2).rounded(.down)
                let shareWidth = max(0, available - primaryWidth - secondaryWidth)

                HStack(spacing: gap) {
                    StudioBentoTileButton(
                        state: item.isEnabled ? .active : .idle,
                        tokens: tokens,
                        action: { actions.onTogglePrimary(item) }
                    ) {
                        HStack(spacing: 6) {
                            medallion(systemImage: "power", tone: item.isEnabled ? .accent : .idle, tokens: tokens)
                            Spacer()
                            if item.isEnabled && item.isPrimary {
                                Text(String(localized: "Primary"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tokens.accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(tokens.accentSoft, in: Capsule())
                            } else if !item.isEnabled {
                                Text(String(localized: "Off"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tokens.inkSecondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(tokens.softButtonFill, in: Capsule())
                            }
                        }
                        Spacer(minLength: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.isEnabled ? String(localized: "Enabled") : String(localized: "Click to Enable"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(tokens.inkPrimary)
                            Text("\(item.isHiDPI ? "HiDPI 2×" : "1×") · \(item.nativeResolutionText)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(tokens.inkSecondary)
                                .lineLimit(1)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if item.isEnabled && !item.isPrimary {
                            Button(String(localized: "Set Primary")) {
                                actions.onSetAsMain(item)
                            }
                            .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true))
                            .padding(.top, 13)
                            .padding(.trailing, 13)
                            .accessibilityIdentifier("studio_quick_set_primary_button")
                        }
                    }
                    .frame(width: primaryWidth)
                    .accessibilityIdentifier("home_virtual_display_toggle_button")

                    StudioBentoTileButton(
                        state: item.isPreviewing && item.isEnabled ? .previewing : .idle,
                        tokens: tokens,
                        action: { actions.onTogglePreview(item) }
                    ) {
                        HStack {
                            medallion(
                                systemImage: "pip",
                                tone: (item.isPreviewing && item.isEnabled) ? .ink : .idle,
                                tokens: tokens
                            )
                            Spacer()
                            Circle()
                                .fill((item.isPreviewing && item.isEnabled) ? tokens.inkPrimary : Color.clear)
                                .frame(width: 7, height: 7)
                        }
                        Spacer(minLength: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.isPreviewing && item.isEnabled ? String(localized: "Previewing") : String(localized: "Floating Preview"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(tokens.inkPrimary)
                                .lineLimit(1)
                            Text(
                                item.isPreviewing && item.isEnabled
                                    ? String(localized: "Click to close")
                                    : (item.isEnabled ? String(localized: "Watch on this Mac") : String(localized: "Enable & preview"))
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.inkSecondary)
                            .lineLimit(1)
                        }
                    }
                    .opacity(item.isEnabled ? 1 : 0.78)
                    .frame(width: secondaryWidth)
                    .accessibilityIdentifier("home_open_preview_button")

                    shareTile(item: item, tokens: tokens)
                        .frame(width: shareWidth)
                }
            }
            .frame(height: 112)
        }
    }

    private func shareTile(item: StudioDisplayItem, tokens: StudioMaterialTokens) -> some View {
        let active = item.isSharing && item.isEnabled
        return StudioBentoTileButton(
            state: active ? .sharing : .idle,
            tokens: tokens,
            action: { actions.onToggleShare(item) }
        ) {
            HStack {
                medallion(systemImage: "dot.radiowaves.left.and.right", tone: active ? .green : .idle, tokens: tokens)
                Spacer()
                StudioPulsingDot(
                    color: active ? tokens.sharingGreen : .clear,
                    isPulsing: active,
                    size: 7
                )
            }
            Spacer(minLength: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(active ? String(localized: "Sharing") : String(localized: "Web Sharing"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimary)
                    .lineLimit(1)
                Text(
                    active
                        ? String(format: String(localized: "%lld watching"), Int64(item.viewerCount))
                        : (item.isEnabled ? String(localized: "View in browser") : String(localized: "Enable & share"))
                )
                .font(.system(size: 11))
                .foregroundStyle(active ? tokens.sharingGreenInk : tokens.inkSecondary)
                .lineLimit(1)
            }
        }
        .opacity(item.isEnabled ? 1 : 0.78)
        .accessibilityIdentifier("home_web_view_button")
    }

    private func permissionStrip(tokens: StudioMaterialTokens) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Screen Recording permission is required to capture video"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimary)
                Text(String(localized: "Core HiDPI needs zero permission. Only Floating Preview and Web Sharing request it on demand."))
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.inkSecondary)
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                Button(String(localized: "Open System Settings")) {
                    actions.onOpenPrivacySettings()
                }
                .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens, compact: true))
                .accessibilityIdentifier("home_open_privacy_settings_button")

                Button(String(localized: "Check Again")) {
                    actions.onRecheckPermission()
                }
                .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true))
                .accessibilityIdentifier("home_check_screen_recording_permission_button")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(tokens.warningAmberSoft, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(tokens.warningAmberBorder, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home_header_screen_recording_permission_status")
    }

    private func inlineShareBar(item: StudioDisplayItem, address: String, tokens: StudioMaterialTokens) -> some View {
        HStack(spacing: 10) {
            Button {
                qrLightboxItem = item
            } label: {
                LocalQRCodeView(content: address, size: 38)
            }
            .buttonStyle(StudioPressScaleButtonStyle())
            .focusEffectDisabled()
            .help(String(localized: "Enlarge QR code"))
            .accessibilityIdentifier("studio_share_qr_button")

            VStack(alignment: .leading, spacing: 2) {
                Text(address.replacingOccurrences(of: "http://", with: ""))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(tokens.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(String(format: String(localized: "%lld watching · Tap QR to enlarge"), Int64(item.viewerCount)))
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.inkSecondary)
            }
            Spacer(minLength: 4)

            HStack(spacing: 6) {
                StudioCircleIconButton(systemImage: "wifi", tokens: tokens, size: 28) {
                    actions.onRefreshLANAddress()
                }
                .help(String(localized: "Refresh LAN address"))
                .accessibilityIdentifier("studio_share_refresh_ip_button")

                StudioCircleIconButton(systemImage: "arrow.triangle.2.circlepath", tokens: tokens, size: 28) {
                    actions.onRotateShareToken(item)
                }
                .help(String(localized: "Rotate access link (revokes old link immediately)"))
                .accessibilityIdentifier("studio_share_rotate_token_button")

                Button(justCopiedAddress ? String(localized: "Copied") : String(localized: "Copy")) {
                    actions.onCopyShareAddress(address)
                    justCopiedAddress = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        justCopiedAddress = false
                    }
                }
                .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens, compact: true))
                .accessibilityIdentifier("home_copy_share_address_button")

                Button(String(localized: "Open")) {
                    actions.onOpenShareAddressInBrowser(address)
                }
                .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true))
                .accessibilityIdentifier("studio_share_open_local_button")
            }
        }
        .padding(11)
        .background(
            LinearGradient(colors: [tokens.tileShareTop, tokens.tileShareBottom], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(tokens.tileShareBorder, lineWidth: 1)
        )
        .shadow(color: tokens.tileShareShadow, radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_inline_share_bar")
    }

    private func emptyDeck(tokens: StudioMaterialTokens) -> some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                Text(String(localized: "No Virtual Displays Yet"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimary)
                Text(String(localized: "Create a HiDPI virtual display sized for your remote viewing device."))
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkSecondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                actions.onOpenCreate()
            } label: {
                Label(String(localized: "New Virtual Display"), systemImage: "plus")
            }
            .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens))
            .accessibilityIdentifier("studio_empty_create_button")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .background(tokens.tileIdleFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(tokens.tileIdleBorder, lineWidth: 1)
        )
    }

    private enum MedallionTone { case idle, accent, green, ink }

    private func medallion(systemImage: String, tone: MedallionTone, tokens: StudioMaterialTokens) -> some View {
        let bg: Color
        let fg: Color
        let glow: Color
        switch tone {
        case .idle:
            bg = tokens.medallionIdleFill
            fg = tokens.inkSecondary
            glow = .clear
        case .accent:
            bg = tokens.accent
            fg = .white
            glow = tokens.accentGlow
        case .green:
            bg = tokens.sharingGreen
            fg = .white
            glow = tokens.sharingGreenGlow
        case .ink:
            bg = tokens.ctaBackground
            fg = tokens.ctaForeground
            glow = Color.black.opacity(0.24)
        }
        return Image(systemName: systemImage)
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(fg)
            .frame(width: 36, height: 36)
            .background(bg, in: Circle())
            .shadow(color: glow, radius: glow == .clear ? 0 : 8, y: glow == .clear ? 0 : 4)
    }
}
