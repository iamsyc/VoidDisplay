@testable import VoidDisplayInterface
import Foundation
import Testing
@testable import VoidDisplayApp
@testable import VoidDisplayFoundation
@testable import VoidDisplayRuntime
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

@MainActor
struct StudioDisplayChangeTests {
    @Test func studioAndCompactShareTheSameLiveConfirmationWithoutReplayingAnOldDecision() async throws {
        let facade = RemoteDisplaySample.makeFacade(online: [.r13: 301])
        let (workspace, _) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let row = try #require(workspace.presentation.items.first)
        let request = try #require(row.powerIntent)
        #expect(request == .setRunning(row.reference, enabled: false))
        let studio = await workspace.perform(request, from: .studio)
        #expect(studio.status == .awaitingConfirmation)
        let first = try #require(workspace.presentation.removal)
        #expect(first.configID == RemoteDisplaySample.r13.id)
        #expect(!first.isDeletion)
        let cancelled = await workspace.perform(.resolveRemoval(first.id, allow: false), from: .compact)
        #expect(cancelled.status == .cancelled)
        #expect(workspace.presentation.removal == nil)
        #expect(workspace.presentation.items.first?.reference == row.reference)
        #expect(workspace.presentation.items.first?.isEnabled == true)

        let compact = await workspace.perform(request, from: .compact)
        #expect(compact == studio)
        let second = try #require(workspace.presentation.removal)
        #expect(first.id != second.id)
        #expect(first.configID == second.configID)
        let stale = await workspace.perform(.resolveRemoval(first.id, allow: true), from: .studio)
        #expect(stale.status == .cancelled)
        #expect(workspace.presentation.removal == second)
        #expect(facade.disableRuntimeDisplayByConfigIDs.isEmpty)
        let applied = await workspace.perform(.resolveRemoval(second.id, allow: true), from: .studio)
        #expect(applied.status == .applied)
        #expect(workspace.presentation.removal == nil)
        #expect(workspace.presentation.items.first?.isEnabled == false)
        #expect(facade.disableRuntimeDisplayByConfigIDs == [RemoteDisplaySample.r13.id])
        #expect(facade.currentDisplayConfigs == RemoteDisplaySample.allCases.map(\.config))
    }

