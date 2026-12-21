@testable import VoidDisplayApp
@testable import VoidDisplayRuntime
@testable import VoidDisplayVirtualDisplay
import Foundation
import VoidDisplayInterface
@testable import VoidDisplayVirtualDisplayTestingSupport
import Testing

@MainActor
struct DisplayActivityPresentationTests {
    @Test func mapsManagedVirtualSurfaceStatusWithoutRawIdentity() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000013"))
        let displayID: DisplayRuntimeDisplayID = 4242
        let identity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let previewLease = makeDisplayConsumerLease(
            surfaceIdentity: identity,
            displayID: displayID,
            kind: .preview,
            state: .attached
        )
        let lanLease = makeDisplayConsumerLease(
            surfaceIdentity: identity,
            displayID: displayID,
            kind: .lanWebView,
            state: .attached,
            activeViewerCount: 3
        )
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedVirtualSurface(
                    configID: configID,
                    displayID: displayID,
                    restoreOnLogin: true,
                    isRunning: true,
                    isLiveRuntime: true,
                    serialNumber: 13,
                    sharing: DisplayRuntimeSharingSurfaceState(
                        displayID: displayID,
                        isStarting: false,
                        isActive: true,
                        viewerCount: 3,
                        hasRoute: true
                    )
                )
            ],
            sharing: sharingSnapshot(displayID: displayID, viewerCount: 3),
            consumerLeases: [previewLease, lanLease].map(DisplayRuntimeConsumerLeaseSnapshot.init),
            aggregatedDemands: [
                DisplayRuntimeAggregatedDemand(
                    surfaceIdentity: identity,
                    surfaceEpoch: .initial,
                    resolvedDisplayID: displayID,
                    activeLeaseIDs: [previewLease.id, lanLease.id],
                    consumerKinds: [.preview, .lanWebView],
                    effectivePixelSize: DisplayRuntimePixelSize(width: 1920, height: 1080),
                    effectiveFramesPerSecond: 60,
                    capturesCursor: false,
                    qualityProfile: .mixed,
                    powerProfile: .automatic,
                    latencyPreference: .realtime,
                    activeViewerCount: 3,
                    permitsExplicitDowngrade: false
                )
            ],
            effectiveCaptureIntents: [
                DisplayRuntimeEffectiveCaptureIntent(
                    intent: DisplayRuntimeCaptureIntent(
                        surfaceIdentity: identity,
                        surfaceEpoch: .initial,
                        resolvedDisplayID: displayID,
                        aggregateDemand: nil,
                        kind: .capture,
                        reason: .attach,
                        revision: DisplayRuntimeCaptureIntentRevision(rawValue: 7)
                    ),
                    lastApplyResult: .applied(revision: DisplayRuntimeCaptureIntentRevision(rawValue: 7))
                )
            ]
        )

        let presentation = makePresentation(
            snapshot: snapshot,
            virtualDisplayNamesByConfigID: [configID: "虚拟显示器 13 寸"]
        )
        let surface = try #require(presentation.first)

        #expect(surface.name == "虚拟显示器 13 寸")
        #expect(surface.isPreviewing)
        #expect(surface.isSharing)
        #expect(surface.accessibilitySummary.contains("Running"))
        #expect(!surface.accessibilitySummary.contains("kind"))
        #expect(!surface.accessibilitySummary.contains("resolution"))
        #expect(surface.statusLabel == "Running")
        let activity = DisplayActivityPresentation(surface: snapshot.surfaces.first, snapshot: snapshot)
        #expect(activity.previewLabel == "Previewing")
        #expect(activity.sharingLabel == "Sharing")
        #expect(String(surface.viewerCount) == "3")
        #expect(surface.unavailableReason == nil)
        #expect(surface.accessibilitySummary.contains("Preview: Previewing"))
        #expect(surface.accessibilitySummary.contains("Web Sharing: Sharing"))
        #expect(surface.accessibilitySummary.contains(SharingConnectionText.status(3)))
        #expect(!surface.accessibilitySummary.contains("Issue:"))
        #expect(surface.viewerCount == 3)
        #expect(!surface.accessibilitySummary.contains(configID.uuidString))
    }

    @Test func filtersUnmanagedSourcesFromVirtualList() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000014"))
        let managedIdentity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedVirtualSurface(
                    configID: configID,
                    restoreOnLogin: true,
                    isRunning: true,
                    maximumPixelWidth: 3840,
                    maximumPixelHeight: 2160
                ),
                physicalSurface(
                    displayID: 900,
                    pixelWidth: 1920,
                    pixelHeight: 1080,
                    isMain: true,
                    sharing: DisplayRuntimeSharingSurfaceState(
                        displayID: 900,
                        isStarting: false,
                        isActive: false,
                        viewerCount: 0,
                        hasRoute: true
                    )
                )
            ],
            sharing: sharingSnapshot(displayID: 900, isActive: false, viewerCount: 0),
            consumerLeases: [],
            aggregatedDemands: [],
            effectiveCaptureIntents: []
        )

        let presentation = makePresentation(
            snapshot: snapshot,
            virtualDisplayNamesByConfigID: [configID: "虚拟显示器 14 寸"]
        )

        #expect(presentation.compactMap { $0.kind.virtualConfigID }.map { DisplaySurfaceIdentity.managedVirtualDisplay(configID: $0) } == [managedIdentity])
        #expect(presentation.first?.name == "虚拟显示器 14 寸")
    }

    @Test(arguments: [
        (restore: Optional(true), running: true, displayID: Optional<DisplayRuntimeDisplayID>(114), expected: "Running"),
        (restore: Optional(true), running: false, displayID: nil, expected: "Not Running"),
        (restore: Optional(false), running: true, displayID: Optional<DisplayRuntimeDisplayID>(114), expected: "Running"),
        (restore: Optional(false), running: false, displayID: nil, expected: "Not Running"),
        (restore: nil, running: false, displayID: nil, expected: "Configuration Missing")
    ])
    func managedVirtualDisplayStatusReflectsConfigurationAndRuntime(
        state: (restore: Bool?, running: Bool, displayID: DisplayRuntimeDisplayID?, expected: String)
    ) throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000114"))
        let surface = managedVirtualSurface(
            configID: configID,
            displayID: state.displayID,
            restoreOnLogin: state.restore,
            isRunning: state.running,
            isLiveRuntime: state.running
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(surface: surface)
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == state.expected)
    }

    @Test func managedVirtualDisplayStatusShowsStartingForActiveStartupRestore() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000115"))
        let surface = managedVirtualSurface(configID: configID, restoreOnLogin: true)
        let trace = transactionTrace(
            kind: .virtualDisplayStartupRestore,
            status: .active,
            startupRestoreIntent: DisplayRuntimeStartupRestoreIntent(
                runID: .init(rawValue: try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000215"))),
                configID: configID,
                configEvidence: .init(
                    id: configID,
                    serialNumber: 15,
                    restoreOnLogin: true,
                    physicalWidthMillimeters: 300,
                    physicalHeightMillimeters: 200,
                    modeCount: 1,
                    maximumPixelWidth: 1920,
                    maximumPixelHeight: 1080
                )
            )
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(surface: surface, activeTransactions: [trace])
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Starting")
    }

    @Test func managedVirtualDisplayStatusShowsStartingForActiveEditRebuild() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000121"))
        let surface = managedVirtualSurface(configID: configID, restoreOnLogin: true)
        let trace = transactionTrace(
            kind: .virtualDisplayEditRebuild,
            status: .active,
            targetConfigID: configID
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(surface: surface, activeTransactions: [trace])
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Starting")
    }

    @Test func managedVirtualDisplayStatusDerivesRebuildFailureFromTransaction() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000122"))
        let surface = managedVirtualSurface(configID: configID, restoreOnLogin: true)
        let trace = transactionTrace(
            kind: .virtualDisplayRebuild,
            status: .failed,
            failure: .init(
                phase: .executingVirtualDisplayCommand,
                reason: "virtual_display_rebuild_failed",
                underlyingDomain: "VirtualDisplay",
                underlyingCode: 1,
                recoverability: .retryable
            ),
            targetConfigID: configID
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(surface: surface, recentTransactions: [trace])
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Startup Failed")
        #expect(item.unavailableReason == "Startup Failed")
    }

    @Test func managedVirtualDisplayStatusIgnoresOlderRebuildFailureAfterNewerSuccess() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000123"))
        let surface = managedVirtualSurface(
            configID: configID,
            displayID: 123,
            restoreOnLogin: true,
            isRunning: true,
            isLiveRuntime: true
        )
        let olderFailure = transactionTrace(
            kind: .virtualDisplayRebuild,
            status: .failed,
            failure: .init(
                phase: .executingVirtualDisplayCommand,
                reason: "virtual_display_rebuild_failed",
                underlyingDomain: "VirtualDisplay",
                underlyingCode: 1,
                recoverability: .retryable
            ),
            targetConfigID: configID
        )
        let newerSuccess = transactionTrace(
            kind: .virtualDisplayRebuild,
            status: .completed,
            targetConfigID: configID
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(
                surface: surface,
                recentTransactions: [newerSuccess, olderFailure]
            )
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Running")
        #expect(item.unavailableReason == nil)
    }

    @Test func managedVirtualDisplayStatusIgnoresFailedDisableTransaction() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000125"))
        let surface = managedVirtualSurface(configID: configID, restoreOnLogin: true)
        let failedDisable = transactionTrace(
            kind: .virtualDisplayDisable,
            status: .failed,
            failure: .init(
                phase: .executingVirtualDisplayCommand,
                reason: "virtual_display_disable_failed",
                underlyingDomain: "VirtualDisplay",
                underlyingCode: 1,
                recoverability: .retryable
            ),
            targetConfigID: configID
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(surface: surface, recentTransactions: [failedDisable])
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Not Running")
        #expect(item.unavailableReason == nil)
    }

    @Test func managedVirtualDisplayRunningStateOverridesStaleRestoreFailure() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000126"))
        let surface = managedVirtualSurface(
            configID: configID,
            displayID: 126,
            restoreOnLogin: true,
            isRunning: true,
            isLiveRuntime: true,
            hasRestoreFailure: true
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(surface: surface)
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Running")
        #expect(item.unavailableReason == nil)
    }

    @Test func managedVirtualDisplayStatusShowsRetryingOverOlderRebuildFailure() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000124"))
        let surface = managedVirtualSurface(configID: configID, restoreOnLogin: true)
        let activeRetry = transactionTrace(
            kind: .virtualDisplayRebuild,
            status: .active,
            targetConfigID: configID
        )
        let olderFailure = transactionTrace(
            kind: .virtualDisplayRebuild,
            status: .failed,
            failure: .init(
                phase: .executingVirtualDisplayCommand,
                reason: "virtual_display_rebuild_failed",
                underlyingDomain: "VirtualDisplay",
                underlyingCode: 1,
                recoverability: .retryable
            ),
            targetConfigID: configID
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(
                surface: surface,
                activeTransactions: [activeRetry],
                recentTransactions: [olderFailure]
            )
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Starting")
        #expect(item.unavailableReason == nil)
    }

    @Test func managedVirtualDisplayStatusShowsStartupFailureForRecentStartupFailure() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000116"))
        let surface = managedVirtualSurface(configID: configID, restoreOnLogin: true)
        let trace = transactionTrace(
            kind: .virtualDisplayStartupRestore,
            status: .failed,
            failure: .init(
                phase: .executingVirtualDisplayCommand,
                reason: "startup_restore_lower_command_failed",
                underlyingDomain: "CGVirtualDisplay",
                underlyingCode: -1,
                recoverability: .retryable
            ),
            startupRestoreCommandResult: .init(
                configID: configID,
                preDisplayID: nil,
                postDisplayID: nil,
                restoreOutcome: .failed,
                didProduceVerifiableSideEffect: false,
                failureReason: "startup_restore_lower_command_failed",
                underlyingDomain: "CGVirtualDisplay",
                underlyingCode: -1,
                compensationOutcome: .notAttempted,
                compensationFailureReason: nil
            )
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(surface: surface, recentTransactions: [trace])
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Startup Failed")
        #expect(item.unavailableReason == "Startup Failed")
    }

    @Test func managedVirtualDisplayStatusIgnoresOlderStartupFailureAfterNewerStartupSuccess() throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000119"))
        let surface = managedVirtualSurface(
            configID: configID,
            displayID: 119,
            restoreOnLogin: true,
            isRunning: true,
            isLiveRuntime: true
        )
        let olderFailure = transactionTrace(
            kind: .virtualDisplayStartupRestore,
            status: .failed,
            failure: .init(
                phase: .executingVirtualDisplayCommand,
                reason: "startup_restore_lower_command_failed",
                underlyingDomain: "CGVirtualDisplay",
                underlyingCode: -1,
                recoverability: .retryable
            ),
            startupRestoreCommandResult: .init(
                configID: configID,
                preDisplayID: nil,
                postDisplayID: nil,
                restoreOutcome: .failed,
                didProduceVerifiableSideEffect: false,
                failureReason: "startup_restore_lower_command_failed",
                underlyingDomain: "CGVirtualDisplay",
                underlyingCode: -1,
                compensationOutcome: .notAttempted,
                compensationFailureReason: nil
            )
        )
        let newerSuccess = transactionTrace(
            kind: .virtualDisplayStartupRestore,
            status: .completed,
            startupRestoreCommandResult: .init(
                configID: configID,
                preDisplayID: nil,
                postDisplayID: 119,
                restoreOutcome: .succeeded,
                didProduceVerifiableSideEffect: true,
                failureReason: nil,
                underlyingDomain: nil,
                underlyingCode: nil,
                compensationOutcome: .notAttempted,
                compensationFailureReason: nil
            )
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(surface: surface, recentTransactions: [newerSuccess, olderFailure])
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Running")
        #expect(item.unavailableReason == nil)
    }

    @Test(arguments: [DisplayRuntimeTransactionKind.virtualDisplayEnable, .virtualDisplayDisable])
    func managedVirtualDisplayStatusIgnoresOlderStartupFailureAfterSuccessfulManualChange(
        kind: DisplayRuntimeTransactionKind
    ) throws {
        let configID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000127"))
        let surface = managedVirtualSurface(configID: configID, restoreOnLogin: true)
        let olderFailure = transactionTrace(
            kind: .virtualDisplayStartupRestore,
            status: .failed,
            failure: .init(
                phase: .executingVirtualDisplayCommand,
                reason: "startup_restore_lower_command_failed",
                underlyingDomain: "CGVirtualDisplay",
                underlyingCode: -1,
                recoverability: .retryable
            ),
            startupRestoreCommandResult: .init(
                configID: configID,
                preDisplayID: nil,
                postDisplayID: nil,
                restoreOutcome: .failed,
                didProduceVerifiableSideEffect: false,
                failureReason: "startup_restore_lower_command_failed",
                underlyingDomain: "CGVirtualDisplay",
                underlyingCode: -1,
                compensationOutcome: .notAttempted,
                compensationFailureReason: nil
            )
        )
        let newerSuccess = transactionTrace(
            kind: kind,
            status: .completed,
            targetConfigID: configID
        )
        let presentation = makePresentation(
            snapshot: managedVirtualSnapshot(
                surface: surface,
                recentTransactions: [newerSuccess, olderFailure]
            )
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Not Running")
        #expect(item.unavailableReason == nil)
    }

    @Test func managedDisplayFailureUsesLeaseStatus() throws {
        let displayID: DisplayRuntimeDisplayID = 77
        let configID = UUID()
        let identity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let failedLease = makeDisplayConsumerLease(
            surfaceIdentity: identity,
            displayID: displayID,
            kind: .preview,
            state: .failed,
            lastFailureCode: "capture_intent_permission_unavailable"
        )
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedVirtualSurface(configID: configID, displayID: displayID, restoreOnLogin: true, maximumPixelWidth: 1280, maximumPixelHeight: 720)
            ],
            consumerLeases: [DisplayRuntimeConsumerLeaseSnapshot(lease: failedLease)]
        )

        let surface = DisplayActivityPresentation(surface: snapshot.surfaces.first, snapshot: snapshot)

        #expect(surface.previewLabel == "Failed")
        #expect(surface.unavailableReason == "Failed")
    }

    @Test func captureFactsWithoutRuntimeDemandRemainOff() throws {
        let configID = UUID()
        let displayID: DisplayRuntimeDisplayID = 78
        let sessionID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000078"))
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedVirtualSurface(
                    configID: configID,
                    displayID: displayID,
                    restoreOnLogin: true,
                    maximumPixelWidth: 2560,
                    maximumPixelHeight: 1440,
                    capture: DisplayRuntimeCaptureSurfaceState(
                        displayID: displayID,
                        isStarting: true,
                        sessionIDs: [sessionID],
                        capturesCursor: true,
                        receivedFrameCount: 99
                    ),
                    sharing: DisplayRuntimeSharingSurfaceState(
                        displayID: displayID,
                        isStarting: true,
                        isActive: true,
                        viewerCount: 2,
                        hasRoute: true
                    )
                )
            ],
            capture: DisplayRuntimeCaptureSnapshot(
                startingDisplayIDs: [displayID],
                sessions: [
                    DisplayRuntimeCaptureSession(
                        id: sessionID,
                        displayID: displayID,
                        isVirtualDisplay: false,
                        capturesCursor: true,
                        state: .active,
                        metrics: .init(
                            currentProfile: nil,
                            currentFrameRateTier: nil,
                            receivedFrameCount: 99,
                            profileReconfigurationCount: 0,
                            cursorOverrideReconfigurationCount: 0
                        )
                    )
                ]
            ),
            sharing: sharingSnapshot(displayID: displayID, isStarting: true, viewerCount: 2),
            consumerLeases: [],
            aggregatedDemands: [],
            effectiveCaptureIntents: []
        )

        let surface = DisplayActivityPresentation(surface: snapshot.surfaces.first, snapshot: snapshot)

        #expect(!surface.isPreviewing)
        #expect(!surface.isSharing)
        #expect(surface.previewLabel == "Off")
        #expect(surface.sharingLabel == "Off")
        #expect(String(surface.viewerCount) == "2")
    }

    @Test func effectiveIntentRuntimeDemandDrivesStatus() throws {
        let displayID: DisplayRuntimeDisplayID = 79
        let configID = UUID()
        let identity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let aggregateDemand = DisplayRuntimeAggregatedDemand(
            surfaceIdentity: identity,
            surfaceEpoch: .initial,
            resolvedDisplayID: displayID,
            activeLeaseIDs: [],
            consumerKinds: [.preview, .lanWebView],
            effectivePixelSize: DisplayRuntimePixelSize(width: 2560, height: 1440),
            effectiveFramesPerSecond: 60,
            capturesCursor: false,
            qualityProfile: .mixed,
            powerProfile: .automatic,
            latencyPreference: .realtime,
            activeViewerCount: 4,
            permitsExplicitDowngrade: false
        )
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedVirtualSurface(configID: configID, displayID: displayID, restoreOnLogin: true, maximumPixelWidth: 2560, maximumPixelHeight: 1440)
            ],
            consumerLeases: [],
            aggregatedDemands: [],
            effectiveCaptureIntents: [
                DisplayRuntimeEffectiveCaptureIntent(
                    intent: DisplayRuntimeCaptureIntent(
                        surfaceIdentity: identity,
                        surfaceEpoch: .initial,
                        resolvedDisplayID: displayID,
                        aggregateDemand: aggregateDemand,
                        kind: .capture,
                        reason: .attach,
                        revision: DisplayRuntimeCaptureIntentRevision(rawValue: 8)
                    ),
                    lastApplyResult: .applied(revision: DisplayRuntimeCaptureIntentRevision(rawValue: 8))
                )
            ]
        )

        let surface = DisplayActivityPresentation(surface: snapshot.surfaces.first, snapshot: snapshot)

        #expect(surface.isPreviewing)
        #expect(surface.isSharing)
        #expect(surface.previewLabel == "Previewing")
        #expect(surface.sharingLabel == "Sharing")
    }

    private func makePresentation(
        snapshot: DisplayRuntimeSnapshot,
        virtualDisplayNamesByConfigID: [UUID: String] = [:]
    ) -> [DisplayItem] {
        let configs = snapshot.surfaces.compactMap { surface -> VirtualDisplayConfig? in
            guard let state = surface.managedVirtualDisplay else { return nil }
            return VirtualDisplayConfig(
                id: state.configID,
                displayName: virtualDisplayNamesByConfigID[state.configID] ?? "Virtual Display",
                serialNum: state.serialNumber ?? 14,
                physicalWidth: 300,
                physicalHeight: 190,
                modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
                restoreOnLogin: state.restoreOnLogin ?? false
            )
        }
        return mapDisplayItems(snapshot: snapshot, displayConfigs: configs)
    }

    private func physicalSurface(
        displayID: DisplayRuntimeDisplayID,
        pixelWidth: Int,
        pixelHeight: Int,
        isMain: Bool = false,
        capture: DisplayRuntimeCaptureSurfaceState? = nil,
        sharing: DisplayRuntimeSharingSurfaceState? = nil
    ) -> DisplaySurface {
        DisplaySurface(
            identity: .physicalDisplay(displayID: displayID),
            kind: .physicalDisplay,
            currentDisplayID: displayID,
            isAuxiliary: true,
            catalog: DisplayRuntimeCatalogSurfaceState(
                displayID: displayID,
                isVisible: true,
                isMain: isMain,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight,
                refreshRateMilliHertz: nil,
                mirrorsDisplayID: nil
            ),
            capture: capture,
            sharing: sharing,
            managedVirtualDisplay: nil
        )
    }

    private func sharingSnapshot(
        displayID: DisplayRuntimeDisplayID,
        isActive: Bool = true,
        isStarting: Bool = false,
        viewerCount: Int
    ) -> DisplayRuntimeSharingSnapshot {
        DisplayRuntimeSharingSnapshot(
            activeSharingDisplayIDs: isActive ? [displayID] : [],
            startingDisplayIDs: isStarting ? [displayID] : [],
            isSharing: isActive,
            isWebServiceRunning: true,
            preferredPort: nil,
            sharingClientCount: viewerCount,
            sharingClientCounts: isActive ? [.init(displayID: displayID, count: viewerCount)] : [],
            lifecycle: .init(
                phase: .running,
                requestedPort: nil,
                boundPort: nil,
                failureReason: nil,
                hasFailureMessage: false
            ),
            routes: [.init(displayID: displayID, hasConcreteRoute: true)]
        )
    }

    private func managedVirtualSnapshot(
        surface: DisplaySurface,
        activeTransactions: [DisplayRuntimeTransactionTrace] = [],
        recentTransactions: [DisplayRuntimeTransactionTrace] = []
    ) -> DisplayRuntimeSnapshot {
        makeHomeRuntimeSnapshot(
            surfaces: [surface],
            transactions: .init(
                activeTransactions: activeTransactions,
                recentTransactions: recentTransactions
            )
        )
    }

    private func managedVirtualSurface(
        configID: UUID,
        displayID: DisplayRuntimeDisplayID? = nil,
        restoreOnLogin: Bool?,
        isRunning: Bool = false,
        isLiveRuntime: Bool = false,
        hasRestoreFailure: Bool = false,
        serialNumber: UInt32 = 14,
        maximumPixelWidth: Int = 1920,
        maximumPixelHeight: Int = 1080,
        capture: DisplayRuntimeCaptureSurfaceState? = nil,
        sharing: DisplayRuntimeSharingSurfaceState? = nil
    ) -> DisplaySurface {
        DisplaySurface(
            identity: .managedVirtualDisplay(configID: configID),
            kind: .managedVirtualDisplay,
            currentDisplayID: displayID,
            isAuxiliary: false,
            catalog: nil,
            capture: capture,
            sharing: sharing,
            managedVirtualDisplay: DisplayRuntimeManagedVirtualDisplaySurfaceState(
                configID: configID,
                serialNumber: serialNumber,
                restoreOnLogin: restoreOnLogin,
                isRunning: isRunning,
                isLiveRuntime: isLiveRuntime,
                hasRestoreFailure: hasRestoreFailure,
                modeCount: 1,
                maximumPixelWidth: maximumPixelWidth,
                maximumPixelHeight: maximumPixelHeight
            )
        )
    }

    private func transactionTrace(
        kind: DisplayRuntimeTransactionKind,
        status: DisplayRuntimeTransactionStatus,
        failure: DisplayRuntimeTransactionFailure? = nil,
        startupRestoreIntent: DisplayRuntimeStartupRestoreIntent? = nil,
        startupRestoreCommandResult: DisplayRuntimeStartupRestoreCommandTrace? = nil,
        targetConfigID: UUID? = nil
    ) -> DisplayRuntimeTransactionTrace {
        DisplayRuntimeTransactionTrace(
            id: .init(),
            kind: kind,
            source: .startup,
            status: status,
            phases: [],
            affectedSurfaces: [],
            preSnapshotEvidence: nil,
            postSnapshotEvidence: nil,
            pauseIntents: [],
            restoreIntents: [],
            restoreResults: [],
            failure: failure,
            compensation: .notRequired,
            coalescedRequestCount: 1,
            targetConfigID: targetConfigID,
            startupRestoreIntent: startupRestoreIntent,
            startupRestoreCommandResult: startupRestoreCommandResult
        )
    }
}
