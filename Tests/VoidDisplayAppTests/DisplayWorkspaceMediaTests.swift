import Foundation
import Synchronization
import Testing
@testable import VoidDisplayApp
@testable import VoidDisplayCapture
@testable import VoidDisplayFoundation
@testable import VoidDisplayInterface
@testable import VoidDisplayRuntime
@testable import VoidDisplaySharing
@testable import VoidDisplayTestingSupport
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

private final class MediaPermission: ScreenCapturePermissionProvider {
    let granted = Mutex(false)
    nonisolated func preflight() -> Bool { granted.withLock { $0 } }
    nonisolated func request() -> Bool {
        Issue.record("The display workspace must not trigger a privacy prompt.")
        return false
    }
}

@MainActor
private final class MutableMediaPanel: PhysicalDisplayConnectionTracking {
    var connection = UUID()
    var mirror: UInt32?
    private(set) var reads = 0

    func disconnect(_ id: UInt32) {}

    func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot] {
        reads += 1
        return [.init(displayID: 310, displayName: "External", vendorNumber: 1, modelNumber: 1, serialNumber: 1,
               isBuiltIn: false, isMain: false, hardwareFormFactor: .externalMonitor, clarityKind: .enhanceableNonRetina,
               logicalWidth: 1920, logicalHeight: 1080, pixelWidth: 1920, pixelHeight: 1080, backingScaleFactor: 1,
               refreshRateMilliHertz: 60_000, physicalDiagonalInches: 24, mirrorsDisplayID: mirror,
               stableFingerprint: "external", connectionID: connection, isActive: mirror == nil)]
    }
}

@MainActor
@Suite(.serialized)
struct DisplayWorkspaceMediaTests {
    private let permission = MediaPermission()
    private let service = MockSharingService()
    private let facade = RemoteDisplaySample.makeFacade()

    private func makeWorkspace(granted: Bool, physical: any PhysicalDisplayConnectionTracking = HeadlessDisplayCatalog()) async -> DisplayWorkspace {
        permission.granted.withLock { $0 = granted }
        let ids: [UInt32] = [301, 302, 303] + physical.currentPhysicalDisplays().filter(\.isActive).map(\.displayID)
        let catalog = ScreenCaptureCatalogService(
            permissionProvider: permission,
            loadShareableDisplays: {
                ids.map { SharedMockSCDisplay.make(displayID: $0, width: 1920, height: 1080) }
            },
            activeDisplayIDsProvider: { Set(ids) },
            physicalDisplayProvider: physical
        )
        let env = AppBootstrap.makeEnvironment(
            preview: true, capturePreviewService: MockCapturePreviewService(), sharingService: service,
            virtualDisplayFacade: facade, physicalDisplayProvider: physical, catalogService: catalog
        )
        await env.waitForStartupTasks()
        let workspace = DisplayWorkspace(environment: env)
        workspace.copyLink = { _ in }
        workspace.openPreview = { _ in Issue.record("An unexpected preview was opened.") }
        return workspace
    }

    @Test func projectionUsesOneCatalogReadingAndRechecksConnectionOnNextUpdate() async throws {
        let panel = MutableMediaPanel()
        let workspace = await makeWorkspace(granted: true, physical: panel)
        let initial = panel.reads
        let first = try #require(workspace.presentation.items.first { $0.kind == .externalEnhanceable })
        #expect(first.primary.target == .physical(panel.connection))
        #expect(first.isEnabled)
        #expect(panel.reads == initial + 1)
        panel.connection = UUID()
        let second = try #require(workspace.presentation.items.first { $0.kind == .externalEnhanceable })
        #expect(second.primary.target == .physical(panel.connection))
        #expect(second.reference != first.reference)
        #expect(second.isEnabled)
        #expect(panel.reads == initial + 2)
        #expect(!workspace.canResetConfigurations)
        #expect(panel.reads == initial + 2)
    }

