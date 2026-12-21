import CoreGraphics
import Foundation
import Testing
@testable import DesktopAcceptance

struct DesktopSessionTests {
    private func screen(_ id: UInt32, _ serial: UInt32, main: Bool = true) -> Output {
        Output(id: id, vendor: 1, product: 2, serial: serial, main: main)
    }

    private func listing(_ outputs: [Output], first: CGError = .success, second: CGError = .success,
                         count: UInt32? = nil) throws -> DisplayList {
        try DisplayList(preflight: first, count: count ?? UInt32(outputs.count),
                        read: second, outputs: outputs, main: 1)
    }

    @Test func invalidTopologyCannotStart() {
        let primary = screen(1, 2)
        #expect(throws: AcceptanceFailure.self) { try listing([primary], first: .failure) }
        #expect(throws: AcceptanceFailure.self) { try listing([primary], second: .failure) }
        #expect(throws: AcceptanceFailure.self) { try listing([primary], count: 2) }
        #expect(throws: AcceptanceFailure.self) { try listing([primary, screen(1, 3, main: false)]) }
        #expect(throws: AcceptanceFailure.self) { try listing([primary, screen(2, 3)]) }
        #expect(throws: AcceptanceFailure.self) { try listing([screen(2, 3)]) }
        #expect(throws: AcceptanceFailure.self) { try listing([]) }
    }

    @Test func reusedIDAndAmbiguousSerialAreNotIdentity() throws {
        let unique = try listing([screen(1, 42)])
        let reused = try listing([screen(1, 43)])
        #expect(reused.samePrimary(as: unique, uninterrupted: true) == false)
        #expect(unique.samePrimary(as: unique, uninterrupted: false) == true)
        let missing = try listing([screen(1, 0)])
        let duplicate = try listing([screen(1, 42), screen(2, 42, main: false)])
        for ambiguous in [missing, duplicate] {
            #expect(ambiguous.samePrimary(as: ambiguous, uninterrupted: false) == nil)
            #expect(ambiguous.samePrimary(as: ambiguous, uninterrupted: true) == true)
        }
    }

    @Test func countAndCleanupRemainIndependent() throws {
        let one = try listing([screen(1, 3)])
        let two = try listing([screen(1, 3), screen(3, 4, main: false)])
        for (start, end) in [(one, two), (two, one)] {
            let result = Restoration(before: start, after: end, configurationUnchanged: true,
                                     uninterrupted: true, released: true)
            #expect(!result.passed && !result.countUnchanged && result.primaryUnchanged)
        }
        #expect(!Restoration(before: one, after: nil, configurationUnchanged: true,
                            uninterrupted: true, released: true).passed)
        #expect(!Restoration(before: one, after: one, configurationUnchanged: true,
                            uninterrupted: true, released: false).passed)
    }

    @MainActor @Test func fileAbsenceAndFirstFailureSurviveCleanup() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/desktop-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sample")
        let list = try listing([screen(1, 1)])
        let session = DesktopSession(files: [file], displays: { list }, uninterrupted: { _ in true })
        let untouched = try await session.run(operation: {}, cleanup: { true })
        #expect(untouched.cleanup.passed)
        for byte in [UInt8(1), UInt8(2)] {
            let result = try await session.run {
                try Data([byte]).write(to: file)
                throw AcceptanceFailure(.unknown, "timeout_scene")
            } cleanup: { true }
            #expect(result.failure?.reason == "timeout_scene")
            #expect(!result.cleanup.configurationUnchanged)
            #expect(!result.cleanup.passed)
        }
    }

    @MainActor @Test func cancellationStillDrainsCleanup() async throws {
        let list = try listing([screen(1, 1)])
        let session = DesktopSession(files: [], displays: { list }, uninterrupted: { _ in true })
        let result = try await Task { @MainActor in
            try await session.run {
                withUnsafeCurrentTask { $0?.cancel() }
                try Task.checkCancellation()
            } cleanup: { !Task.isCancelled }
        }.value
        #expect(result.failure?.reason == "cancelled")
        #expect(result.cleanup.passed)
    }

    @MainActor @Test func childExitsOnEveryAbnormalPath() async throws {
        let list = try listing([screen(1, 1)])
        let session = DesktopSession(files: [], displays: { list }, uninterrupted: { _ in true })
        for cancel in [false, true] {
            let child = Process()
            let input = Pipe()
            child.executableURL = URL(fileURLWithPath: "/bin/cat")
            child.standardInput = input
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            let result = try await Task { @MainActor in
                try await session.run {
                    try child.run()
                    _ = try await observe("child_started") {
                        ProcessImage.read(child.processIdentifier)
                    } as ProcessImage
                    if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                    try await observe("missing_event", timeout: .zero) { nil } as Void
                } cleanup: {
                    try? input.fileHandleForWriting.close()
                    return await stopChild(child)
                }
            }.value
            #expect(result.cleanup.passed)
            #expect(result.failure?.reason == (cancel ? "cancelled" : "timeout_missing_event"))
            #expect(!child.isRunning)
        }
    }
}
