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

    @State private var availableWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var dropTargetVirtualID: String?
    @FocusState private var focusedItemID: String?

    static func neighbor(of id: String?, in items: [DisplayItem], forward: Bool) -> String? {
        guard let current = items.firstIndex(where: { $0.id == id }) else { return nil }
        let next = current + (forward ? 1 : -1)
        return items.indices.contains(next) ? items[next].id : nil
    }

    var body: some View {
        let tokens = theme.palette(for: colorScheme)
        let overflows = contentWidth > availableWidth && availableWidth > 0

        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    railCapsule(tokens: tokens)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .fixedSize(horizontal: false, vertical: true)
                .clipShape(Capsule())
                .onChange(of: selectedID, initial: true) { previous, id in
                    guard let id else { return }
                    withAnimation(reduceMotion || previous == nil ? nil : .easeOut(duration: 0.18)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
                .onChange(of: availableWidth) { _, _ in
                    if let selectedID { proxy.scrollTo(selectedID, anchor: .center) }
                }
            }
            if overflows {
                Menu {
                    ForEach(items) { item in
                        Button {
                            onSelect(item.id)
                        } label: {
                            if item.id == selectedID {
                                Label(item.name, systemImage: "checkmark")
                            } else {
                                Text(item.name)
                            }
                        }
                    }
                } label: {
                    Label(String(localized: "All Displays"), systemImage: "list.bullet")
                }
                .labelStyle(.iconOnly)
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(String(localized: "All Displays"))
                .accessibilityIdentifier("studio_all_displays")
            }
        }
        .frame(maxWidth: 760)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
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
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.9), value: selectedID)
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
            onSelect(item.id)
        } label: {
            HStack(spacing: 6) {
                if item.isSharing || item.primary.isCurrent {
                    Image(systemName: item.isSharing ? "dot.radiowaves.left.and.right" : "star.fill")
                        .font(.caption2)
                        .foregroundStyle(dotColor)
                        .accessibilityHidden(true)
                } else {
                    Circle()
                        .fill(item.isEnabled ? dotColor : .clear)
                        .stroke(dotColor, lineWidth: 1)
                        .frame(width: 6, height: 6)
                }
                Text(item.name)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? tokens.inkPrimary : tokens.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 132)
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
        .help(item.name + " · " + item.specSummaryText)
        .accessibilityLabel(Text(item.name))
        .accessibilityValue(Text([
            item.isEnabled ? String(localized: "Enabled") : String(localized: "Off"),
            item.primary.isCurrent ? String(localized: "Primary") : nil,
            item.isSharing ? String(localized: "Sharing") : nil
        ].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
