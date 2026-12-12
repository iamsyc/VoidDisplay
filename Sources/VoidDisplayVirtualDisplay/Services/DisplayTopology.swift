import VoidDisplayCapabilities
import Foundation
import VoidDisplayDesignSystem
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
    func snapshot(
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

package func makeSystemManagedDisplayOnlineChecker(
    managedVendorID: UInt32,
    managedProductID: UInt32
) -> (UInt32) -> Bool {
    { serialNum in
        systemOnlineDisplayIDs().contains { displayID in
            CGDisplayVendorNumber(displayID) == managedVendorID &&
            CGDisplayModelNumber(displayID) == managedProductID &&
            CGDisplaySerialNumber(displayID) == serialNum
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
    package func snapshot(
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
            let serialNumber = CGDisplaySerialNumber(displayID)
            let mirrorMaster = CGDisplayMirrorsDisplay(displayID)
            return DisplayTopologySnapshot.DisplayInfo(
                id: displayID,
                serialNumber: serialNumber,
                isManagedVirtualDisplay: vendorID == managedVendorID &&
                    productID == managedProductID &&
                    trackedManagedSerials.contains(serialNumber),
                isActive: CGDisplayIsActive(displayID) != 0,
                isInMirrorSet: CGDisplayIsInMirrorSet(displayID) != 0,
                mirrorMasterDisplayID: mirrorMaster == kCGNullDirectDisplay ? nil : mirrorMaster,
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
    private let horizontalSpacing: Int32 = 80

    package func repair(
        snapshot: DisplayTopologySnapshot,
        managedDisplayIDs: [CGDirectDisplayID],
        anchorDisplayID: CGDirectDisplayID
    ) -> Bool {
        let uniqueManagedDisplayIDs = Array(Set(managedDisplayIDs)).sorted()
        guard !uniqueManagedDisplayIDs.isEmpty else { return false }

        var displayConfig: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&displayConfig) == .success,
              let displayConfig else {
            AppLog.virtualDisplay.error("Topology repair failed: CGBeginDisplayConfiguration failed.")
            return false
        }

        func fail() -> Bool {
            CGCancelDisplayConfiguration(displayConfig)
            AppLog.virtualDisplay.error("Topology repair cancelled due to intermediate failure.")
            return false
        }

        for displayID in uniqueManagedDisplayIDs {
            let status = CGConfigureDisplayMirrorOfDisplay(
                displayConfig,
                displayID,
                kCGNullDirectDisplay
            )
            guard status == .success else {
                AppLog.virtualDisplay.error(
                    "Topology repair failed while clearing mirror (displayID: \(displayID, privacy: .public), status: \(status.rawValue, privacy: .public))."
                )
                return fail()
            }
        }

        let placementAnchorID: CGDirectDisplayID

        if uniqueManagedDisplayIDs.contains(anchorDisplayID) {
            placementAnchorID = anchorDisplayID
        } else if let firstManaged = uniqueManagedDisplayIDs.first {
            placementAnchorID = firstManaged
        } else {
            return fail()
        }
        let placementOrder = orderedDisplayIDs(
            anchorDisplayID: placementAnchorID,
            managedDisplayIDs: uniqueManagedDisplayIDs,
            snapshot: snapshot
        )

        let baselineY: Int32 = 0
        var nextX: Int32 = 0

        for displayID in placementOrder {
            if let currentMode = CGDisplayCopyDisplayMode(displayID) {
                _ = CGConfigureDisplayWithDisplayMode(
                    displayConfig,
                    displayID,
                    currentMode,
                    nil
                )
            }

            let originStatus = CGConfigureDisplayOrigin(
                displayConfig,
                displayID,
                nextX,
                baselineY
            )
            guard originStatus == .success else {
                AppLog.virtualDisplay.error(
                    "Topology repair failed while setting origin (displayID: \(displayID, privacy: .public), x: \(nextX, privacy: .public), y: \(baselineY, privacy: .public), status: \(originStatus.rawValue, privacy: .public))."
                )
                return fail()
            }

            guard let bounds = bounds(for: displayID, snapshot: snapshot) else {
                return fail()
            }
            guard let afterWidth = safeAdd(nextX, toInt32(bounds.width)),
                  let afterSpacing = safeAdd(afterWidth, horizontalSpacing) else {
                return fail()
            }
            nextX = afterSpacing
        }

        let completeStatus = CGCompleteDisplayConfiguration(displayConfig, .forSession)
        if completeStatus != .success {
            AppLog.virtualDisplay.error(
                "Topology repair commit failed (status: \(completeStatus.rawValue, privacy: .public))."
            )
            return false
        }
        return true
    }

    private func orderedDisplayIDs(
        anchorDisplayID: CGDirectDisplayID,
        managedDisplayIDs: [CGDirectDisplayID],
        snapshot: DisplayTopologySnapshot
    ) -> [CGDirectDisplayID] {
        let trailingIDs = managedDisplayIDs
            .filter { $0 != anchorDisplayID }
            .sorted { lhs, rhs in
                let lhsBounds = bounds(for: lhs, snapshot: snapshot) ?? .zero
                let rhsBounds = bounds(for: rhs, snapshot: snapshot) ?? .zero
                if lhsBounds.origin.x != rhsBounds.origin.x {
                    return lhsBounds.origin.x < rhsBounds.origin.x
                }
                if lhsBounds.origin.y != rhsBounds.origin.y {
                    return lhsBounds.origin.y < rhsBounds.origin.y
                }
                return lhs < rhs
            }
        return [anchorDisplayID] + trailingIDs
    }

    private func bounds(
        for displayID: CGDirectDisplayID,
        snapshot: DisplayTopologySnapshot
    ) -> CGRect? {
        if let sampled = snapshot.display(for: displayID) {
            return sampled.bounds
        }
        return nil
    }

    private func toInt32(_ value: CGFloat) -> Int32 {
        let rounded = value.rounded()
        let lowerBound = CGFloat(Int32.min)
        let upperBound = CGFloat(Int32.max)
        return Int32(min(max(rounded, lowerBound), upperBound))
    }

    private func safeAdd(_ lhs: Int32, _ rhs: Int32) -> Int32? {
        lhs.addingReportingOverflow(rhs).overflow ? nil : lhs + rhs
    }
}

package protocol DisplayMirrorConfiguring: Sendable {
    func configureMirror(physicalDisplayID: CGDirectDisplayID, targetMasterDisplayID: CGDirectDisplayID) -> Bool
    func clearMirror(displayID: CGDirectDisplayID) -> Bool
    @MainActor func switchDisplayMode(displayID: CGDirectDisplayID, width: Int, height: Int, refreshRate: Double, enableHiDPI: Bool) -> Bool
    func setMainDisplay(displayID: CGDirectDisplayID) -> Bool
}

package struct SystemDisplayMirrorConfigurator: DisplayMirrorConfiguring {
    package init() {}

    package func configureMirror(physicalDisplayID: CGDirectDisplayID, targetMasterDisplayID: CGDirectDisplayID) -> Bool {
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else { return false }
        guard CGConfigureDisplayMirrorOfDisplay(configuration, physicalDisplayID, targetMasterDisplayID) == .success else {
            CGCancelDisplayConfiguration(configuration)
            return false
        }
        return CGCompleteDisplayConfiguration(configuration, .forSession) == .success
    }

    package func clearMirror(displayID: CGDirectDisplayID) -> Bool {
        configureMirror(physicalDisplayID: displayID, targetMasterDisplayID: kCGNullDirectDisplay)
    }

    @MainActor package func switchDisplayMode(
        displayID: CGDirectDisplayID, width: Int, height: Int, refreshRate: Double, enableHiDPI: Bool
    ) -> Bool {
        let preserver = SystemVirtualDisplayModePreserver()
        let request = VirtualDisplayRuntimeMode(width: width, height: height, refreshRate: refreshRate, isHiDPI: enableHiDPI)
        guard let mode = VirtualDisplayModeSelection.select(
            current: CGDisplayCopyDisplayMode(displayID).map(SystemVirtualDisplayModePreserver.snapshot),
            available: preserver.availableModes(displayID: displayID), requested: [request]
        ) else { return false }
        do {
            let verified = try preserver.restore([
                .init(displayID: displayID, serialNumber: CGDisplaySerialNumber(displayID), mode: mode)
            ])
            return verified.first?.mode == mode
        } catch {
            return false
        }
    }

    package func setMainDisplay(displayID: CGDirectDisplayID) -> Bool {
        let mirrorMaster = CGDisplayMirrorsDisplay(displayID)
        let effectiveTarget = mirrorMaster != kCGNullDirectDisplay ? mirrorMaster : displayID

        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var activeIDs = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &activeIDs, &count) == .success else { return false }

        let boundsList = activeIDs.prefix(Int(count)).map { (id: $0, bounds: CGDisplayBounds($0)) }
        guard let shifted = Self.shiftedOriginsToMakeMain(
            targetDisplayID: effectiveTarget,
            activeDisplayBounds: boundsList
        ) else { return false }

        if let currentTarget = boundsList.first(where: { $0.id == effectiveTarget }),
           Int32(currentTarget.bounds.origin.x.rounded()) == 0,
           Int32(currentTarget.bounds.origin.y.rounded()) == 0 {
            return true
        }

        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else { return false }
        for entry in shifted {
            if CGConfigureDisplayOrigin(configuration, entry.id, entry.x, entry.y) != .success {
                CGCancelDisplayConfiguration(configuration)
                return false
            }
        }
        return CGCompleteDisplayConfiguration(configuration, .permanently) == .success
    }

    package static func shiftedOriginsToMakeMain(
        targetDisplayID: CGDirectDisplayID,
        activeDisplayBounds: [(id: CGDirectDisplayID, bounds: CGRect)]
    ) -> [(id: CGDirectDisplayID, x: Int32, y: Int32)]? {
        guard let target = activeDisplayBounds.first(where: { $0.id == targetDisplayID }) else {
            return nil
        }
        let dx = Int32(target.bounds.origin.x.rounded())
        let dy = Int32(target.bounds.origin.y.rounded())
        return activeDisplayBounds.map { entry in
            (
                id: entry.id,
                x: Int32(entry.bounds.origin.x.rounded()) - dx,
                y: Int32(entry.bounds.origin.y.rounded()) - dy
            )
        }
    }
}
