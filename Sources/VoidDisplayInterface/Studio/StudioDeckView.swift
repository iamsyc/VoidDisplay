import SwiftUI
import VoidDisplayDesignSystem

@MainActor
struct StudioDeckActions {
    let submit: (DisplayIntent) -> Void
    let onOpenFullEdit: (DisplayItem) -> Void
    let onRequestDelete: (DisplayItem) -> Void
    let onOpenCreate: () -> Void
    let onRecheckPermission: () -> Void
}

@MainActor
struct StudioDeckView: View {
    @Environment(\.displayTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    let item: DisplayItem?
    let shareAddress: String?
    let failureMessage: String?
    let showPermissionStrip: Bool
    let protectsLastDisplay: Bool
    let actions: StudioDeckActions

    @Binding var showResolutionPopover: Bool
    @State var sizeCorrection: DisplayItem?
    @State private var showsShareCode = false
    @State private var isHoveringMoreMenu = false

    var body: some View {
        let tokens = theme.palette(for: colorScheme)

        Group {
            if let item {
                VStack(alignment: .leading, spacing: 14) {
                    headerRow(item: item, tokens: tokens)
                    bentoDeck(item: item, tokens: tokens)
                        .disabled(item.isTransitionBusy)

                    if let message = failureMessage ?? item.rebuildFailureMessage {
                        failureNotice(message, tokens: tokens)
                    }

                    if item.needsPhysicalSize {
                        HStack {
                            Text(String(localized: "Enter the screen size to get workspace recommendations."))
                                .font(.callout)
                                .foregroundStyle(tokens.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button(String(localized: "Set Screen Size…")) { sizeCorrection = item }
                                .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true))
                                .disabled(item.isTransitionBusy)
                                .accessibilityIdentifier("studio_enter_screen_size")
                        }
                    } else if let reason = item.unavailableReason, failureMessage == nil, item.rebuildFailureMessage == nil {
                        failureNotice(reason, tokens: tokens)
                    }

                    if showPermissionStrip {
                        permissionStrip(tokens: tokens)
                    }

                    if item.isSharing, item.isEnabled {
                        if let shareAddress {
                            inlineShareBar(item: item, address: shareAddress, tokens: tokens)
                        } else if !item.isWebViewStarting && !item.isTransitionBusy {
                            HStack {
                                Label(String(localized: "No LAN IPv4 address available"), systemImage: "wifi.exclamationmark")
                                    .foregroundStyle(tokens.inkSecondary)
                                Spacer()
                                Button(String(localized: "Refresh LAN address")) { actions.submit(.refreshLANAddress) }
                                    .accessibilityIdentifier("studio_share_refresh_ip_button")
                            }
                            .font(.callout)
                        }
                    }
                }
                .onChange(of: isEnabled) { _, enabled in
                    if !enabled { dismissDetails() }
                }
                .sheet(item: $sizeCorrection) { target in
                    StudioScreenSizeSheet(item: target, submit: actions.submit)
                }
                .onChange(of: shareAddress) { _, address in
                    if address == nil { showsShareCode = false }
                }
                .sheet(isPresented: $showsShareCode) {
                    if let shareAddress {
                        StudioQRLightboxSheet(displayName: item.name, address: shareAddress) {
                            actions.submit(.copyLink(item.reference))
                        }
                    }
                }
            } else if let failureMessage {
                failureNotice(failureMessage, tokens: tokens)
            } else {
                emptyDeck(tokens: tokens)
            }
        }
        .onChange(of: item?.reference) { _, _ in dismissDetails() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_display_deck")
    }

    private func dismissDetails() {
        sizeCorrection = nil
        showResolutionPopover = false
        showsShareCode = false
    }

    private func failureNotice(_ message: String, tokens: DisplayPalette) -> some View {
        Text(message)
            .font(.system(size: 11.5))
            .foregroundStyle(tokens.dangerRed)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tokens.dangerRedSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityIdentifier("studio_display_failure")
    }

    private func headerRow(item: DisplayItem, tokens: DisplayPalette) -> some View {
        HStack(spacing: 10) {
            Text(item.name)
                .font(.system(size: 18, weight: .semibold))
                .tracking(-0.35)
                .foregroundStyle(tokens.inkPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(item.name)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(Text("Selected Display"))
                .accessibilityValue(Text(item.name))
                .accessibilityIdentifier("studio_selected_display_title")

            if protectsLastDisplay {
                Image(systemName: "checkmark.shield")
                    .foregroundStyle(tokens.inkSecondary)
                    .accessibilityLabel(Text("Headless Host · Last Display Protection"))
                    .help(String(localized: "Headless Host · Last Display Protection"))
                    .accessibilityIdentifier("studio_last_display_protection")
            }

            if item.primary.isPreferred {
                Image(systemName: "star.fill")
                    .foregroundStyle(tokens.accent)
                    .help(String(localized: "Preferred Primary Display"))
                    .accessibilityLabel(Text("Preferred Primary Display"))
                    .accessibilityIdentifier("studio_preferred_primary")
            }

            if item.hasPendingChanges {
                Text(String(localized: "Pending Changes"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.inkSecondary)
                    .accessibilityIdentifier("studio_pending_changes")
            } else if item.hasRecentApplySuccess {
                Text(String(localized: "Applied"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.sharingGreenInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(tokens.sharingGreenSoft, in: Capsule())
            }

            resolutionReadoutOrTrigger(item: item, tokens: tokens)
                .fixedSize()
                .help(item.measurementDescription)
                .accessibilityHint(item.measurementDescription)

            Spacer(minLength: 4)

            if item.canCorrectPhysicalSize || item.kind == .externalEnhanceable
                || item.kind.isVirtual || (item.primary.isCurrent && item.primary.canSelect) {
                Menu {
                    moreMenuContent(item: item)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13.2, weight: .semibold))
                        .foregroundStyle(tokens.inkSecondary)
                        .frame(width: 30, height: 30)
                        .studioGlassSurface(
                            in: Circle(),
                            variant: .regular,
                            tint: isHoveringMoreMenu ? tokens.softButtonHoverFill : nil,
                            interactive: true,
                            fallbackFill: isHoveringMoreMenu ? tokens.softButtonHoverFill : tokens.softButtonFill,
                            strokeColor: tokens.tileIdleBorder,
                            specularHighlight: tokens.tileSpecularHighlight
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .onHover { isHoveringMoreMenu = $0 }
                .help(item.virtualConfig == nil ? String(localized: "More Settings")
                      : String(localized: "More Settings") + " · " + String(localized: "Edit Full Specifications…") + " (E)")
                .accessibilityLabel(Text("More Settings"))
                .accessibilityIdentifier("home_virtual_display_more_button")
            }
        }
    }

    @ViewBuilder
    private func resolutionReadoutOrTrigger(item: DisplayItem, tokens: DisplayPalette) -> some View {
        let external = item.kind == .externalEnhanceable && !item.scales.isEmpty
        if external || (item.kind.isVirtual && item.hasMultipleRegisteredModes) {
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
                .studioGlassSurface(
                    in: Capsule(),
                    variant: .regular,
                    tint: showResolutionPopover ? tokens.accentSoft : nil,
                    interactive: true,
                    fallbackFill: showResolutionPopover ? tokens.accentSoft : tokens.softButtonFill,
                    strokeColor: showResolutionPopover ? tokens.accent.opacity(0.32) : tokens.tileIdleBorder,
                    specularHighlight: tokens.tileSpecularHighlight
                )
            }
            .buttonStyle(.plain)
            .disabled(!item.canChangeDisplay)
            .accessibilityIdentifier(external ? "studio_external_modes_trigger" : "studio_registered_modes_trigger")
            .popover(isPresented: $showResolutionPopover, arrowEdge: .bottom) {
                if external {
                    externalScalePopover(item: item, tokens: tokens)
                } else {
                    registeredModesPopover(item: item, tokens: tokens)
                }
            }
        } else {
            Text(item.specSummaryText)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(tokens.inkTertiary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func bentoDeck(item: DisplayItem, tokens: DisplayPalette) -> some View {
        switch item.kind {
        case .externalEnhanceable:
            let isVerified = item.isEnhancementVerified
            GeometryReader { proxy in
                let gap: CGFloat = 10
                let available = max(0, proxy.size.width - gap)
                let primaryWidth = (available * 1.38 / 2.38).rounded()
                let shareWidth = max(0, available - primaryWidth)

                StudioGlassContainer(spacing: gap) {
                    HStack(spacing: gap) {
                        StudioBentoTileButton(
                            state: isVerified ? .active : .idle,
                            tokens: tokens,
                            action: { if let action = item.powerIntent { actions.submit(action) } }
                        ) {
                            HStack {
                                medallion(systemImage: "sparkles", tone: isVerified ? .accent : .idle, tokens: tokens)
                                Spacer()
                                Text(item.enhancementStatus)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(isVerified ? tokens.accent : tokens.inkSecondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(isVerified ? tokens.accentSoft : tokens.softButtonFill, in: Capsule())
                            }
                            Spacer(minLength: 10)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "HiDPI Clarity Enhancement"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(tokens.inkPrimary)
                                Text(item.enhancementDescription)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(tokens.inkSecondary)
                                    .lineLimit(2)
                            }
                        }
                        .frame(width: primaryWidth)
                        .disabled(item.powerIntent == nil)
                        .accessibilityIdentifier("studio_external_hidpi_tile")

                        shareTile(item: item, tokens: tokens)
                            .frame(width: shareWidth)
                    }
                }
            }
            .frame(height: 112)

        case .builtInRetina, .externalNativeRetina:
            GeometryReader { proxy in
                let gap: CGFloat = 10
                let available = max(0, proxy.size.width - gap)
                let infoWidth = (available * 1.38 / 2.38).rounded()
                let shareWidth = max(0, available - infoWidth)

                StudioGlassContainer(spacing: gap) {
                    HStack(spacing: gap) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                medallion(systemImage: "checkmark", tone: .green, tokens: tokens)
                                Spacer()
                                if item.primary.isCurrent {
                                    Text(String(localized: "Primary"))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(tokens.accent)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 3.5)
                                        .background(tokens.accentSoft, in: Capsule())
                                } else if item.primary.canSelect {
                                    Button(String(localized: "Set Primary")) {
                                        actions.submit(.setPrimary(item.reference))
                                    }
                                    .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true, useGlass: false))
                                    .accessibilityIdentifier("studio_quick_set_primary_button")
                                }
                            }
                            Spacer(minLength: 10)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "Native Retina Clarity"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(tokens.inkPrimary)
                                Text(item.isEnabled ? String(localized: "Optimal display. Use Web Sharing on the right.") : String(localized: "Off"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(tokens.inkSecondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(14)
                        .frame(width: infoWidth, height: 112, alignment: .leading)
                        .studioGlassSurface(
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                            variant: .regular,
                            tint: nil,
                            interactive: false,
                            fallbackFill: tokens.tileIdleFill,
                            strokeColor: tokens.tileIdleBorder,
                            specularHighlight: tokens.tileSpecularHighlight
                        )

                        shareTile(item: item, tokens: tokens)
                            .frame(width: shareWidth)
                    }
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

                StudioGlassContainer(spacing: gap) {
                    HStack(spacing: gap) {
                        StudioBentoTileButton(
                            state: item.isEnabled ? .active : .idle,
                            tokens: tokens,
                            action: { if let action = item.powerIntent { actions.submit(action) } }
                        ) {
                            HStack(spacing: 6) {
                                medallion(
                                    systemImage: "power", tone: item.isEnabled ? .accent : .idle, tokens: tokens,
                                    working: item.isToggling || item.isRebuilding
                                )
                                Spacer()
                                if item.isEnabled && item.primary.isCurrent {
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
                                Text(item.powerTitle)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(tokens.inkPrimary)
                                Text(item.isModeUnverified ? String(localized: "Unverified")
                                    : "\(item.isHiDPI ? "HiDPI 2×" : "1×") · \(item.renderedResolutionText)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(tokens.inkSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .accessibilityLabel(item.isEnabled ? Text("Disable") : Text("Enable"))
                        .accessibilityValue(item.isEnabled ? Text("Enabled") : Text("Off"))
                        .help((item.isEnabled ? String(localized: "Disable") : String(localized: "Enable"))
                              + " (" + String(localized: "Space") + ")")
                        .accessibilityIdentifier("home_virtual_display_toggle_button")
                        .overlay(alignment: .topTrailing) {
                            if item.primary.canSelect && !item.primary.isCurrent {
                                Button(String(localized: "Set Primary")) {
                                    actions.submit(.setPrimary(item.reference))
                                }
                                .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true, useGlass: false))
                                .padding(.top, 13)
                                .padding(.trailing, 13)
                                .accessibilityIdentifier("studio_quick_set_primary_button")
                            }
                        }
                        .frame(width: primaryWidth)
                        .disabled(item.powerIntent == nil)

                        StudioBentoTileButton(
                            state: item.isPreviewing && item.isEnabled ? .previewing : .idle,
                            tokens: tokens,
                            action: { actions.submit(.preview(item.reference, enabled: !item.isPreviewing)) }
                        ) {
                            HStack {
                                medallion(
                                    systemImage: item.isPreviewing ? "pip.exit" : "pip",
                                    tone: (item.isPreviewing && item.isEnabled) ? .ink : .idle,
                                    tokens: tokens, working: item.isPreviewStarting
                                )
                                Spacer()
                                Circle()
                                    .fill((item.isPreviewing && item.isEnabled) ? tokens.inkPrimary : Color.clear)
                                    .frame(width: 7, height: 7)
                            }
                            Spacer(minLength: 10)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.isPreviewStarting ? String(localized: "Starting") : item.isPreviewing
                                     ? String(localized: "Stop Preview") : String(localized: "Floating Preview"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(tokens.inkPrimary)
                                    .lineLimit(1)
                                Text(
                                    item.isPreviewing && item.isEnabled
                                        ? String(localized: "Previewing")
                                        : (item.isEnabled ? String(localized: "Watch on this Mac") : String(localized: "Enable & preview"))
                                )
                                .font(.system(size: 11))
                                .foregroundStyle(tokens.inkSecondary)
                                .lineLimit(1)
                            }
                        }
                        .opacity(item.isEnabled ? 1 : 0.78)
                        .frame(width: secondaryWidth)
                        .disabled(item.isPreviewStarting)
                        .help((item.isPreviewing ? String(localized: "Stop Preview") : String(localized: "Floating Preview")) + " (P)")
                        .accessibilityIdentifier("home_open_preview_button")

                        shareTile(item: item, tokens: tokens)
                            .frame(width: shareWidth)
                    }
                }
            }
            .frame(height: 112)
        }
    }

    private func shareTile(item: DisplayItem, tokens: DisplayPalette) -> some View {
        let active = item.isSharing
        let subtitle: String = if active {
            String(localized: "Sharing")
        } else if item.isEnabled {
            String(localized: "View in browser")
        } else if item.kind.isVirtual {
            String(localized: "Enable & share")
        } else {
            String(localized: "Off")
        }
        return StudioBentoTileButton(
            state: active ? .sharing : .idle,
            tokens: tokens,
            action: { if let action = item.shareIntent { actions.submit(action) } }
        ) {
            HStack {
                medallion(
                    systemImage: active ? "stop.fill" : "dot.radiowaves.left.and.right",
                    tone: active ? .green : .idle, tokens: tokens, working: item.isWebViewStarting
                )
                Spacer()
                StudioPulsingDot(
                    color: active ? tokens.sharingGreen : .clear,
                    isPulsing: active,
                    size: 7
                )
            }
            Spacer(minLength: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.isWebViewStarting ? String(localized: "Starting") : active
                     ? String(localized: "Stop Sharing") : String(localized: "Web Sharing"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(active ? tokens.sharingGreenInk : tokens.inkSecondary)
                    .lineLimit(1)
            }
        }
        .opacity(item.isEnabled ? 1 : 0.78)
        .disabled(item.shareIntent == nil)
        .help((active ? String(localized: "Stop Sharing") : String(localized: "Web Sharing")) + " (S)")
        .accessibilityIdentifier("home_web_view_button")
    }

    private func permissionStrip(tokens: DisplayPalette) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Allow screen recording for preview and sharing"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimary)
                Text(String(localized: "You can use HiDPI without this permission."))
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.inkSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                Button(String(localized: "Open System Settings")) {
                    actions.submit(.privacySettings)
                }
                .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens, compact: true))
                .accessibilityIdentifier("home_open_privacy_settings_button")

                Button(String(localized: "Check Again")) {
                    actions.onRecheckPermission()
                }
                .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true, useGlass: false))
                .accessibilityIdentifier("home_check_screen_recording_permission_button")
            }
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .studioGlassSurface(
            in: RoundedRectangle(cornerRadius: 15, style: .continuous),
            variant: .regular,
            tint: tokens.warningAmberSoft,
            interactive: false,
            fallbackFill: tokens.warningAmberSoft,
            strokeColor: tokens.warningAmberBorder,
            specularHighlight: tokens.tileSpecularHighlight
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home_header_screen_recording_permission_status")
    }

    private func inlineShareBar(item: DisplayItem, address: String, tokens: DisplayPalette) -> some View {
        HStack(spacing: 10) {
            Button {
                showsShareCode = true
            } label: {
                Label(String(localized: "Show QR code"), systemImage: "qrcode")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 24))
                    .foregroundStyle(tokens.inkPrimary)
                    .frame(width: 40, height: 40)
                    .background(tokens.railThumbFill, in: .rect(cornerRadius: 10))
            }
            .buttonStyle(StudioPressScaleButtonStyle())
            .help(String(localized: "Show QR code"))
            .accessibilityIdentifier("studio_share_qr_button")

            VStack(alignment: .leading, spacing: 2) {
                Text(Self.shareLocation(address))
                    .accessibilityIdentifier("studio_share_address")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(tokens.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(SharingConnectionText.status(item.viewerCount))
                    .accessibilityIdentifier("studio_viewer_count")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.inkSecondary)
            }
            Spacer(minLength: 4)

            HStack(spacing: 6) {
                StudioCircleIconButton(systemImage: "wifi", tokens: tokens, size: 28, useGlass: false) {
                    actions.submit(.refreshLANAddress)
                }
                .accessibilityLabel(Text("Refresh LAN address"))
                .help(String(localized: "Refresh LAN address"))
                .accessibilityIdentifier("studio_share_refresh_ip_button")

                StudioCircleIconButton(systemImage: "arrow.triangle.2.circlepath", tokens: tokens, size: 28, useGlass: false) {
                    actions.submit(.rotateLink(item.reference))
                }
                .accessibilityLabel(Text("Rotate access link (revokes old link immediately)"))
                .help(String(localized: "Rotate access link (revokes old link immediately)"))
                .accessibilityIdentifier("studio_share_rotate_token_button")

                Button(String(localized: "Copy")) {
                    actions.submit(.copyLink(item.reference))
                }
                .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens, compact: true))
                .accessibilityIdentifier("home_copy_share_address_button")

                Button(String(localized: "Open")) {
                    actions.submit(.openLink(item.reference))
                }
                .buttonStyle(StudioPillButtonStyle(variant: .elevated, tokens: tokens, compact: true, useGlass: false))
                .accessibilityIdentifier("studio_share_open_local_button")
            }
        }
        .padding(11)
        .studioGlassSurface(
            in: RoundedRectangle(cornerRadius: 16, style: .continuous),
            variant: .regular,
            tint: tokens.tileShareTint,
            interactive: false,
            fallbackFill: tokens.tileShareBottom,
            strokeColor: tokens.tileShareBorder,
            specularHighlight: tokens.tileSpecularHighlight
        )
        .shadow(color: tokens.tileShareShadow, radius: 12, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_inline_share_bar")
    }

    // The capability is only revealed on request in the QR sheet or via Copy.
    static func shareLocation(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host() else { return String(localized: "Web Sharing") }
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(host)\(port)/…"
    }

    private func emptyDeck(tokens: DisplayPalette) -> some View {
        VStack(spacing: 10) {
            Text(String(localized: "Create your first display"))
                .font(.title2.weight(.semibold))
                .foregroundStyle(tokens.inkPrimary)
            Text(String(localized: "Choose the screen you’ll use to view this Mac. You can save a setup before enabling it."))
                .font(.body)
                .foregroundStyle(tokens.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                actions.onOpenCreate()
            } label: {
                Label(String(localized: "New Virtual Display"), systemImage: "plus")
            }
            .buttonStyle(StudioPillButtonStyle(variant: .primaryInk, tokens: tokens))
            .padding(.top, 6)
            .accessibilityIdentifier("studio_empty_create_button")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 15)
    }

    private enum MedallionTone { case idle, accent, green, ink }

    private func medallion(systemImage: String, tone: MedallionTone, tokens: DisplayPalette, working: Bool = false) -> some View {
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
        return Group {
            if working {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(fg)
            }
        }
            .accessibilityHidden(true)
            .frame(width: 36, height: 36)
            .background(bg, in: Circle())
            .shadow(color: glow, radius: glow == .clear ? 0 : 8, y: glow == .clear ? 0 : 4)
    }
}

extension DisplayItem {
    var powerTitle: String {
        if isRebuilding { return String(localized: "Rebuilding") }
        if isToggling { return String(localized: "Working") }
        return isEnabled ? String(localized: "Disable") : String(localized: "Enable")
    }

