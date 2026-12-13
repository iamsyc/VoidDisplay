import CoreGraphics
import Foundation
import VoidDisplayFoundation

package enum PrimaryDisplayTarget: Equatable, Sendable {
    case independent(UUID)
    case physical(UUID)
}

package enum PrimaryDisplayFailure: Sendable {
    case unavailable, systemRejected, readbackMismatch, persistenceFailed
}

package struct PrimaryDisplayResult: Equatable, Sendable {
    package enum Compensation: Sendable { case notRequired, completed, degraded }
    package let failure: PrimaryDisplayFailure?
    package let compensation: Compensation
    package let actual: PrimaryDisplayTarget?
    package let persistence: VirtualDisplayCommandPersistenceOutcome
    package var succeeded: Bool { failure == nil }

    package init(
        failure: PrimaryDisplayFailure? = nil, compensation: Compensation = .notRequired,
        actual: PrimaryDisplayTarget? = nil, persistence: VirtualDisplayCommandPersistenceOutcome = .notAttempted
    ) {
        self.failure = failure
        self.compensation = compensation
        self.actual = actual
        self.persistence = persistence
    }
}

/// One read of the complete session, including the physical end of a mirror pair.
struct DisplayLayout {
    let displays: [PhysicalDisplaySnapshot]

    var main: PhysicalDisplaySnapshot? { displays.first(where: \.isMain) }

    func display(_ id: CGDirectDisplayID) -> PhysicalDisplaySnapshot? {
        displays.first { $0.displayID == id }
    }

    func matches(_ original: PhysicalDisplaySnapshot) -> Bool {
        display(original.displayID)?.connectionID == original.connectionID
    }

    func preserves(_ original: Self, primary: CGDirectDisplayID) -> Bool {
        guard main?.displayID == primary, let anchor = original.display(primary) else { return false }
        return original.displays.allSatisfy { before in
            guard let now = display(before.displayID), now.connectionID == before.connectionID,
                  now.mirrorsDisplayID == before.mirrorsDisplayID, now.isActive == before.isActive else { return false }
            guard before.isActive, before.mirrorsDisplayID == nil else { return true }
            return now.originX == before.originX - anchor.originX && now.originY == before.originY - anchor.originY
        }
    }

    /// Only write surviving connections. Never follow a reused display number.
    func restoring(_ original: Self) -> [DisplayLayoutEntry] {
        original.displays.compactMap { before in
            guard matches(before), let now = display(before.displayID) else { return nil }
            let previousMaster = before.mirrorsDisplayID
            if let previousMaster {
                guard let source = original.display(previousMaster), matches(source) else { return nil }
            }
            let mirror = now.mirrorsDisplayID == previousMaster ? nil : (previousMaster ?? kCGNullDirectDisplay)
            let move = before.isActive && previousMaster == nil
            guard move || mirror != nil else { return nil }
            return .init(id: before.displayID, origin: move ? CGPoint(x: before.originX, y: before.originY) : nil, mirror: mirror)
        }
    }
}

@MainActor
struct PrimaryDisplayCoordinator {
    let catalog: any PhysicalDisplayCatalogProviding
    let managed: [ManagedVirtualDisplayRuntimeSnapshot]
    let companions: [CGDirectDisplayID: CGDirectDisplayID]
    let preferred: PreferredPrimaryDisplay?
    let apply: ([DisplayLayoutEntry]) -> Bool
    let save: (PreferredPrimaryDisplay?) throws -> Void

    private func read() -> DisplayLayout { .init(displays: catalog.currentPhysicalDisplays()) }

    private func resolve(_ target: PrimaryDisplayTarget, in layout: DisplayLayout)
        -> (output: PhysicalDisplaySnapshot, preference: PreferredPrimaryDisplay?)? {
        switch target {
        case .independent(let id):
            guard let host = managed.first(where: { $0.configId == id && $0.isLiveRuntime }),
                  let output = layout.display(host.displayID),
                  output.serialNumber == host.serialNum, output.hardwareFormFactor == .virtualCanvas,
                  output.isActive, output.mirrorsDisplayID == nil else { return nil }
            return (output, .independent(id))
        case .physical(let connection):
            guard let panel = layout.displays.first(where: { $0.connectionID == connection }),
                  panel.hardwareFormFactor != .virtualCanvas else { return nil }
            let source = companions[panel.displayID]
            guard panel.mirrorsDisplayID == source,
                  let output = layout.display(source ?? panel.displayID), output.isActive else { return nil }
            return (output, panel.preferenceKey.map(PreferredPrimaryDisplay.physical))
        }
    }

