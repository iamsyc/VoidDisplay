import VoidDisplayCapabilities
import Foundation
import VoidDisplayFoundation
import VoidDisplayObservability
import CoreGraphics
import OSLog
package struct DisplayTopologySnapshot: Equatable {
    package struct DisplayInfo: Equatable {
        let id: CGDirectDisplayID
        let serialNumber: UInt32
        let isManagedVirtualDisplay: Bool
        let isActive: Bool
        let isInMirrorSet: Bool
        let mirrorMasterDisplayID: CGDirectDisplayID?
        let bounds: CGRect
    }

    package let mainDisplayID: CGDirectDisplayID
    package let displays: [DisplayInfo]

    func containsRunningDisplays(_ serials: Set<UInt32>) -> Bool {
        let tracked = displays.filter { $0.isManagedVirtualDisplay && serials.contains($0.serialNumber) }
        return tracked.count == serials.count && Set(tracked.map(\.serialNumber)) == serials
            && tracked.allSatisfy { $0.isViable || $0.mirrorMasterDisplayID != nil }
    }

    package func display(for id: CGDirectDisplayID) -> DisplayInfo? {
        displays.first(where: { $0.id == id })
    }
}

package extension DisplayTopologySnapshot.DisplayInfo {
    var isViable: Bool {
        isActive && bounds.width > 1 && bounds.height > 1
    }
}
package protocol DisplayTopologyInspecting {
    @MainActor func snapshot(
        trackedManagedSerials: Set<UInt32>,
        managedVendorID: UInt32,
        managedProductID: UInt32
    ) -> DisplayTopologySnapshot?
}
package protocol DisplayTopologyRepairing {
    func repair(
        snapshot: DisplayTopologySnapshot,
        managedDisplayIDs: [CGDirectDisplayID],
        anchorDisplayID: CGDirectDisplayID
    ) -> Bool
}

@MainActor
package func makeSystemManagedDisplayOnlineChecker(
    managedVendorID: UInt32,
    managedProductID: UInt32
) -> (UInt32) -> Bool {
    { serialNum in
        systemOnlineDisplayIDs().contains { displayID in
            CGDisplayVendorNumber(displayID) == managedVendorID &&
            CGDisplayModelNumber(displayID) == managedProductID &&
            [0, serialNum].contains(ManagedDisplayReadback.shared.serialNumber(for: displayID))
        }
    }
}

private func systemOnlineDisplayIDs() -> [CGDirectDisplayID] {
    var displayCount: UInt32 = 0
    let preflight = CGGetOnlineDisplayList(0, nil, &displayCount)
    guard preflight == .success, displayCount > 0 else {
        return []
    }

    var ids = Array(repeating: CGDirectDisplayID(), count: Int(displayCount))
    var resolvedCount: UInt32 = 0
    let status = CGGetOnlineDisplayList(displayCount, &ids, &resolvedCount)
    guard status == .success else {
        return []
    }
    return Array(ids.prefix(Int(resolvedCount)))
}
package struct SystemDisplayTopologyInspector: DisplayTopologyInspecting {
    @MainActor package func snapshot(
        trackedManagedSerials: Set<UInt32>,
        managedVendorID: UInt32,
        managedProductID: UInt32
    ) -> DisplayTopologySnapshot? {
        var displayCount: UInt32 = 0
        let preflight = CGGetOnlineDisplayList(0, nil, &displayCount)
        guard preflight == .success else { return nil }

        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        var resolvedCount: UInt32 = 0
        let listStatus = CGGetOnlineDisplayList(displayCount, &displayIDs, &resolvedCount)
        guard listStatus == .success else { return nil }

        let infos = displayIDs.prefix(Int(resolvedCount)).map { displayID in
            let vendorID = CGDisplayVendorNumber(displayID)
            let productID = CGDisplayModelNumber(displayID)
            let serialNumber = ManagedDisplayReadback.shared.serialNumber(for: displayID)
            let mirrorMaster = CGDisplayMirrorsDisplay(displayID)
            return DisplayTopologySnapshot.DisplayInfo(
                id: displayID,
                serialNumber: serialNumber,
                isManagedVirtualDisplay: vendorID == managedVendorID &&
                    productID == managedProductID &&
                    (serialNumber == 0 || trackedManagedSerials.contains(serialNumber)),
                isActive: CGDisplayIsActive(displayID) != 0,
                isInMirrorSet: CGDisplayIsInMirrorSet(displayID) != 0,
                mirrorMasterDisplayID: mirrorMaster == kCGNullDirectDisplay || mirrorMaster == .max ? nil : mirrorMaster,
                bounds: CGDisplayBounds(displayID)
            )
        }
        .sorted { $0.id < $1.id }

        return DisplayTopologySnapshot(
            mainDisplayID: CGMainDisplayID(),
            displays: infos
        )
    }
}
package struct SystemDisplayTopologyRepairer: DisplayTopologyRepairing {
    package func repair(
        snapshot: DisplayTopologySnapshot,
        managedDisplayIDs: [CGDirectDisplayID],
        anchorDisplayID: CGDirectDisplayID
    ) -> Bool {
        let changes = Self.changes(snapshot: snapshot, managedDisplayIDs: managedDisplayIDs, anchor: anchorDisplayID)
        return !changes.isEmpty && SystemDisplayMirrorConfigurator().applyLayout(changes)
    }

    /// Keep every non-conflicting origin and mirror relationship. Only the affected
    /// secondary outputs occupy new positions, to the right of the existing desktop.
    static func changes(
        snapshot: DisplayTopologySnapshot, managedDisplayIDs: [CGDirectDisplayID], anchor: CGDirectDisplayID
    ) -> [DisplayLayoutEntry] {
        let managed = Set(managedDisplayIDs)
        let displays = snapshot.displays.filter { managed.contains($0.id) && $0.isManagedVirtualDisplay }
        guard displays.count >= 2, displays.count == managed.count else { return [] }
        let issue = TopologyHealthEvaluator.evaluate(
            snapshot: snapshot, runningSerials: Set(displays.map(\.serialNumber))
        ).issue
        let moving: [DisplayTopologySnapshot.DisplayInfo]
        switch issue {
        case .managedDisplaysCollapsedIntoSingleMirrorSet:
            // A physical mirror source may be the main display. Preserve its relationship to the anchor.
            let root = displays.first { $0.mirrorMasterDisplayID == nil }?.id ?? anchor
            moving = displays.filter { $0.id != root && $0.id != snapshot.mainDisplayID }
        case .managedDisplaysOverlappingInExtendedSpace:
            let fixed = Set(snapshot.displays.compactMap(\.mirrorMasterDisplayID))
            moving = TopologyHealthEvaluator.overlappingGroups(displays).flatMap { group -> [DisplayTopologySnapshot.DisplayInfo] in
                let keep = group.first { $0.id == snapshot.mainDisplayID }
                    ?? group.first { fixed.contains($0.id) }
                    ?? group.first { $0.id == anchor }
                    ?? group.min { $0.id < $1.id }
                return group.filter { $0.id != keep?.id && !fixed.contains($0.id) }
            }
        case .mainDisplayOutsideManagedSetWithoutPhysicalFallback, nil: return []
        }
        var nextX = snapshot.displays.map(\.bounds.maxX).max() ?? 0
        let y = snapshot.display(for: anchor)?.bounds.minY ?? 0
        return moving.sorted { $0.id < $1.id }.map { display in
            let position = CGPoint(x: nextX, y: y)
            nextX += display.bounds.width
            return DisplayLayoutEntry(id: display.id, origin: position,
                                      mirror: display.mirrorMasterDisplayID == nil ? nil : kCGNullDirectDisplay)
        }
    }
}

