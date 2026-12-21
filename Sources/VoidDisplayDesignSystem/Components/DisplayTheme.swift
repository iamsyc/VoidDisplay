import SwiftUI

package struct DisplayTheme: Sendable {
    package var light = DisplayPalette.standard(for: .light)
    package var dark = DisplayPalette.standard(for: .dark)

    package init() {}

    package func palette(for colorScheme: ColorScheme) -> DisplayPalette {
        colorScheme == .dark ? dark : light
    }
}

private struct DisplayThemeKey: EnvironmentKey {
    static let defaultValue = DisplayTheme()
}

package extension EnvironmentValues {
    var displayTheme: DisplayTheme {
        get { self[DisplayThemeKey.self] }
        set { self[DisplayThemeKey.self] = newValue }
    }
}

package struct DisplayPalette: Sendable {
    package let colorScheme: ColorScheme
    package var windowVeil: Color
    package var hairline: Color
    package var tileIdleFill: Color
    package var tileIdleHoverFill: Color
    package var tileIdleBorder: Color
    package var tileSpecularHighlight: Color
    package var tileActiveTint: Color
    package var tileActiveBottom: Color
    package var tileActiveBorder: Color
    package var tileActiveShadow: Color
    package var railThumbFill: Color
    package var railThumbStroke: Color
    package var railThumbShadow: Color
    package var softButtonFill: Color
    package var softButtonHoverFill: Color
    package var ctaBackground: Color
    package var ctaForeground: Color
    package var inkPrimary: Color
    package var inkSecondary: Color
    package var inkTertiary: Color
    package var accent: Color
    package var accentSoft: Color
    package var accentGlow: Color
    package var sharingGreen: Color
    package var sharingGreenInk: Color
    package var sharingGreenSoft: Color
    package var sharingGreenGlow: Color
    package var warningAmber: Color
    package var warningAmberSoft: Color
    package var warningAmberBorder: Color
    package var dangerRed: Color
    package var dangerRedSoft: Color

    package static func standard(for colorScheme: ColorScheme) -> DisplayPalette {
        switch colorScheme {
        case .dark:
            return DisplayPalette(
                colorScheme: colorScheme,
                windowVeil: Color(red: 0.055, green: 0.063, blue: 0.090).opacity(0.36),
                hairline: .white.opacity(0.11),
                tileIdleFill: .white.opacity(0.055),
                tileIdleHoverFill: .white.opacity(0.095),
                tileIdleBorder: .white.opacity(0.12),
                tileSpecularHighlight: .white.opacity(0.24),
                tileActiveTint: Color(red: 0.231, green: 0.620, blue: 1.0).opacity(0.22),
                tileActiveBottom: Color(red: 0.141, green: 0.173, blue: 0.251).opacity(0.62),
                tileActiveBorder: Color(red: 0.35, green: 0.70, blue: 1.0).opacity(0.42),
                tileActiveShadow: Color(red: 0.08, green: 0.35, blue: 0.72).opacity(0.30),
                railThumbFill: .white.opacity(0.16),
                railThumbStroke: .white.opacity(0.24),
                railThumbShadow: .black.opacity(0.34),
                softButtonFill: .white.opacity(0.085),
                softButtonHoverFill: .white.opacity(0.145),
                ctaBackground: Color(red: 0.961, green: 0.965, blue: 0.976),
                ctaForeground: Color(red: 0.067, green: 0.075, blue: 0.094),
                inkPrimary: Color(red: 0.965, green: 0.970, blue: 0.985),
                inkSecondary: Color(red: 0.72, green: 0.75, blue: 0.81),
                inkTertiary: Color(red: 0.52, green: 0.55, blue: 0.62),
                accent: Color(red: 0.231, green: 0.620, blue: 1.0),
                accentSoft: Color(red: 0.231, green: 0.620, blue: 1.0).opacity(0.20),
                accentGlow: Color(red: 0.231, green: 0.620, blue: 1.0).opacity(0.54),
                sharingGreen: Color(red: 0.204, green: 0.827, blue: 0.600),
                sharingGreenInk: Color(red: 0.24, green: 0.88, blue: 0.65),
                sharingGreenSoft: Color(red: 0.204, green: 0.827, blue: 0.600).opacity(0.18),
                sharingGreenGlow: Color(red: 0.204, green: 0.827, blue: 0.600).opacity(0.50),
                warningAmber: Color(red: 0.984, green: 0.749, blue: 0.141),
                warningAmberSoft: Color(red: 0.984, green: 0.749, blue: 0.141).opacity(0.16),
                warningAmberBorder: Color(red: 0.984, green: 0.749, blue: 0.141).opacity(0.36),
                dangerRed: Color(red: 0.973, green: 0.443, blue: 0.443),
                dangerRedSoft: Color(red: 0.973, green: 0.443, blue: 0.443).opacity(0.16)
            )
        default:
            return DisplayPalette(
                colorScheme: colorScheme,
                windowVeil: Color.white.opacity(0.34),
                hairline: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.085),
                tileIdleFill: Color.white.opacity(0.36),
                tileIdleHoverFill: Color.white.opacity(0.52),
                tileIdleBorder: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.08),
                tileSpecularHighlight: .white.opacity(0.95),
                tileActiveTint: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.13),
                tileActiveBottom: Color(red: 0.90, green: 0.95, blue: 1.0).opacity(0.76),
                tileActiveBorder: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.28),
                tileActiveShadow: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.18),
                railThumbFill: .white.opacity(0.86),
                railThumbStroke: Color.white.opacity(0.92),
                railThumbShadow: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.14),
                softButtonFill: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.06),
                softButtonHoverFill: Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.10),
                ctaBackground: Color(red: 0.078, green: 0.086, blue: 0.106),
                ctaForeground: .white,
                inkPrimary: Color(red: 0.071, green: 0.078, blue: 0.098),
                inkSecondary: Color(red: 0.30, green: 0.33, blue: 0.39),
                inkTertiary: Color(red: 0.46, green: 0.49, blue: 0.56),
                accent: Color(red: 0.0, green: 0.443, blue: 0.890),
                accentSoft: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.12),
                accentGlow: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.48),
                sharingGreen: Color(red: 0.063, green: 0.725, blue: 0.506),
                sharingGreenInk: Color(red: 0.020, green: 0.56, blue: 0.39),
                sharingGreenSoft: Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.14),
                sharingGreenGlow: Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.46),
                warningAmber: Color(red: 0.851, green: 0.467, blue: 0.024),
                warningAmberSoft: Color(red: 0.851, green: 0.467, blue: 0.024).opacity(0.14),
                warningAmberBorder: Color(red: 0.851, green: 0.467, blue: 0.024).opacity(0.28),
                dangerRed: Color(red: 0.863, green: 0.149, blue: 0.149),
                dangerRedSoft: Color(red: 0.863, green: 0.149, blue: 0.149).opacity(0.10)
            )
        }
    }
}
