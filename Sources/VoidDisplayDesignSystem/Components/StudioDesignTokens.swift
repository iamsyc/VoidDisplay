import SwiftUI

package struct StudioMaterialTokens: Sendable {
    package let windowBackground: Color
    package let stageSpotCenter: Color
    package let stageSpotMid: Color
    package let stageSpotEdge: Color
    package let stageFloorShadow: Color
    package let hairline: Color
    package let tileIdleFill: Color
    package let tileIdleHoverFill: Color
    package let tileIdleBorder: Color
    package let tileSpecularHighlight: Color
    package let tileActiveTop: Color
    package let tileActiveBottom: Color
    package let tileActiveBorder: Color
    package let tileActiveShadow: Color
    package let tileShareTop: Color
    package let tileShareBottom: Color
    package let tileShareBorder: Color
    package let tileShareShadow: Color
    package let tilePreviewTop: Color
    package let tilePreviewBottom: Color
    package let tilePreviewBorder: Color
    package let tilePreviewShadow: Color
    package let railBackground: Color
    package let railThumbFill: Color
    package let railThumbStroke: Color
    package let railThumbShadow: Color
    package let softButtonFill: Color
    package let softButtonHoverFill: Color
    package let ctaBackground: Color
    package let ctaForeground: Color
    package let inkPrimary: Color
    package let inkSecondary: Color
    package let inkTertiary: Color
    package let medallionIdleFill: Color
    package let accent: Color
    package let accentSoft: Color
    package let accentGlow: Color
    package let sharingGreen: Color
    package let sharingGreenInk: Color
    package let sharingGreenSoft: Color
    package let sharingGreenGlow: Color
    package let warningAmber: Color
    package let warningAmberSoft: Color
    package let warningAmberBorder: Color
    package let dangerRed: Color
    package let dangerRedSoft: Color

    package static func resolve(for colorScheme: ColorScheme) -> StudioMaterialTokens {
        switch colorScheme {
        case .dark:
            return StudioMaterialTokens(
                windowBackground: Color(red: 0.102, green: 0.114, blue: 0.149),
                stageSpotCenter: Color(red: 0.212, green: 0.243, blue: 0.337).opacity(0.55),
                stageSpotMid: Color(red: 0.075, green: 0.086, blue: 0.118).opacity(0.82),
                stageSpotEdge: Color(red: 0.055, green: 0.063, blue: 0.090),
                stageFloorShadow: Color.black.opacity(0.62),
                hairline: .white.opacity(0.08),
                tileIdleFill: .white.opacity(0.048),
                tileIdleHoverFill: .white.opacity(0.082),
                tileIdleBorder: .white.opacity(0.088),
                tileSpecularHighlight: .white.opacity(0.14),
                tileActiveTop: Color(red: 0.231, green: 0.620, blue: 1.0).opacity(0.22),
                tileActiveBottom: Color(red: 0.141, green: 0.173, blue: 0.251).opacity(0.84),
                tileActiveBorder: Color(red: 0.231, green: 0.620, blue: 1.0).opacity(0.38),
                tileActiveShadow: Color.black.opacity(0.50),
                tileShareTop: Color(red: 0.204, green: 0.827, blue: 0.600).opacity(0.20),
                tileShareBottom: Color(red: 0.110, green: 0.173, blue: 0.180).opacity(0.84),
                tileShareBorder: Color(red: 0.204, green: 0.827, blue: 0.600).opacity(0.38),
                tileShareShadow: Color.black.opacity(0.46),
                tilePreviewTop: .white.opacity(0.15),
                tilePreviewBottom: Color(red: 0.165, green: 0.180, blue: 0.227).opacity(0.86),
                tilePreviewBorder: .white.opacity(0.24),
                tilePreviewShadow: Color.black.opacity(0.48),
                railBackground: .white.opacity(0.065),
                railThumbFill: .white.opacity(0.14),
                railThumbStroke: .white.opacity(0.16),
                railThumbShadow: .black.opacity(0.36),
                softButtonFill: .white.opacity(0.072),
                softButtonHoverFill: .white.opacity(0.125),
                ctaBackground: Color(red: 0.961, green: 0.965, blue: 0.976),
                ctaForeground: Color(red: 0.067, green: 0.075, blue: 0.094),
                inkPrimary: Color(red: 0.957, green: 0.961, blue: 0.973),
                inkSecondary: Color(red: 0.608, green: 0.635, blue: 0.698),
                inkTertiary: Color(red: 0.400, green: 0.427, blue: 0.494),
                medallionIdleFill: .white.opacity(0.095),
                accent: Color(red: 0.231, green: 0.620, blue: 1.0),
                accentSoft: Color(red: 0.231, green: 0.620, blue: 1.0).opacity(0.18),
                accentGlow: Color(red: 0.231, green: 0.620, blue: 1.0).opacity(0.48),
                sharingGreen: Color(red: 0.204, green: 0.827, blue: 0.600),
                sharingGreenInk: Color(red: 0.204, green: 0.827, blue: 0.600),
                sharingGreenSoft: Color(red: 0.204, green: 0.827, blue: 0.600).opacity(0.16),
                sharingGreenGlow: Color(red: 0.204, green: 0.827, blue: 0.600).opacity(0.46),
                warningAmber: Color(red: 0.984, green: 0.749, blue: 0.141),
                warningAmberSoft: Color(red: 0.984, green: 0.749, blue: 0.141).opacity(0.14),
                warningAmberBorder: Color(red: 0.984, green: 0.749, blue: 0.141).opacity(0.32),
                dangerRed: Color(red: 0.973, green: 0.443, blue: 0.443),
                dangerRedSoft: Color(red: 0.973, green: 0.443, blue: 0.443).opacity(0.15)
            )
        default:
            return StudioMaterialTokens(
                windowBackground: Color(red: 0.988, green: 0.990, blue: 0.994),
                stageSpotCenter: Color.white,
                stageSpotMid: Color(red: 0.949, green: 0.961, blue: 0.980),
                stageSpotEdge: Color(red: 0.922, green: 0.937, blue: 0.969),
                stageFloorShadow: Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.18),
                hairline: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.072),
                tileIdleFill: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.035),
                tileIdleHoverFill: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.058),
                tileIdleBorder: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.068),
                tileSpecularHighlight: .white.opacity(0.92),
                tileActiveTop: Color.white,
                tileActiveBottom: Color(red: 0.937, green: 0.965, blue: 1.0),
                tileActiveBorder: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.26),
                tileActiveShadow: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.18),
                tileShareTop: Color.white,
                tileShareBottom: Color(red: 0.925, green: 0.992, blue: 0.961),
                tileShareBorder: Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.28),
                tileShareShadow: Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.18),
                tilePreviewTop: Color.white,
                tilePreviewBottom: Color(red: 0.957, green: 0.957, blue: 0.973),
                tilePreviewBorder: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.16),
                tilePreviewShadow: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.12),
                railBackground: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.052),
                railThumbFill: .white,
                railThumbStroke: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.065),
                railThumbShadow: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.13),
                softButtonFill: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.052),
                softButtonHoverFill: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.092),
                ctaBackground: Color(red: 0.078, green: 0.086, blue: 0.106),
                ctaForeground: .white,
                inkPrimary: Color(red: 0.071, green: 0.078, blue: 0.098),
                inkSecondary: Color(red: 0.345, green: 0.369, blue: 0.424),
                inkTertiary: Color(red: 0.545, green: 0.573, blue: 0.635),
                medallionIdleFill: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.072),
                accent: Color(red: 0.0, green: 0.443, blue: 0.890),
                accentSoft: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.10),
                accentGlow: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.45),
                sharingGreen: Color(red: 0.063, green: 0.725, blue: 0.506),
                sharingGreenInk: Color(red: 0.020, green: 0.588, blue: 0.412),
                sharingGreenSoft: Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.12),
                sharingGreenGlow: Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.42),
                warningAmber: Color(red: 0.851, green: 0.467, blue: 0.024),
                warningAmberSoft: Color(red: 0.851, green: 0.467, blue: 0.024).opacity(0.11),
                warningAmberBorder: Color(red: 0.851, green: 0.467, blue: 0.024).opacity(0.26),
                dangerRed: Color(red: 0.863, green: 0.149, blue: 0.149),
                dangerRedSoft: Color(red: 0.863, green: 0.149, blue: 0.149).opacity(0.095)
            )
        }
    }
}

