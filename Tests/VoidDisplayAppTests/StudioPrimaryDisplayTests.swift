@testable import VoidDisplayInterface
import Foundation
import Testing
@testable import VoidDisplayApp
@testable import VoidDisplayFoundation
@testable import VoidDisplayRuntime
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

@MainActor
struct StudioPrimaryDisplayTests {
    @Test func choosingBAndReorderingAOnlyWritesOnePrimaryRequest() async throws {
        let facade = RemoteDisplaySample.makeFacade()
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let runtime = environment.displayRuntime
        let displays = environment.virtualDisplay
        let b = RemoteDisplaySample.r14B.id
        let a = RemoteDisplaySample.r14A.id
        let initial = displays.displayConfigs.map(\.id)
        let initialHosts = facade.runtimeDisplayIDByConfigId
        let studio = DisplayItemMapper.buildItems(
            snapshot: runtime.makeSnapshot(), physicalDisplays: [], virtualDisplay: displays,
            sharing: environment.sharing, capture: environment.capture, displayRuntime: runtime
        )
        let choice = try #require(studio.first { $0.kind == .virtual(b) }?.primary)
        #expect(choice.canSelect)
        #expect(choice.target == .independent(b))
        #expect(studio.first { $0.kind == .virtual(RemoteDisplaySample.r27.id) }?.primary.canSelect == false)
        let item = try #require(studio.first { $0.primary == choice })
        let result = await controller.perform(.setPrimary(item.reference), from: .studio)
        #expect(result.status == .applied)
        #expect(displays.preferredPrimary == .independent(b))
        #expect(displays.displayConfigs.map(\.id) == initial)
        let reordered = [a] + initial.filter { $0 != a }
        let changed = await controller.perform(.reorder(reordered), from: .compact)
        #expect(changed.status == .saved)
        #expect(displays.displayConfigs.map(\.id) == reordered)
        #expect(facade.primaryRequests == [.independent(b)])
        #expect(facade.primaryRestoreRequests.isEmpty)
        #expect(facade.runtimeDisplayIDByConfigId == initialHosts)
        #expect(facade.currentDisplayConfigs.first { $0.id == b }?.restoreOnLogin == false)
        let menu = controller.presentation
        let bRow = try #require(menu.items.first { $0.kind.virtualConfigID == b })
        #expect(bRow.primary.isPreferred)
        #expect(!bRow.primary.isCurrent)
        #expect(bRow.primary.canSelect)
    }

    @Test func primaryFailureShowsWhenRestoreAlsoFailsAndDoesNotChangePreference() async throws {
        let facade = RemoteDisplaySample.makeFacade()
        let r13 = RemoteDisplaySample.r13.id
        facade.preferredPrimary = .independent(r13)
        facade.primaryResult = .init(failure: .persistenceFailed, compensation: .degraded, persistence: .failed)
        let (workspace, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let ref = try #require(workspace.presentation.items.first { $0.kind == .virtual(RemoteDisplaySample.r14B.id) }?.reference)
        let alert = await workspace.perform(.setPrimary(ref), from: .studio)
        #expect(alert.status == .recoveryFailed)
        let message = try #require(alert.message)
        #expect(message.contains("Could not save"))
        #expect(message.contains("could not be fully restored"))
        #expect(environment.virtualDisplay.preferredPrimary == .independent(r13))
        let trace = try #require(environment.displayRuntime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.kind == .setPrimary)
        #expect(trace.primaryResult?.compensation == .degraded)
    }

    @Test func companionMainBelongsToTheConnectionAndNeverBecomesASelectableScreen() {
        let connection = UUID()
        let companionID = UUID()
        let panel = PhysicalDisplaySnapshot(
            displayID: 310, displayName: "P27", vendorNumber: 23, modelNumber: 72, serialNumber: 27,
            isBuiltIn: false, isMain: false, hardwareFormFactor: .externalMonitor,
            clarityKind: .enhanceableNonRetina, logicalWidth: 1600, logicalHeight: 900,
            pixelWidth: 1920, pixelHeight: 1080, backingScaleFactor: 1,
            refreshRateMilliHertz: 60_000, physicalDiagonalInches: 27, mirrorsDisplayID: 311,
            stableFingerprint: "23-72-serial-27", connectionID: connection, isActive: false
        )
        let catalog = DisplayRuntimeCatalogSnapshot(
            hasScreenCapturePermission: false, lastPreflightPermission: nil, lastRequestPermission: nil,
            isLoadingDisplays: false, hasLoadError: false, lastLoadError: nil, loadedDisplays: [],
            topologySignature: [
                .init(displayID: 310, isMain: false, pixelWidth: 1920, pixelHeight: 1080, refreshRateMilliHertz: 60_000,
                      mirrorsDisplayID: 311, hardwareFormFactor: .externalMonitor,
                      connectionID: connection, isActive: false),
                .init(displayID: 311, isMain: true, pixelWidth: 3200, pixelHeight: 1800, refreshRateMilliHertz: 60_000,
                      mirrorsDisplayID: nil, hardwareFormFactor: .virtualCanvas)
            ]
        )
        let virtual = DisplayRuntimeVirtualDisplaySnapshot(
            runningConfigIDs: [], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
            managedDisplays: [
                .init(configID: companionID, serialNumber: 311, displayID: 311, isLiveRuntime: true,
                      isCompanion: true, companionTargetDisplayID: 310, companionConnectionID: connection)
            ], configs: [], restoreFailureConfigIDs: [],
            preferredPrimary: .independent(RemoteDisplaySample.r13.id)
        )
        let surfaces = DisplaySurfaceGraphBuilder.makeSurfaces(
            catalog: catalog, capture: .empty, sharing: .empty, virtualDisplay: virtual
        )
        let snapshot = makeHomeRuntimeSnapshot(surfaces: surfaces, catalog: catalog, virtualDisplay: virtual)
        let primary = PrimaryDisplayPresentation(physical: panel, snapshot: snapshot)
        #expect(primary.target == .physical(connection))
        #expect(primary.isCurrent && !primary.isPreferred)
        #expect(primary.canSelect)
        #expect(!PrimaryDisplayPresentation(independent: companionID, snapshot: snapshot).canSelect)
        #expect(snapshot.sharingOutput(for: panel) == 311)
        let (_, environment) = makeDisplayWorkspace()
        let item = DisplayItemMapper.buildItems(
            snapshot: snapshot, physicalDisplays: [panel], virtualDisplay: environment.virtualDisplay,
            sharing: environment.sharing, capture: environment.capture, displayRuntime: environment.displayRuntime
        ).first
        #expect(item?.hasCompanion == true && item?.isEnabled == true)
        #expect(item?.currentMode == nil)
        #expect(item?.powerIntent == .disableEnhancement(.init(target: .physical(connection), generation: nil)))
        var replacement = panel
        replacement.connectionID = UUID()
        replacement.hasUniqueSerial = false
        let stale = PrimaryDisplayPresentation(physical: replacement, snapshot: snapshot)
        #expect(!stale.canSelect && stale.isSessionOnly)
        #expect(!stale.isCurrent)
        #expect(snapshot.sharingOutput(for: replacement) == nil)
    }
}