    #if DEBUG
    @Test func suspendedStreamRechecksOwnershipOnEveryStart() async throws {
        _ = await makeWorkspace(granted: true, physical: MutableMediaPanel())
        let serial = Mutex<UInt32?>(RemoteDisplaySample.r14A.rawValue)
        let authorization = AcceptanceLaunch.captureAuthorization(
            for: facade, bundle: PersistenceContext.acceptanceBundleIdentifier,
            onlineSerial: { _ in serial.withLock { $0 } }
        )
        let authorize = try #require(authorization)
        let starts = Mutex(0)
        let stops = Mutex(0)
        let activity = DisplayCaptureStreamActivity(
            displayID: 302, authorizeCapture: authorize,
            start: { starts.withLock { $0 += 1 } },
            stop: { stops.withLock { $0 += 1 } }
        )
        try authorize(302)
        for changed in [UInt32(82), nil] {
            serial.withLock { $0 = changed }
            await #expect(throws: AcceptanceLaunch.CaptureFailure.self) { try await activity.setActive(true) }
            #expect(starts.withLock { $0 } == 0)
        }
        serial.withLock { $0 = RemoteDisplaySample.r14A.rawValue }
        try await activity.setActive(true)
        try await activity.setActive(false)
        serial.withLock { $0 = nil }
        await #expect(throws: AcceptanceLaunch.CaptureFailure.self) { try await activity.setActive(true) }
        #expect(starts.withLock { $0 } == 1)
        #expect(stops.withLock { $0 } == 1)
    }

    @Test func acceptanceRejectsPhysicalAndReusedOutputsBeforePreviewOrSharing() async throws {
        let source = await makeWorkspace(granted: true, physical: MutableMediaPanel())
        let serial = Mutex<UInt32?>(RemoteDisplaySample.r14A.rawValue)
        let authorization = AcceptanceLaunch.captureAuthorization(
            for: facade, bundle: PersistenceContext.acceptanceBundleIdentifier,
            onlineSerial: { _ in serial.withLock { $0 } }
        )
        let check = try #require(authorization)
        #expect(AcceptanceLaunch.captureAuthorization(for: facade, bundle: PersistenceContext.defaultBundleIdentifier) == nil)
        #expect(AcceptanceLaunch.captureAuthorization(for: facade, bundle: PersistenceContext.uiBundleIdentifier) == nil)
        let created = Mutex<[UInt32]>([])
        let registry = DisplayCaptureRegistry(authorizeCapture: check, captureSessionFactory: { display, _, _, _ in
            created.withLock { $0.append(display.displayID) }
            return TestAppDisplayCaptureSession()
        })
        let workspace = workspaceWithRuntime(source.runtime, environment: source.environment, captureRegistry: registry)
        let panel = try #require(workspace.presentation.items.first { $0.kind == .externalEnhanceable })
        let owned = try #require(workspace.presentation.items.first { $0.kind == .virtual(RemoteDisplaySample.r14A.id) })
        let mock = SendableDisplay(SharedMockSCDisplay.make(displayID: 302, width: 1920, height: 1080))
        #expect(await workspace.perform(.share(panel.reference, enabled: true), from: .studio).status == .cancelled)
        #expect(await workspace.perform(.preview(panel.reference, enabled: true), from: .menuBar).status == .cancelled)
        #expect(throws: AcceptanceLaunch.CaptureFailure.self) { try check(310) }
        serial.withLock { $0 = 82 }
        #expect(await workspace.perform(.share(owned.reference, enabled: true), from: .studio).status == .cancelled)
        #expect(await workspace.perform(.preview(owned.reference, enabled: true), from: .studio).status == .cancelled)
        await #expect(throws: AcceptanceLaunch.CaptureFailure.self) { try await registry.acquirePreview(display: mock) }
        #expect(service.startWebServiceCallCount == 0)
        #expect(service.startSharingCallCount == 0)
        #expect(workspace.environment.capture.screenPreviewSessions.isEmpty)
        #expect(created.withLock { $0.isEmpty })

        serial.withLock { $0 = RemoteDisplaySample.r14A.rawValue }
        let preview = try await registry.acquirePreview(display: mock)
        #expect(created.withLock { $0 } == [302])
        #expect(await workspace.perform(.share(owned.reference, enabled: true), from: .studio).status == .applied)
        #expect(service.activeSharingDisplayIDs == [302])
        serial.withLock { $0 = nil }
        await #expect(throws: AcceptanceLaunch.CaptureFailure.self) { try await registry.acquireShare(display: mock) }
        #expect(created.withLock { $0 } == [302])
        #expect(await workspace.perform(.share(owned.reference, enabled: false), from: .studio).status == .applied)
        #expect(service.activeSharingDisplayIDs.isEmpty)
        preview.cancel()
        await registry.shutdown()
    }
    #endif

