@testable import VoidDisplayFoundation
@testable import VoidDisplayObservability
@testable import VoidDisplayRuntime
import Foundation
import Testing
import VoidDisplayTestingSupport

@MainActor
func waitUntilRuntime(
    file: StaticString = #fileID, line: UInt = #line, _ ready: @MainActor () -> Bool
) async throws {
    try #require(await waitUntil(file: file, line: line) { ready() }, "Missing runtime state at \(file):\(line)")
}

@MainActor
func activeTransactionIDs(
    _ runtime: DisplayRuntime, count: Int, coalesced: Int = 0
) async throws -> Set<DisplayRuntimeTransactionID> {
    var ids: Set<DisplayRuntimeTransactionID> = []
    try await waitUntilRuntime {
        let active = runtime.makeSnapshot().transactions.activeTransactions
        guard active.count == count, active.reduce(0, { $0 + $1.coalescedRequestCount }) == coalesced else { return false }
        ids = Set(active.map(\.id))
        return true
    }
    return ids
}

func fastTopologyWaitPolicy(maximumSampleCount: Int = 3) -> DisplayRuntimeTopologyWaitPolicy {
    .init(
        requiredStableSampleCount: 2,
        maximumSampleCount: maximumSampleCount,
        sampleIntervalNanoseconds: 0
    )
}

func editConfigDTO(
    id: UUID,
    displayName: String,
    serial: UInt32,
    restoreOnLogin: Bool = true,
    physicalWidthMillimeters: UInt32 = 600,
    physicalHeightMillimeters: UInt32 = 340
) -> DisplayRuntimeVirtualDisplayConfigEditDTO {
    DisplayRuntimeVirtualDisplayConfigEditDTO(
        id: id,
        displayName: displayName,
        serialNumber: serial,
        restoreOnLogin: restoreOnLogin,
        physicalWidthMillimeters: physicalWidthMillimeters,
        physicalHeightMillimeters: physicalHeightMillimeters,
        modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
        maximumPixelWidth: 1920,
        maximumPixelHeight: 1080,
        fingerprint: "fixture-\(serial)-\(restoreOnLogin)-\(displayName)"
    )
}

@MainActor
final class RuntimeOperationRecorder {
    var events: [String] = []

    func append(_ event: String) {
        events.append(event)
    }
}
