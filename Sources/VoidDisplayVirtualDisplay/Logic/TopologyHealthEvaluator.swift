import VoidDisplayFoundation
import VoidDisplayObservability
import CoreGraphics
import Foundation
package struct TopologyHealthEvaluation {
    package enum Issue {
        case managedDisplaysCollapsedIntoSingleMirrorSet
        case managedDisplaysOverlappingInExtendedSpace
        case mainDisplayOutsideManagedSetWithoutPhysicalFallback
    }

    package let issue: Issue?
    package let managedDisplayIDs: [CGDirectDisplayID]

    /// A missing main is a readback failure. Changing the entire arrangement cannot prove which output was intended.
    package var needsRepair: Bool {
        switch issue {
        case .managedDisplaysCollapsedIntoSingleMirrorSet, .managedDisplaysOverlappingInExtendedSpace: true
        case .mainDisplayOutsideManagedSetWithoutPhysicalFallback, nil: false
        }
    }
}
package enum TopologyHealthEvaluator {
    package static func evaluate(
        snapshot: DisplayTopologySnapshot,
        runningSerials: Set<UInt32>
    ) -> TopologyHealthEvaluation {
        let managedDisplays = snapshot.displays.filter(\.isManagedVirtualDisplay)
        let runningDisplays = managedDisplays.filter { runningSerials.contains($0.serialNumber) }
        let managedDisplayIDs = runningDisplays.map(\.id).sorted()
        let hasPhysicalDisplay = snapshot.displays.contains {
            !$0.isManagedVirtualDisplay && $0.isViable
        }
        if runningSerials.count >= 2 &&
            managedDisplayIDs.count >= 2 &&
            areManagedDisplaysCollapsedIntoSingleMirrorSet(
                snapshot: snapshot,
                managedDisplayIDs: managedDisplayIDs
            ) {
            return TopologyHealthEvaluation(
                issue: .managedDisplaysCollapsedIntoSingleMirrorSet,
                managedDisplayIDs: managedDisplayIDs
            )
        }

        if runningSerials.count >= 2 &&
            runningDisplays.count >= 2 &&
            !overlappingGroups(runningDisplays).isEmpty {
            return TopologyHealthEvaluation(
                issue: .managedDisplaysOverlappingInExtendedSpace,
                managedDisplayIDs: managedDisplayIDs
            )
        }

        let mainInManagedSet = managedDisplays.contains { $0.id == snapshot.mainDisplayID }
        if !hasPhysicalDisplay && !mainInManagedSet {
            return TopologyHealthEvaluation(
                issue: .mainDisplayOutsideManagedSetWithoutPhysicalFallback,
                managedDisplayIDs: managedDisplayIDs
            )
        }

        return TopologyHealthEvaluation(
            issue: nil,
            managedDisplayIDs: managedDisplayIDs
        )
    }

    package static func selectRepairAnchorDisplayID(
        snapshot: DisplayTopologySnapshot,
        managedDisplayIDs: [CGDirectDisplayID]
    ) -> CGDirectDisplayID {
        let uniqueManagedDisplayIDs = Array(Set(managedDisplayIDs)).sorted()
        guard !uniqueManagedDisplayIDs.isEmpty else {
            return snapshot.mainDisplayID
        }
        if let current = preferredManagedMainDisplayID(snapshot: snapshot), uniqueManagedDisplayIDs.contains(current) {
            return current
        }

        let orderedCandidates = uniqueManagedDisplayIDs.sorted { lhs, rhs in
            let lhsBounds = snapshot.display(for: lhs)?.bounds ?? .zero
            let rhsBounds = snapshot.display(for: rhs)?.bounds ?? .zero
            if lhsBounds.origin.x != rhsBounds.origin.x {
                return lhsBounds.origin.x < rhsBounds.origin.x
            }
            if lhsBounds.origin.y != rhsBounds.origin.y {
                return lhsBounds.origin.y < rhsBounds.origin.y
            }
            return lhs < rhs
        }
        return orderedCandidates.first ?? uniqueManagedDisplayIDs[0]
    }

    package static func preferredManagedMainDisplayID(
        snapshot: DisplayTopologySnapshot?
    ) -> CGDirectDisplayID? {
        guard let snapshot,
              let mainDisplay = snapshot.display(for: snapshot.mainDisplayID),
              mainDisplay.isManagedVirtualDisplay,
              mainDisplay.isViable else {
            return nil
        }
        return snapshot.mainDisplayID
    }

    private static func areManagedDisplaysCollapsedIntoSingleMirrorSet(
        snapshot: DisplayTopologySnapshot,
        managedDisplayIDs: [CGDirectDisplayID]
    ) -> Bool {
        let uniqueManagedIDs = Array(Set(managedDisplayIDs))
        guard uniqueManagedIDs.count >= 2 else { return false }

        // On some macOS transitions the mirror root may not report `isInMirrorSet == true`
        // while mirrored dependents do. Treat any mirror relationship as a collapsed candidate.
        let hasMirrorRelationship = uniqueManagedIDs.contains { id in
            guard let display = snapshot.display(for: id) else { return false }
            return display.isInMirrorSet || display.mirrorMasterDisplayID != nil
        }
        guard hasMirrorRelationship else { return false }

        let roots = Set(uniqueManagedIDs.map { mirrorRoot(for: $0, snapshot: snapshot) })
        return roots.count == 1
    }

    static func overlappingGroups(
        _ managedDisplays: [DisplayTopologySnapshot.DisplayInfo]
    ) -> [[DisplayTopologySnapshot.DisplayInfo]] {
        let extended = managedDisplays.filter { $0.mirrorMasterDisplayID == nil }
        return Dictionary(grouping: extended, by: { $0.bounds.integral }).values.filter { $0.count > 1 }
    }

    private static func mirrorRoot(
        for displayID: CGDirectDisplayID,
        snapshot: DisplayTopologySnapshot
    ) -> CGDirectDisplayID {
        var current = displayID
        var visited: Set<CGDirectDisplayID> = []

        while let display = snapshot.display(for: current),
              let mirrorMaster = display.mirrorMasterDisplayID,
              mirrorMaster != current,
              !visited.contains(current) {
            visited.insert(current)
            current = mirrorMaster
        }

        return current
    }
}