package struct StudioBrandMark: View {
    package var size: CGFloat = 16

    package init(size: CGFloat = 16) {
        self.size = size
    }

    package var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.22, green: 0.74, blue: 0.97), Color(red: 0.0, green: 0.443, blue: 0.890)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: size * 0.08, style: .continuous)
                .fill(Color.white.opacity(0.34))
                .frame(width: size * 0.44, height: size * 0.31)
                .offset(x: -size * 0.10, y: -size * 0.10)
            RoundedRectangle(cornerRadius: size * 0.09, style: .continuous)
                .fill(Color.white.opacity(0.96))
                .frame(width: size * 0.47, height: size * 0.34)
                .offset(x: size * 0.09, y: size * 0.09)
        }
        .frame(width: size, height: size)
    }
}

package enum StudioBentoTileState: Equatable {
    case idle, active, sharing, previewing
}

package struct StudioBentoTileButton<Content: View>: View {
    private let state: StudioBentoTileState
    private let tokens: StudioMaterialTokens
    private let action: () -> Void
    private let content: Content

    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    package init(
        state: StudioBentoTileState,
        tokens: StudioMaterialTokens,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.state = state
        self.tokens = tokens
        self.action = action
        self.content = content()
    }

    package var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(fillStyle, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(tokens.accent.opacity(0.85), lineWidth: 2)
                    .padding(-1.5)
                    .opacity(isFocused ? 1 : 0)
                    .allowsHitTesting(false)
            )
            .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowY)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(StudioPressScaleButtonStyle())
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                isHovering = hovering
            }
        }
    }

    private var fillStyle: AnyShapeStyle {
        switch state {
        case .idle:
            AnyShapeStyle(isHovering ? tokens.tileIdleHoverFill : tokens.tileIdleFill)
        case .active:
            AnyShapeStyle(LinearGradient(colors: [tokens.tileActiveTop, tokens.tileActiveBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
        case .sharing:
            AnyShapeStyle(LinearGradient(colors: [tokens.tileShareTop, tokens.tileShareBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
        case .previewing:
            AnyShapeStyle(LinearGradient(colors: [tokens.tilePreviewTop, tokens.tilePreviewBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    private var borderColor: Color {
        switch state {
        case .idle: tokens.tileIdleBorder
        case .active: tokens.tileActiveBorder
        case .sharing: tokens.tileShareBorder
        case .previewing: tokens.tilePreviewBorder
        }
    }

    private var shadowColor: Color {
        switch state {
        case .idle: .clear
        case .active: tokens.tileActiveShadow
        case .sharing: tokens.tileShareShadow
        case .previewing: tokens.tilePreviewShadow
        }
    }

    private var shadowRadius: CGFloat {
        state == .idle ? 0 : 12
    }

    private var shadowY: CGFloat {
        state == .idle ? 0 : 6
    }
}

package struct StudioPressScaleButtonStyle: ButtonStyle {
    package init() {}

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

package struct StudioPillButtonStyle: ButtonStyle {
    package enum Variant {
        case primaryInk
        case soft
        case elevated
        case destructive
    }

    private let variant: Variant
    private let tokens: StudioMaterialTokens
    private let compact: Bool

    package init(variant: Variant, tokens: StudioMaterialTokens, compact: Bool = false) {
        self.variant = variant
        self.tokens = tokens
        self.compact = compact
    }

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11.5 : 12, weight: variant == .primaryInk ? .semibold : .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 11 : 15)
            .padding(.vertical, compact ? 5.5 : 7.5)
            .background(background, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(border, lineWidth: 0.6)
            )
            .shadow(color: shadowColor, radius: variant == .elevated ? 5 : 0, y: variant == .elevated ? 2 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch variant {
        case .primaryInk: tokens.ctaForeground
        case .soft: tokens.inkSecondary
        case .elevated: tokens.inkPrimary
        case .destructive: tokens.dangerRed
        }
    }

    private var background: Color {
        switch variant {
        case .primaryInk: tokens.ctaBackground
        case .soft: tokens.softButtonFill
        case .elevated: tokens.railThumbFill
        case .destructive: tokens.dangerRedSoft
        }
    }

    private var border: Color {
        switch variant {
        case .elevated: tokens.railThumbStroke
        default: .clear
        }
    }

    private var shadowColor: Color {
        variant == .elevated ? tokens.railThumbShadow : .clear
    }
}

package struct StudioCircleIconButton: View {
    private let systemImage: String
    private let tokens: StudioMaterialTokens
    private let isHighlighted: Bool
    private let badgeColor: Color?
    private let size: CGFloat
    private let action: () -> Void

    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    package init(
        systemImage: String,
        tokens: StudioMaterialTokens,
        isHighlighted: Bool = false,
        badgeColor: Color? = nil,
        size: CGFloat = 28,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.tokens = tokens
        self.isHighlighted = isHighlighted
        self.badgeColor = badgeColor
        self.size = size
        self.action = action
    }

    package var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(isHighlighted ? tokens.accent : (badgeColor ?? tokens.inkSecondary))
                    .frame(width: size, height: size)
                    .background(
                        isHighlighted ? tokens.accentSoft : (isHovering ? tokens.softButtonHoverFill : tokens.softButtonFill),
                        in: Circle()
                    )
                    .overlay(
                        Circle()
                            .stroke(tokens.accent.opacity(0.85), lineWidth: 2)
                            .padding(-1.5)
                            .opacity(isFocused ? 1 : 0)
                    )
                if let badgeColor {
                    Circle()
                        .fill(badgeColor)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(tokens.windowBackground, lineWidth: 1.5))
                        .offset(x: 1, y: -1)
                }
            }
        }
        .buttonStyle(StudioPressScaleButtonStyle())
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
    }
}

package struct StudioPulsingDot: View {
    package let color: Color
    package let isPulsing: Bool
    package let size: CGFloat
    @State private var animatePulse = false

    package init(color: Color, isPulsing: Bool = false, size: CGFloat = 6) {
        self.color = color
        self.isPulsing = isPulsing
        self.size = size
    }

    package var body: some View {
        ZStack {
            if isPulsing {
                Circle()
                    .fill(color.opacity(animatePulse ? 0.0 : 0.5))
                    .frame(width: animatePulse ? size * 2.6 : size, height: animatePulse ? size * 2.6 : size)
                    .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: animatePulse)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .onAppear {
            if isPulsing { animatePulse = true }
        }
        .onChange(of: isPulsing) { _, pulsing in
            animatePulse = pulsing
        }
    }
}
