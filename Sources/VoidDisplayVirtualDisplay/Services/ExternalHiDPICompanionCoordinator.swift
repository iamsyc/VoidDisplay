import CoreGraphics
import Foundation
import Observation
import VoidDisplayCapabilities
import VoidDisplayFoundation

/// Owns native hosts and platform recovery data. The Runtime queue owns the trial and its deadline.
@MainActor
@Observable
package final class ExternalHiDPICompanionCoordinator {
    package struct CompanionSession {
        package let id: UUID
        package let connectionID: UUID
        package let physicalDisplayID: CGDirectDisplayID
        package let displayID: CGDirectDisplayID
        package let serialNumber: UInt32
        package let scale: ExternalHiDPILogicalScale

        package init(
            id: UUID, connectionID: UUID, physicalDisplayID: CGDirectDisplayID,
            displayID: CGDirectDisplayID, serialNumber: UInt32, scale: ExternalHiDPILogicalScale
        ) {
            self.id = id
            self.connectionID = connectionID
            self.physicalDisplayID = physicalDisplayID
            self.displayID = displayID
            self.serialNumber = serialNumber
            self.scale = scale
        }
    }

    private struct Running {
        let session: CompanionSession
        let handle: any VirtualDisplayRuntimeHandling
        let host: PhysicalDisplaySnapshot
        let originalPanel: PhysicalDisplaySnapshot
        let originalMirror: PhysicalDisplaySnapshot?

        func ownsMirror(in layout: DisplayLayout) -> Bool {
            layout.matches(originalPanel) && layout.matches(host)
                && layout.display(session.physicalDisplayID)?.mirrorsDisplayID == session.displayID
                && layout.display(session.displayID)?.hardwareFormFactor == .virtualCanvas
                && layout.display(session.displayID)?.serialNumber == session.serialNumber
        }

        func isSource(in layout: DisplayLayout) -> Bool {
            guard ownsMirror(in: layout), let output = layout.display(session.displayID) else { return false }
            return output.isActive && output.mirrorsDisplayID == nil
        }
    }

    private struct Baseline {
        let layout: DisplayLayout
        let panel: PhysicalDisplaySnapshot
        let profile: ExternalDisplayEnhancementProfile?
        let previous: Running?

        var output: PhysicalDisplaySnapshot {
            if let previous, let source = layout.display(previous.session.displayID) { return source }
            return panel
        }
    }

    /// Retain the original host until the user decides, so undo restores the exact instance.
    private struct Trial {
        let id: UUID
        let before: Baseline
        let candidate: Running
    }

    package nonisolated static let reservedSerials: ClosedRange<UInt32> = 900_000 ... 999_999
    private let runtimeDriver: any VirtualDisplayRuntimeDriving
    private let mirrorConfigurator: any DisplayMirrorConfiguring
    private let physicalCatalog: any PhysicalDisplayCatalogProviding
    package let repository: ExternalDisplayEnhancementRepository
    private let userSerials: () -> Set<UInt32>
    private var running: [UUID: Running] = [:]
    private var corrections: [UUID: Double] = [:]
    @ObservationIgnored private var creating: (connection: UUID, id: UUID)?
    @ObservationIgnored private var trial: Trial?
    @ObservationIgnored private var connected: Set<UUID> = []
    @ObservationIgnored private var nextSerial = reservedSerials.lowerBound
    @ObservationIgnored private var stopped = false
    @ObservationIgnored package var onDisconnected: ((UUID) -> Void)?
    @ObservationIgnored package var onReconnect: ((UUID) -> Void)?

    package init(
        runtimeDriver: any VirtualDisplayRuntimeDriving,
        mirrorConfigurator: any DisplayMirrorConfiguring,
        physicalCatalog: any PhysicalDisplayCatalogProviding,
        repository: ExternalDisplayEnhancementRepository,
        userSerials: @escaping () -> Set<UInt32> = { [] }
    ) {
        self.runtimeDriver = runtimeDriver
        self.mirrorConfigurator = mirrorConfigurator
        self.physicalCatalog = physicalCatalog
        self.repository = repository
        self.userSerials = userSerials
    }

    package var activeCompanionDisplayIDs: Set<CGDirectDisplayID> {
        Set(activeCompanionByPhysicalDisplayID.values.map(\.displayID))
    }

    package var activeCompanionByPhysicalDisplayID: [CGDirectDisplayID: CompanionSession] {
        guard !running.isEmpty else { return [:] }
        let layout = read()
        return Dictionary(uniqueKeysWithValues: running.values.filter { $0.isSource(in: layout) }.map {
            ($0.session.physicalDisplayID, $0.session)
        })
    }

    package func originalPanel(for connectionID: UUID) -> PhysicalDisplaySnapshot? {
        guard let item = running[connectionID], item.ownsMirror(in: read()) else { return nil }
        return item.originalPanel
    }

    package func currentMode(for connectionID: UUID) -> VirtualDisplayConfig.ModeConfig? {
        guard let item = running[connectionID] else { return nil }
        return verifiedMode(item, in: read())
    }

    package func correctedDiagonal(for connectionID: UUID) -> Double? {
        corrections[connectionID]
    }

    @discardableResult
    package func setPhysicalSize(connectionID: UUID, diagonalInches: Double) -> Bool {
        guard !stopped, let current = read().displays.first(where: { $0.connectionID == connectionID }),
              current.hardwareFormFactor == .externalMonitor else { return false }
        let original = originalPanel(for: connectionID) ?? current
        guard original.physicalDiagonalInches == nil, let target = DisplayModePolicy.panelTarget(original),
              DisplayModePolicy.physicalSize(diagonalInches: diagonalInches, width: Int(target.width),
                                             height: Int(target.height)) != nil else { return false }
        corrections[connectionID] = diagonalInches
        return true
    }

    private func read() -> DisplayLayout {
        .init(displays: physicalCatalog.currentPhysicalDisplays())
    }

    /// Called immediately by the native monitor, including while the queue waits for confirmation.
    package func synchronizeConnections() {
        guard !stopped else { return }
        let layout = read()
        let panels = layout.displays.filter { $0.hardwareFormFactor == .externalMonitor }
        let online = Set(panels.map(\.connectionID))
        var previous = connected.union(running.keys)
        if let creating { previous.insert(creating.connection) }
        if let trial { previous.insert(trial.before.panel.connectionID) }
        connected = onReconnect == nil ? [] : online
        corrections = corrections.filter { online.contains($0.key) }
        for id in previous.subtracting(online) {
            if creating?.connection == id { creating = nil }
            if trial?.before.panel.connectionID == id { trial = nil }
            running[id] = nil
            onDisconnected?(id)
        }
        for panel in panels where creating?.connection != panel.connectionID {
            reconcileMirror(of: panel, in: layout)
        }
        for panel in panels where !previous.contains(panel.connectionID) {
            guard let key = panel.preferenceKey, let profile = repository.profile(for: key),
                  profile.isEnabled, profile.rememberOnReconnect else { continue }
            onReconnect?(panel.connectionID)
        }
    }

    /// An active independent panel or a different master is a system-side decision.
    /// A missing mode, an inactive panel in transition, or a temporarily absent host isn't.
    private func reconcileMirror(of panel: PhysicalDisplaySnapshot, in layout: DisplayLayout) {
        let connection = panel.connectionID
        guard let item = running[connection] else { return }
        if panel.mirrorsDisplayID == item.session.displayID {
            guard layout.display(item.session.displayID) != nil, !item.ownsMirror(in: layout) else { return }
        } else if panel.mirrorsDisplayID == nil && !panel.isActive {
            return
        }
        running[connection] = nil
        if let trial, trial.candidate.session.connectionID == connection {
            if let previous = trial.before.previous, previous.ownsMirror(in: layout) {
                running[connection] = previous
            }
            self.trial = nil
            onDisconnected?(connection)
        }
    }

    package func apply(_ change: EnhancementChange, transactionID: UUID) async -> EnhancementResult {
        guard !stopped, creating == nil, trial == nil else { return .init(status: .cancelled, reason: "busy") }
        let initial = read()
        let id = change.connectionID
        guard let panel = initial.displays.first(where: { $0.connectionID == id && $0.hardwareFormFactor == .externalMonitor }) else {
            return .init(status: .cancelled, reason: "disconnected")
        }
        // A replacement can be observed by the queue before its monitor event.
        if let old = running.values.first(where: { $0.session.physicalDisplayID == panel.displayID && $0.session.connectionID != id }) {
            running[old.session.connectionID] = nil
        }
        reconcileMirror(of: panel, in: initial)
        if panel.preferenceKey != nil, repository.loadError != nil {
            return .init(status: .failed, reason: "profile_unreadable")
        }
        let profile = panel.preferenceKey.flatMap(repository.profile)
        let before = Baseline(layout: initial, panel: panel, profile: profile, previous: running[id])
        if let previous = before.previous, !previous.ownsMirror(in: initial) {
            return .init(status: .failed, reason: "source_changed")
        }
        switch change {
        case .remember(_, let enabled):
            guard let key = panel.preferenceKey else { return .init(status: .failed, reason: "ambiguous_identity") }
            var value = profile ?? .init(
                fingerprint: key, isEnabled: before.previous != nil,
                preferredScale: before.previous?.session.scale ?? .init(logicalWidth: panel.logicalWidth, logicalHeight: panel.logicalHeight),
                rememberOnReconnect: enabled
            )
            value.rememberOnReconnect = enabled
            do {
                try repository.upsert(value, replacing: profile)
                return .init(status: .applied)
            } catch {
                return .init(status: .failed, reason: "persistence_failed")
            }
        case .disableEnhancement:
            return disable(before)
        case .reconnect:
            guard let profile, profile.isEnabled, profile.rememberOnReconnect, before.previous == nil,
                  panel.mirrorsDisplayID == nil else {
                return .init(status: .cancelled, reason: "not_requested")
            }
            return await enable(before, scale: profile.preferredScale, trialID: nil)
        case .enhance(_, let width, let height):
            return await enable(before, scale: .init(logicalWidth: width, logicalHeight: height), trialID: transactionID)
        }
    }

    package func finish(transactionID: UUID, keep: Bool) async -> EnhancementResult {
        guard let trial, trial.id == transactionID else { return .init(status: .cancelled, reason: "stale_trial") }
        let before = trial.before
        let current = read()
        guard current.matches(before.panel), let panel = current.display(before.panel.displayID) else {
            self.trial = nil
            running[before.panel.connectionID] = nil
            return .init(status: .cancelled, reason: "disconnected")
        }
        reconcileMirror(of: panel, in: current)
        self.trial = nil
        guard trial.candidate.ownsMirror(in: current) else {
            return .init(status: .cancelled, reason: "source_changed")
        }
        guard keep else { return recover(before, reason: nil) }
        guard verifiedMode(trial.candidate, in: current) != nil, preservesPeers(before, in: current, output: trial.candidate.session.displayID) else {
            return recover(before, reason: "readback_mismatch")
        }
        if let key = before.panel.preferenceKey {
            guard current.display(before.panel.displayID)?.preferenceKey == key else {
                return recover(before, reason: "ambiguous_identity")
            }
            do {
                let profile = ExternalDisplayEnhancementProfile(
                    fingerprint: key, isEnabled: true, preferredScale: trial.candidate.session.scale,
                    rememberOnReconnect: before.profile?.rememberOnReconnect ?? true
                )
                try repository.upsert(profile, replacing: before.profile)
            } catch {
                return recover(before, reason: "persistence_failed")
            }
        }
        return .init(status: .applied)
    }

    package func shutdown() {
        stopped = true
        creating = nil
        onReconnect = nil
        onDisconnected = nil
        if let trial, trial.candidate.ownsMirror(in: read()) { _ = recover(trial.before, reason: nil) }
        trial = nil
        for item in running.values {
            let layout = read()
            guard item.ownsMirror(in: layout) else { continue }
            _ = detach(item, in: layout)
        }
        running.removeAll()
    }

    private func enable(_ before: Baseline, scale: ExternalHiDPILogicalScale, trialID: UUID?) async -> EnhancementResult {
        let panel = before.panel
        let connection = panel.connectionID
        let original = before.previous?.originalPanel ?? panel
        guard scale.isValid, before.previous != nil || panel.clarityKind == .enhanceableNonRetina,
              before.layout.main != nil, let target = DisplayModePolicy.panelTarget(original),
              let inches = original.physicalDiagonalInches ?? corrections[connection],
              let mm = DisplayModePolicy.physicalSize(
                  diagonalInches: inches, width: Int(target.width), height: Int(target.height)
              ), DisplayModePolicy.externalScales(
                  for: original, diagonalInches: inches, preferred: scale
              ).contains(scale) else { return .init(status: .failed, reason: "unsupported_display") }

        if let previous = before.previous, previous.session.scale == scale, verifiedMode(previous, in: before.layout) != nil {
            if let trialID { trial = Trial(id: trialID, before: before, candidate: previous) }
            return .init(status: .applied)
        }
        let excluded = userSerials().union(running.values.map { $0.session.serialNumber })
        while Self.reservedSerials.contains(nextSerial), excluded.contains(nextSerial) { nextSerial += 1 }
        guard Self.reservedSerials.contains(nextSerial) else { return .init(status: .failed, reason: "serial_exhausted") }
        let serial = nextSerial
        nextSerial += 1

        let descriptor = VirtualDisplayRuntimeDescriptor(
            name: panel.displayName,
            serialNumber: serial,
            physicalSize: CGSize(width: mm.width, height: mm.height),
            maximumPixelDimensions: .init(width: UInt32(scale.backingPixelWidth), height: UInt32(scale.backingPixelHeight)),
            modes: [.init(
                width: scale.logicalWidth, height: scale.logicalHeight,
                refreshRate: Double(original.refreshRateMilliHertz ?? 60_000) / 1000, isHiDPI: true
            )]
        )
        let id = UUID()
        creating = (connection, id)
        defer { if creating?.id == id { creating = nil } }
        let handle: any VirtualDisplayRuntimeHandling
        do {
            handle = try await runtimeDriver.createRuntimeDisplay(descriptor: descriptor) { [weak self] in
                guard let self else { return }
                if creating?.id == id { creating = nil }
                if running[connection]?.session.id == id {
                    running[connection] = nil
                    onDisconnected?(connection)
                }
            }
        } catch {
            if error is CancellationError || creating?.id != id { return .init(status: .cancelled, reason: "invalidated") }
            return .init(status: .failed, reason: "creation_failed")
        }
        let current = read()
        guard creating?.id == id, current.matches(panel) else {
            return .init(status: .cancelled, reason: "invalidated")
        }
        if Task.isCancelled { return .init(status: .cancelled) }
        // Nothing has been submitted yet. Never compensate a mirror the user changed during creation.
        if let latest = current.display(panel.displayID) { reconcileMirror(of: latest, in: current) }
        guard current.display(panel.displayID)?.preferenceKey == panel.preferenceKey,
              current.display(panel.displayID)?.mirrorsDisplayID == panel.mirrorsDisplayID,
              let host = current.display(handle.displayID), host.hardwareFormFactor == .virtualCanvas,
              host.serialNumber == serial else { return .init(status: .cancelled, reason: "source_changed") }

        let item = Running(
            session: .init(id: id, connectionID: connection, physicalDisplayID: panel.displayID,
                           displayID: handle.displayID, serialNumber: serial, scale: scale),
            handle: handle, host: host,
            originalPanel: before.previous?.originalPanel ?? panel,
            originalMirror: before.previous == nil ? panel.mirrorsDisplayID.flatMap(before.layout.display) : before.previous?.originalMirror
        )
        var entries = [DisplayLayoutEntry(id: panel.displayID, origin: nil, mirror: host.displayID)]
        if let previous = before.previous {
            guard previous.ownsMirror(in: current) else { return .init(status: .cancelled, reason: "source_changed") }
            // Keep the rollback host out of the new output's position during the trial.
            entries.append(current.parking(previous.host.displayID))
        }
        if before.output.mirrorsDisplayID == nil {
            entries.append(.init(id: host.displayID, origin: before.output.origin))
        }
        let submitted = mirrorConfigurator.applyLayout(entries)
        running[connection] = item
        guard submitted else { return recover(before, reason: "mirror_rejected") }
        let verified = read()
        guard verifiedMode(item, in: verified) != nil, preservesPeers(before, in: verified, output: host.displayID) else {
            return recover(before, reason: "readback_mismatch")
        }
        if let trialID { trial = Trial(id: trialID, before: before, candidate: item) }
        return .init(status: .applied)
    }

    private func disable(_ before: Baseline) -> EnhancementResult {
        if let previous = before.previous {
            guard detach(previous, in: before.layout) else { return recover(before, reason: "detach_failed") }
            let current = read()
            guard preservesPeers(before, in: current, output: before.panel.displayID) else {
                return recover(before, reason: "readback_mismatch")
            }
        }
        if var profile = before.profile {
            guard let now = read().display(before.panel.displayID), now.connectionID == before.panel.connectionID,
                  now.preferenceKey == profile.fingerprint else { return recover(before, reason: "identity_changed") }
            profile.isEnabled = false
            do {
                try repository.upsert(profile, replacing: before.profile)
            } catch {
                return recover(before, reason: "persistence_failed")
            }
        }
        running[before.panel.connectionID] = nil
        return .init(status: .applied)
    }

    private func detach(_ item: Running, in current: DisplayLayout) -> Bool {
        let original = item.originalPanel
        guard let host = current.display(item.host.displayID) else { return false }
        if let master = original.mirrorsDisplayID {
            guard let source = item.originalMirror, source.displayID == master, current.matches(source) else { return false }
        }
        var entries = [DisplayLayoutEntry(
            id: original.displayID, origin: original.mirrorsDisplayID == nil ? host.origin : nil,
            mirror: original.mirrorsDisplayID ?? kCGNullDirectDisplay
        )]
        if original.mirrorsDisplayID == nil {
            entries.append(current.parking(host.displayID))
        }
        guard mirrorConfigurator.applyLayout(entries) else { return false }
        return restorePanelMode(original)
    }

    private func restorePanelMode(_ original: PhysicalDisplaySnapshot) -> Bool {
        let current = read()
        guard current.matches(original), let panel = current.display(original.displayID),
              panel.mirrorsDisplayID == original.mirrorsDisplayID else { return false }
        if original.mirrorsDisplayID != nil || panel.hasSameMode(as: original) { return true }
        guard mirrorConfigurator.restorePhysicalMode(original) else { return false }
        let verified = read()
        return verified.matches(original) && verified.display(original.displayID)?.hasSameMode(as: original) == true
    }

    private func verifiedMode(_ item: Running, in layout: DisplayLayout) -> VirtualDisplayConfig.ModeConfig? {
        let session = item.session
        guard item.isSource(in: layout),
              let mode = mirrorConfigurator.readMode(displayID: session.displayID, serialNumber: session.serialNumber) else { return nil }
        let expected = VirtualDisplayConfig.ModeConfig(
            width: session.scale.logicalWidth, height: session.scale.logicalHeight,
            refreshRate: Double(item.originalPanel.refreshRateMilliHertz ?? 60_000) / 1000, enableHiDPI: true
        )
        return expected.matches(mode) ? mode : nil
    }

    private func preservesPeers(_ before: Baseline, in layout: DisplayLayout, output: CGDirectDisplayID) -> Bool {
        let previous = before.output
        guard let main = before.layout.main, layout.main?.displayID == (previous.isMain ? output : main.displayID),
              let next = layout.display(output) else { return false }
        if previous.mirrorsDisplayID == nil, next.mirrorsDisplayID == nil,
           (!next.isActive || next.origin != previous.origin) { return false }
        return before.layout.displays.allSatisfy { panel in
            if panel.displayID == before.panel.displayID || panel.displayID == previous.displayID { return true }
            guard let current = layout.display(panel.displayID), current.connectionID == panel.connectionID else { return false }
            return current.mirrorsDisplayID == panel.mirrorsDisplayID && current.origin == panel.origin && current.isActive == panel.isActive
        }
    }

    /// Re-check connection identity before each write and trust the final readback, including after a rejected write.
    private func recover(_ before: Baseline, reason: String?) -> EnhancementResult {
        let panel = before.panel
        let current = read()
        guard current.matches(panel) else {
            running[panel.connectionID] = nil
            return .init(status: .cancelled, reason: "disconnected")
        }
        var entries = current.restoring(before.layout).filter { entry in
            entry.mirror != nil || entry.origin != current.display(entry.id)?.origin
        }
        if !entries.isEmpty, let candidate = running[panel.connectionID],
           before.layout.display(candidate.host.displayID) == nil, current.matches(candidate.host),
           entries.contains(where: { $0.id == panel.displayID }) {
            entries.append(current.parking(candidate.host.displayID))
        }
        if !entries.isEmpty { _ = mirrorConfigurator.applyLayout(entries) }
        var unrestored: [String] = []
        if !restorePanelMode(panel) { unrestored.append("panel") }
        let final = read()
        if let main = before.layout.main, !final.preserves(before.layout, primary: main.displayID) { unrestored.append("layout") }
        if let previous = before.previous, verifiedMode(previous, in: final) == nil { unrestored.append("companion") }
        if let previous = before.previous, previous.ownsMirror(in: final) {
            running[panel.connectionID] = previous
        } else if let candidate = running[panel.connectionID],
                  !final.matches(candidate.host) || final.display(panel.displayID)?.mirrorsDisplayID != candidate.session.displayID {
            running[panel.connectionID] = nil
        }
        if !unrestored.isEmpty {
            return .init(status: .recoveryFailed, reason: reason ?? "restore_failed", unrestored: unrestored)
        }
        return .init(status: reason == nil ? .restored : .failed, reason: reason)
    }
}

private extension DisplayLayout {
    func parking(_ id: CGDirectDisplayID) -> DisplayLayoutEntry {
        let edge = displays.map { $0.originX + $0.logicalWidth }.max() ?? 0
        return .init(id: id, origin: CGPoint(x: edge + 1, y: 0))
    }
}

private extension PhysicalDisplaySnapshot {
    var origin: CGPoint { CGPoint(x: originX, y: originY) }

    func hasSameMode(as original: Self) -> Bool {
        modeID == original.modeID && logicalWidth == original.logicalWidth && logicalHeight == original.logicalHeight &&
            pixelWidth == original.pixelWidth && pixelHeight == original.pixelHeight && refreshRateMilliHertz == original.refreshRateMilliHertz
    }
}
