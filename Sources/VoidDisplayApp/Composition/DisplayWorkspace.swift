import AppKit
import Observation
import VoidDisplayObservability
import VoidDisplayCapture
import VoidDisplayFoundation
import VoidDisplayInterface
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay

/// App lifetime. A view can be replaced without taking ownership of a trial, a permission retry or a stream.
@MainActor
@Observable
final class DisplayWorkspace: DisplayInterfaceSource {
    let environment: AppEnvironment
    let navigation = AppNavigationController()
    var pendingMedia: PendingMediaRequest?
    var showsPermissionGuide = UITestRuntime.isEnabled && UITestRuntime.scenario == .permissionDenied
    var mediaInFlight: [MediaOperation: UUID] = [:]
    @ObservationIgnored var acquiringShares: Set<UUID> = []
    private var topologyRevision = 0
    @ObservationIgnored var openMain: () -> Void = {}
    @ObservationIgnored var openPreview: (CapturePreviewID) -> Void = { _ in }
    @ObservationIgnored var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored var copyLink: (String) -> Void = { _ in }
    @ObservationIgnored var onShareStarted: ((CGDirectDisplayID, Result<URL, SharingController.SharePageURLFailure>) -> Void)?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    var runtime: DisplayRuntime { environment.displayRuntime }
    var displays: VirtualDisplayController { environment.virtualDisplay }

    var presentation: DisplayPresentation {
        _ = topologyRevision
        let (snapshot, panels) = environment.capture.catalogService.withCurrentTopology { topology in
            (runtime.makeSnapshot(), topology.compactMap(\.physicalDisplay))
        }
        var state = DisplayPresentation()
        state.items = DisplayItemMapper.buildItems(
            snapshot: snapshot, physicalDisplays: panels,
            virtualDisplay: displays, sharing: environment.sharing, capture: environment.capture,
            displayRuntime: runtime,
            inFlight: Set(mediaInFlight.keys)
        )
        state.hasDiagnosticAlert = snapshot.hasDiagnosticAlert
        state.isHeadlessEnvironment = snapshot.isHeadlessEnvironment
        state.trial = runtime.activeSafetyNet.map(DisplayTrial.init)
        state.removal = runtime.pendingRemovalConfirmation.map {
            .init(id: $0.id, configID: $0.configID, isDeletion: $0.kind == .virtualDisplayDelete)
        }
        state.retry = pendingMedia?.retry
        state.showsPermissionGuide = showsPermissionGuide
        state.failureMessage = displays.configStorePresentation.loadErrorMessage
            ?? Self.restoreFailureSummary(displays.restoreFailures)
        return state
    }

    static func restoreFailureSummary(_ failures: [VirtualDisplayRestoreFailure]) -> String? {
        guard !failures.isEmpty else { return nil }
        let limit = 3
        var messages = failures.prefix(limit).map {
            String(format: String(localized: "%@ (Serial %u): %@"), $0.name, $0.serialNum, $0.message)
        }
        if failures.count > limit { messages.append("…") }
        return messages.joined(separator: "\n\n")
    }

    // Reset only removes saved configurations. Live displays must go through normal removal first.
    var canResetConfigurations: Bool {
        !runtime.hasActiveTransactions && displays.runningConfigIds.isEmpty
            && !runtime.currentVirtualDisplaySnapshot().managedDisplays.contains { $0.isLiveRuntime && !$0.isCompanion }
    }

    func resetConfigurations() -> DisplayOutcome {
        guard canResetConfigurations else {
            return .init(.failed, message: String(localized: "Stop running virtual displays and finish pending changes before resetting."))
        }
        do {
            _ = try displays.resetVirtualDisplayData()
            return .init(.applied)
        } catch {
            let message = displays.persistenceAlert?.message ?? String(localized: "Failed to reset virtual display configurations.")
            displays.dismissPersistenceAlert()
            return .init(.failed, message: message)
        }
    }

    func topologyChanged() async {
        await runtime.handleCatalogTopologyChanged()
        displays.refreshVirtualDisplayState()
        topologyRevision += 1
        if let pendingMedia, item(for: pendingMedia.reference) == nil,
           !mediaInFlight.values.contains(pendingMedia.retry.id) {
            self.pendingMedia = nil
        }
    }

    func wallpaperURL(for displayID: UInt32) -> URL? {
        environment.wallpaperProvider.wallpaperURL(for: displayID)
    }

    func item(for reference: DisplayReference) -> DisplayItem? {
        presentation.items.first { $0.reference == reference }
    }

