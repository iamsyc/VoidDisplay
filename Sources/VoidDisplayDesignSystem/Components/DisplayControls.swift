import SwiftUI

package struct StudioPressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    package init() {}

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

package struct StudioPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    package enum Variant {
        case primaryInk
        case soft
        case elevated
        case destructive
    }

    private let variant: Variant
    private let tokens: DisplayPalette
    private let compact: Bool
    private let useGlass: Bool

    package init(
        variant: Variant,
        tokens: DisplayPalette,
        compact: Bool = false,
        useGlass: Bool = true
    ) {
        self.variant = variant
        self.tokens = tokens
        self.compact = compact
        self.useGlass = useGlass
    }

    package func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: compact ? 11.5 : 12, weight: variant == .primaryInk ? .semibold : .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 11 : 15)
            .padding(.vertical, compact ? 5.5 : 7.5)

        Group {
            switch variant {
            case .primaryInk:
                label
                    .background(tokens.ctaBackground, in: Capsule())
                    .shadow(color: Color.black.opacity(0.18), radius: 6, y: 2)
            case .destructive:
                if useGlass {
                    label
                        .studioGlassSurface(
                            in: Capsule(),
                            variant: .regular,
                            tint: tokens.dangerRedSoft,
                            interactive: true,
                            fallbackFill: tokens.dangerRedSoft,
                            strokeColor: tokens.dangerRed.opacity(0.25),
                            specularHighlight: tokens.tileSpecularHighlight
                        )
                } else {
                    label
                        .background(tokens.dangerRedSoft, in: Capsule())
                        .overlay(Capsule().strokeBorder(tokens.dangerRed.opacity(0.25), lineWidth: 0.75))
                }
            case .elevated:
                if useGlass {
                    label
                        .studioGlassSurface(
                            in: Capsule(),
                            variant: .regular,
                            tint: nil,
                            interactive: true,
                            fallbackFill: tokens.railThumbFill,
                            strokeColor: tokens.railThumbStroke,
                            specularHighlight: tokens.tileSpecularHighlight
                        )
                        .shadow(color: tokens.railThumbShadow, radius: 5, y: 2)
                } else {
                    label
                        .background(tokens.railThumbFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(tokens.railThumbStroke, lineWidth: 0.75))
                        .shadow(color: tokens.railThumbShadow.opacity(0.75), radius: 4, y: 1.5)
                }
            case .soft:
                if useGlass {
                    label
                        .studioGlassSurface(
                            in: Capsule(),
                            variant: .clear,
                            tint: tokens.softButtonFill,
                            interactive: true,
                            fallbackFill: tokens.softButtonFill,
                            strokeColor: tokens.tileIdleBorder,
                            specularHighlight: tokens.tileSpecularHighlight
                        )
                } else {
                    label
                        .background(tokens.softButtonFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(tokens.tileIdleBorder, lineWidth: 0.75))
                }
            }
        }
        .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
        .opacity(isEnabled ? (configuration.isPressed ? 0.90 : 1.0) : 0.48)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch variant {
        case .primaryInk: tokens.ctaForeground
        case .soft: tokens.inkSecondary
        case .elevated: tokens.inkPrimary
        case .destructive: tokens.dangerRed
        }
    }
}

package struct StudioCircleIconButton: View {
    private let systemImage: String
    private let tokens: DisplayPalette
    private let isHighlighted: Bool
    private let badgeColor: Color?
    private let size: CGFloat
    private let useGlass: Bool
    private let action: () -> Void

    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    package init(
        systemImage: String,
        tokens: DisplayPalette,
        isHighlighted: Bool = false,
        badgeColor: Color? = nil,
        size: CGFloat = 28,
        useGlass: Bool = true,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.tokens = tokens
        self.isHighlighted = isHighlighted
        self.badgeColor = badgeColor
        self.size = size
        self.useGlass = useGlass
        self.action = action
    }

    package var body: some View {
        let surfaceFill = isHighlighted
            ? tokens.accentSoft
            : (isHovering ? tokens.softButtonHoverFill : tokens.softButtonFill)
        let surfaceStroke = isHighlighted ? tokens.accent.opacity(0.35) : tokens.tileIdleBorder

        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                let icon = Image(systemName: systemImage)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(isHighlighted ? tokens.accent : (badgeColor ?? tokens.inkSecondary))
                    .frame(width: size, height: size)

                Group {
                    if useGlass {
                        icon
                            .studioGlassSurface(
                                in: Circle(),
                                variant: .regular,
                                tint: isHighlighted ? tokens.accentSoft : (isHovering ? tokens.softButtonHoverFill : nil),
                                interactive: true,
                                fallbackFill: surfaceFill,
                                strokeColor: surfaceStroke,
                                specularHighlight: tokens.tileSpecularHighlight
                            )
                    } else {
                        icon
                            .background(surfaceFill, in: Circle())
                            .overlay(Circle().strokeBorder(surfaceStroke, lineWidth: 0.75))
                    }
                }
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
                        .shadow(color: badgeColor.opacity(0.55), radius: 3)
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        let shouldPulse = isPulsing && !reduceMotion && scenePhase == .active
        ZStack {
            if shouldPulse {
                Circle()
                    .fill(color.opacity(animatePulse ? 0.0 : 0.55))
                    .frame(width: size, height: size)
                    .scaleEffect(animatePulse ? 2.6 : 1)
                    .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: animatePulse)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .shadow(color: isPulsing ? color.opacity(0.6) : .clear, radius: 3)
        }
        .frame(width: size, height: size)
        .onChange(of: shouldPulse, initial: true) { _, pulsing in
            animatePulse = pulsing
        }
    }
}