    @Test func stoppingOneOfTwoRoutesKeepsOtherRouteAndPreviewAttached() async throws {
        let workspace = await makeWorkspace(granted: true)
        let first = try #require(workspace.presentation.items.first { $0.kind == .virtual(RemoteDisplaySample.r14A.id) })
        let second = try #require(workspace.presentation.items.first { $0.kind == .virtual(RemoteDisplaySample.r14B.id) })
        service.sharePagePathByDisplayID = [302: "/display/1/first", 303: "/display/2/second"]
        var links: [UInt32: String] = [:]
        workspace.onShareStarted = { id, resolution in links[id] = try? resolution.get().path }
        var previews = 0
        workspace.openPreview = { _ in previews += 1 }
        #expect(await workspace.perform(.preview(first.reference, enabled: true), from: .studio).status == .applied)
        #expect(await workspace.perform(.share(first.reference, enabled: true), from: .studio).status == .applied)
        #expect(await workspace.perform(.share(second.reference, enabled: true), from: .menuBar).status == .applied)
        #expect(links == service.sharePagePathByDisplayID)
        #expect(service.activeSharingDisplayIDs == [302, 303])
        #expect(previews == 1)
        #expect(await workspace.perform(.share(first.reference, enabled: false), from: .menuBar).status == .applied)
        #expect(workspace.shareAddress(for: first.reference) == nil)
        #expect(workspace.shareAddress(for: second.reference)?.hasSuffix("/display/2/second") == true)
        #expect(workspace.environment.capture.screenPreviewSessions.map(\.displayID) == [302])
        #expect(service.activeSharingDisplayIDs == [303])
        #expect(service.isWebServiceRunning)
        #expect(await workspace.perform(.preview(first.reference, enabled: false), from: .studio).status == .applied)
        #expect(await workspace.perform(.share(second.reference, enabled: false), from: .studio).status == .applied)
        #expect(workspace.environment.capture.screenPreviewSessions.isEmpty)
        #expect(service.activeSharingDisplayIDs.isEmpty)
        #expect(!service.isWebServiceRunning)
        #expect(workspace.runtime.currentConsumerLeaseSnapshot().isEmpty)
    }

    @Test(arguments: [true, false])
    func changingMirrorOrReusingPanelNumberCannotExposeOldShare(reusedID: Bool) async throws {
        let physical = MutableMediaPanel()
        let source = await makeWorkspace(granted: true, physical: physical)
        let panel = try #require(source.presentation.items.first { $0.kind == .externalEnhanceable })
        service.sharePagePathByDisplayID[310] = "/display/310/test-only"
        #expect(source.output(for: panel.reference) == 310)
        #expect(await source.perform(.share(panel.reference, enabled: true), from: .studio).status == .applied)
        #expect(service.activeSharingDisplayIDs == [310])
        #expect(source.shareAddress(for: panel.reference) != nil)

        if reusedID { physical.connection = UUID() } else { physical.mirror = 303 }
        let changed = try #require(source.presentation.items.first { $0.kind == .externalEnhanceable })
        #expect(!changed.isSharing && !changed.hasShareLink && !changed.hasCompanion)
        #expect(source.output(for: changed.reference) == nil)
        #expect(source.shareAddress(for: changed.reference) == nil)
        if reusedID {
            await source.topologyChanged()
            #expect(source.output(for: changed.reference) == 310)
            #expect(source.shareAddress(for: changed.reference) == nil)
        } else {
            #expect(await source.perform(.share(panel.reference, enabled: false), from: .menuBar).status == .applied)
        }
        #expect(service.activeSharingDisplayIDs.isEmpty)
        #expect(service.startSharingCallCount == 1)
    }

