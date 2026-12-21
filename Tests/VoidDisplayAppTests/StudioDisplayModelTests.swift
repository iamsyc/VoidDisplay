@testable import VoidDisplayInterface
import Foundation
import Testing
@testable import VoidDisplayApp
import VoidDisplayFoundation
import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

@Suite("StudioDisplayModel")
struct StudioDisplayModelTests {
    @MainActor
    @Test func savedEditDoesNotReplaceActiveModesOrLoseDraftBaseline() throws {
        let facade = RemoteDisplaySample.makeFacade()
        let id = RemoteDisplaySample.r14A.id
        let b = RemoteDisplaySample.r14B.id
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let displays = environment.virtualDisplay
        let original = try #require(displays.getConfig(id))
        let draft = StudioEditDraft(config: .init(original))
        var updated = original
        updated.modes = [.init(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)]
        try displays.updateConfig(updated, expectedConfigFingerprint: draft.originalConfig.fingerprint)
        let studio = DisplayItemMapper.buildItems(
            snapshot: environment.displayRuntime.makeSnapshot(),
            physicalDisplays: [],
            virtualDisplay: displays,
            sharing: environment.sharing,
            capture: environment.capture,
            displayRuntime: environment.displayRuntime
        )
        let aItem = try #require(studio.first { $0.kind == .virtual(id) })
        let bItem = try #require(studio.first { $0.kind == .virtual(b) })
        #expect(aItem.isEnabled && bItem.isEnabled)
        #expect(aItem.reference != bItem.reference && facade.runtimeDisplayIDByConfigId[id] != facade.runtimeDisplayIDByConfigId[b])
        #expect(aItem.virtualConfig == DisplayConfiguration(updated))
        #expect(aItem.hasPendingChanges)
        #expect(!bItem.hasPendingChanges)
        #expect(aItem.registeredModes == original.effectiveModes.map(DisplayMode.init))
        #expect(aItem.logicalWidth == 1920 && aItem.pixelWidth == 3840)
        #expect(bItem.registeredModes == aItem.registeredModes)
        let row = try #require(controller.presentation.items.first { $0.kind.virtualConfigID == id })
        #expect(row.specSummaryText.contains("1920 × 1080"))
        #expect(facade.rebuildVirtualDisplayConfigIds.isEmpty)

        let secondDraft = StudioEditDraft(config: .init(updated))
        try displays.setRestoreOnLogin(configId: id, enabled: true)
        #expect(throws: VirtualDisplayEditRebuildPersistenceError.editRequestStale) {
            try displays.updateConfig(original, expectedConfigFingerprint: secondDraft.originalConfig.fingerprint)
        }
        #expect(displays.getConfig(id)?.restoreOnLogin == true)
        #expect(displays.getConfig(id)?.modes == updated.modes)
    }
}
