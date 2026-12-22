import SwiftUI

/// A static stand-in for a desktop. No screen capture or display session is needed.
struct StudioDisplayArtwork: View {
    enum Tone {
        case ocean, violet, dawn

        var colors: [Color] {
            switch self {
            case .ocean:
                [Color(red: 0.04, green: 0.12, blue: 0.38), Color(red: 0.18, green: 0.39, blue: 0.94),
                 Color(red: 0.36, green: 0.87, blue: 0.98), Color(red: 0.05, green: 0.17, blue: 0.52)]
            case .violet:
                [Color(red: 0.17, green: 0.09, blue: 0.42), Color(red: 0.42, green: 0.29, blue: 0.89),
                 Color(red: 0.99, green: 0.70, blue: 0.92), Color(red: 0.19, green: 0.14, blue: 0.56)]
            case .dawn:
                [Color(red: 0.29, green: 0.26, blue: 0.64), Color(red: 0.95, green: 0.40, blue: 0.49),
                 Color(red: 1, green: 0.82, blue: 0.52), Color(red: 0.36, green: 0.10, blue: 0.42)]
            }
        }
    }

    let tone: Tone

    var body: some View {
        let palette = tone.colors
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .linearGradient(
                Gradient(colors: [palette[0], palette[1], palette[2]]),
                startPoint: .zero, endPoint: CGPoint(x: w * 0.85, y: h * 0.72)
            ))
            for layer in 0..<4 {
                let step = CGFloat(layer)
                var wave = Path()
                wave.move(to: CGPoint(x: 0, y: h * (0.20 + step * 0.20)))
                wave.addCurve(
                    to: CGPoint(x: w, y: h * (0.08 + step * 0.18)),
                    control1: CGPoint(x: w * 0.49, y: h * (1.24 - step * 0.15)),
                    control2: CGPoint(x: w * 0.62, y: h * (0.06 + step * 0.26))
                )
                wave.addLine(to: CGPoint(x: w, y: h))
                wave.addLine(to: CGPoint(x: 0, y: h))
                wave.closeSubpath()
                context.fill(wave, with: .linearGradient(
                    Gradient(colors: [palette[2], palette[1], palette[3]]),
                    startPoint: CGPoint(x: w * (0.2 + step * 0.23), y: h * (0.48 + step * 0.12)),
                    endPoint: CGPoint(x: w * (0.52 - step * 0.08), y: h * 1.04)
                ))
                context.stroke(wave, with: .color(.white.opacity(0.27)), lineWidth: 0.7)
            }
        }
        .accessibilityHidden(true)
    }
}

struct StudioWelcomeIllustration: View {
    var body: some View {
        ZStack {
            screen(.violet, width: 146, height: 94)
                .rotationEffect(.degrees(-9))
                .offset(x: -106, y: -13)
            screen(.dawn, width: 89, height: 138)
                .rotationEffect(.degrees(9))
                .offset(x: 130, y: -5)
            screen(.ocean, width: 212, height: 134)
                .offset(y: 9)
        }
        .frame(width: 390, height: 180)
        .accessibilityHidden(true)
    }

    private func screen(_ tone: StudioDisplayArtwork.Tone, width: CGFloat, height: CGFloat) -> some View {
        StudioDisplayArtwork(tone: tone)
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: 7))
            .padding(4)
            .background(.regularMaterial, in: .rect(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.55), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.22), radius: 16, y: 11)
    }
}
