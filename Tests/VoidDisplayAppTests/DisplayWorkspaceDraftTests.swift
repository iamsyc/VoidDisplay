import Foundation
import Testing
@testable import VoidDisplayApp
import VoidDisplayFoundation
import VoidDisplayInterface
@testable import VoidDisplayTestingSupport
import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

@MainActor
@Suite(.serialized)
struct DisplayWorkspaceDraftTests {
    private func workspace(
        _ facade: any VirtualDisplayFacade, catalog: ScreenCaptureCatalogService? = nil
    ) async -> DisplayWorkspace {
        let environment = AppBootstrap.makeEnvironment(
            preview: true, capturePreviewService: MockCapturePreviewService(), sharingService: MockSharingService(),
            virtualDisplayFacade: facade, physicalDisplayProvider: HeadlessDisplayCatalog(), catalogService: catalog,
            startupPlan: .init(shouldRestoreVirtualDisplays: false), isRunningUnderXCTestOverride: true
        )
        await environment.waitForStartupTasks()
        return DisplayWorkspace(environment: environment)
    }

    @Test func createAndSaveDraftFromSharedEntryPreservesOfflineStateAndFingerprint() async throws {
        let facade = UITestVirtualDisplayFacade()
        let source = await workspace(facade)
        var draft = StudioCreateDraft()
        draft.name = "R27"
        draft.restoreOnLogin = true
        let created = await source.perform(.create(draft, enableImmediately: false), from: .studio)
        let id = try #require(created.configID)
        #expect(created.status == .saved && created.saved)
        let config = try #require(facade.snapshot.configs.first { $0.id == id })
        #expect(config.displayName == "R27" && config.restoreOnLogin)
        #expect(!facade.snapshot.runningConfigIds.contains(id))
        var edit = StudioEditDraft(config: .init(config))
        edit.name = "R27 Updated"
        let saved = await source.perform(.edit(edit, applyImmediately: false), from: .compact)
        #expect(saved.status == .saved && saved.saved)
        #expect(saved.configID == id)
        #expect(facade.snapshot.configs.first { $0.id == id }?.displayName == "R27 Updated")
        #expect(!facade.snapshot.runningConfigIds.contains(id))
        edit.name = "Stale"
        let stale = await source.perform(.edit(edit, applyImmediately: false), from: .studio)
        #expect(stale.status == .failed && !stale.saved)
        #expect(facade.snapshot.configs.first { $0.id == id }?.displayName == "R27 Updated")
    }

    @Test func writeFailurePreservesOriginalAndReturnsActionableResult() async {
        let facade = RemoteDisplaySample.makeFacade()
        let source = await workspace(facade)
        let original = RemoteDisplaySample.r14A.config
        var draft = StudioEditDraft(config: .init(original))
        draft.name = "New"
        facade.updateConfigError = VirtualDisplayOperationError.creationFailed
        let result = await source.perform(.edit(draft, applyImmediately: false), from: .studio)
        #expect(result.status == .failed && !result.saved)
        #expect(result.message?.isEmpty == false)
        #expect(result.configID == original.id)
        #expect(facade.currentDisplayConfigs.first { $0.id == original.id } == original)
        #expect(facade.rebuildVirtualDisplayConfigIds.isEmpty)
    }

    @Test(arguments: [true, false])
    func failedCreationReportsExactlyWhichConfigurationSurvived(_ rollbackFails: Bool) async {
        let facade = MockVirtualDisplayFacade()
        let id = UUID()
        facade.createDisplayResult = .success(id)
        facade.createRuntimeFailureRollback = rollbackFails ? .rollbackFailed : .rolledBack
        let source = await workspace(facade)
        let result = await source.perform(.create(.init(), enableImmediately: true), from: .studio)
        #expect(result.status == (rollbackFails ? .recoveryFailed : .failed))
        #expect(result.configID == id)
        #expect(result.saved == rollbackFails)
        #expect(result.message?.isEmpty == false)
        #expect(facade.currentDisplayConfigs.map(\.id) == (rollbackFails ? [id] : []))
        #expect(facade.currentRunningConfigIds.isEmpty)
    }

