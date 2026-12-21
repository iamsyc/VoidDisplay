import CoreGraphics
import Testing
@testable import DesktopAcceptance

struct DisplayJourneyTests {
    private func desktop(_ serials: [UInt32]) throws -> DisplayList {
        let outputs = serials.enumerated().map {
            Output(id: UInt32($0.offset + 1), vendor: 0x3456, product: 0x1234, serial: $0.element,
                   main: $0.offset == 0)
        }
        return try DisplayList(preflight: .success, count: UInt32(outputs.count),
                               read: .success, outputs: outputs, main: 1)
    }

    @Test func onlineOneAndTwoRequireCreateOnlyAndReassignment() throws {
        let first = try SerialPlan(displays: desktop([1, 2]), protected: [], assigned: [])
        #expect(!first.canCreateEnabled)
        #expect(first.proposal == 1 && first.target == 3)
        try first.requireFree(3)
        let second = try SerialPlan(displays: desktop([1, 2, 3]), protected: [4], assigned: [3])
        #expect(!second.canCreateEnabled)
        #expect(second.target == 5)
        for conflict: UInt32 in [0, 1, 2, 3, 4, 900_000, 999_999] {
            #expect(throws: AcceptanceFailure.self) { try second.requireFree(conflict) }
        }
    }

    @Test func freshReadBeforeRestartRejectsReusedNumber() throws {
        let original = try SerialPlan(displays: desktop([3]), protected: [], assigned: [])
        #expect(original.canCreateEnabled && original.target == 1)
        try original.requireFree(1)
        let changed = try SerialPlan(displays: desktop([3, 1]), protected: [], assigned: [])
        #expect(throws: AcceptanceFailure.self) { try changed.requireFree(1) }
        #expect(throws: AcceptanceFailure.self) {
            try SerialPlan(displays: desktop([0]), protected: [], assigned: [])
        }
    }
}
