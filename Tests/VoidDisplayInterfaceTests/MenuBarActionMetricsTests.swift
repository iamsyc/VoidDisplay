@testable import VoidDisplayInterface
import SwiftUI
import Testing
import VoidDisplayDesignSystem

@MainActor
struct MenuBarActionMetricsTests {
    @Test func menuAndRowsRetainTheCompactSpacingContract() {
        let source = InMemoryDisplaySource(.single)
        let view = NSHostingView(rootView: MenuBarQuickActionsView(source: source))
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width == 340)
        #expect(340 - 2 * AppUI.Spacing.large == 308)
        #expect(view.fittingSize.height < 170)
    }

    @Test(arguments: [true, false])
    func labelsKeepControlWidthStableAcrossWorkingAndFailureStates(working: Bool) {
        let controls = [("Preview", "dot.scope.display"), ("Web Sharing", "network")]
        for (title, icon) in controls {
            let baseline = width(MenuBarQuickActionLabel(title: title, systemImage: icon, isWorking: false))
            for tint: Color in [.secondary, .orange, .red] {
                let label = MenuBarQuickActionLabel(title: title, systemImage: icon, isWorking: working)
                #expect(abs(width(label.foregroundStyle(tint)) - baseline) < 1)
            }
        }
    }

    @Test func copyFeedbackKeepsTheSameWidth() {
        #expect(abs(width(MenuBarCopyLabel(confirmed: true)) - width(MenuBarCopyLabel(confirmed: false))) < 1)
    }

    private func width(_ view: some View) -> CGFloat {
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.width
    }
}

@MainActor
struct MenuBarSummaryStatusItemLayoutTests {
    @Test func zeroThroughTwoDigitCountsKeepFollowingMetricPositionStable() {
        let baselineWidth = fittingWidth(value: "0", isActive: false)

        for value in ["1", "9", "10", "88"] {
            let width = fittingWidth(value: value, isActive: true)
            #expect(abs(width - baselineWidth) < 0.1)
        }

        #expect(fittingWidth(value: "100", isActive: true) > baselineWidth)
    }

    private func fittingWidth(value: String, isActive: Bool) -> CGFloat {
        let view = MenuBarSummaryStatusItem(
            title: "Web Sharing",
            value: value,
            systemImage: "network",
            tint: isActive ? .green : .secondary,
            isActive: isActive,
            minimumValueDigitCount: 2
        )
        let hostingView = NSHostingView(rootView: view)
        hostingView.layoutSubtreeIfNeeded()
        return hostingView.fittingSize.width
    }
}
