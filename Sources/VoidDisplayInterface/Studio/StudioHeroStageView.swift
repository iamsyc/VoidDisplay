import AppKit
import ImageIO
import SwiftUI
import VoidDisplayDesignSystem

@MainActor
struct StudioHeroStageView: View {
    @Environment(\.displayTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let source: any DisplayInterfaceSource
    @Environment(\.scenePhase) private var scenePhase

    let selectedItem: DisplayItem?
    let focusBeamTrigger: Int
    let compact: Bool
    let submit: (DisplayIntent) -> Void

    @State private var wallpaper: (target: WallpaperTarget, image: LoadedWallpaper)?
    private static let thumbnails: NSCache<NSURL, LoadedWallpaper> = {
        let cache = NSCache<NSURL, LoadedWallpaper>()
        cache.countLimit = 6
        return cache
    }()
    @State private var beamOffset: CGFloat = -1.2
    @State private var beamOpacity: Double = 0

    private struct WallpaperTarget: Equatable {
        let reference: DisplayReference
        let displayID: UInt32
    }

    private var wallpaperTarget: WallpaperTarget? {
        guard let item = selectedItem, item.isEnabled, let displayID = item.wallpaperDisplayID else { return nil }
        return WallpaperTarget(reference: item.reference, displayID: displayID)
    }

    private final class LoadedWallpaper: Sendable {
        let image: CGImage
        let isTopLight: Bool

        init(image: CGImage, isTopLight: Bool) {
            self.image = image
            self.isTopLight = isTopLight
        }
    }

    var body: some View {
        let tokens = theme.palette(for: colorScheme)

        stageContent(tokens: tokens)
            .frame(maxWidth: .infinity)
            .onChange(of: focusBeamTrigger) { _, _ in
                triggerFocusBeam()
            }
            .task(id: scenePhase == .active ? wallpaperTarget : nil) {
                guard scenePhase == .active, let target = wallpaperTarget else { return }
                await loadWallpaper(for: target)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("studio_hero_stage")
    }

    @ViewBuilder
    private func stageContent(tokens: DisplayPalette) -> some View {
        if let item = selectedItem {
            let size = StudioStageGeometry.computeStageBox(
                width: item.panelWidth ?? item.logicalWidth,
                height: item.panelHeight ?? item.logicalHeight,
                inches: item.diagonalInches ?? 14,
                formFactor: item.hardwareFormFactor
            )
            let factor = compact ? 0.67 : 1.0
            let box = CGSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
            hardwareWrapper(
                formFactor: item.hardwareFormFactor,
                box: box,
                isEnabled: item.isEnabled,
                isSharing: item.isSharing,
                tokens: tokens
            ) {
                authenticDisplaySurface(item: item, box: box)
                    .help(item.measurementDescription)
            }
        } else {
            StudioWelcomeIllustration()
        }
    }

    @ViewBuilder
    private func hardwareWrapper<Content: View>(
        formFactor: DisplayFormFactor,
        box: CGSize,
        isEnabled: Bool,
        isSharing: Bool,
        tokens: DisplayPalette,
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
            .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.84), value: box)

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
            .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.84), value: box)

        case .virtualCanvas:
            VStack(spacing: 8) {
                let bezelShape = RoundedRectangle(cornerRadius: 13, style: .continuous)
                ZStack {
                    content()
                    focusBeamOverlay(width: box.width)
                }
                .frame(width: box.width, height: box.height)
                .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                .padding(4.5)
                .studioGlassSurface(
                    in: bezelShape,
                    variant: .clear,
                    tint: isSharing && isEnabled ? tokens.sharingGreen.opacity(0.16) : nil,
                    interactive: false,
                    fallbackFill: isEnabled ? tokens.tileIdleFill : tokens.tileIdleFill.opacity(0.6),
                    strokeColor: .clear,
                    specularHighlight: .white.opacity(colorScheme == .dark ? 0.28 : 0.92)
                )
                .overlay(
                    bezelShape
                        .strokeBorder(
                            virtualBezelStrokeColor(isEnabled: isEnabled, isSharing: isSharing, tokens: tokens),
                            style: isEnabled
                                ? StrokeStyle(lineWidth: isSharing ? 1.5 : 1.0)
                                : StrokeStyle(lineWidth: 1.0, dash: [4, 3])
                        )
                )
                .shadow(
                    color: isSharing
                        ? tokens.sharingGreen.opacity(0.36)
                        : .black.opacity(colorScheme == .dark ? 0.68 : (isEnabled ? 0.22 : 0.13)),
                    radius: isEnabled ? 20 : 12,
                    y: isEnabled ? 12 : 6
                )

                floorShadow(width: min(204, box.width * 0.84), tokens: tokens)
            }
            .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.84), value: box)
        }
    }

    private func floorShadow(width: CGFloat, tokens: DisplayPalette) -> some View {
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
    private func authenticDisplaySurface(item: DisplayItem, box: CGSize) -> some View {
        let loaded = wallpaper?.target == wallpaperTarget ? wallpaper?.image : nil
        let light = loaded?.isTopLight ?? false
        ZStack {
            if item.isEnabled, let loaded {
                Image(decorative: loaded.image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: box.width, height: box.height)
                    .clipped()
            } else {
                StudioDisplayArtwork(tone: item.kind == .externalEnhanceable ? .dawn : item.kind.isVirtual ? .ocean : .violet)
                    .saturation(item.isEnabled ? 1 : 0.5)
                    .overlay(Color.black.opacity(item.isEnabled ? 0 : 0.59))
            }
            if !item.isEnabled, item.kind.isVirtual, let action = item.powerIntent {
                Button { submit(action) } label: {
                    Image(systemName: "power")
                        .font(.system(size: compact ? 13 : 18, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: compact ? 32 : 44, height: compact ? 32 : 44)
                        .background(.white.opacity(0.16), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.28)))
                        .contentShape(Circle())
                }
                .buttonStyle(StudioPressScaleButtonStyle())
                .help(String(localized: "Enable"))
                .accessibilityLabel(Text("Enable"))
                .accessibilityValue(Text(item.name))
                .accessibilityIdentifier("studio_hero_enable_button")
            } else if item.isEnabled, box.width >= 144 && box.height >= 76 {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        if let inches = item.diagonalInches {
                            Text(verbatim: "\(inches.formatted(.number.precision(.fractionLength(0 ... 1))))″")
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        unifiedTopRightBadge(item: item, isLightWallpaper: light)
                            .fixedSize()
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 23)
                    .foregroundStyle(light ? Color.black : Color.white)
                    .background(light ? Color.white.opacity(0.72) : Color.black.opacity(0.46))
                    Spacer()
                }
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func unifiedTopRightBadge(item: DisplayItem, isLightWallpaper: Bool) -> some View {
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
        } else if item.isModeUnverified || (item.hasCompanion && !item.isEnhancementVerified) {
            Text(String(localized: "Unverified"))
                .font(.caption2)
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
        guard !reduceMotion else { return }
        beamOffset = -1.2
        beamOpacity = 0.85
        withAnimation(.easeOut(duration: 0.65)) {
            beamOffset = 1.4
            beamOpacity = 0
        }
    }

    private func virtualBezelStrokeColor(
        isEnabled: Bool,
        isSharing: Bool,
        tokens: DisplayPalette
    ) -> Color {
        if isSharing && isEnabled {
            return tokens.sharingGreen.opacity(0.75)
        }
        if !isEnabled {
            return colorScheme == .dark ? .white.opacity(0.28) : Color(white: 0.42).opacity(0.42)
        }
        return colorScheme == .dark ? .white.opacity(0.20) : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.11)
    }

    private func loadWallpaper(for target: WallpaperTarget) async {
        guard let url = source.wallpaperURL(for: target.displayID), url.isFileURL else {
            wallpaper = nil
            return
        }
        if let cached = Self.thumbnails.object(forKey: url as NSURL) {
            wallpaper = (target, cached)
            return
        }
        let loaded = await Self.decodeWallpaperThumbnail(at: url)
        guard !Task.isCancelled else { return }
        if let loaded { Self.thumbnails.setObject(loaded, forKey: url as NSURL) }
        wallpaper = loaded.map { (target, $0) }
    }

    @concurrent private static func decodeWallpaperThumbnail(at url: URL) async -> LoadedWallpaper? {
        guard !Task.isCancelled else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return LoadedWallpaper(image: cgImage, isTopLight: estimateTopStripIsLight(cgImage: cgImage))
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