    @Test func selectionIncludesTheActualInstanceGenerationAndRegisteredMode() throws {
        let facade = RemoteDisplaySample.makeFacade()
        let id = RemoteDisplaySample.r14A.id
        let next = VirtualDisplayConfig.ModeConfig(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)
        facade.activeConfigs[id]?.modes.append(next)
        facade.generations[id] = 23
        let (_, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let runtime = environment.displayRuntime
        let items = DisplayItemMapper.buildItems(
            snapshot: runtime.makeSnapshot(), physicalDisplays: [], virtualDisplay: environment.virtualDisplay,
            sharing: environment.sharing, capture: environment.capture, displayRuntime: runtime
        )
        let item = try #require(items.first { $0.kind == .virtual(id) })
        #expect(item.modeChange(for: DisplayMode(next)) == .mode(.init(target: .independent(id), generation: 23), DisplayMode(next)))
        #expect(item.modeChange(for: .init(RemoteDisplaySample.r14A.config.modes[0])) == nil)
        #expect(item.modeChange(for: .init(RemoteDisplaySample.r27.config.modes[0])) == nil)
        #expect(items.first { $0.kind == .virtual(RemoteDisplaySample.r14B.id) }?.modeChange(for: DisplayMode(next)) == nil)
        let offline = try #require(items.first { $0.kind == .virtual(RemoteDisplaySample.r27.id) })
        #expect(offline.generation == nil && offline.currentMode == nil)
        #expect(offline.registeredModes.isEmpty)
        #expect(offline.virtualConfig?.modes.isEmpty == false)
    }

    @Test func roundedReadbackKeepsTheExactRegisteredModeSelected() throws {
        let facade = RemoteDisplaySample.makeFacade()
        let id = RemoteDisplaySample.r14A.id
        let alternate = VirtualDisplayConfig.ModeConfig(width: 1600, height: 900, refreshRate: 59.94, enableHiDPI: true)
        var registered = RemoteDisplaySample.r14A.config
        registered.modes[0].refreshRate = 59.94
        registered.modes.append(alternate)
        facade.activeConfigs[id] = registered
        let (source, _) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let item = try #require(source.presentation.items.first { $0.kind == .virtual(id) })
        #expect(item.refreshRateHz == 60)
        #expect(item.currentMode == DisplayMode(registered.modes[0]))
        #expect(item.modeChange(for: DisplayMode(registered.modes[0])) == nil)
        #expect(item.modeChange(for: DisplayMode(alternate)) == .mode(item.reference, DisplayMode(alternate)))
        #expect(facade.rebuildVirtualDisplayConfigIds.isEmpty)
    }

    @Test func liveSurfaceProvidesBothReadbackAndRegisteredModesBetweenControllerRefreshes() throws {
        let sample = RemoteDisplaySample.r14B
        let facade = RemoteDisplaySample.makeFacade(online: [.r14A: 121, .r14B: 122])
        let (workspace, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let old = try #require(workspace.presentation.items.first { $0.kind == .virtual(sample.id) })
        let exact = VirtualDisplayConfig.ModeConfig(width: 1600, height: 900, refreshRate: 59.94, enableHiDPI: true)
        let other = VirtualDisplayConfig.ModeConfig(width: 1280, height: 720, refreshRate: 59.94, enableHiDPI: true)
        facade.activeConfigs[sample.id]?.modes = [exact, other]
        facade.currentModes[sample.id] = .init(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)
        let row = try #require(workspace.presentation.items.first { $0.kind == .virtual(sample.id) })
        #expect(row.reference == old.reference)
        #expect(row.registeredModes == [DisplayMode(exact), DisplayMode(other)])
        #expect(row.currentMode == DisplayMode(exact))
        #expect(row.refreshRateHz == 60)
        #expect(row.logicalWidth == 1600 && row.pixelWidth == 3200)
        #expect(row.hasPendingChanges)
        #expect(row.modeChange(for: DisplayMode(other)) == .mode(row.reference, DisplayMode(other)))
        #expect(row.modeChange(for: DisplayMode(sample.config.modes[0])) == nil)
        let cached = try #require(environment.virtualDisplay.managedDisplays.first { $0.configId == sample.id })
        #expect(cached.currentMode == sample.config.modes[0])
    }

    @Test func reusedDisplayNumberNeverExposesThePreviousGenerationsModesOrStaleSelection() throws {
        let sample = RemoteDisplaySample.r14B
        let facade = RemoteDisplaySample.makeFacade(online: [.r14B: 122])
        facade.activeConfigs[sample.id]?.physicalWidth = 460
        let (_, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let runtime = environment.displayRuntime
        let registered = DisplayRuntimeVirtualDisplayMode(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)
        func project(generation: UInt64, current: DisplayRuntimeVirtualDisplayMode?) throws -> DisplayItem {
            let virtual = DisplayRuntimeVirtualDisplaySnapshot(
                runningConfigIDs: [sample.id], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
                managedDisplays: [
                    .init(configID: sample.id, serialNumber: sample.rawValue, displayID: 122, isLiveRuntime: true,
                          generation: generation, activeModes: [registered], currentMode: current)
                ], configs: runtime.currentVirtualDisplaySnapshot().configs, restoreFailureConfigIDs: []
            )
            let surfaces = DisplaySurfaceGraphBuilder.makeSurfaces(
                catalog: .empty, capture: .empty, sharing: .empty, virtualDisplay: virtual
            )
            let items = DisplayItemMapper.buildItems(
                snapshot: makeHomeRuntimeSnapshot(surfaces: surfaces, virtualDisplay: virtual),
                physicalDisplays: [], virtualDisplay: environment.virtualDisplay, sharing: environment.sharing,
                capture: environment.capture, displayRuntime: runtime
            )
            return try #require(items.first { $0.kind == .virtual(sample.id) })
        }

        let missing = try project(generation: 1, current: nil)
        #expect(missing.isModeUnverified && missing.currentMode == nil)
        let recovered = try project(generation: 1, current: registered)
        #expect(recovered.reference == missing.reference)
        #expect(recovered.currentMode == DisplayMode(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true))
        let replaced = try project(generation: 2, current: registered)
        #expect(replaced.generation == 2)
        #expect(replaced.diagonalInches != recovered.diagonalInches)
        #expect(replaced.diagonalInches == 14)
        #expect(replaced.registeredModes == recovered.registeredModes)
        #expect(replaced.currentMode == recovered.currentMode)
    }

    @Test func ambiguousMonitorDoesNotOfferAutomaticRestore() throws {
        let (_, environment) = makeDisplayWorkspace()
        let runtime = environment.displayRuntime
        var monitor = PhysicalDisplaySnapshot(
            displayID: 310, displayName: "P27", vendorNumber: 23, modelNumber: 72, serialNumber: 27,
            isBuiltIn: false, isMain: true, hardwareFormFactor: .externalMonitor,
            clarityKind: .enhanceableNonRetina, logicalWidth: 1600, logicalHeight: 900,
            pixelWidth: 1920, pixelHeight: 1080, backingScaleFactor: 1,
            refreshRateMilliHertz: 60_000, physicalDiagonalInches: 27, mirrorsDisplayID: nil,
            stableFingerprint: "23-72-serial-27", connectionID: UUID(), isActive: true
        )
        func projection(_ panel: PhysicalDisplaySnapshot) throws -> DisplayItem {
            let projection = DisplayItemMapper.buildItems(
                snapshot: runtime.makeSnapshot(), physicalDisplays: [panel], virtualDisplay: environment.virtualDisplay,
                sharing: environment.sharing, capture: environment.capture, displayRuntime: runtime
            )
            return try #require(projection.first)
        }
        monitor.hasUniqueSerial = false
        let ambiguous = try projection(monitor)
        #expect(!ambiguous.canRememberOnReconnect)
        #expect(!ambiguous.rememberOnReconnect)
        monitor.hasUniqueSerial = true
        let identified = try projection(monitor)
        #expect(identified.canRememberOnReconnect)
        #expect(identified.panelWidth == nil && identified.panelHeight == nil)
        #expect(identified.logicalWidth == 1600 && identified.pixelWidth == 1920)
        #expect(!identified.canCorrectPhysicalSize)
        monitor.panelPixelWidth = 2160
        monitor.panelPixelHeight = 3840
        let portrait = try projection(monitor)
        #expect(portrait.panelWidth == 2160 && portrait.panelHeight == 3840)
        #expect(portrait.preferredScale == portrait.scales.first)
        #expect(!portrait.scales.isEmpty && portrait.scales.allSatisfy { $0.logicalWidth < $0.logicalHeight })
        #expect(portrait.currentMode == nil)

        let unknown = try projection(PhysicalDisplaySnapshot(
            displayID: 311, displayName: "Panel", vendorNumber: 23, modelNumber: 72, serialNumber: 0,
            isBuiltIn: false, isMain: false, hardwareFormFactor: .externalMonitor,
            clarityKind: .enhanceableNonRetina, logicalWidth: 1080, logicalHeight: 1920,
            pixelWidth: 1080, pixelHeight: 1920, backingScaleFactor: 1,
            refreshRateMilliHertz: 60_000, physicalDiagonalInches: nil, mirrorsDisplayID: nil,
            stableFingerprint: "23-72-serial-0"
        ))
        #expect(unknown.diagonalInches == nil && unknown.canCorrectPhysicalSize)
        #expect(unknown.scales.isEmpty && unknown.preferredScale == nil)
    }

    @Test func failuresAndPendingDecisionsNeverReportAppliedOrRestored() {
        let restored = DisplayChangeFeedback(DisplayRuntimeChangeResult(status: .restored))
        let failed = DisplayChangeFeedback(DisplayRuntimeChangeResult(status: .failed, reason: "mirror_rejected"))
        let degraded = DisplayChangeFeedback(DisplayRuntimeChangeResult(status: .recoveryFailed, unrestored: ["mode"]))
        #expect(restored == .restored)
        #expect(failed == .failed)
        #expect(degraded == .recoveryFailed)
        #expect(failed.message != nil && degraded.message != nil)
        #expect(degraded.message != restored.message && failed.message != restored.message)
        #expect(DisplayChangeFeedback(VirtualDisplayInterruption.awaitingConfirmation) == .none)
        #expect(DisplayChangeFeedback(VirtualDisplayInterruption.restored) == restored)
        #expect(DisplayChangeFeedback(VirtualDisplayInterruption.recoveryFailed) == degraded)
        #expect(DisplayChangeFeedback(DisplayRuntimeTransactionStatus.completedWithRecoveryFailures) == degraded)
        #expect(DisplayChangeFeedback(DisplayRuntimeTransactionStatus.cancelled) == .none)
    }
}
