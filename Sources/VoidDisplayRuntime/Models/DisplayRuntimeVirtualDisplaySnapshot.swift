import Foundation

package nonisolated struct DisplayRuntimeVirtualDisplaySnapshot: Codable, Equatable, Sendable {
    package let runningConfigIDs: [UUID]
    package let configStoreHasLoadFailure: Bool
    package let configStoreHasDiagnostics: Bool
    package let managedDisplays: [DisplayRuntimeManagedVirtualDisplay]
    package let configs: [DisplayRuntimeVirtualDisplayConfig]
    package let restoreFailureConfigIDs: [UUID]
    package let preferredPrimary: DisplayRuntimePreferredPrimary?

    package init(
        runningConfigIDs: [UUID],
        configStoreHasLoadFailure: Bool,
        configStoreHasDiagnostics: Bool,
        managedDisplays: [DisplayRuntimeManagedVirtualDisplay],
        configs: [DisplayRuntimeVirtualDisplayConfig],
        restoreFailureConfigIDs: [UUID],
        preferredPrimary: DisplayRuntimePreferredPrimary? = nil
    ) {
        self.runningConfigIDs = runningConfigIDs.sortedByUUIDString()
        self.configStoreHasLoadFailure = configStoreHasLoadFailure
        self.configStoreHasDiagnostics = configStoreHasDiagnostics
        self.managedDisplays = managedDisplays.sorted { $0.configID.uuidString < $1.configID.uuidString }
        self.configs = configs
        self.restoreFailureConfigIDs = restoreFailureConfigIDs.sortedByUUIDString()
        self.preferredPrimary = preferredPrimary
    }

    package static let empty = Self(
        runningConfigIDs: [],
        configStoreHasLoadFailure: false,
        configStoreHasDiagnostics: false,
        managedDisplays: [],
        configs: [],
        restoreFailureConfigIDs: []
    )
}

package nonisolated struct DisplayRuntimeManagedVirtualDisplay: Codable, Equatable, Sendable {
    package let configID: UUID
    package let serialNumber: UInt32
    package let displayID: DisplayRuntimeDisplayID
    package let isLiveRuntime: Bool
    package let generation: UInt64?
    package let activeModes: [DisplayRuntimeVirtualDisplayMode]
    package let currentMode: DisplayRuntimeVirtualDisplayMode?
    package let isCompanion: Bool
    package let companionTargetDisplayID: DisplayRuntimeDisplayID?
    package let companionConnectionID: UUID?

    package init(
        configID: UUID,
        serialNumber: UInt32,
        displayID: DisplayRuntimeDisplayID,
        isLiveRuntime: Bool,
        generation: UInt64? = nil,
        activeModes: [DisplayRuntimeVirtualDisplayMode] = [],
        currentMode: DisplayRuntimeVirtualDisplayMode? = nil,
        isCompanion: Bool = false,
        companionTargetDisplayID: DisplayRuntimeDisplayID? = nil,
        companionConnectionID: UUID? = nil
    ) {
        self.configID = configID
        self.serialNumber = serialNumber
        self.displayID = displayID
        self.isLiveRuntime = isLiveRuntime
        self.generation = generation
        self.activeModes = activeModes
        self.currentMode = currentMode
        self.isCompanion = isCompanion
        self.companionTargetDisplayID = companionTargetDisplayID
        self.companionConnectionID = companionConnectionID
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayConfig: Codable, Equatable, Sendable {
    package let id: UUID
    package let serialNumber: UInt32
    package let restoreOnLogin: Bool
    package let physicalWidthMillimeters: Int
    package let physicalHeightMillimeters: Int
    package let modes: [DisplayRuntimeVirtualDisplayMode]
    package let maximumPixelWidth: UInt32
    package let maximumPixelHeight: UInt32

    package init(
        id: UUID,
        serialNumber: UInt32,
        restoreOnLogin: Bool,
        physicalWidthMillimeters: Int,
        physicalHeightMillimeters: Int,
        modes: [DisplayRuntimeVirtualDisplayMode],
        maximumPixelWidth: UInt32,
        maximumPixelHeight: UInt32
    ) {
        self.id = id
        self.serialNumber = serialNumber
        self.restoreOnLogin = restoreOnLogin
        self.physicalWidthMillimeters = physicalWidthMillimeters
        self.physicalHeightMillimeters = physicalHeightMillimeters
        self.modes = modes
        self.maximumPixelWidth = maximumPixelWidth
        self.maximumPixelHeight = maximumPixelHeight
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayMode: Codable, Equatable, Sendable {
    package let width: Int
    package let height: Int
    package let refreshRate: Double
    package let enableHiDPI: Bool

    package init(width: Int, height: Int, refreshRate: Double, enableHiDPI: Bool) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.enableHiDPI = enableHiDPI
    }

    /// Keep exact rates for registration and intent. CoreGraphics can report 59.94 Hz as 60 Hz.
    func matchesReadback(_ actual: Self?) -> Bool {
        guard let actual else { return false }
        return width == actual.width && height == actual.height && enableHiDPI == actual.enableHiDPI
            && refreshRate.rounded() == actual.refreshRate.rounded()
    }
}

private nonisolated extension Array where Element == UUID {
    func sortedByUUIDString() -> [UUID] {
        sorted { $0.uuidString < $1.uuidString }
    }
}
