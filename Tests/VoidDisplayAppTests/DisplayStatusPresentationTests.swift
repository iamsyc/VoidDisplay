import Foundation
import Testing
@testable import VoidDisplayApp
import VoidDisplayInterface
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

@MainActor
struct DisplayStatusPresentationTests {
    @Test func selectedDisplayExposesSerialAndActiveWorkspaceIndependentlyOfTheLargestMode() throws {
        let facade = RemoteDisplaySample.makeFacade()
        let id = RemoteDisplaySample.r14A.id
        let extra = VirtualDisplayConfig.ModeConfig(width: 2560, height: 1440, refreshRate: 60, enableHiDPI: true)
        facade.activeConfigs[id]?.modes.append(extra)
        let (workspace, _) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let item = try #require(workspace.presentation.items.first { $0.kind.virtualConfigID == id })
        #expect(item.virtualConfig?.serialNum == RemoteDisplaySample.r14A.rawValue)
        #expect(item.registeredModes.last == DisplayMode(extra))
        #expect(item.specSummaryText.contains("1920 × 1080"))
        #expect(!item.specSummaryText.contains("2560 × 1440"))
    }

    @Test func appliedAndFailedAreMutuallyExclusiveAndDoNotLeakToOtherRows() {
        var state = RebuildPresentationState()
        let id = RemoteDisplaySample.r14A.id
        let other = RemoteDisplaySample.r14B.id
        #expect(state.recentlyAppliedConfigIds.isEmpty && state.rebuildFailureMessageByConfigId.isEmpty)
        state.markRebuildSuccess(configId: id)
        #expect(state.recentlyAppliedConfigIds == [id])
        state.markRebuildFailure(configId: id, message: "boom")
        #expect(!state.recentlyAppliedConfigIds.contains(id))
        #expect(state.rebuildFailureMessageByConfigId == [id: "boom"])
        #expect(state.rebuildFailureMessageByConfigId[other] == nil)
    }

    @Test func restoreFailureSummaryTruncatesWithEllipsis() throws {
        let failures = [
            VirtualDisplayRestoreFailure(id: UUID(), name: "A", serialNum: 1, message: "m1"),
            VirtualDisplayRestoreFailure(id: UUID(), name: "B", serialNum: 2, message: "m2"),
            VirtualDisplayRestoreFailure(id: UUID(), name: "C", serialNum: 3, message: "m3"),
            VirtualDisplayRestoreFailure(id: UUID(), name: "D", serialNum: 4, message: "m4")
        ]

        let facade = RemoteDisplaySample.makeFacade()
        facade.currentRestoreFailures = failures
        let (workspace, _) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let summary = try #require(workspace.presentation.failureMessage)
        #expect(DisplayWorkspace.restoreFailureSummary([]) == nil)
        #expect(summary.contains("A (Serial 1): m1"))
        #expect(summary.contains("C (Serial 3): m3"))
        #expect(summary.contains("…"))
        #expect(summary.contains("D (Serial 4): m4") == false)
    }
}
