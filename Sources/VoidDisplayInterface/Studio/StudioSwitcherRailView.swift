import SwiftUI
import VoidDisplayDesignSystem

@MainActor
struct StudioSwitcherRailView: View {
    @Environment(\.displayTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumbNamespace

    let items: [DisplayItem]
    let selectedID: String?
    let onSelect: (String) -> Void
    let onReorderVirtualDisplays: ([UUID]) -> Void

    @State private var dropTargetVirtualID: String?
    @FocusState private var focusedItemID: String?

    var body: some View {
        let tokens = theme.palette(for: colorScheme)

        ViewThatFits(in: .horizontal) {
            railCapsule(tokens: tokens)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    railCapsule(tokens: tokens)
                }
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: selectedID) { _, newValue in
                    guard let newValue else { return }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.84)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio_switcher_rail")
    }

    private func railCapsule(tokens: DisplayPalette) -> some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                railPill(item: item, tokens: tokens)
                    .id(item.id)
            }
        }
        .padding(4)
        .background(tokens.railBackground, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(tokens.tileIdleBorder, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    private func railPill(item: DisplayItem, tokens: DisplayPalette) -> some View {
        let isSelected = item.id == selectedID
        let dotColor: Color = {
            if !item.isEnabled { return tokens.inkTertiary }
            if item.isSharing { return tokens.sharingGreen }
            return tokens.accent
        }()

        let pill = Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.80)) {
                onSelect(item.id)
            }
        } label: {
            HStack(spacing: 6) {
                StudioPulsingDot(
                    color: dotColor,
                    isPulsing: item.isSharing && item.isEnabled,
                    size: 6
                )
                Text(item.name)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? tokens.inkPrimary : tokens.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 132)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background {
                if isSelected {
                    Capsule()
                        .fill(.clear)
                        .studioGlassSurface(
                            in: Capsule(),
                            variant: .regular,
                            tint: item.isSharing && item.isEnabled ? tokens.sharingGreenSoft : nil,
                            interactive: true,
                            fallbackFill: tokens.railThumbFill,
                            strokeColor: tokens.railThumbStroke,
                            specularHighlight: tokens.tileSpecularHighlight
                        )
                        .shadow(color: tokens.railThumbShadow, radius: 6, y: 2)
                        .matchedGeometryEffect(id: "studio_rail_thumb", in: thumbNamespace)
                }
            }
            .overlay {
                if dropTargetVirtualID == item.id {
                    Capsule()
                        .strokeBorder(tokens.accent, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                } else if focusedItemID == item.id {
                    Capsule()
                        .stroke(tokens.accent.opacity(0.85), lineWidth: 2)
                        .padding(-1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused($focusedItemID, equals: item.id)
        .focusEffectDisabled()
        .help(item.isSharing ? "\(item.name) · \(String(localized: "Sharing"))" : item.name)
        .accessibilityIdentifier("studio_rail_pill_\(item.id)")

        if let configID = item.kind.virtualConfigID {
            pill
                .draggable(configID.uuidString) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                }
                .dropDestination(for: String.self) { droppedIDs, _ in
                    defer { dropTargetVirtualID = nil }
                    guard let rawSource = droppedIDs.first,
                          let sourceUUID = UUID(uuidString: rawSource),
                          sourceUUID != configID
                    else { return false }

                    var virtualIDs = items.compactMap(\.kind.virtualConfigID)
                    guard let fromIndex = virtualIDs.firstIndex(of: sourceUUID),
                          let toIndex = virtualIDs.firstIndex(of: configID)
                    else { return false }

                    let moved = virtualIDs.remove(at: fromIndex)
                    virtualIDs.insert(moved, at: toIndex)
                    onReorderVirtualDisplays(virtualIDs)
                    return true
                } isTargeted: { targeted in
                    dropTargetVirtualID = targeted ? item.id : nil
                }
        } else {
            pill
        }
    }
}