    var needsPhysicalSize: Bool {
        canCorrectPhysicalSize && diagonalInches == nil
    }

    var enhancementStatus: String {
        guard hasCompanion else { return String(localized: "Off") }
        return isEnhancementVerified ? String(localized: "Enabled") : String(localized: "Unverified")
    }

    var enhancementDescription: String {
        if !hasCompanion && preferredScale == nil {
            return String(format: String(localized: "Panel pixels: %@"), panelResolutionText)
        }
        guard hasCompanion else { return String(localized: "Enable 2× supersampled mirror enhancement") }
        guard isEnhancementVerified else { return String(localized: "Disable enhancement to restore the original output.") }
        return String(format: String(localized: "2× · %@ · Reversible"), renderedResolutionText)
    }

    var inchesText: String {
        diagonalInches.map { String(format: "%.1f\"", $0) } ?? "—"
    }

    var panelResolutionText: String {
        guard let panelWidth, let panelHeight else { return "—" }
        return "\(panelWidth) × \(panelHeight)"
    }

    var measurementDescription: String {
        [
            String(format: String(localized: "Workspace: %@"), logicalResolutionText),
            String(format: String(localized: "Rendered pixels: %@"), renderedResolutionText),
            String(format: String(localized: "Panel pixels: %@"), panelResolutionText),
            String(format: String(localized: "Diagonal: %@"), inchesText)
        ].joined(separator: "\n")
    }
}