package struct DisplayLayoutEntry: Equatable, Sendable {
    let id: CGDirectDisplayID
    let origin: CGPoint?
    var mirror: CGDirectDisplayID?
}

package protocol DisplayMirrorConfiguring: Sendable {
    @MainActor func restorePhysicalMode(_ original: PhysicalDisplaySnapshot) -> Bool
    @MainActor func readMode(displayID: CGDirectDisplayID, serialNumber: UInt32) -> VirtualDisplayConfig.ModeConfig?

    func applyLayout(_ entries: [DisplayLayoutEntry]) -> Bool
}

package struct SystemDisplayMirrorConfigurator: DisplayMirrorConfiguring {
    package init() {}

    @MainActor package func restorePhysicalMode(_ original: PhysicalDisplaySnapshot) -> Bool {
        let id = original.displayID
        guard CGDisplayIsOnline(id) != 0, CGDisplayVendorNumber(id) == original.vendorNumber,
              CGDisplayModelNumber(id) == original.modelNumber, CGDisplaySerialNumber(id) == original.serialNumber,
              let modeID = original.modeID else { return false }
        func matches(_ mode: CGDisplayMode) -> Bool {
            mode.ioDisplayModeID == modeID && mode.pixelWidth == original.pixelWidth && mode.pixelHeight == original.pixelHeight &&
                (original.refreshRateMilliHertz == nil || Int((mode.refreshRate * 1000).rounded()) == original.refreshRateMilliHertz)
        }
        if let current = CGDisplayCopyDisplayMode(id), matches(current) { return true }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode],
              let selected = modes.first(where: matches) else { return false }
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else { return false }
        guard CGConfigureDisplayWithDisplayMode(configuration, id, selected, nil) == .success else {
            CGCancelDisplayConfiguration(configuration)
            return false
        }
        guard CGCompleteDisplayConfiguration(configuration, .forSession) == .success,
              let restored = CGDisplayCopyDisplayMode(id) else { return false }
        return matches(restored)
    }

    @MainActor package func readMode(displayID: CGDirectDisplayID, serialNumber: UInt32) -> VirtualDisplayConfig.ModeConfig? {
        guard let mode = ManagedDisplayReadback.shared.currentMode(displayID: displayID, serialNumber: serialNumber) else {
            return nil
        }
        let highDensity = mode.pixelWidth == mode.width * 2 && mode.pixelHeight == mode.height * 2
        guard highDensity || (mode.pixelWidth == mode.width && mode.pixelHeight == mode.height) else { return nil }
        return .init(width: mode.width, height: mode.height, refreshRate: mode.refreshRate, enableHiDPI: highDensity)
    }

    package func applyLayout(_ entries: [DisplayLayoutEntry]) -> Bool {
        var configuration: CGDisplayConfigRef?
        guard !entries.isEmpty, CGBeginDisplayConfiguration(&configuration) == .success,
              let configuration else { return false }
        for entry in entries {
            if let mirror = entry.mirror,
               CGConfigureDisplayMirrorOfDisplay(configuration, entry.id, mirror) != .success {
                CGCancelDisplayConfiguration(configuration)
                return false
            }
            if let origin = entry.origin {
                guard let x = Int32(exactly: origin.x), let y = Int32(exactly: origin.y),
                      CGConfigureDisplayOrigin(configuration, entry.id, x, y) == .success else {
                    CGCancelDisplayConfiguration(configuration)
                    return false
                }
            }
        }
        return CGCompleteDisplayConfiguration(configuration, .forSession) == .success
    }
}
