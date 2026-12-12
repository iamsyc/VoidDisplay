import VoidDisplayCapabilities
import CoreGraphics
import Foundation

package typealias PreservedVirtualDisplayMode = VirtualDisplayHostRequest.PreservedMode

@MainActor
package protocol VirtualDisplayModePreserving {
    func capture(_ displays: [PreservedVirtualDisplayMode]) throws -> [PreservedVirtualDisplayMode]
    func waitForDisconnection(serialNumber: UInt32) async throws
    func availableModes(displayID: CGDirectDisplayID) -> [VirtualDisplayRuntimeDisplayMode]
    @discardableResult func restore(_ displays: [PreservedVirtualDisplayMode]) throws -> [PreservedVirtualDisplayMode]
}

/// Mode commits belong to the login session, not the lifetime of one display host.
@MainActor
package struct SystemVirtualDisplayModePreserver: VirtualDisplayModePreserving {
    package init() {}

    package func capture(_ displays: [PreservedVirtualDisplayMode]) throws -> [PreservedVirtualDisplayMode] {
        try displays.map { display in
            guard CGDisplaySerialNumber(display.displayID) == display.serialNumber,
                  let mode = CGDisplayCopyDisplayMode(display.displayID) else {
                throw VirtualDisplayOperationError.creationFailed
            }
            return .init(displayID: display.displayID, serialNumber: display.serialNumber, mode: Self.snapshot(mode))
        }
    }

    package func waitForDisconnection(serialNumber: UInt32) async throws {
        let inspector = SystemDisplayTopologyInspector()
        let coordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: { serialNumber in
                // An unavailable snapshot cannot prove the host display is gone.
                let topology = inspector.snapshot(
                    trackedManagedSerials: [serialNumber],
                    managedVendorID: ManagedVirtualDisplayIdentity.vendorID,
                    managedProductID: ManagedVirtualDisplayIdentity.productID
                )
                return topology?.displays.contains(where: \.isManagedVirtualDisplay) ?? true
            },
            isReconfigurationMonitorAvailable: false
        )
        let monitor = VirtualDisplayReconfigurationMonitor()
        defer { monitor.stop() }
        let isAvailable = monitor.start {
            coordinator.completeOfflineWaitersIfPossible()
        }
        coordinator.setReconfigurationMonitorAvailable(isAvailable)
        guard await coordinator.waitForManagedDisplayOffline(serialNum: serialNumber, timeout: 5) else {
            try Task.checkCancellation()
            throw VirtualDisplayOperationError.teardownTimedOut
        }
    }

    private func nativeModes(displayID: CGDirectDisplayID) -> [CGDisplayMode] {
        CGDisplayCopyAllDisplayModes(
            displayID, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        ) as? [CGDisplayMode] ?? []
    }

    package func availableModes(displayID: CGDirectDisplayID) -> [VirtualDisplayRuntimeDisplayMode] {
        nativeModes(displayID: displayID).map(Self.snapshot)
    }

    @discardableResult
    package func restore(_ displays: [PreservedVirtualDisplayMode]) throws -> [PreservedVirtualDisplayMode] {
        var assignments: [(CGDirectDisplayID, CGDisplayMode)] = []
        var expected: [PreservedVirtualDisplayMode] = []
        for display in displays {
            guard CGDisplayIsOnline(display.displayID) != 0 else { continue }
            guard CGDisplaySerialNumber(display.displayID) == display.serialNumber,
                  let current = CGDisplayCopyDisplayMode(display.displayID) else {
                throw VirtualDisplayOperationError.creationFailed
            }
            let available = nativeModes(displayID: display.displayID)
            guard let selected = ([current] + available).first(where: { Self.snapshot($0) == display.mode }) else {
                throw VirtualDisplayOperationError.creationFailed
            }
            assignments.append((display.displayID, selected))
            expected.append(display)
        }
        guard !assignments.isEmpty else { return [] }
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else {
            throw VirtualDisplayOperationError.creationFailed
        }
        for (displayID, mode) in assignments {
            guard CGConfigureDisplayWithDisplayMode(configuration, displayID, mode, nil) == .success else {
                CGCancelDisplayConfiguration(configuration)
                throw VirtualDisplayOperationError.creationFailed
            }
        }
        guard CGCompleteDisplayConfiguration(configuration, .forSession) == .success else {
            throw VirtualDisplayOperationError.creationFailed
        }
        let actual = try capture(expected)
        guard actual == expected else { throw VirtualDisplayOperationError.creationFailed }
        return actual
    }

    package static func snapshot(_ mode: CGDisplayMode) -> VirtualDisplayRuntimeDisplayMode {
        .init(id: mode.ioDisplayModeID, width: mode.width, height: mode.height,
              pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight, refreshRate: mode.refreshRate)
    }
}

package enum VirtualDisplayModeSelection {
    package typealias Mode = VirtualDisplayRuntimeDisplayMode

    package static func select(
        current: Mode?,
        available: [Mode],
        requested: [VirtualDisplayRuntimeMode]
    ) -> Mode? {
        if let current, requested.contains(where: { matches(current, requested: $0) }) {
            return current
        }
        for request in requested {
            if let mode = available.first(where: { matches($0, requested: request) }) {
                return mode
            }
        }
        return nil
    }

    /// The same display can receive new mode IDs after applySettings. Keep the user's
    /// logical/physical choice only if it still belongs to the replacement catalog.
    package static func afterUpdate(previous: Mode, available: [Mode], requested: [VirtualDisplayRuntimeMode]) -> Mode? {
        let candidates = requested.compactMap { request in
            available.first { matches($0, requested: request) }
        }
        guard candidates.count == requested.count else { return nil }
        if let index = requested.firstIndex(where: { matches(previous, requested: $0) }) {
            return candidates[index]
        }
        return candidates.first
    }

    private static func matches(_ mode: Mode, requested: VirtualDisplayRuntimeMode) -> Bool {
        let scale = requested.isHiDPI ? 2 : 1
        return mode.width == requested.width &&
            mode.height == requested.height &&
            mode.pixelWidth == requested.width * scale &&
            mode.pixelHeight == requested.height * scale &&
            // CoreGraphics reports virtual display refresh rates as whole Hertz.
            mode.refreshRate.rounded() == requested.refreshRate.rounded()
    }
}
