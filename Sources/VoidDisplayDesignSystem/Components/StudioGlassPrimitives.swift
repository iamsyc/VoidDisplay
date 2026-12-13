import SwiftUI

package struct StudioGlassContainer<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    package init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    package var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

package enum StudioGlassVariant {
    case regular
    case clear
}

package extension View {
    @ViewBuilder
    func studioGlassSurface<S: InsettableShape>(
        in shape: S,
        variant: StudioGlassVariant = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackFill: Color = .clear,
        strokeColor: Color = .clear,
        specularHighlight: Color = .clear
    ) -> some View {
        if #available(macOS 26.0, *) {
            let base: Glass = variant == .clear ? .clear : .regular
            let tinted = tint.map { base.tint($0) } ?? base
            let resolved = interactive ? tinted.interactive() : tinted
            self
                .glassEffect(resolved, in: shape)
                .overlay(
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [specularHighlight, .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                )
                .overlay(
                    shape
                        .strokeBorder(strokeColor, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .background(fallbackFill, in: shape)
                .overlay(
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [specularHighlight, .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 0.8
                        )
                        .allowsHitTesting(false)
                )
                .overlay(
                    shape
                        .strokeBorder(strokeColor, lineWidth: 1)
                        .allowsHitTesting(false)
                )
        }
    }

    func studioWindowGlassBackdrop() -> some View {
        self.containerBackground(.ultraThinMaterial, for: .window)
    }
}
