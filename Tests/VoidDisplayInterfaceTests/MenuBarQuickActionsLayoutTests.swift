@testable import VoidDisplayInterface
import AppKit
import SwiftUI
import Testing

@MainActor
struct MenuBarQuickActionsLayoutTests {
    @Test
    func headerFitsOneCompactUtilityRow() {
        let view = MenuBarQuickActionsHeader(
            summary: MenuBarSummary(InMemoryDisplaySource(.triple).presentation.items),
            openMainWindow: {}
        )
        let hostingView = NSHostingView(rootView: view)

        hostingView.layoutSubtreeIfNeeded()

        #expect(hostingView.fittingSize.height <= 28)
    }

    @Test
    func quickActionLabelShowsItsTitle() {
        let view = MenuBarQuickActionLabel(
            title: "Preview",
            systemImage: "dot.scope.display",
            isWorking: false
        )
        let hostingView = NSHostingView(rootView: view)

        hostingView.layoutSubtreeIfNeeded()

        #expect(hostingView.fittingSize.width >= 56)
    }

    @Test
    func fullyActionableRowFitsCompactPanelHeight() {
        let view = MenuBarVirtualDisplayRow(
            item: InMemoryDisplaySource(.sharing).presentation.items[0],
            address: "https://display.invalid/preview", perform: { _ in .init(.applied) }, showDetails: {}
        )
        .frame(width: 308)
        let hostingView = NSHostingView(rootView: view)

        hostingView.layoutSubtreeIfNeeded()

        #expect(hostingView.fittingSize.height <= 80)
    }
}
