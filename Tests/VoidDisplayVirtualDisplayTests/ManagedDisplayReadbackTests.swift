import CoreGraphics
import Foundation
import Testing
@testable import VoidDisplayVirtualDisplay

@MainActor
@Suite("Managed display mode readback")
struct ManagedDisplayReadbackTests {
    private let peer = PreservedVirtualDisplayMode(
        displayID: 122, serialNumber: 4, mode: .init(
            id: 11, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60
        )
    )
    private let alternate = VirtualDisplayRuntimeDisplayMode(
        id: 14, width: 1600, height: 900, pixelWidth: 3200, pixelHeight: 1800, refreshRate: 60
    )

    private func result(
        id: CGDirectDisplayID = 122, vendor: UInt32 = 0x3456, product: UInt32 = 0x1234, serial: UInt32 = 4,
        mode: VirtualDisplayRuntimeDisplayMode? = nil
    ) -> ManagedDisplayObservation {
        .init(displayID: id, vendor: vendor, product: product, serialNumber: serial,
              mode: mode ?? peer.mode, sizeInMillimeters: .init(width: 310, height: 174), available: [peer.mode, alternate])
    }

    @Test(arguments: [UInt32(0), UInt32(4)])
    func replacingAnotherHostReacquiresSurvivingPeerAndPreservesExternalChanges(serial: UInt32) async throws {
        var parentMode: VirtualDisplayRuntimeDisplayMode? = peer.mode
        var reads = 0
        let reader = ManagedDisplayReadback(local: { _ in
            .init(serialNumber: parentMode == nil ? serial : 4, mode: parentMode)
        }, query: { operation in
            guard case .inspect(let displays) = operation else { throw VirtualDisplayOperationError.creationFailed }
            #expect(displays == [peer])
            reads += 1
            return [result(mode: reads == 1 ? peer.mode : alternate)]
        })
        let preserver = SystemVirtualDisplayModePreserver(readback: reader)
        try await preserver.refresh([peer])
        #expect(try preserver.capture([peer]) == [peer])
        #expect(reads == 0)
        parentMode = nil
        #expect(throws: VirtualDisplayOperationError.self) { try preserver.capture([peer]) }
        try await preserver.refresh([peer])
        #expect(reader.observation(displayID: 122, serialNumber: serial)?.serialNumber == 4)
        for _ in 0..<10 { #expect(try preserver.capture([peer]) == [peer]) }
        #expect(reads == 1)
        reader.invalidate(122)
        #expect(reader.currentMode(displayID: 122, serialNumber: 4) == nil)
        try await preserver.refresh([peer])
        #expect(try preserver.capture([peer]).first?.mode == alternate)
        #expect(reads == 2)
        reader.reconfigured(122, flags: .removeFlag)
        #expect(reader.currentMode(displayID: 122, serialNumber: 4) == nil)
    }

    @Test(arguments: [false, true])
    func aCallbackInvalidatesOnlyItsOwnInFlightObservation(sameDisplay: Bool) async throws {
        var reads = 0
        var notify: (() -> Void)?
        let reader = ManagedDisplayReadback(local: { _ in .init(serialNumber: 4, mode: nil) }, query: { _ in
            reads += 1
            if !sameDisplay || reads == 1 { notify?() }
            return [result(mode: reads == 1 ? peer.mode : alternate)]
        })
        notify = { [weak reader] in
            reader?.reconfigured(sameDisplay ? 122 : 181, flags: .setModeFlag)
        }
        try await reader.refresh([peer])
        #expect(reads == (sameDisplay ? 2 : 1))
        #expect(try reader.capture([peer]).first?.mode == (sameDisplay ? alternate : peer.mode))
    }

    @Test func releaseDuringAnInFlightRestoreCannotReviveTheOldObservation() async throws {
        var remove: (() -> Void)?
        let reader = ManagedDisplayReadback(local: { _ in .init(serialNumber: 4, mode: nil) }, query: { _ in
            remove?()
            return [result()]
        })
        remove = { [weak reader] in reader?.reconfigured(122, flags: .removeFlag) }
        await #expect(throws: VirtualDisplayOperationError.self) { try await reader.restore([peer]) }
        #expect(reader.currentMode(displayID: 122, serialNumber: 4) == nil)
    }

    @Test func staleIDsOrIncompleteSnapshotsCannotAuthorizeAWrite() async throws {
        for response in [[result(id: 123)], [result(serial: 1)], [result(product: 0)], [result(vendor: 0)], []] {
            let reader = ManagedDisplayReadback(
                local: { _ in .init(serialNumber: 4, mode: nil) }, query: { _ in response }
            )
            await #expect(throws: VirtualDisplayOperationError.self) { try await reader.refresh([peer]) }
            #expect(reader.currentMode(displayID: 122, serialNumber: 4) == nil)
        }
        for localSerial: UInt32? in [nil, 7] {
            let reader = ManagedDisplayReadback(local: { _ in
                localSerial.map { .init(serialNumber: $0, mode: nil) }
            }, query: { _ in
                Issue.record("An unrecognized or foreign display cannot receive a mode commit")
                return []
            })
            await #expect(throws: VirtualDisplayOperationError.self) { try await reader.restore([peer]) }
        }
    }

    @Test func restoredPeerRequiresAnExactCurrentMode() async throws {
        var responses = [[result(mode: alternate)], [result()]]
        let reader = ManagedDisplayReadback(local: { _ in .init(serialNumber: 4, mode: nil) }, query: { operation in
            guard case .restore(let targets) = operation else { throw VirtualDisplayOperationError.creationFailed }
            #expect(targets == [peer])
            return responses.removeFirst()
        })
        let preserver = SystemVirtualDisplayModePreserver(readback: reader)
        await #expect(throws: VirtualDisplayOperationError.self) { try await preserver.restore([peer]) }
        #expect(reader.currentMode(displayID: 122, serialNumber: 4) == nil)
        #expect(try await preserver.restore([peer]) == [peer])
        #expect(try preserver.capture([peer]) == [peer])
        #expect(reader.currentMode(displayID: 122, serialNumber: 2) == nil)
    }
}
