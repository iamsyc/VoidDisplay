import Foundation

package nonisolated struct DisplayRuntimeVirtualDisplaySnapshot: Codable, Equatable, Sendable {
    package let runningConfigIDs: [UUID]
    package let configStoreHasLoadFailure: Bool
    package let configStoreHasDiagnostics: Bool
    package let managedDisplays: [DisplayRuntimeManagedVirtualDisplay]
    package let configs: [DisplayRuntimeVirtualDisplayConfig]
    package let restoreFailureConfigIDs: [UUID]

    package init(
        runningConfigIDs: [UUID],
        configStoreHasLoadFailure: Bool,
        configStoreHasDiagnostics: Bool,
        managedDisplays: [DisplayRuntimeManagedVirtualDisplay],
        configs: [DisplayRuntimeVirtualDisplayConfig],
        restoreFailureConfigIDs: [UUID]
    ) {
        self.runningConfigIDs = runningConfigIDs.sortedByUUIDString()
        self.configStoreHasLoadFailure = configStoreHasLoadFailure
        self.configStoreHasDiagnostics = configStoreHasDiagnostics
        self.managedDisplays = managedDisplays.sorted { $0.configID.uuidString < $1.configID.uuidString }
        self.configs = configs.sorted { $0.id.uuidString < $1.id.uuidString }
        self.restoreFailureConfigIDs = restoreFailureConfigIDs.sortedByUUIDString()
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
    package let isCompanion: Bool
    package let companionTargetDisplayID: DisplayRuntimeDisplayID?

    package init(
        configID: UUID,
        serialNumber: UInt32,
        displayID: DisplayRuntimeDisplayID,
        isLiveRuntime: Bool,
        isCompanion: Bool = false,
        companionTargetDisplayID: DisplayRuntimeDisplayID? = nil
    ) {
        self.configID = configID
        self.serialNumber = serialNumber
        self.displayID = displayID
        self.isLiveRuntime = isLiveRuntime
        self.isCompanion = isCompanion
        self.companionTargetDisplayID = companionTargetDisplayID
    }

    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            configID: values.decode(UUID.self, forKey: .configID),
            serialNumber: values.decode(UInt32.self, forKey: .serialNumber),
            displayID: values.decode(DisplayRuntimeDisplayID.self, forKey: .displayID),
            isLiveRuntime: values.decode(Bool.self, forKey: .isLiveRuntime),
            isCompanion: values.decodeIfPresent(Bool.self, forKey: .isCompanion) ?? false,
            companionTargetDisplayID: values.decodeIfPresent(DisplayRuntimeDisplayID.self, forKey: .companionTargetDisplayID)
        )
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayConfig: Codable, Equatable, Sendable {
    package let id: UUID
    package let serialNumber: UInt32
    package let desiredEnabled: Bool
    package let physicalWidthMillimeters: Int
    package let physicalHeightMillimeters: Int
    package let modes: [DisplayRuntimeVirtualDisplayMode]
    package let maximumPixelWidth: UInt32
    package let maximumPixelHeight: UInt32

    package init(
        id: UUID,
        serialNumber: UInt32,
        desiredEnabled: Bool,
        physicalWidthMillimeters: Int,
        physicalHeightMillimeters: Int,
        modes: [DisplayRuntimeVirtualDisplayMode],
        maximumPixelWidth: UInt32,
        maximumPixelHeight: UInt32
    ) {
        self.id = id
        self.serialNumber = serialNumber
        self.desiredEnabled = desiredEnabled
        self.physicalWidthMillimeters = physicalWidthMillimeters
        self.physicalHeightMillimeters = physicalHeightMillimeters
        self.modes = modes.sorted {
            ($0.width, $0.height, $0.refreshRate, $0.enableHiDPI ? 1 : 0)
                < ($1.width, $1.height, $1.refreshRate, $1.enableHiDPI ? 1 : 0)
        }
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
}

private nonisolated extension Array where Element == UUID {
    func sortedByUUIDString() -> [UUID] {
        sorted { $0.uuidString < $1.uuidString }
    }
}
