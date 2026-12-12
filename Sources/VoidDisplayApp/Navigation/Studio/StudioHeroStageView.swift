import AppKit
import ImageIO
import SwiftUI
import VoidDisplayDesignSystem
import VoidDisplayFoundation

@MainActor
package struct StudioHeroStageView: View {
    @Environment(\.colorScheme) private var colorScheme

    package let mode: StudioWindowMode
    package let selectedItem: StudioDisplayItem?
    package let createDraft: StudioCreateDraft
    package let editDraft: StudioEditDraft?
    package let isHeadless: Bool
    package let focusBeamTrigger: Int
    package let wallpaperProvider: any DisplayWallpaperProviding

    @State private var cachedWallpapers: [CGDirectDisplayID: LoadedWallpaper] = [:]
    @State private var beamOffset: CGFloat = -1.2
    @State private var beamOpacity: Double = 0

    private struct LoadedWallpaper {
        let image: NSImage
        let isTopLight: Bool
    }

    package var body: some View {
        let tokens = StudioMaterialTokens.resolve(for: colorScheme)

        VStack(spacing: 12) {
            if isHeadless {
                HStack(spacing: 6) {
                    Circle()
                        .fill(tokens.accent)
                        .frame(width: 6, height: 6)
                    Text(String(localized: "Headless Remote Host · Auto-Restore & Anti-Lockout Active"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.inkSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(tokens.railThumbFill, in: Capsule())
                .overlay(Capsule().strokeBorder(tokens.railThumbStroke, lineWidth: 0.6))
                .shadow(color: tokens.railThumbShadow, radius: 5, y: 2)
            }

            ZStack {
                stageContent(tokens: tokens)
            }
            .frame(minHeight: 192)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: focusBeamTrigger) { _, _ in
            triggerFocusBeam()
        }
        .task(id: selectedItem?.displayID) {
            await loadWallpaperIfNeeded()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_hero_stage")
    }

    @ViewBuilder
    private func stageContent(tokens: StudioMaterialTokens) -> some View {
        switch mode {
        case .create:
            let box = StudioStageGeometry.computeStageBox(
                width: createDraft.width,
                height: createDraft.height,
                inches: createDraft.inches,
                formFactor: .virtualCanvas
            )
            hardwareWrapper(
                formFactor: .virtualCanvas,
                box: box,
                isEnabled: true,
                isSharing: false,
                tokens: tokens
            ) {
                blueprintSurface(
                    name: createDraft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? String(localized: "Untitled Virtual Display")
                        : createDraft.name,
                    inches: createDraft.inches,
                    width: createDraft.width,
                    height: createDraft.height,
                    hz: createDraft.refreshRateHz,
                    isHiDPI: createDraft.effectiveHiDPI
                )
            }
        case .edit:
            if let editDraft {
                let primary = editDraft.primaryMode
                let box = StudioStageGeometry.computeStageBox(
                    width: primary.width,
                    height: primary.height,
                    inches: editDraft.inches,
                    formFactor: .virtualCanvas
                )
                hardwareWrapper(
                    formFactor: .virtualCanvas,
                    box: box,
                    isEnabled: true,
                    isSharing: false,
                    tokens: tokens
                ) {
                    blueprintSurface(
                        name: editDraft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? String(localized: "Untitled Virtual Display")
                            : editDraft.name,
                        inches: editDraft.inches,
                        width: primary.width,
                        height: primary.height,
                        hz: max(1, Int(primary.refreshRate.rounded())),
                        isHiDPI: primary.enableHiDPI
                    )
                }
            }
        case .inspect:
            if let item = selectedItem {
                let box = StudioStageGeometry.computeStageBox(
                    width: item.logicalWidth,
                    height: item.logicalHeight,
                    inches: item.diagonalInches,
                    formFactor: item.hardwareFormFactor
                )
                hardwareWrapper(
                    formFactor: item.hardwareFormFactor,
                    box: box,
                    isEnabled: item.isEnabled,
                    isSharing: item.isSharing,
                    tokens: tokens
                ) {
                    authenticDisplaySurface(item: item, box: box)
                }
            } else {
                emptyStageSurface(tokens: tokens)
            }
        }
    }

    @ViewBuilder
    private func hardwareWrapper<Content: View>(
        formFactor: DisplayHardwareFormFactor,
        box: CGSize,
        isEnabled: Bool,
        isSharing: Bool,
        tokens: StudioMaterialTokens,
        @ViewBuilder content: () -> Content
    ) -> some View {
        switch formFactor {
        case .externalMonitor, .desktopBuiltIn:
            VStack(spacing: 0) {
                ZStack {
                    content()
                    focusBeamOverlay(width: box.width)
                }
                .frame(width: box.width, height: box.height)
                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                .padding(4.5)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(colorScheme == .dark ? Color(red: 0.047, green: 0.055, blue: 0.078) : Color(red: 0.078, green: 0.090, blue: 0.122))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(.white.opacity(colorScheme == .dark ? 0.10 : 0.14), lineWidth: 0.6)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11.5, style: .continuous)
                        .stroke(colorScheme == .dark ? Color.white.opacity(0.16) : Color.slateBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.72 : 0.26), radius: 22, y: 14)

                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color(red: 0.235, green: 0.255, blue: 0.302), Color(red: 0.380, green: 0.408, blue: 0.471), Color(red: 0.267, green: 0.290, blue: 0.345)]
                                : [Color(red: 0.596, green: 0.631, blue: 0.682), Color(red: 0.812, green: 0.839, blue: 0.878), Color(red: 0.690, green: 0.722, blue: 0.769)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 30, height: 15)

                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color(red: 0.412, green: 0.439, blue: 0.502), Color(red: 0.255, green: 0.278, blue: 0.329)]
                                : [Color(red: 0.886, green: 0.906, blue: 0.937), Color(red: 0.647, green: 0.682, blue: 0.737)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 82, height: 4)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.55 : 0.22), radius: 6, y: 3)

                floorShadow(width: min(204, box.width * 0.82), tokens: tokens)
                    .padding(.top, 5)
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.84), value: box)

        case .macBookBuiltIn:
            VStack(spacing: 0) {
                ZStack {
                    content()
                    focusBeamOverlay(width: box.width)
                }
                .frame(width: box.width, height: box.height)
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 6,
                        bottomLeadingRadius: 1,
                        bottomTrailingRadius: 1,
                        topTrailingRadius: 6,
                        style: .continuous
                    )
                )
                .padding(.top, 4.5)
                .padding(.horizontal, 4.5)
                .padding(.bottom, 5.5)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 10,
                        bottomLeadingRadius: 2,
                        bottomTrailingRadius: 2,
                        topTrailingRadius: 10,
                        style: .continuous
                    )
                    .fill(colorScheme == .dark ? Color(red: 0.047, green: 0.055, blue: 0.078) : Color(red: 0.078, green: 0.090, blue: 0.122))
                )
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 10,
                        bottomLeadingRadius: 2,
                        bottomTrailingRadius: 2,
                        topTrailingRadius: 10,
                        style: .continuous
                    )
                    .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.16) : Color.slateBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.68 : 0.24), radius: 18, y: 12)

                ZStack(alignment: .top) {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 1,
                        bottomLeadingRadius: 8,
                        bottomTrailingRadius: 8,
                        topTrailingRadius: 1,
                        style: .continuous
                    )
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color(red: 0.420, green: 0.447, blue: 0.510), Color(red: 0.302, green: 0.325, blue: 0.380), Color(red: 0.208, green: 0.227, blue: 0.271)]
                                : [Color(red: 0.898, green: 0.914, blue: 0.941), Color(red: 0.776, green: 0.804, blue: 0.847), Color(red: 0.612, green: 0.647, blue: 0.702)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(.white.opacity(colorScheme == .dark ? 0.22 : 0.75))
                            .frame(height: 0.8)
                    }
                    .frame(width: box.width + 34, height: 7)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.62 : 0.24), radius: 8, y: 4)

                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 3,
                        bottomTrailingRadius: 3,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(Color.black.opacity(colorScheme == .dark ? 0.36 : 0.18))
                    .frame(width: 34, height: 2.5)
                }

                floorShadow(width: min(216, box.width * 0.95), tokens: tokens)
                    .padding(.top, 6)
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.84), value: box)

        case .virtualCanvas:
            VStack(spacing: 8) {
                ZStack {
                    content()
                    focusBeamOverlay(width: box.width)
                }
                .frame(width: box.width, height: box.height)
                .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                .padding(4.5)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(virtualBezelFill(isEnabled: isEnabled))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(colorScheme == .dark ? 0.24 : 0.92), .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 0.8
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(
                            virtualBezelStrokeColor(isEnabled: isEnabled, isSharing: isSharing, tokens: tokens),
                            style: isEnabled
                                ? StrokeStyle(lineWidth: isSharing ? 1.5 : 1.0)
                                : StrokeStyle(lineWidth: 1.0, dash: [4, 3])
                        )
                )
                .shadow(
                    color: isSharing
                        ? tokens.sharingGreen.opacity(0.34)
                        : .black.opacity(colorScheme == .dark ? 0.68 : (isEnabled ? 0.22 : 0.13)),
                    radius: isEnabled ? 20 : 12,
                    y: isEnabled ? 12 : 6
                )

                floorShadow(width: min(204, box.width * 0.84), tokens: tokens)
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.84), value: box)
        }
    }

    private func floorShadow(width: CGFloat, tokens: StudioMaterialTokens) -> some View {
        Ellipse()
            .fill(
                RadialGradient(
                    colors: [tokens.stageFloorShadow, .clear],
                    center: .center,
                    startRadius: 2,
                    endRadius: width * 0.5
                )
            )
            .frame(width: width, height: 11)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func authenticDisplaySurface(item: StudioDisplayItem, box: CGSize) -> some View {
        if !item.isEnabled {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.145, green: 0.169, blue: 0.227), Color(red: 0.086, green: 0.106, blue: 0.157)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                VStack(spacing: 0) {
                    HStack {
                        Text(item.name)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(String(format: "%.1f\"", item.diagonalInches))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(.white.opacity(0.06))

                    Spacer()

                    HStack(spacing: 5) {
                        Image(systemName: "power")
                            .font(.system(size: 10, weight: .semibold))
                        Text(String(localized: "Off"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.11), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 0.75))

                    Spacer()
                }
            }
        } else {
            let loaded = item.displayID.flatMap { cachedWallpapers[$0] }
            let isLightWallpaper = loaded?.isTopLight ?? (item.kind == .externalEnhanceable)
            ZStack(alignment: .top) {
                wallpaperBackground(item: item, loaded: loaded, box: box)
                    .blur(radius: item.isHiDPI ? 0 : 0.45)
                    .saturation(item.isHiDPI ? 1.0 : 0.88)

                // Diagonal glass sheen
                LinearGradient(
                    colors: [.white.opacity(0.18), .white.opacity(0.03), .clear],
                    startPoint: .topLeading,
                    endPoint: UnitPoint(x: 0.6, y: 0.65)
                )
                .allowsHitTesting(false)

                // Authentic minimal macOS Menu Bar
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Text("")
                            .font(.system(size: 10, weight: .semibold))
                        Text(item.name)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    unifiedTopRightBadge(item: item, isLightWallpaper: isLightWallpaper)
                }
                .foregroundStyle(isLightWallpaper ? Color(white: 0.08) : Color.white)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(
                    isLightWallpaper
                        ? Color.white.opacity(item.isPrimary ? 0.78 : 0.60)
                        : Color.black.opacity(item.isPrimary ? 0.42 : 0.28)
                )
            }
        }
    }

    @ViewBuilder
    private func wallpaperBackground(item: StudioDisplayItem, loaded: LoadedWallpaper?, box: CGSize) -> some View {
        if let loaded {
            Image(nsImage: loaded.image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: box.width, height: box.height)
                .clipped()
        } else {
            switch item.kind {
            case .externalEnhanceable:
                // wp-sunrise atmospheric mesh
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.859, green: 0.918, blue: 0.996),
                            Color(red: 0.929, green: 0.914, blue: 0.996),
                            Color(red: 0.996, green: 0.953, blue: 0.780)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color(red: 0.996, green: 0.843, blue: 0.667).opacity(0.75), .clear],
                        center: UnitPoint(x: 0.15, y: 0.12),
                        startRadius: 4,
                        endRadius: box.width * 0.7
                    )
                    RadialGradient(
                        colors: [Color(red: 0.576, green: 0.773, blue: 0.992).opacity(0.82), .clear],
                        center: UnitPoint(x: 0.88, y: 0.84),
                        startRadius: 4,
                        endRadius: box.width * 0.7
                    )
                }
            case .builtInRetina, .externalNativeRetina:
                // wp-aurora atmospheric mesh
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.059, green: 0.161, blue: 0.251),
                            Color(red: 0.090, green: 0.204, blue: 0.349),
                            Color(red: 0.114, green: 0.141, blue: 0.267)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color(red: 0.176, green: 0.831, blue: 0.749).opacity(0.46), .clear],
                        center: UnitPoint(x: 0.22, y: 0.18),
                        startRadius: 4,
                        endRadius: box.width * 0.65
                    )
                    RadialGradient(
                        colors: [Color(red: 0.388, green: 0.400, blue: 0.945).opacity(0.58), .clear],
                        center: UnitPoint(x: 0.85, y: 0.80),
                        startRadius: 4,
                        endRadius: box.width * 0.65
                    )
                    RadialGradient(
                        colors: [Color(red: 0.220, green: 0.741, blue: 0.973).opacity(0.36), .clear],
                        center: UnitPoint(x: 0.58, y: 0.32),
                        startRadius: 4,
                        endRadius: box.width * 0.55
                    )
                }
            case .virtual:
                // wp-midnight atmospheric mesh
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.090, green: 0.145, blue: 0.329),
                            Color(red: 0.118, green: 0.161, blue: 0.349),
                            Color(red: 0.106, green: 0.122, blue: 0.231)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color(red: 0.376, green: 0.647, blue: 0.980).opacity(0.54), .clear],
                        center: UnitPoint(x: 0.16, y: 0.18),
                        startRadius: 4,
                        endRadius: box.width * 0.65
                    )
                    RadialGradient(
                        colors: [Color(red: 0.506, green: 0.549, blue: 0.973).opacity(0.56), .clear],
                        center: UnitPoint(x: 0.86, y: 0.82),
                        startRadius: 4,
                        endRadius: box.width * 0.65
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func unifiedTopRightBadge(item: StudioDisplayItem, isLightWallpaper: Bool) -> some View {
        if item.isSharing {
            HStack(spacing: 4) {
                Circle()
                    .fill(Color(red: 0.204, green: 0.827, blue: 0.600))
                    .frame(width: 5.5, height: 5.5)
                Text(String(localized: "Sharing"))
            }
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(isLightWallpaper ? Color(red: 0.02, green: 0.48, blue: 0.32) : Color(red: 0.82, green: 0.99, blue: 0.91))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.28), in: Capsule())
        } else if item.isPreviewing {
            Text(String(localized: "Previewing"))
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(isLightWallpaper ? Color.black.opacity(0.80) : Color.white.opacity(0.24), in: Capsule())
        } else {
            Text(item.isHiDPI ? "HiDPI 2×" : "1×")
                .font(.system(size: 9.5, weight: item.isHiDPI ? .semibold : .medium))
                .foregroundStyle(
                    item.isHiDPI
                        ? (isLightWallpaper ? Color(white: 0.09) : Color.white)
                        : (isLightWallpaper ? Color(white: 0.35) : Color.white.opacity(0.72))
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    item.isHiDPI
                        ? (isLightWallpaper ? Color.white.opacity(0.90) : Color.white.opacity(0.22))
                        : (isLightWallpaper ? Color.black.opacity(0.10) : Color.white.opacity(0.10)),
                    in: Capsule()
                )
        }
    }

    private func blueprintSurface(
        name: String,
        inches: Double,
        width: Int,
        height: Int,
        hz: Int,
        isHiDPI: Bool
    ) -> some View {
        let ratioLabel = StudioStageGeometry.formatAspectRatio(width: width, height: height)
        return ZStack {
            LinearGradient(
                colors: [Color(red: 0.067, green: 0.094, blue: 0.153), Color(red: 0.086, green: 0.125, blue: 0.220), Color(red: 0.059, green: 0.090, blue: 0.165)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Canvas { context, size in
                let majorStep: CGFloat = 24
                let minorStep: CGFloat = 12
                if isHiDPI {
                    var minorPath = Path()
                    var x: CGFloat = 0
                    while x <= size.width {
                        minorPath.move(to: CGPoint(x: x, y: 0))
                        minorPath.addLine(to: CGPoint(x: x, y: size.height))
                        x += minorStep
                    }
                    var y: CGFloat = 0
                    while y <= size.height {
                        minorPath.move(to: CGPoint(x: 0, y: y))
                        minorPath.addLine(to: CGPoint(x: size.width, y: y))
                        y += minorStep
                    }
                    context.stroke(minorPath, with: .color(Color(red: 0.58, green: 0.77, blue: 1.0).opacity(0.06)), lineWidth: 0.75)
                }

                var majorPath = Path()
                var x: CGFloat = 0
                while x <= size.width {
                    majorPath.move(to: CGPoint(x: x, y: 0))
                    majorPath.addLine(to: CGPoint(x: x, y: size.height))
                    x += majorStep
                }
                var y: CGFloat = 0
                while y <= size.height {
                    majorPath.move(to: CGPoint(x: 0, y: y))
                    majorPath.addLine(to: CGPoint(x: size.width, y: y))
                    y += majorStep
                }
                context.stroke(majorPath, with: .color(Color(red: 0.58, green: 0.77, blue: 1.0).opacity(0.14)), lineWidth: 0.8)

                var diag = Path()
                diag.move(to: CGPoint(x: 12, y: size.height - 12))
                diag.addLine(to: CGPoint(x: size.width - 12, y: 12))
                context.stroke(
                    diag,
                    with: .color(Color(red: 0.58, green: 0.77, blue: 1.0).opacity(0.36)),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                )
            }

            VStack {
                HStack {
                    Text(name)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(ratioLabel)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color(red: 0.80, green: 0.91, blue: 1.0))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)

                Spacer()

                HStack(spacing: 5) {
                    Text(String(format: "%.1f\"", inches))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                    Text(verbatim: "\(width)×\(height)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color(red: 0.80, green: 0.91, blue: 1.0).opacity(0.92))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 4.5)
                .background(Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.90), in: Capsule())
                .overlay(Capsule().stroke(Color(red: 0.58, green: 0.77, blue: 1.0).opacity(0.36), lineWidth: 0.8))

                Spacer()

                HStack {
                    Text(isHiDPI ? String(localized: "2× HiDPI Fine Grid") : String(localized: "1× Standard Grid"))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.82))
                    Spacer()
                    Text("\(hz) Hz")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(red: 0.80, green: 0.91, blue: 1.0))
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
    }

    private func emptyStageSurface(tokens: StudioMaterialTokens) -> some View {
        hardwareWrapper(
            formFactor: .virtualCanvas,
            box: CGSize(width: 236, height: 142),
            isEnabled: false,
            isSharing: false,
            tokens: tokens
        ) {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.145, green: 0.169, blue: 0.227), Color(red: 0.086, green: 0.106, blue: 0.157)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                VStack(spacing: 5) {
                    Text(String(localized: "No Virtual Displays"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                    Text(String(localized: "Create a HiDPI virtual display below"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.58))
                }
                .padding(.horizontal, 14)
            }
        }
    }

    private func focusBeamOverlay(width: CGFloat) -> some View {
        LinearGradient(
            colors: [.clear, .white.opacity(0.72), .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: width * 0.45)
        .rotationEffect(.degrees(-16))
        .offset(x: beamOffset * width)
        .opacity(beamOpacity)
        .allowsHitTesting(false)
    }

    private func triggerFocusBeam() {
        beamOffset = -1.2
        beamOpacity = 0.85
        withAnimation(.easeOut(duration: 0.65)) {
            beamOffset = 1.4
            beamOpacity = 0
        }
    }

    private func virtualBezelFill(isEnabled: Bool) -> LinearGradient {
        if colorScheme == .dark {
            return LinearGradient(
                colors: isEnabled
                    ? [.white.opacity(0.16), Color(red: 0.58, green: 0.64, blue: 0.72).opacity(0.08)]
                    : [.white.opacity(0.06), .white.opacity(0.04)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: isEnabled
                ? [.white.opacity(0.84), Color(red: 0.886, green: 0.910, blue: 0.941).opacity(0.52)]
                : [Color(red: 0.945, green: 0.961, blue: 0.976).opacity(0.75), Color(red: 0.886, green: 0.910, blue: 0.941).opacity(0.44)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func virtualBezelStrokeColor(
        isEnabled: Bool,
        isSharing: Bool,
        tokens: StudioMaterialTokens
    ) -> Color {
        if isSharing && isEnabled {
            return tokens.sharingGreen.opacity(0.75)
        }
        if !isEnabled {
            return colorScheme == .dark ? .white.opacity(0.28) : Color(white: 0.42).opacity(0.42)
        }
        return colorScheme == .dark ? .white.opacity(0.20) : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.11)
    }

    private func loadWallpaperIfNeeded() async {
        guard let displayID = selectedItem?.displayID,
              selectedItem?.isEnabled == true,
              cachedWallpapers[displayID] == nil,
              let url = wallpaperProvider.wallpaperURL(for: displayID)
        else { return }

        let loaded: LoadedWallpaper? = await Task.detached(priority: .utility) {
            Self.decodeWallpaperThumbnail(at: url)
        }.value

        if let loaded {
            cachedWallpapers[displayID] = loaded
        }
    }

    nonisolated private static func decodeWallpaperThumbnail(at url: URL) -> LoadedWallpaper? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let isTopLight = estimateTopStripIsLight(cgImage: cgImage)
        return LoadedWallpaper(
            image: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)),
            isTopLight: isTopLight
        )
    }

    nonisolated private static func estimateTopStripIsLight(cgImage: CGImage) -> Bool {
        let sampleW = 16
        let sampleH = 4
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        guard let context = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        let topStripHeight = max(1, cgImage.height / 5)
        if let cropped = cgImage.cropping(to: CGRect(x: 0, y: 0, width: cgImage.width, height: topStripHeight)) {
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
        } else {
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
        }
        var luminanceSum = 0.0
        let count = sampleW * sampleH
        for index in 0 ..< count {
            let offset = index * 4
            let r = Double(pixels[offset]) / 255.0
            let g = Double(pixels[offset + 1]) / 255.0
            let b = Double(pixels[offset + 2]) / 255.0
            luminanceSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return (luminanceSum / Double(count)) > 0.62
    }
}

private extension Color {
    static let slateBorder = Color(red: 0.580, green: 0.639, blue: 0.722).opacity(0.36)
}