    private func owner(in layout: DisplayLayout) -> PrimaryDisplayTarget? {
        guard let main = layout.main else { return nil }
        if let panel = layout.displays.first(where: {
            $0.hardwareFormFactor != .virtualCanvas && ($0.isMain || (companions[$0.displayID] == main.displayID && $0.mirrorsDisplayID == main.displayID))
        }) {
            return .physical(panel.connectionID)
        }
        return managed.first {
            $0.isLiveRuntime && $0.displayID == main.displayID && $0.serialNum == main.serialNumber
        }.map { .independent($0.configId) }
    }

    func restorePreferredPrimary(after configID: UUID?) -> PrimaryDisplayResult? {
        let layout = read()
        let target: PrimaryDisplayTarget
        switch preferred {
        case .independent(let id) where configID == nil || configID == id:
            target = .independent(id)
        case .physical(let key) where configID == nil:
            guard let panel = layout.displays.first(where: { $0.preferenceKey == key }) else { return nil }
            target = .physical(panel.connectionID)
        default:
            return nil
        }
        guard resolve(target, in: layout) != nil else { return nil }
        return select(target, initial: layout, explicit: false)
    }

    func setPrimary(_ target: PrimaryDisplayTarget) -> PrimaryDisplayResult {
        select(target, initial: read(), explicit: true)
    }

    private func select(_ target: PrimaryDisplayTarget, initial: DisplayLayout, explicit: Bool) -> PrimaryDisplayResult {
        guard let original = initial.main, let resolved = resolve(target, in: initial) else {
            return .init(failure: .unavailable, actual: owner(in: initial))
        }
        let output = resolved.output
        func failure(_ reason: PrimaryDisplayFailure, in current: DisplayLayout) -> PrimaryDisplayResult {
            var recovery = PrimaryDisplayResult.Compensation.notRequired
            var final = current
            if !current.preserves(initial, primary: original.displayID) {
                let entries = current.restoring(initial)
                if !entries.isEmpty && current.matches(original) {
                    _ = apply(entries)
                    final = read()
                }
                recovery = final.preserves(initial, primary: original.displayID) ? .completed : .degraded
            }
            return .init(failure: reason, compensation: recovery, actual: owner(in: final),
                         persistence: reason == .persistenceFailed ? .failed : .notAttempted)
        }

        if original.displayID != output.displayID {
            let entries = initial.displays.filter { $0.isActive && $0.mirrorsDisplayID == nil }.map {
                DisplayLayoutEntry(id: $0.displayID, origin: .init(x: $0.originX - output.originX, y: $0.originY - output.originY))
            }
            guard apply(entries) else { return failure(.systemRejected, in: read()) }
        }
        let current = read()
        guard current.preserves(initial, primary: output.displayID), owner(in: current) == target,
              let confirmed = resolve(target, in: current), confirmed.preference == resolved.preference else {
            return failure(.readbackMismatch, in: current)
        }
        guard explicit else { return .init(actual: target) }
        do {
            // A session-only choice clears the superseded preference; never save the connection UUID.
            try save(resolved.preference)
            return .init(actual: target, persistence: .saved)
        } catch {
            return failure(.persistenceFailed, in: current)
        }
    }
}

extension PrimaryDisplayCoordinator {
    init(orchestrator: VirtualDisplayOrchestrator, catalog: any PhysicalDisplayCatalogProviding) {
        self.init(
            catalog: catalog, managed: orchestrator.snapshot.managedDisplays,
            companions: orchestrator.companionCoordinator?.activeCompanionByPhysicalDisplayID.mapValues(\.displayID) ?? [:],
            preferred: orchestrator.configManager.preferredPrimary, apply: orchestrator.mirrorConfigurator.applyLayout,
            save: orchestrator.configManager.setPreferredPrimary
        )
    }
}