    func output(for reference: DisplayReference) -> CGDirectDisplayID? {
        switch reference.target {
        case .independent(let id):
            return runtime.currentVirtualDisplaySnapshot().managedDisplays.first {
                $0.configID == id && $0.generation == reference.generation && !$0.isCompanion && $0.isLiveRuntime
            }?.displayID
        case .physical(let connection):
            return environment.capture.catalogService.withCurrentTopology { topology in
                guard let panel = topology.lazy.compactMap(\.physicalDisplay).first(where: {
                    $0.connectionID == connection && $0.hardwareFormFactor != .virtualCanvas
                }) else { return nil }
                return runtime.makeSnapshot().sharingOutput(for: panel)
            }
        }
    }

    @discardableResult
    func perform(_ intent: DisplayIntent, from origin: DisplayOrigin) async -> DisplayOutcome {
        do {
            let result = try await execute(intent, from: origin)
            if origin == .menuBar, result.status == .needsPermission ||
                (runtime.pendingRemovalConfirmation != nil && result.status == .awaitingConfirmation) {
                openMain()
                navigation.showHome()
            }
            return result
        } catch let interruption as VirtualDisplayInterruption {
            return .init(interruption)
        } catch is CancellationError {
            return .init(.cancelled)
        } catch {
            return .init(.failed, message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Display Change Failed")))
        }
    }

    private func execute(_ intent: DisplayIntent, from origin: DisplayOrigin) async throws -> DisplayOutcome {
        switch intent {
        case .home:
            openMain()
            navigation.showHome()
        case .settings: navigation.showSettings()
        case .diagnostics: navigation.showDiagnostics()
        case .privacySettings: environment.openScreenCapturePrivacySettings(openURL)
        case .recheckPermission:
            await runtime.refreshCatalogPermission(source: .capturePage)
            showsPermissionGuide = runtime.currentCatalogSnapshot().hasScreenCapturePermission != true
            if showsPermissionGuide { return .init(.failed, message: String(localized: "Screen Recording permission not granted yet")) }
        case .retry(let id): return try await retryMedia(id, origin: origin)
        case .cancelRetry(let id):
            if pendingMedia?.retry.id == id { pendingMedia = nil }
            return .init(.cancelled)
        case .preview(let ref, let enabled): return try await media(.preview, ref, enabled, origin)
        case .share(let ref, let enabled): return try await media(.sharing, ref, enabled, origin)
        case .refreshLANAddress:
            let ip = environment.sharing.refreshLANAddress()
            return .init(.applied, message: ip.map { String(format: String(localized: "Refreshed LAN address: %@"), $0) }
                         ?? String(localized: "No LAN IPv4 address available"))
        case .copyLink(let ref), .openLink(let ref), .rotateLink(let ref):
            return try handleLink(intent, for: ref)
        case .create(let draft, let enable): return await create(draft, enableImmediately: enable)
        case .edit(let draft, let apply):
            if !apply, let conflict = pendingWriteConflict(draft.configID) { return conflict }
            return await edit(draft, applyImmediately: apply)
        case .setRunning(let ref, let enabled):
            return try await setRunning(ref, enabled, origin)
        case .setPrimary(let ref):
            guard let item = item(for: ref), item.primary.canSelect else { return .init(.cancelled) }
            let result = try await runtime.setPrimary(ref.target.runtimeTarget, source: origin.source)
            displays.refreshVirtualDisplayState()
            if let alert = PrimaryDisplayAction.failureAlert(for: result) {
                return .init(result.compensation == .degraded ? .recoveryFailed : .failed, message: alert.message)
            }
            return .init(.applied, message: item.primary.isSessionOnly
                         ? String(localized: "Primary display set for this connection only")
                         : String(format: String(localized: "Set %@ as primary display"), item.name))
        case .restoreOnLogin(let id, let enabled):
            if let conflict = pendingWriteConflict(id) { return conflict }
            try displays.setRestoreOnLogin(configId: id, enabled: enabled)
            return .init(.saved, configID: id, saved: true)
        case .delete(let ref):
            guard case .independent(let id) = ref.target, item(for: ref) != nil else { return .init(.cancelled) }
            do {
                try await displays.deleteVirtualDisplay(configId: id)
            } catch let interruption as VirtualDisplayInterruption { return .init(interruption) }
        case .reorder(let ids):
            let changed = try displays.reorderConfigs(orderedIDs: ids)
            guard changed || displays.displayConfigs.map(\.id) == ids else { return .init(.cancelled) }
            return .init(.saved, saved: true)
        case .mode(let ref, let mode):
            guard case .independent(let id) = ref.target, let generation = ref.generation else { return .init(.cancelled) }
            return try await change(.mode(configID: id, generation: generation, mode: .init(adapterMode: .init(mode))),
                                    origin, String(localized: "Switched display mode"))
        case .setPhysicalSize(let ref, let inches):
            guard case .physical(let id) = ref.target, item(for: ref)?.canCorrectPhysicalSize == true else {
                return .init(.cancelled)
            }
            guard displays.companionCoordinator?.setPhysicalSize(connectionID: id, diagonalInches: inches) == true else {
                return .init(.failed, message: String(localized: "Check the screen size and connection."))
            }
            topologyRevision += 1
        case .enhance(let ref, let scale):
            guard case .physical(let id) = ref.target, item(for: ref)?.scales.contains(scale) == true else { return .init(.cancelled) }
            return try await change(.enhance(connectionID: id, width: scale.logicalWidth, height: scale.logicalHeight),
                                    origin, String(format: String(localized: "Switched to %@"), scale.label))
        case .disableEnhancement(let ref):
            guard case .physical(let id) = ref.target else { return .init(.cancelled) }
            return try await change(.disableEnhancement(connectionID: id), origin, String(localized: "HiDPI enhancement disabled"))
        case .remember(let ref, let enabled):
            guard case .physical(let id) = ref.target else { return .init(.cancelled) }
            return try await change(.remember(connectionID: id, enabled: enabled), origin,
                                    enabled ? String(localized: "Auto-restore on reconnect enabled")
                                            : String(localized: "Auto-restore on reconnect disabled"))
        case .decideTrial(let id, let keep):
            guard runtime.activeSafetyNet?.id == id, runtime.activeSafetyNet?.phase == .awaitingTrial else {
                return .init(.cancelled)
            }
            runtime.decideTrial(id: id, keep: keep)
            return .init(.applied)
        case .resolveRemoval(let id, let allow):
            let status = try await runtime.resolveRemovalConfirmation(id: id, allow: allow)
            displays.refreshVirtualDisplayState()
            return .init(feedback: DisplayChangeFeedback(status))
        }
        return .init(.applied)
    }

    // A save-only operation must not replace the baseline that an outstanding
    // transaction is using to apply or compensate this display.
    private func pendingWriteConflict(_ id: UUID) -> DisplayOutcome? {
        let busy = runtime.makeSnapshot().transactions.activeTransactions.contains { trace in
            trace.targetConfigID == id || trace.createdConfigID == id
                || trace.affectedSurfaces.contains { $0.identity == .managedVirtualDisplay(configID: id) }
        }
        guard busy else { return nil }
        return .init(.failed, message: String(localized: "Finish the current change to this display before saving."), configID: id)
    }

    func setRunning(_ ref: DisplayReference, _ enabled: Bool, _ origin: DisplayOrigin) async throws -> DisplayOutcome {
        guard case .independent(let id) = ref.target, let current = item(for: ref) else { return .init(.cancelled) }
        if current.isEnabled != enabled {
            do {
                try await displays.setVirtualDisplayRunning(configId: id, enabled: enabled, source: origin == .menuBar ? .menuBar : .studio)
            } catch let interruption as VirtualDisplayInterruption {
                return .init(interruption, configID: id)
            }
        }
        guard displays.isVirtualDisplayRunning(configId: id) == enabled else { return .init(.failed) }
        return .init(.applied, configID: id)
    }

    private func change(_ change: DisplayRuntimeChange, _ origin: DisplayOrigin, _ success: String) async throws -> DisplayOutcome {
        let result = try await runtime.applyDisplayChange(change, source: origin.source)
        displays.refreshVirtualDisplayState()
        return .init(feedback: DisplayChangeFeedback(result), success: success)
    }
}

private extension DisplayOrigin {
    var source: DisplayRuntimeTransactionSource { self == .menuBar ? .menuBar : .studio }
}

private extension DisplayTrial {
    init(_ state: DisplayRuntimeSafetyNetState) {
        let target: DisplayTarget = switch state.target {
        case .independent(let id): .independent(id)
        case .physical(let id): .physical(id)
        }
        let phase: Phase = switch state.phase {
        case .reverting: .reverting
        case .committing: .committing
        default: .awaitingTrial
        }
        self.init(id: state.id, target: target, phase: phase,
                  remainingSeconds: state.remainingSeconds, totalSeconds: state.totalSeconds)
    }
}

extension DisplayOutcome {
    init(_ interruption: VirtualDisplayInterruption, configID: UUID? = nil, saved: Bool = false) {
        let status: Status = switch interruption {
        case .awaitingConfirmation: .awaitingConfirmation
        case .cancelled: .cancelled
        case .restored: .restored
        case .recoveryFailed: .recoveryFailed
        }
        self.init(status, message: DisplayChangeFeedback(interruption).message, configID: configID, saved: saved)
    }

    init(feedback: DisplayChangeFeedback, success: String? = nil) {
        let status: Status = switch feedback {
        case .none: .cancelled
        case .applied: .applied
        case .restored: .restored
        case .failed: .failed
        case .recoveryFailed: .recoveryFailed
        }
        self.init(status, message: status == .applied ? success : feedback.message)
    }
}
