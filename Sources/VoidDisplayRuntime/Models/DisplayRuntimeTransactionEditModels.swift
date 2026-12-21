import Foundation

package nonisolated struct DisplayRuntimeRenderingDTO: Codable, Equatable, Sendable {
    package enum Color: String, Codable, Sendable {
        case sRGB, displayP3, hdr, referenceHDR
    }

    package let colorMode: Color
    package let automaticHiDPI: Bool
    package let targetWidth: UInt32?
    package let targetHeight: UInt32?

    package init(
        colorMode: Color = .sRGB, automaticHiDPI: Bool = false,
        targetWidth: UInt32? = nil, targetHeight: UInt32? = nil
    ) {
        self.colorMode = colorMode
        self.automaticHiDPI = automaticHiDPI
        self.targetWidth = targetWidth
        self.targetHeight = targetHeight
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayModeDTO: Codable, Equatable, Sendable {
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

package nonisolated struct DisplayRuntimeVirtualDisplayConfigEditDTO: Codable, Equatable, Sendable {
    package let id: UUID
    package let displayName: String
    package let serialNumber: UInt32
    package let restoreOnLogin: Bool
    package let physicalWidthMillimeters: UInt32
    package let physicalHeightMillimeters: UInt32
    package let modes: [DisplayRuntimeVirtualDisplayModeDTO]
    package let maximumPixelWidth: UInt32
    package let maximumPixelHeight: UInt32
    package let rendering: DisplayRuntimeRenderingDTO
    package let fingerprint: String

    package init(
        id: UUID,
        displayName: String,
        serialNumber: UInt32,
        restoreOnLogin: Bool,
        physicalWidthMillimeters: UInt32,
        physicalHeightMillimeters: UInt32,
        modes: [DisplayRuntimeVirtualDisplayModeDTO],
        maximumPixelWidth: UInt32,
        maximumPixelHeight: UInt32,
        rendering: DisplayRuntimeRenderingDTO = .init(),
        fingerprint: String
    ) {
        self.id = id
        self.displayName = displayName
        self.serialNumber = serialNumber
        self.restoreOnLogin = restoreOnLogin
        self.physicalWidthMillimeters = physicalWidthMillimeters
        self.physicalHeightMillimeters = physicalHeightMillimeters
        self.modes = modes
        self.maximumPixelWidth = maximumPixelWidth
        self.maximumPixelHeight = maximumPixelHeight
        self.rendering = rendering
        self.fingerprint = fingerprint
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayConfigEvidence: Codable, Equatable, Sendable {
    package let id: UUID
    package let serialNumber: UInt32
    package let restoreOnLogin: Bool
    package let physicalWidthMillimeters: UInt32
    package let physicalHeightMillimeters: UInt32
    package let modeCount: Int
    package let maximumPixelWidth: UInt32
    package let maximumPixelHeight: UInt32

    package init(
        id: UUID,
        serialNumber: UInt32,
        restoreOnLogin: Bool,
        physicalWidthMillimeters: UInt32,
        physicalHeightMillimeters: UInt32,
        modeCount: Int,
        maximumPixelWidth: UInt32,
        maximumPixelHeight: UInt32
    ) {
        self.id = id
        self.serialNumber = serialNumber
        self.restoreOnLogin = restoreOnLogin
        self.physicalWidthMillimeters = physicalWidthMillimeters
        self.physicalHeightMillimeters = physicalHeightMillimeters
        self.modeCount = modeCount
        self.maximumPixelWidth = maximumPixelWidth
        self.maximumPixelHeight = maximumPixelHeight
    }

    package init(config: DisplayRuntimeVirtualDisplayConfigEditDTO) {
        self.init(
            id: config.id,
            serialNumber: config.serialNumber,
            restoreOnLogin: config.restoreOnLogin,
            physicalWidthMillimeters: config.physicalWidthMillimeters,
            physicalHeightMillimeters: config.physicalHeightMillimeters,
            modeCount: config.modes.count,
            maximumPixelWidth: config.maximumPixelWidth,
            maximumPixelHeight: config.maximumPixelHeight
        )
    }

    package init(snapshotConfig: DisplayRuntimeVirtualDisplayConfig) {
        self.init(
            id: snapshotConfig.id,
            serialNumber: snapshotConfig.serialNumber,
            restoreOnLogin: snapshotConfig.restoreOnLogin,
            physicalWidthMillimeters: UInt32(clamping: snapshotConfig.physicalWidthMillimeters),
            physicalHeightMillimeters: UInt32(clamping: snapshotConfig.physicalHeightMillimeters),
            modeCount: snapshotConfig.modes.count,
            maximumPixelWidth: snapshotConfig.maximumPixelWidth,
            maximumPixelHeight: snapshotConfig.maximumPixelHeight
        )
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayEditRebuildRequest: Codable, Equatable, Sendable {
    package let transactionID: DisplayRuntimeTransactionID
    package let editedConfig: DisplayRuntimeVirtualDisplayConfigEditDTO
    package let expectedConfigFingerprint: String
    package let source: DisplayRuntimeTransactionSource

    package init(
        transactionID: DisplayRuntimeTransactionID = DisplayRuntimeTransactionID(),
        editedConfig: DisplayRuntimeVirtualDisplayConfigEditDTO,
        expectedConfigFingerprint: String,
        source: DisplayRuntimeTransactionSource
    ) {
        self.transactionID = transactionID
        self.editedConfig = editedConfig
        self.expectedConfigFingerprint = expectedConfigFingerprint
        self.source = source
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayEditRebuildSaveGateResult: Codable, Equatable, Sendable {
    package let transactionID: DisplayRuntimeTransactionID
    package let configID: UUID
    package let persistenceOutcome: DisplayRuntimePersistenceOutcome
    package let savedConfigEvidence: DisplayRuntimeVirtualDisplayConfigEvidence

    package init(
        transactionID: DisplayRuntimeTransactionID,
        configID: UUID,
        persistenceOutcome: DisplayRuntimePersistenceOutcome,
        savedConfigEvidence: DisplayRuntimeVirtualDisplayConfigEvidence
    ) {
        self.transactionID = transactionID
        self.configID = configID
        self.persistenceOutcome = persistenceOutcome
        self.savedConfigEvidence = savedConfigEvidence
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult: Codable, Equatable, Sendable {
    package let configID: UUID
    package let persistenceOutcome: DisplayRuntimePersistenceOutcome
    package let previousConfigForCompensation: DisplayRuntimeVirtualDisplayConfigEditDTO
    package let previousRuntimeConfigForCompensation: DisplayRuntimeVirtualDisplayConfigEditDTO?
    package let previousModeForCompensation: DisplayRuntimeVirtualDisplayMode?
    package let savedConfigEvidence: DisplayRuntimeVirtualDisplayConfigEvidence

    package init(
        configID: UUID,
        persistenceOutcome: DisplayRuntimePersistenceOutcome,
        previousConfigForCompensation: DisplayRuntimeVirtualDisplayConfigEditDTO,
        previousRuntimeConfigForCompensation: DisplayRuntimeVirtualDisplayConfigEditDTO?,
        previousModeForCompensation: DisplayRuntimeVirtualDisplayMode?,
        savedConfigEvidence: DisplayRuntimeVirtualDisplayConfigEvidence
    ) {
        self.configID = configID
        self.persistenceOutcome = persistenceOutcome
        self.previousConfigForCompensation = previousConfigForCompensation
        self.previousRuntimeConfigForCompensation = previousRuntimeConfigForCompensation
        self.previousModeForCompensation = previousModeForCompensation
        self.savedConfigEvidence = savedConfigEvidence
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayEditRebuildRestoreCommandRequest: Codable, Equatable, Sendable {
    package let transactionID: DisplayRuntimeTransactionID
    package let previousConfigForCompensation: DisplayRuntimeVirtualDisplayConfigEditDTO
    package let expectedConfigFingerprint: String

    package init(
        transactionID: DisplayRuntimeTransactionID,
        previousConfigForCompensation: DisplayRuntimeVirtualDisplayConfigEditDTO,
        expectedConfigFingerprint: String
    ) {
        self.transactionID = transactionID
        self.expectedConfigFingerprint = expectedConfigFingerprint
        self.previousConfigForCompensation = previousConfigForCompensation
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayPersistenceCommandResult: Codable, Equatable, Sendable {
    package let configID: UUID
    package let persistenceOutcome: DisplayRuntimePersistenceOutcome

    package init(configID: UUID, persistenceOutcome: DisplayRuntimePersistenceOutcome) {
        self.configID = configID
        self.persistenceOutcome = persistenceOutcome
    }
}

package nonisolated enum DisplayRuntimeVirtualDisplayEditRebuildSaveCommandError: Error, Equatable, Sendable {
    case editRequestStale
}

package nonisolated struct DisplayRuntimeVirtualDisplayEditRebuildFailure: LocalizedError, Equatable, Sendable {
    package let reason: String

    package init(reason: String) {
        self.reason = reason
    }

    package var errorDescription: String? {
        nil
    }
}

@MainActor
package final class DisplayRuntimeAsyncGate<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, any Error>?
    private var result: Result<Value, any Error>?

    package init() {}

    package func wait() async throws -> Value {
        if let result {
            return try result.get()
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    package func succeed(_ value: Value) {
        complete(.success(value))
    }

    package func fail(_ error: any Error) {
        complete(.failure(error))
    }

    private func complete(_ result: Result<Value, any Error>) {
        guard self.result == nil else { return }
        let completion = result
        self.result = completion
        continuation?.resume(with: completion)
        continuation = nil
    }
}

@MainActor
package struct DisplayRuntimeVirtualDisplayEditRebuildTransactionHandle {
    package let transactionID: DisplayRuntimeTransactionID
    private let saveGate: DisplayRuntimeAsyncGate<DisplayRuntimeVirtualDisplayEditRebuildSaveGateResult>
    private let terminalTask: Task<DisplayRuntimeVirtualDisplayRebuildTransactionResult, Error>

    package init(
        transactionID: DisplayRuntimeTransactionID,
        saveGate: DisplayRuntimeAsyncGate<DisplayRuntimeVirtualDisplayEditRebuildSaveGateResult>,
        terminalTask: Task<DisplayRuntimeVirtualDisplayRebuildTransactionResult, Error>
    ) {
        self.transactionID = transactionID
        self.saveGate = saveGate
        self.terminalTask = terminalTask
    }

    package func waitForSaveGate() async throws -> DisplayRuntimeVirtualDisplayEditRebuildSaveGateResult {
        try await saveGate.wait()
    }

    package func waitForTerminalResult() async throws -> DisplayRuntimeVirtualDisplayRebuildTransactionResult {
        try await terminalTask.value
    }
}
