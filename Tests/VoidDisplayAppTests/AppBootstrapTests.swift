@testable import VoidDisplayApp
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayCapture
@testable import VoidDisplaySharing
@testable import VoidDisplayRuntime
@testable import VoidDisplayObservability
@testable import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport
@testable import VoidDisplayVirtualDisplayTestingSupport
import Darwin
import AppKit
import Foundation
import Testing

@MainActor
@Suite(.serialized)
struct AppBootstrapTests {
    @Test func dedicatedLaunchRolesRejectMissingOrMixedInputs() {
        let id = PersistenceContext.testIsolationIDEnvironmentKey
        let ui = [UITestRuntime.modeEnvironmentKey: "1", id: UUID().uuidString]
        let app = [id: UUID().uuidString, "VOIDDISPLAY_ACCEPTANCE_NONCE": UUID().uuidString]
        let args = ["-sharing.preferredPort", "40321"]
        let acceptance = PersistenceContext.acceptanceBundleIdentifier
        let automated = PersistenceContext.uiBundleIdentifier
        #expect(AppLaunchRole.resolve(
            bundle: PersistenceContext.defaultBundleIdentifier, environment: [:],
            arguments: ["/tmp/name.xctest/VoidDisplay.app/Contents/MacOS/VoidDisplay", "example.xctest"]
        ) == .daily)
        #expect(AppLaunchRole.resolve(bundle: PersistenceContext.defaultBundleIdentifier, environment: app) == nil)
        #expect(AppLaunchRole.resolve(bundle: automated, environment: ui) == .ui)
        #expect(AppLaunchRole.resolve(bundle: automated, environment: [UITestRuntime.modeEnvironmentKey: "1"]) == nil)
        #expect(AppLaunchRole.resolve(bundle: automated, environment: app) == nil)
        #expect(AppLaunchRole.resolve(bundle: acceptance, environment: ui, arguments: args) == nil)
        #expect(AppLaunchRole.resolve(bundle: acceptance, environment: app, arguments: []) == nil)
        #expect(AppLaunchRole.resolve(bundle: acceptance, environment: app, arguments: args, developmentSigned: { false }) == nil)
        #if DEBUG
        #expect(AppLaunchRole.resolve(bundle: acceptance, environment: app, arguments: args, developmentSigned: { true }) == .acceptance)
        #endif
        let locks = Set([automated, acceptance, PersistenceContext.defaultBundleIdentifier].map {
            AppSingleInstanceGuard.lockFileName(bundleIdentifier: $0)
        })
        #expect(locks.count == 3)
    }

    @Test func isolatedLinksAndLoginChangesNeverReachSystemServices() async {
        let (workspace, environment) = makeDisplayWorkspace()
        await environment.waitForStartupTasks()
        var copied: [String] = []
        AppLaunchRole.ui.configureLinks(in: workspace) { copied.append($0) }
        workspace.copyLink("memory")
        #expect(copied.isEmpty)
        #expect(environment.launchAtLogin is StubLaunchAtLoginService)
        AppLaunchRole.daily.configureLinks(in: workspace) { copied.append($0) }
        workspace.copyLink("daily")
        #expect(copied == ["daily"])
    }

    #if DEBUG
    @Test func acceptanceOnlyDeliversNewlyResolvedLinksOnItsPipe() throws {
        let pipe = Pipe()
        let nonce = UUID().uuidString
        let output = pipe.fileHandleForWriting
        #expect(AcceptanceLaunch.open(nonce: nil, output: output.fileDescriptor) == nil)
        let address = try #require(URL(string: "http://127.0.0.1:41111/display/2/example"))
        do {
            let channel = try #require(AcceptanceLaunch.open(nonce: nonce, output: output.fileDescriptor))
            #expect(AcceptanceLaunch.open(nonce: nonce, output: output.fileDescriptor) == nil)
            try output.write(contentsOf: Data("unrelated stdout\n".utf8))
            channel.ready(permission: false)
            channel.deliver(displayID: 42, resolution: .failure(.lanUnavailable))
            channel.deliver(displayID: 73, resolution: .success(address))
        }
        try #require(fcntl(pipe.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) == 0)
        let data = try #require(try pipe.fileHandleForReading.readToEnd())
        let records = try data.split(separator: 10).map {
            try #require(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
        #expect(records.compactMap { $0["kind"] as? String } == ["ready", "noAddress", "share"])
        #expect(records.compactMap { $0["displayID"] as? UInt32 } == [42, 73])
        #expect(records.compactMap { $0["permission"] as? Bool } == [false])
        #expect(records.compactMap { $0["request"] as? Int } == [1, 2])
        #expect(records.allSatisfy { $0["nonce"] as? String == nonce && $0["pid"] as? Int32 == getpid() })
        #expect(records.compactMap { $0["url"] as? String } == [address.absoluteString])
    }
    #endif

    @Test func terminationCancelsRuntimeStartupRestoreOwner() async throws {
        let environment = AppBootstrap.makeEnvironment(
            preview: true, capturePreviewService: MockCapturePreviewService(),
            sharingService: MockSharingService(), virtualDisplayFacade: MockVirtualDisplayFacade(),
            isRunningUnderXCTestOverride: true
        )
        await environment.waitForStartupTasks()
        let gate = TestEventGate("startup restore owner")
        defer { gate.cancel() }
        let owner = Task {
            do { try await gate.pause() } catch is CancellationError {} catch { Issue.record(error) }
            return DisplayRuntimeStartupRestoreResult(
                runID: .init(), status: .succeededNoOp, source: .startup, duplicateBehavior: .started,
                configLoadTrace: .init(loadResult: .succeeded(configs: [])),
                configResults: [], traceIDs: [], coalescedRequestCount: 0
            )
        }
        environment.displayRuntime.activeStartupRestoreTask = owner
        try await gate.waitForEntry()
        await environment.prepareForTermination()
        #expect(owner.isCancelled)
        _ = await owner.value
        #expect(gate.waiterCount == 0)
    }

    @Test func terminationWaitsForCleanupAndRepliesOnce() async throws {
        let cleanup = AppTerminationCleanup()
        let gate = TestEventGate("termination cleanup")
        defer { gate.cancel() }
        var replies = 0
        cleanup.install {
            do { try await gate.pause() }
            catch { Issue.record(error) }
        }
        #expect(cleanup.requestTermination { replies += 1 } == .terminateLater)
        #expect(cleanup.requestTermination { replies += 1 } == .terminateLater)
        try await gate.waitForEntry()
        #expect(replies == 0)
        #expect(gate.release())
        try #require(await waitUntil { replies == 1 })
        #expect(gate.entryCount == 1)
        #expect(replies == 1)
        #expect(cleanup.requestTermination { replies += 1 } == .terminateNow)
        #expect(replies == 1)
    }

    @Test func terminationWithoutCleanupCanProceedImmediately() {
        #expect(AppTerminationCleanup().requestTermination {
            Issue.record("Immediate termination must not send a delayed reply.")
        } == .terminateNow)
    }

    @Test func runtimeExecutorValidationAcceptsSuccessfulTerminalResults() throws {
        try AppBootstrap.requireSuccessfulRuntimeResult(
            status: .completed,
            commandSucceeded: true,
            operation: .create
        )
        for status in [DisplayRuntimeTransactionStatus.completedWithRecoveryFailures, .recoveryFailed] {
            #expect(throws: VirtualDisplayInterruption.recoveryFailed) {
                try AppBootstrap.requireSuccessfulRuntimeResult(
                    status: status, commandSucceeded: true, operation: .editAndRebuild
                )
            }
        }
    }

    @Test func runtimeExecutorValidationRejectsFailedCancelledAndCommandFailureResults() {
        #expect(throws: DisplayRuntimeExecutorError.self) {
            try AppBootstrap.requireSuccessfulRuntimeResult(
                status: .failed,
                commandSucceeded: true,
                operation: .create
            )
        }
        #expect(throws: VirtualDisplayInterruption.cancelled) {
            try AppBootstrap.requireSuccessfulRuntimeResult(
                status: .cancelled,
                commandSucceeded: true,
                operation: .delete
            )
        }
        #expect(throws: DisplayRuntimeExecutorError.self) {
            try AppBootstrap.requireSuccessfulRuntimeResult(
                status: .completed,
                commandSucceeded: false,
                operation: .rebuild
            )
        }
    }

    @Test func runtimeExecutorRequiresCreatedConfigID() throws {
        let configID = UUID()
        #expect(try AppBootstrap.requireCreatedConfigID(configID) == configID)
        #expect(throws: DisplayRuntimeExecutorError.self) {
            try AppBootstrap.requireCreatedConfigID(nil)
        }
    }

    @Test func runtimeExecutorMapsThrownErrorsAtCompositionBoundary() async {
        await expectRuntimeExecutorError(operation: .create, reason: "runtime_operation_failed") {
            throw RuntimeExecutorProbeError.failed
        }
        await expectRuntimeExecutorError(operation: .delete, reason: "cancelled") {
            throw CancellationError()
        }
        await expectRuntimeExecutorError(operation: .rebuild, reason: "known_failure") {
            throw DisplayRuntimeExecutorError(operation: .rebuild, reason: "known_failure")
        }
    }

    @Test func runtimeExecutorRetainsUnderlyingFailureInDiagnostics() async {
        let cause = NSError(domain: "RuntimeExecutorProbe", code: 73)
        do {
            let _: Void = try await AppBootstrap.performRuntimeOperation(operation: .create) { throw cause }
            Issue.record("Expected a runtime executor error")
        } catch let error as DisplayRuntimeExecutorError {
            #expect(error.errorDescription == String(localized: "Create failed."))
            #expect((error.underlyingError as? NSError) === cause)
            #expect(String(describing: error).contains(cause.domain))
        } catch {
            Issue.record("Unexpected error type")
        }
    }

    @Test func runtimeExecutorPreservesAlreadyWrappedFailure() async {
        let cause = NSError(domain: "RuntimeExecutorProbe", code: 73)
        let wrapped = DisplayRuntimeExecutorError(operation: .rebuild, reason: "known_failure", underlyingError: cause)
        do {
            let _: Void = try await AppBootstrap.performRuntimeOperation(operation: .delete) { throw wrapped }
            Issue.record("Expected a runtime executor error")
        } catch let error as DisplayRuntimeExecutorError {
            #expect(error.operation == .rebuild)
            #expect(error.reason == "known_failure")
            #expect((error.underlyingError as? NSError) === cause)
        } catch {
            Issue.record("Unexpected error type")
        }
    }

    @Test func runtimeExecutorUsesRunningFailureMessage() {
        let enableError = DisplayRuntimeExecutorError(
            operation: .setRunning(true),
            reason: "runtime_operation_failed"
        )
        let disableError = DisplayRuntimeExecutorError(
            operation: .setRunning(false),
            reason: "runtime_operation_failed"
        )

        #expect(enableError.errorDescription == String(localized: "Enable failed."))
        #expect(disableError.errorDescription == String(localized: "Disable failed."))
    }

    @Test func runtimeExecutorMapsRunningFailureThroughLiveWiring() async {
        let config = VirtualDisplayConfig(
            displayName: "Executor Boundary",
            serialNum: 88,
            physicalWidth: 300,
            physicalHeight: 200,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            restoreOnLogin: true
        )
        let virtualDisplay = MockVirtualDisplayFacade()
        let other = RemoteDisplaySample.r13
        virtualDisplay.currentDisplayConfigs = [config, other.config]
        virtualDisplay.currentRunningConfigIds = [config.id, other.id]
        virtualDisplay.runtimeDisplayIDByConfigId[other.id] = 301
        virtualDisplay.runtimeDisplayIDByConfigId[config.id] = 10_088
        virtualDisplay.disableRuntimeDisplayByConfigError = RuntimeExecutorProbeError.failed
        let (_, environment) = makeDisplayWorkspace(virtualDisplayFacade: virtualDisplay)
        let before = environment.displayRuntime.makeSnapshot()
        #expect(before.isHeadlessEnvironment)
        #expect(!before.requiresRemovalConfirmation(configID: config.id))

        do {
            try await environment.virtualDisplay.setVirtualDisplayRunning(
                configId: config.id,
                enabled: false,
                source: .rowToggle
            )
            Issue.record("Expected DisplayRuntimeExecutorError.")
        } catch let error as DisplayRuntimeExecutorError {
            #expect(error.operation == .setRunning(false))
            #expect(error.reason == "runtime_operation_failed")
            #expect(error.errorDescription == String(localized: "Disable failed."))
        } catch {
            Issue.record("Expected DisplayRuntimeExecutorError, received \(type(of: error)).")
        }

        #expect(virtualDisplay.disableRuntimeDisplayByConfigCallCount == 1)
        #expect(virtualDisplay.disableRuntimeDisplayByConfigIDs == [config.id])
        #expect(virtualDisplay.setRestoreOnLoginCallCount == 0)
    }

    @Test func singleInstanceGuardBuildsStableSanitizedLockFileName() {
        #expect(
            AppSingleInstanceGuard.lockFileName(bundleIdentifier: "com.developerchen.voiddisplay")
                == "com.developerchen.voiddisplay.single-instance.lock"
        )
        #expect(
            AppSingleInstanceGuard.lockFileName(bundleIdentifier: "com developerchen/voiddisplay")
                == "com_developerchen_voiddisplay.single-instance.lock"
        )
        #expect(
            AppSingleInstanceGuard.lockFileName(bundleIdentifier: nil)
                == "voiddisplay.single-instance.lock"
        )
    }

    @Test func singleInstanceGuardClassifiesAcquiredLock() {
        #expect(
            AppSingleInstanceGuard.classifyLockAttempt(
                openedDescriptor: 42,
                flockResult: 0,
                errorCode: 0
            ) == .acquired
        )
    }

    @Test func singleInstanceGuardClassifiesOpenFailureWithoutTreatingItAsContention() {
        #expect(
            AppSingleInstanceGuard.classifyLockAttempt(
                openedDescriptor: -1,
                flockResult: nil,
                errorCode: EACCES
            ) == .failed(errorCode: EACCES)
        )
    }

    @Test func singleInstanceGuardClassifiesHeldLockSeparatelyFromFlockFailure() {
        #expect(
            AppSingleInstanceGuard.classifyLockAttempt(
                openedDescriptor: 42,
                flockResult: -1,
                errorCode: EWOULDBLOCK
            ) == .heldByOtherInstance
        )
        #expect(
            AppSingleInstanceGuard.classifyLockAttempt(
                openedDescriptor: 42,
                flockResult: -1,
                errorCode: EPERM
            ) == .failed(errorCode: EPERM)
        )
    }

    @Test func initRegistersRuntimeSnapshotProvider() async throws {
        let env = AppBootstrap.makeEnvironment(
            preview: true,
            capturePreviewService: MockCapturePreviewService(),
            sharingService: MockSharingService(),
            virtualDisplayFacade: MockVirtualDisplayFacade(),
            isRunningUnderXCTestOverride: true
        )

        await env.waitForStartupTasks()
        let diagnostics = await env.observability.diagnosticsSnapshot()
        let runtimeSection = try #require(diagnostics.state.sections["runtime"])
        let runtime = try runtimeSection.decode(DisplayRuntimeSnapshot.self)

        #expect(runtime.schemaVersion == 9)
        #expect(diagnostics.state.sections["system"] != nil)
        #expect(diagnostics.state.sections["persistence"] != nil)
        #expect(diagnostics.state.sections["capture"] == nil)
        #expect(diagnostics.state.sections["sharing"] == nil)
        #expect(diagnostics.state.sections["virtualDisplay"] == nil)
        #expect(diagnostics.state.sections["screenCatalog"] == nil)
    }

    @Test func previewEnvironmentDoesNotPersistPreferredPortToStandardDefaults() async {
        let requestedPort = TestPortAllocator.randomUnprivilegedPort()
        let sharing = MockSharingService()
        let capture = MockCapturePreviewService()
        let virtualDisplay = MockVirtualDisplayFacade()
        sharing.startResult = .started(WebServiceBinding(requestedPort: requestedPort, boundPort: requestedPort))

        let defaults = UserDefaults.standard
        let key = "sharing.preferredPort"
        let previousValue = defaults.object(forKey: key)
        defer {
            if let previousValue {
                defaults.set(previousValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        let env = AppBootstrap.makeEnvironment(
            preview: true,
            capturePreviewService: capture,
            sharingService: sharing,
            virtualDisplayFacade: virtualDisplay,
            isRunningUnderXCTestOverride: false
        )

        let startResult = await env.sharing.startWebService(requestedPort: requestedPort)

        #expect(startResult == .started(WebServiceBinding(requestedPort: requestedPort, boundPort: requestedPort)))
        let currentValue = defaults.object(forKey: key)
        let valuesMatch: Bool
        if let previousObject = previousValue as? NSObject,
           let currentObject = currentValue as? NSObject {
            valuesMatch = previousObject.isEqual(currentObject)
        } else {
            valuesMatch = previousValue == nil && currentValue == nil
        }
        #expect(valuesMatch)
    }

    @Test func initUITestModeAppliesFixtureAndSkipsServiceBoot() async {
        let sharing = MockSharingService()
        let capture = MockCapturePreviewService()
        let virtualDisplay = UITestVirtualDisplayFacade()

        let sut = AppBootstrap.makeEnvironment(
            preview: false,
            capturePreviewService: capture,
            sharingService: sharing,
            virtualDisplayFacade: virtualDisplay,
            startupPlan: .init(
                shouldRestoreVirtualDisplays: true
            ),
            isRunningUnderXCTestOverride: false
        )

        #expect(sharing.startWebServiceCallCount == 0)
        #expect(sut.virtualDisplay.displayConfigs.count == 2)
        #expect(sut.virtualDisplay.runningConfigIds.count == 1)
    }

    @Test func initNormalModeHydratesVirtualDisplayConfigsBeforeStartupTaskCompletes() async {
        let sharing = MockSharingService()
        let capture = MockCapturePreviewService()
        let virtualDisplay = MockVirtualDisplayFacade()
        let fixtureConfig = VirtualDisplayConfig(
            displayName: "Named Startup Display",
            serialNum: 13,
            physicalWidth: 300,
            physicalHeight: 200,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            restoreOnLogin: true
        )
        virtualDisplay.currentDisplayConfigs = [fixtureConfig]
        virtualDisplay.runtimeDisplayIDByConfigId[fixtureConfig.id] = 10_013

        let sut = AppBootstrap.makeEnvironment(
            preview: false,
            capturePreviewService: capture,
            sharingService: sharing,
            virtualDisplayFacade: virtualDisplay,
            isRunningUnderXCTestOverride: false
        )

        #expect(virtualDisplay.loadPersistedConfigsCallCount == 1)
        #expect(sut.virtualDisplay.displayConfigs.map(\.id) == [fixtureConfig.id])
        #expect(sut.virtualDisplay.displayConfigs.map(\.displayName) == ["Named Startup Display"])
        await sut.waitForStartupTasks()
        #expect(virtualDisplay.loadPersistedConfigsCallCount == 1)
    }

    @Test func initNormalModeKeepsObservabilityInTestIsolationWhenRunningUnderXCTest() async {
        let sut = AppBootstrap.makeEnvironment(
            preview: false,
            capturePreviewService: MockCapturePreviewService(),
            sharingService: MockSharingService(),
            virtualDisplayFacade: MockVirtualDisplayFacade(),
            isRunningUnderXCTestOverride: false
        )

        let dataDirectoryURL = await sut.observability.dataDirectoryURL()
        #expect(dataDirectoryURL?.path.contains(".tests") == true)
    }

    @Test func initNormalModeRestoresStartupVirtualDisplaysThroughRuntimeWithoutStartingWebService() async throws {
        let sharing = MockSharingService()
        let capture = MockCapturePreviewService()
        let virtualDisplay = MockVirtualDisplayFacade()

        let fixtureConfig = VirtualDisplayConfig(
            displayName: "Fixture",
            serialNum: 1,
            physicalWidth: 300,
            physicalHeight: 200,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            restoreOnLogin: true
        )
        virtualDisplay.currentDisplayConfigs = [fixtureConfig]
        virtualDisplay.runtimeDisplayIDByConfigId[fixtureConfig.id] = 10_001

        let sut = AppBootstrap.makeEnvironment(
            preview: false,
            capturePreviewService: capture,
            sharingService: sharing,
            virtualDisplayFacade: virtualDisplay,
            isRunningUnderXCTestOverride: false
        )
        await sut.waitForStartupTasks()
        let startupTrace = try #require(
            sut.displayRuntime.makeSnapshot().transactions.recentTransactions.first {
                $0.kind == .virtualDisplayStartupRestore
            }
        )

        #expect(sharing.startWebServiceCallCount == 0)
        #expect(virtualDisplay.loadPersistedConfigsCallCount == 1)
        #expect(virtualDisplay.startupRestoreCommandRequests.map(\.configID) == [fixtureConfig.id])
        #expect(startupTrace.source == .startup)
        #expect(sut.virtualDisplay.displayConfigs.count == 1)
        #expect(sut.virtualDisplay.displayConfigs.first?.id == fixtureConfig.id)
        #expect(sut.virtualDisplay.displayConfigs.first?.serialNum == fixtureConfig.serialNum)
        #expect(sut.virtualDisplay.runningConfigIds == [fixtureConfig.id])
    }

    private func expectRuntimeExecutorError(
        operation: DisplayRuntimeExecutorError.Operation,
        reason: String,
        body: () async throws -> Void
    ) async {
        do {
            try await AppBootstrap.performRuntimeOperation(operation: operation, body)
            Issue.record("Expected DisplayRuntimeExecutorError.")
        } catch let error as DisplayRuntimeExecutorError {
            #expect(error.operation == operation)
            #expect(error.reason == reason)
        } catch {
            Issue.record("Expected DisplayRuntimeExecutorError, received \(type(of: error)).")
        }
    }
}

private enum RuntimeExecutorProbeError: Error {
    case failed
}