    @Test func pendingEditProtectsOnlyItsOwnSavedBaselineUntilRollbackFinishes() async throws {
        let facade = RemoteDisplaySample.makeFacade()
        // The catalog must expose the same three hosts as the facade. A headless
        // machine has no physical panel, but it still reports its virtual outputs.
        let catalog = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: false),
            loadShareableDisplays: {
                [301, 302, 303].map { SharedMockSCDisplay.make(displayID: $0, width: 1920, height: 1080) }
            },
            activeDisplayIDsProvider: { [301, 302, 303] },
            physicalDisplayProvider: HeadlessDisplayCatalog()
        )
        let source = await workspace(facade, catalog: catalog)
        let original = RemoteDisplaySample.r14A.config
        var proposed = StudioEditDraft(config: .init(original))
        proposed.name = "A trial"
        let operation = Task { await source.perform(.edit(proposed, applyImmediately: true), from: .studio) }
        try #require(await waitUntil { source.runtime.activeSafetyNet != nil })
        let trial = try #require(source.presentation.trial)
        let saved = try #require(source.displays.getConfig(original.id))
        #expect(saved.displayName == proposed.name)
        var conflicting = StudioEditDraft(config: .init(saved))
        conflicting.name = "Competing save"
        let second = await source.perform(.edit(conflicting, applyImmediately: false), from: .compact)
        #expect(second.status == .failed && !second.saved && second.message != nil)
        #expect(await source.perform(.restoreOnLogin(original.id, enabled: true), from: .compact).status == .failed)
        #expect(source.displays.getConfig(original.id) == saved)
        let other = RemoteDisplaySample.r27.id
        #expect(await source.perform(.restoreOnLogin(other, enabled: true), from: .studio).status == .saved)
        await source.perform(.decideTrial(trial.id, keep: false), from: .compact)
        #expect(await operation.value.status == .restored)
        #expect(source.displays.getConfig(original.id) == original)
        #expect(source.displays.getConfig(other)?.restoreOnLogin == true)
        #expect(await source.perform(.restoreOnLogin(original.id, enabled: true), from: .compact).status == .saved)
    }

    @Test func draftWarnsOnlyForTheRunningDisplayWhoseHostWillBeReplaced() async throws {
        let facade = RemoteDisplaySample.makeFacade()
        facade.preferredPrimary = .independent(RemoteDisplaySample.r13.id)
        let source = await workspace(facade)
        let evaluator = AppDisplayDraftEvaluator(controller: source.displays)
        let initialConfigs = facade.currentDisplayConfigs
        let initialGenerations = facade.generations
        var draft = StudioEditDraft(config: .init(RemoteDisplaySample.r13.config))
        #expect(evaluator.evaluate(draft).interruptedDisplayName == nil)
        draft.modes = [.init(width: 1200, height: 750, refreshRate: 60, enableHiDPI: true)]
        let inPlace = try evaluator.editedConfig(draft, configs: initialConfigs)
        #expect(facade.preflightUpdate(inPlace) == .updateModes)
        #expect(evaluator.evaluate(draft).interruptedDisplayName == nil)
        draft.name = "R13 updated"
        #expect(evaluator.evaluate(draft).interruptedDisplayName == "R13")
        var peer = StudioEditDraft(config: .init(RemoteDisplaySample.r14B.config))
        peer.name = "R14B updated"
        #expect(evaluator.evaluate(peer).interruptedDisplayName == "R14B")
        var offline = StudioEditDraft(config: .init(RemoteDisplaySample.r27.config))
        offline.name = "R27 updated"
        #expect(evaluator.evaluate(offline).interruptedDisplayName == nil)
        #expect(facade.currentDisplayConfigs == initialConfigs)
        #expect(facade.generations == initialGenerations)
        #expect(facade.rebuildVirtualDisplayConfigIds.isEmpty)
        #expect(facade.enableRuntimeDisplayConfigIDs.isEmpty)
        #expect(facade.disableRuntimeDisplayByConfigIDs.isEmpty)
    }

    @Test func invalidCreateDoesNotReachRuntime() async {
        let facade = MockVirtualDisplayFacade()
        let source = await workspace(facade)
        var draft = StudioCreateDraft()
        draft.width = 8192
        draft.enableHiDPI = true
        let result = await source.perform(.create(draft, enableImmediately: true), from: .studio)
        #expect(result.status == .failed && !result.saved)
        #expect(result.message?.isEmpty == false)
        #expect(facade.createDisplayCommandCallCount == 0)
    }
}
