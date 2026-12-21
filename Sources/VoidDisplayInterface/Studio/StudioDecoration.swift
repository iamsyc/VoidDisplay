import SwiftUI
import VoidDisplayDesignSystem

extension DisplayPalette {
    var stageSpotCenter: Color {
        colorScheme == .dark ? Color(red: 0.34, green: 0.42, blue: 0.62).opacity(0.22) : Color.white.opacity(0.58)
    }
    var stageSpotMid: Color {
        colorScheme == .dark ? Color(red: 0.08, green: 0.10, blue: 0.15).opacity(0.16) : Color(red: 0.94, green: 0.96, blue: 0.99).opacity(0.22)
    }
    var stageSpotEdge: Color {
        colorScheme == .dark ? Color(red: 0.04, green: 0.05, blue: 0.08).opacity(0.38) : Color(red: 0.86, green: 0.90, blue: 0.96).opacity(0.26)
    }
    var stageFloorShadow: Color {
        colorScheme == .dark ? Color.black.opacity(0.64) : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.18)
    }
    var tileShareTint: Color {
        colorScheme == .dark ? Color(red: 0.204, green: 0.827, blue: 0.600).opacity(0.22) : Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.14)
    }
    var tileShareBottom: Color {
        colorScheme == .dark ? Color(red: 0.110, green: 0.173, blue: 0.180).opacity(0.62) : Color(red: 0.89, green: 0.985, blue: 0.945).opacity(0.76)
    }
    var tileShareBorder: Color {
        colorScheme == .dark ? Color(red: 0.28, green: 0.88, blue: 0.66).opacity(0.42) : Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.30)
    }
    var tileShareShadow: Color {
        colorScheme == .dark ? Color(red: 0.05, green: 0.55, blue: 0.38).opacity(0.28) : Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.18)
    }
    var tilePreviewTint: Color {
        colorScheme == .dark ? .white.opacity(0.12) : Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.08)
    }
    var tilePreviewBottom: Color {
        colorScheme == .dark ? Color(red: 0.165, green: 0.180, blue: 0.227).opacity(0.66) : Color(red: 0.94, green: 0.945, blue: 0.965).opacity(0.78)
    }
    var tilePreviewBorder: Color {
        colorScheme == .dark ? .white.opacity(0.28) : Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.18)
    }
    var tilePreviewShadow: Color {
        colorScheme == .dark ? Color.black.opacity(0.38) : Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.13)
    }
    var railBackground: Color {
        colorScheme == .dark ? .white.opacity(0.075) : Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.06)
    }
    var medallionIdleFill: Color {
        colorScheme == .dark ? .white.opacity(0.11) : Color(red: 0.063, green: 0.071, blue: 0.094).opacity(0.08)
    }
}

struct StudioBrandMark: View {
    var size: CGFloat = 16

    init(size: CGFloat = 16) {
        self.size = size
    }

    var body: some View {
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
        .shadow(color: Color(red: 0.0, green: 0.443, blue: 0.890).opacity(0.32), radius: 4, y: 1.5)
    }
}

enum StudioBentoTileState: Equatable {
    case idle, active, sharing, previewing
}

struct StudioBentoTileButton<Content: View>: View {
    private let state: StudioBentoTileState
    private let tokens: DisplayPalette
    private let action: () -> Void
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    init(
        state: StudioBentoTileState,
        tokens: DisplayPalette,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.state = state
        self.tokens = tokens
        self.action = action
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .studioGlassSurface(
                in: shape,
                variant: .regular,
                tint: glassTint,
                interactive: true,
                fallbackFill: fallbackFillColor,
                strokeColor: borderColor,
                specularHighlight: tokens.tileSpecularHighlight
            )
            .overlay(
                shape
                    .stroke(tokens.accent.opacity(0.85), lineWidth: 2)
                    .padding(-1.5)
                    .opacity(isFocused ? 1 : 0)
                    .allowsHitTesting(false)
            )
            .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowY)
            .contentShape(shape)
        }
        .buttonStyle(StudioPressScaleButtonStyle())
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                isHovering = hovering
            }
        }
    }

    private var glassTint: Color? {
        switch state {
        case .idle:
            isHovering ? tokens.tileIdleHoverFill : nil
        case .active:
            tokens.tileActiveTint
        case .sharing:
            tokens.tileShareTint
        case .previewing:
            tokens.tilePreviewTint
        }
    }

    private var fallbackFillColor: Color {
        switch state {
        case .idle:
            isHovering ? tokens.tileIdleHoverFill : tokens.tileIdleFill
        case .active:
            tokens.tileActiveBottom
        case .sharing:
            tokens.tileShareBottom
        case .previewing:
            tokens.tilePreviewBottom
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
        state == .idle ? 0 : 14
    }

    private var shadowY: CGFloat {
        state == .idle ? 0 : 6
    }
}