    @Test func inactivePhysicalPanelDoesNotRequestPermissionOrStartSharing() async throws {
        struct Inactive: PhysicalDisplayConnectionTracking {
            let connectionID = UUID()
            func disconnect(_ id: UInt32) {}
            func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot] {
                [.init(displayID: 310, displayName: "Inactive", vendorNumber: 1, modelNumber: 1, serialNumber: 1,
                       isBuiltIn: true, isMain: false, hardwareFormFactor: .macBookBuiltIn, clarityKind: .nativeRetina,
                       logicalWidth: 1440, logicalHeight: 900, pixelWidth: 2880, pixelHeight: 1800, backingScaleFactor: 2,
                       refreshRateMilliHertz: nil, physicalDiagonalInches: 13, mirrorsDisplayID: nil,
                       stableFingerprint: "inactive", connectionID: connectionID, isActive: false)]
            }
        }
        let source = await makeWorkspace(granted: false, physical: Inactive())
        let panel = try #require(source.presentation.items.first { $0.kind == .builtInRetina })
        #expect(!panel.isEnabled && panel.unavailableReason != nil)
        #expect(await source.perform(.share(panel.reference, enabled: true), from: .studio).status == .failed)
        #expect(source.presentation.retry == nil)
        #expect(service.startWebServiceCallCount == 0)
    }

    @Test func resettingSettingsCannotBypassLiveOutputProtection() async throws {
        let workspace = await makeWorkspace(granted: false)
        #expect(!workspace.canResetConfigurations)
        #expect(workspace.resetConfigurations().status == .failed)
        #expect(facade.resetAllVirtualDisplayDataCallCount == 0)
        #expect(facade.currentRunningConfigIds.count == 3)
        #expect(facade.currentDisplayConfigs == RemoteDisplaySample.allCases.map(\.config))
    }

    @Test func pendingPermissionCannotBeReplayedAfterSelectionChangeOrGenerationReplacement() async throws {
        let workspace = await makeWorkspace(granted: false)
        let item = try #require(workspace.presentation.items.first)
        let request = DisplayIntent.preview(item.reference, enabled: true)
        #expect(await workspace.perform(request, from: .studio).status == .needsPermission)
        let first = try #require(workspace.presentation.retry)
        await workspace.perform(.cancelRetry(first.id), from: .compact)
        #expect(await workspace.perform(.retry(first.id), from: .studio).status == .cancelled)
        #expect(await workspace.perform(request, from: .studio).status == .needsPermission)
        let second = try #require(workspace.presentation.retry)
        #expect(first.id != second.id)
        facade.generations[RemoteDisplaySample.r13.id] = 8
        permission.granted.withLock { $0 = true }
        #expect(await workspace.perform(.retry(second.id), from: .studio).status == .cancelled)
        #expect(workspace.presentation.retry == nil)
        #expect(workspace.runtime.currentConsumerLeaseSnapshot().isEmpty)
        #expect(service.startWebServiceCallCount == 0)
    }

    @Test func cancellingAnAuthorizedRetryDuringAcquisitionReleasesOnlyItsOwnRoute() async throws {
        let workspace = await makeWorkspace(granted: false)
        let item = try #require(workspace.presentation.items.first)
        let request = DisplayIntent.share(item.reference, enabled: true)
        #expect(await workspace.perform(request, from: .studio).status == .needsPermission)
        let pending = try #require(workspace.presentation.retry)
        permission.granted.withLock { $0 = true }
        workspace.copyLink = { _ in Issue.record("A cancelled request must not copy a link.") }
        let gate = TestEventGate("workspace share")
        defer { gate.cancel() }
        service.startSharingHandler = { [service] display in
            try await gate.pause()
            service.hasAnyActiveSharing = true
            service.activeSharingDisplayIDs.insert(display.displayID)
            return .started(())
        }
        let operation = Task { await gate.observing { await workspace.perform(.retry(pending.id), from: .studio) } }
        try await gate.waitForEntry()
        #expect(workspace.presentation.retry == pending)
        await workspace.perform(.cancelRetry(pending.id), from: .compact)
        #expect(gate.release())
        #expect(await operation.value.status == .cancelled)
        service.startSharingHandler = nil
        #expect(!service.isWebServiceRunning)
        #expect(service.activeSharingDisplayIDs.isEmpty)
        #expect(workspace.presentation.retry == nil)
        #expect(await workspace.perform(.retry(pending.id), from: .studio).status == .cancelled)
    }

    @Test func failedActivationCannotStartListenerAndDoesNotChangeLoginChoice() async throws {
        let workspace = await makeWorkspace(granted: true)
        let item = try #require(workspace.presentation.items.last)
        #expect(!item.isEnabled)
        facade.enableRuntimeDisplayError = CocoaError(.fileReadUnknown)
        let result = await workspace.perform(.share(item.reference, enabled: true), from: .studio)
        #expect(result.status == .failed)
        #expect(result.message != nil)
        #expect(facade.enableRuntimeDisplayCallCount == 1)
        #expect(facade.setRestoreOnLoginCallCount == 0)
        #expect(service.startWebServiceCallCount == 0)
        #expect(service.startSharingCallCount == 0)
    }

    @Test func refreshAndTrialKeepSharingAndDoNotReplayClipboardOrChangeOtherHosts() async throws {
        let id = RemoteDisplaySample.r14A.id
        let mode = VirtualDisplayConfig.ModeConfig(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)
        facade.activeConfigs[id]?.modes.append(mode)
        let workspace = await makeWorkspace(granted: true)
        let a = try #require(workspace.presentation.items.first { $0.kind == .virtual(id) })
        let b = try #require(workspace.presentation.items.first { $0.kind == .virtual(RemoteDisplaySample.r14B.id) })
        service.sharePagePathByDisplayID[303] = "/display/303/test-only"
        var copied: [String] = []
        workspace.copyLink = { copied.append($0) }
        #expect(await workspace.perform(.share(b.reference, enabled: true), from: .menuBar).status == .applied)
        #expect(copied.count == 1)
        #expect(service.activeSharingDisplayIDs == [303])
        let operation = Task { await workspace.perform(.mode(a.reference, DisplayMode(mode)), from: .studio) }
        try #require(await waitForDisplayTrial(workspace.runtime))
        let trial = try #require(workspace.presentation.trial)
        for _ in 0..<4 {
            let state = workspace.presentation
            #expect(state.trial?.id == trial.id)
            #expect(state.items.first { $0.reference == b.reference }?.isSharing == true)
        }
        await workspace.perform(.decideTrial(trial.id, keep: false), from: .compact)
        #expect(await operation.value.status == .restored)
        #expect(facade.currentModes[id] == RemoteDisplaySample.r14A.config.modes[0])
        #expect(copied.count == 1)
        #expect(service.startSharingCallCount == 1)
        #expect(service.activeSharingDisplayIDs == [303])
        #expect(await workspace.perform(.share(b.reference, enabled: false), from: .studio).status == .applied)
        #expect(!service.isWebServiceRunning)
        #expect(workspace.shareAddress(for: b.reference) == nil)
    }

    @Test func stopLastRouteWhileNewOneIsStartingDoesNotStopListener() async throws {
        let workspace = await makeWorkspace(granted: true)
        let first = try #require(workspace.presentation.items.first)
        let second = try #require(workspace.presentation.items.first { $0.kind == .virtual(RemoteDisplaySample.r14A.id) })
        #expect(await workspace.perform(.share(first.reference, enabled: true), from: .studio).status == .applied)
        let gate = TestEventGate("workspace share")
        defer { gate.cancel() }
        service.startSharingHandler = { [service] display in
            try await gate.pause()
            service.hasAnyActiveSharing = true
            service.activeSharingDisplayIDs.insert(display.displayID)
            return .started(())
        }
        let pending = Task { await gate.observing { await workspace.perform(.share(second.reference, enabled: true), from: .menuBar) } }
        try await gate.waitForEntry()
        await workspace.perform(.share(first.reference, enabled: false), from: .menuBar)
        #expect(service.isWebServiceRunning)
        #expect(service.activeSharingDisplayIDs.isEmpty)
        #expect(gate.release())
        #expect(await pending.value.status == .applied)
        service.startSharingHandler = nil
        #expect(service.startWebServiceCallCount == 1)
        #expect(service.activeSharingDisplayIDs == [302])
        await workspace.perform(.share(second.reference, enabled: false), from: .compact)
        #expect(!service.isWebServiceRunning)
    }

    @Test(arguments: [false, true])
    func failedStartOnlyClosesOwnedService(preexisting: Bool) async throws {
        service.isWebServiceRunning = preexisting
        service.startSharingHandler = { _ in throw CocoaError(.fileReadUnknown) }
        let workspace = await makeWorkspace(granted: true)
        let item = try #require(workspace.presentation.items.first)
        let result = await workspace.perform(.share(item.reference, enabled: true), from: .studio)
        #expect(result.status == .failed)
        #expect(service.isWebServiceRunning == preexisting)
        #expect(service.startWebServiceCallCount == (preexisting ? 0 : 1))
        #expect(workspace.runtime.currentConsumerLeaseSnapshot().isEmpty)
    }
}
