import VoidDisplayCapabilities
import CoreGraphics
import Darwin
import Foundation
import Testing
import VoidDisplayTestingSupport
import VoidDisplayVirtualDisplay
@testable import VoidDisplayCGVirtualDisplay

@MainActor
@Suite("Virtual display process lifecycle", .serialized)
struct VirtualDisplayProcessTests {
    @Test(arguments: [false, true])
    func exitingHostRestoresOnlySurvivorsBeforeReportingTermination(unexpectedExit: Bool) async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/process-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("host-pid")
        let quotedPIDPath = "'" + pidFile.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        let firstJSON = try readyJSON(displayID: 9001)
        let secondJSON = try readyJSON(displayID: 9002)
        let script = """
        printf '%s\\n' "$$" >\(quotedPIDPath)
        read request
        case "$request" in
          *'"serialNumber":32'*) printf '%s\\n' '\(secondJSON)' ;;
          *) printf '%s\\n' '\(firstJSON)' ;;
        esac
        while IFS= read -r line; do :; done
        """
        let modes = FakeModePreserver()
        let driver = CGVirtualDisplayRuntimeDriver(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], modePreserver: modes
        )
        var first: (any VirtualDisplayRuntimeHandling)? = try await driver.createRuntimeDisplay(
            descriptor: descriptor, onTermination: {}
        )
        #expect(first?.displayID == 9001)
        // Preserve a mode chosen outside the app, rather than pinning the creation mode.
        let userMode = VirtualDisplayRuntimeDisplayMode(
            id: 3, width: 1280, height: 720, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 60
        )
        modes.current[9001] = userMode
        let secondDescriptor = VirtualDisplayRuntimeDescriptor(
            name: "Second", serialNumber: 32, physicalSize: descriptor.physicalSize,
            maximumPixelDimensions: descriptor.maximumPixelDimensions, modes: descriptor.modes
        )
        var terminated = false
        var second: (any VirtualDisplayRuntimeHandling)? = try await driver.createRuntimeDisplay(
            descriptor: secondDescriptor,
            onTermination: {
                #expect(modes.restored.last?.map(\.displayID) == [9001])
                #expect(modes.restored.last?.first?.mode == userMode)
                terminated = true
            }
        )
        #expect(second?.displayID == 9002)
        #expect(modes.captured.map { $0.map(\.displayID) } == [[], [9001]])
        if unexpectedExit {
            let text = try String(contentsOf: pidFile, encoding: .utf8)
            let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(kill(pid, SIGTERM) == 0)
        } else {
            second = nil
        }
        #expect(await waitUntil { terminated })
        #expect(modes.current[9001] == userMode)
        second = nil
        first = nil
    }

    @Test
    func terminationWaitsForNativeDisconnectionBeforeRestoringOrCreating() async throws {
        let modes = FakeModePreserver()
        let driver = CGVirtualDisplayRuntimeDriver(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", try readyScript()], modePreserver: modes
        )
        var terminated = false
        var handle: (any VirtualDisplayRuntimeHandling)? = try await driver.createRuntimeDisplay(
            descriptor: descriptor, onTermination: { terminated = true }
        )
        #expect(handle?.displayID == 9001)
        let disconnected = modes.pauseDisconnection(descriptor.serialNumber)
        defer { disconnected.cancel() }
        handle = nil
        let capturesBeforeNextCreate = modes.captured.count
        try await disconnected.waitForEntry()
        #expect(modes.restored.isEmpty)
        #expect(!terminated)

        var waiting = false
        driver.onWaitingForSettlement = { _ in waiting = true }
        var createdAgain = false
        let next = Task {
            let result = try await driver.createRuntimeDisplay(descriptor: descriptor, onTermination: {})
            createdAgain = true
            return result
        }
        try #require(await waitUntil { waiting })
        #expect(!createdAgain)
        #expect(modes.captured.count == capturesBeforeNextCreate)
        #expect(disconnected.release())
        let nextHandle = try await next.value
        #expect(await waitUntil { terminated })
        #expect(modes.waitedSerialNumbers.first == descriptor.serialNumber)
        #expect(!modes.restored.isEmpty)
        withExtendedLifetime(nextHandle) {}
    }

    @Test(arguments: [0, 8192])
    func releasingHandleClosesHostInputAndReportsTermination(leadingWhitespace: Int) async throws {
        var terminated = false
        var handle: (any VirtualDisplayRuntimeHandling)? = try await driver(
            script: try readyScript(leadingWhitespace: leadingWhitespace)
        ).createRuntimeDisplay(
            descriptor: descriptor, onTermination: { terminated = true }
        )
        #expect(handle?.displayID == 9001)
        #expect(handle?.serialNum == 31)
        #expect(!terminated)
        handle = nil
        #expect(await waitUntil { terminated })
    }

    @Test
    func overlappingTeardownsPreserveModesAndBlockCreateUntilEveryDisconnection() async throws {
        let responses = try (31...34).map { serial in
            "*'\"name\":\"Display \(serial)\"'*) printf '%s\\n' '\(try readyJSON(displayID: UInt32(9001 + serial - 31)))' ;;"
        }.joined(separator: "\n")
        let script = "read request; case \"$request\" in\n\(responses)\nesac; while IFS= read -r line; do :; done"
        let modes = FakeModePreserver()
        let driver = CGVirtualDisplayRuntimeDriver(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], modePreserver: modes
        )
        func descriptorForSerial(_ serial: UInt32) -> VirtualDisplayRuntimeDescriptor {
            .init(name: "Display \(serial)", serialNumber: serial, physicalSize: descriptor.physicalSize,
                  maximumPixelDimensions: descriptor.maximumPixelDimensions, modes: descriptor.modes)
        }
        var firstTerminated = false
        var first: (any VirtualDisplayRuntimeHandling)? = try await driver.createRuntimeDisplay(
            descriptor: descriptorForSerial(31), onTermination: { firstTerminated = true }
        )
        var second: (any VirtualDisplayRuntimeHandling)? = try await driver.createRuntimeDisplay(
            descriptor: descriptorForSerial(32), onTermination: {}
        )
        let survivor = try await driver.createRuntimeDisplay(descriptor: descriptorForSerial(33), onTermination: {})
        #expect(first?.displayID == 9001)
        #expect(second?.displayID == 9002)
        #expect(survivor.displayID == 9003)
        let userMode = VirtualDisplayRuntimeDisplayMode(
            id: 3, width: 1280, height: 720, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 60
        )
        let transitionalMode = VirtualDisplayRuntimeDisplayMode(
            id: 4, width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720, refreshRate: 60
        )
        modes.current[9003] = userMode
        let removeFirst = modes.pauseDisconnection(31)
        let removeSecond = modes.pauseDisconnection(32)
        defer { removeFirst.cancel(); removeSecond.cancel() }
        first = nil
        try await removeFirst.waitForEntry()
        let capturesBeforeSecondRelease = modes.captured.count
        // The first native removal has changed the survivor, but restoration is still pending.
        modes.current[9003] = transitionalMode
        var blockedBy: [UUID] = []
        driver.onWaitingForSettlement = { blockedBy.append($0) }
        let next = Task {
            try await driver.createRuntimeDisplay(descriptor: descriptorForSerial(34), onTermination: {})
        }
        try #require(await waitUntil { blockedBy.count == 1 })
        second = nil
        try await removeSecond.waitForEntry()
        #expect(modes.captured.count == capturesBeforeSecondRelease)
        let capturesBeforeFirstSettlement = modes.captured.count
        #expect(removeFirst.release())
        #expect(await waitUntil { firstTerminated })
        // A create already awaiting A must also discover B's subsequently registered settlement.
        try #require(await waitUntil { Set(blockedBy).count == 2 })
        #expect(modes.captured.count == capturesBeforeFirstSettlement)
        #expect(modes.current[9003] == userMode)
        #expect(removeSecond.release())
        let nextHandle = try await next.value
        #expect(nextHandle.displayID == 9004)
        #expect(modes.current[9003] == userMode)
        withExtendedLifetime((survivor, nextHandle)) {}
    }

    @Test(arguments: [false, true])
    func switchWaitsForPeerDisconnectionAndReleaseReportsRestoreFailure(rejectRestore: Bool) async throws {
        let firstJSON = try readyJSON(displayID: 9001)
        let secondJSON = try readyJSON(displayID: 9002)
        let script = """
        read request
        case "$request" in
          *'"serialNumber":32'*) printf '%s\\n' '\(secondJSON)' ;;
          *) printf '%s\\n' '\(firstJSON)' ;;
        esac
        while IFS= read -r line; do :; done
        """
        let modes = FakeModePreserver()
        let driver = CGVirtualDisplayRuntimeDriver(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], modePreserver: modes
        )
        let request = VirtualDisplayRuntimeMode(width: 1280, height: 720, refreshRate: 60, isHiDPI: false)
        let survivor = try await driver.createRuntimeDisplay(
            descriptor: .init(name: "Survivor", serialNumber: 31, physicalSize: descriptor.physicalSize,
                              maximumPixelDimensions: descriptor.maximumPixelDimensions, modes: descriptor.modes + [request]),
            onTermination: {}
        )
        let peer = try await driver.createRuntimeDisplay(
            descriptor: .init(name: "Peer", serialNumber: 32, physicalSize: descriptor.physicalSize,
                              maximumPixelDimensions: descriptor.maximumPixelDimensions, modes: descriptor.modes),
            onTermination: {}
        )
        let selected = VirtualDisplayRuntimeDisplayMode(
            id: 2, width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720, refreshRate: 60
        )
        modes.available = [selected]
        let disconnected = modes.pauseDisconnection(32)
        defer { disconnected.cancel() }
        modes.rejectCommit = rejectRestore
        var released = false
        let release = Task {
            try await peer.release()
            released = true
        }
        try await disconnected.waitForEntry()
        #expect(!released)
        var waiting = false
        driver.onWaitingForSettlement = { _ in waiting = true }
        let change = Task {
            try await survivor.switchMode(request)
        }
        try #require(await waitUntil { waiting })
        #expect(modes.catalogReads == 0)
        #expect(modes.restored.isEmpty)
        #expect(disconnected.release())
        if rejectRestore {
            await #expect(throws: VirtualDisplayOperationError.self) { try await release.value }
            await #expect(throws: VirtualDisplayOperationError.self) { try await change.value }
            #expect(!released)
        } else {
            try await release.value
            try await change.value
            #expect(released)
            #expect(modes.restored.map { $0.map(\.mode.id) } == [[1], [2]])
            #expect(modes.current[9001] == selected)
        }
    }

    @Test func unexpectedHostExitReportsTermination() async throws {
        var terminated = false
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/process-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("host-pid")
        let quotedPIDPath = "'" + pidFile.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        // Keep the host alive until creation finishes before simulating an unexpected exit.
        let script = "printf '%s\\n' \"$$\" >\(quotedPIDPath); \(try readyScript())"
        let handle = try await driver(script: script).createRuntimeDisplay(
            descriptor: descriptor, onTermination: { terminated = true }
        )
        let pidText = try String(contentsOf: pidFile, encoding: .utf8)
        let hostPID = try #require(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))
        try #require(hostPID > 0)
        try #require(!terminated)
        #expect(kill(hostPID, SIGTERM) == 0)
        #expect(await waitUntil { terminated })
        withExtendedLifetime(handle) {}
    }

    @Test(arguments: ["printf 'invalid\\n'", "exit 1"])
    func invalidOrMissingReadyResponseFailsAndReapsHost(script: String) async {
        var terminated = false
        await #expect(throws: VirtualDisplayOperationError.self) {
            _ = try await driver(script: "read request; " + script).createRuntimeDisplay(
                descriptor: descriptor, onTermination: { terminated = true }
            )
        }
        #expect(await waitUntil { terminated })
    }

    @Test
    func failedCreationBlocksNextCreateBeforeHostTermination() async throws {
        try await checkFailedCreation(expireBeforeExit: false)
    }

    @Test func lateHostExitAfterTeardownTimeoutStillRequiresNativeReadback() async throws {
        try await checkFailedCreation(expireBeforeExit: true)
    }

    private func checkFailedCreation(expireBeforeExit: Bool) async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/failed-create-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func quoted(_ name: String) -> String {
            "'" + directory.appendingPathComponent(name).path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        }
        let releaseMarker = directory.appendingPathComponent("release-first-host")
        let failed = String(decoding: try JSONEncoder().encode(VirtualDisplayHostResponse.failed("mode readback failed")), as: UTF8.self)
        let script = """
        read request
        if mkdir \(quoted("first-request")) 2>/dev/null; then
            trap '' TERM
            printf '%s\\n' "$$" >\(quoted("first-pid"))
            printf '%s\\n' '\(failed)'
            while [ -d \(quoted("first-request")) ] && [ ! -f \(quoted("release-first-host")) ] && [ "$SECONDS" -lt 5 ]; do /bin/sleep 0.01; done
            exit 1
        fi
        printf '%s\\n' "$$" >\(quoted("second-pid"))
        printf '%s\\n' '\(try readyJSON(displayID: 9002))'
        while IFS= read -r line; do :; done
        """
        let modes = FakeModePreserver()
        let disconnected = modes.pauseDisconnection(descriptor.serialNumber)
        defer {
            disconnected.cancel()
            try? FileManager.default.removeItem(at: directory)
        }
        let driver = CGVirtualDisplayRuntimeDriver(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
            readyTimeout: expireBeforeExit ? .seconds(1) : .seconds(5), modePreserver: modes
        )
        var firstTerminated = false
        await #expect(throws: VirtualDisplayOperationError.self) {
            _ = try await driver.createRuntimeDisplay(descriptor: descriptor, onTermination: { firstTerminated = true })
        }
        let pidText = try String(contentsOf: directory.appendingPathComponent("first-pid"), encoding: .utf8)
        let firstPID = try #require(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))
        try #require(kill(firstPID, 0) == 0)
        #expect(!firstTerminated)
        let capturesBeforeNextCreate = modes.captured.count
        var waiting = false
        driver.onWaitingForSettlement = { _ in waiting = true }
        var createdAgain = false
        var secondTerminated = false
        var nextHandle: (any VirtualDisplayRuntimeHandling)?
        let next = Task {
            nextHandle = try await driver.createRuntimeDisplay(descriptor: descriptor, onTermination: { secondTerminated = true })
            createdAgain = true
        }
        defer { next.cancel() }
        // Do not wait for a termination callback before starting the next create.
        // The failed host stays alive until the assertions below have observed the boundary.
        try #require(await waitUntil { waiting })
        #expect(modes.waitedSerialNumbers.isEmpty, "The host is still alive. Native readback cannot establish final disconnection yet.")
        #expect(kill(firstPID, 0) == 0)
        #expect(modes.captured.count == capturesBeforeNextCreate)
        #expect(!createdAgain)

        if expireBeforeExit {
            let failure = await #expect(throws: VirtualDisplayOperationError.self) { try await next.value }
            guard case .teardownTimedOut = failure else {
                Issue.record("Expected the blocked creation to report teardown timeout")
                return
            }
            #expect(!createdAgain)
            #expect(modes.waitedSerialNumbers.isEmpty)
        }
        try Data().write(to: releaseMarker)
        #expect(await waitUntil { kill(firstPID, 0) != 0 })
        try await disconnected.waitForEntry()
        #expect(!firstTerminated)
        #expect(disconnected.release())
        #expect(await waitUntil { firstTerminated })
        #expect(modes.waitedSerialNumbers == [descriptor.serialNumber])
        if expireBeforeExit {
            nextHandle = try await driver.createRuntimeDisplay(
                descriptor: descriptor, onTermination: { secondTerminated = true }
            )
        } else {
            try await next.value
        }
        #expect(nextHandle?.displayID == 9002)
        nextHandle = nil
        #expect(await waitUntil { secondTerminated })
    }

    @Test func earlyExitDuringRequestWriteDoesNotTerminateParent() async {
        // Exceed pipe capacity so the peer closes while the request is still being written.
        let largeRequest = VirtualDisplayRuntimeDescriptor(
            name: String(repeating: "x", count: 131_072), serialNumber: 31,
            physicalSize: descriptor.physicalSize, maximumPixelDimensions: descriptor.maximumPixelDimensions,
            modes: descriptor.modes
        )
        var terminated = false
        await #expect(throws: VirtualDisplayOperationError.self) {
            _ = try await driver(script: "exit 1").createRuntimeDisplay(
                descriptor: largeRequest, onTermination: { terminated = true }
            )
        }
        #expect(await waitUntil { terminated })
    }

    @Test func readyTimeoutTerminatesHost() async {
        var terminated = false
        let start = ContinuousClock.now
        await #expect(throws: VirtualDisplayOperationError.self) {
            _ = try await driver(script: "read request; exec sleep 60", timeout: .milliseconds(100)).createRuntimeDisplay(
                descriptor: descriptor, onTermination: { terminated = true }
            )
        }
        #expect(start.duration(to: .now) < .seconds(2))
        #expect(await waitUntil { terminated })
    }

    @Test func partialReadyLineCannotEscapeTheExchangeDeadline() async throws {
        try await checkExchangeDeadline(request: descriptor, hostAction: "read request; printf '{'")
    }

    @Test func timeoutIncludesBlockedRequestWrite() async throws {
        let largeRequest = VirtualDisplayRuntimeDescriptor(
            name: String(repeating: "x", count: 131_072), serialNumber: 31,
            physicalSize: descriptor.physicalSize, maximumPixelDimensions: descriptor.maximumPixelDimensions,
            modes: descriptor.modes
        )
        try await checkExchangeDeadline(request: largeRequest, hostAction: ":")
    }

    private func checkExchangeDeadline(request: VirtualDisplayRuntimeDescriptor, hostAction: String) async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/process-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent("host-state")
        let quotedMarker = "'" + marker.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        // Keep both pipes open even after TERM. The fixture exits on explicit
        // release or its own failsafe if the exchange is still using blocking I/O.
        let script = """
        set -e
        trap '' TERM
        : > \(quotedMarker)
        \(hostAction)
        printf waiting > \(quotedMarker)
        while [ -f \(quotedMarker) ] && [ "$SECONDS" -lt 5 ]; do /bin/sleep 0.01; done
        """
        let timeout = Duration.milliseconds(100)
        let host = driver(script: script, timeout: timeout)
        // Exclude shell startup from the exchange clock. The empty file means
        // TERM is trapped. Only a completed host action can publish "waiting".
        var exchangeStart: ContinuousClock.Instant?
        host.beforeInitialHostExchange = {
            if await waitUntil(condition: { FileManager.default.fileExists(atPath: marker.path) }) {
                exchangeStart = .now
            }
        }
        var terminated = false
        let start = ContinuousClock.now
        await #expect(throws: VirtualDisplayOperationError.self) {
            _ = try await host.createRuntimeDisplay(descriptor: request, onTermination: { terminated = true })
        }
        let end = ContinuousClock.now
        let started = try #require(exchangeStart, "The host fixture did not signal readiness")
        #expect(started.duration(to: end) >= timeout)
        #expect(start.duration(to: end) < .seconds(2))
        #expect(!terminated)
        let state = try String(contentsOf: marker, encoding: .utf8)
        #expect(state == "waiting")
        try FileManager.default.removeItem(at: marker)
        #expect(await waitUntil { terminated })
    }

    @Test func cancellationTerminatesHostBeforeReady() async throws {
        var terminated = false
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/process-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let readyMarker = directory.appendingPathComponent("request-read")
        let quotedPath = "'" + readyMarker.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        let task = Task {
            try await driver(script: "read request; touch \(quotedPath); exec sleep 60").createRuntimeDisplay(
                descriptor: descriptor, onTermination: { terminated = true }
            )
        }
        defer { task.cancel() }
        #expect(await waitUntil { FileManager.default.fileExists(atPath: readyMarker.path) })
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await waitUntil { terminated })
    }

    @Test func updatesShareTheOriginalHostAndCommitFreshModeIDsWithPeerSnapshots() async throws {
        let modes = FakeModePreserver()
        let script = """
        read request
        case "$request" in
          *'"name":"Peer"'*) printf '%s\\n' '\(try readyJSON(displayID: 9002))' ;;
          *) printf '%s\\n' '\(try readyJSON(displayID: 9001))' ;;
        esac
        while read update; do
          case "$update" in
            *'"serialNumber"'*) exit 1 ;;
            *) printf '%s\\n' '{"applied":{"displayID":9001}}' ;;
          esac
        done
        """
        let driver = CGVirtualDisplayRuntimeDriver(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], modePreserver: modes
        )
        let handle = try await driver.createRuntimeDisplay(descriptor: descriptor, onTermination: {})
        let peer = try await driver.createRuntimeDisplay(
            descriptor: .init(name: "Peer", serialNumber: 32, physicalSize: descriptor.physicalSize,
                              maximumPixelDimensions: descriptor.maximumPixelDimensions, modes: descriptor.modes),
            onTermination: {}
        )
        defer { withExtendedLifetime(peer) {} }
        let preferred = VirtualDisplayRuntimeDisplayMode(
            id: 37, width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720, refreshRate: 30
        )
        let original = VirtualDisplayRuntimeDisplayMode(
            id: 41, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refreshRate: 60
        )
        modes.current[peer.displayID] = original
        modes.suspendedCatalog = true
        let replacement = VirtualDisplayRuntimeDescriptor(
            name: descriptor.name, serialNumber: descriptor.serialNumber, physicalSize: descriptor.physicalSize,
            maximumPixelDimensions: .init(width: 1280, height: 720),
            modes: [.init(width: 1280, height: 720, refreshRate: 30, isHiDPI: false)]
        )
        let first = Task { try await handle.updateModes(replacement) }
        try #require(await waitUntil { modes.catalogReads > 0 })
        #expect(handle.descriptor == descriptor)
        let second = Task { try await handle.updateModes(descriptor) }
        try #require(await waitUntil { driver.queuedConfigurationCount == 1 })
        modes.available = [preferred, original]
        modes.suspendedCatalog = false
        #expect(try await first.value == preferred)
        #expect(try await second.value == original)
        #expect(handle.descriptor == descriptor)
        #expect(handle.displayID == 9001)
        #expect(modes.restored.map { $0.map(\.mode) } == [[preferred, original], [original, original]])
    }

    @Test func failedUpdatesPreserveDescriptorAndAllowRollbackOnTheSameConnection() async throws {
        let script = """
        read request; printf '%s\\n' '\(try readyJSON(displayID: 9001))'
        read update; printf '%s\\n' '{"failed":{"_0":"rejected"}}'
        while read update; do printf '%s\\n' '{"applied":{"displayID":9001}}'; done
        """
        let modes = FakeModePreserver()
        let driver = CGVirtualDisplayRuntimeDriver(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], modePreserver: modes
        )
        let handle = try await driver.createRuntimeDisplay(descriptor: descriptor, onTermination: {})
        let changed = VirtualDisplayRuntimeDescriptor(
            name: descriptor.name, serialNumber: descriptor.serialNumber, physicalSize: descriptor.physicalSize,
            maximumPixelDimensions: descriptor.maximumPixelDimensions,
            modes: [.init(width: 1920, height: 1080, refreshRate: 30, isHiDPI: false)]
        )
        let original = VirtualDisplayRuntimeDisplayMode(
            id: 1, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refreshRate: 60
        )
        modes.available = [original, .init(id: 2, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refreshRate: 30)]
        await #expect(throws: VirtualDisplayOperationError.self) { _ = try await handle.updateModes(changed) }
        #expect(modes.catalogReads == 0)
        #expect(modes.captured.map { $0.map(\.displayID) } == [[], [9001], [9001]])
        modes.rejectCommit = true
        await #expect(throws: VirtualDisplayOperationError.self) { _ = try await handle.updateModes(changed) }
        #expect(handle.descriptor == descriptor)
        #expect(modes.captured.map { $0.map(\.displayID) } == [[], [9001], [9001], [9001], [9001]])
        modes.rejectCommit = false
        #expect(try await handle.updateModes(descriptor) == original)
    }

    @Test func acknowledgedButUnrequestedCreationModeIsRejected() async throws {
        let request = VirtualDisplayRuntimeDescriptor(
            name: descriptor.name, serialNumber: descriptor.serialNumber, physicalSize: descriptor.physicalSize,
            maximumPixelDimensions: descriptor.maximumPixelDimensions,
            modes: [.init(width: 1280, height: 720, refreshRate: 60, isHiDPI: false)]
        )
        let host = driver(script: try readyScript())
        await #expect(throws: VirtualDisplayOperationError.self) {
            _ = try await host.createRuntimeDisplay(descriptor: request, onTermination: {})
        }
    }

    @Test func updateTimeoutEndsTheUnresponsiveHost() async throws {
        let script = "read request; printf '%s\\n' '\(try readyJSON(displayID: 9001))'; read update; exec sleep 60"
        let modes = FakeModePreserver()
        let driver = CGVirtualDisplayRuntimeDriver(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
            readyTimeout: .milliseconds(200), modePreserver: modes
        )
        var terminated = false
        let handle = try await driver.createRuntimeDisplay(descriptor: descriptor, onTermination: { terminated = true })
        await #expect(throws: VirtualDisplayOperationError.self) { _ = try await handle.updateModes(descriptor) }
        #expect(await waitUntil { terminated })
        try await handle.release()
    }

    private var descriptor: VirtualDisplayRuntimeDescriptor {
        .init(name: "Test", serialNumber: 31, physicalSize: CGSize(width: 310, height: 174),
              maximumPixelDimensions: .init(width: 1920, height: 1080),
              modes: [.init(width: 1920, height: 1080, refreshRate: 60, isHiDPI: false)])
    }

    private func driver(script: String, timeout: Duration = .seconds(5)) -> CGVirtualDisplayRuntimeDriver {
        CGVirtualDisplayRuntimeDriver(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
            readyTimeout: timeout, modePreserver: FakeModePreserver()
        )
    }

    private func readyScript(leadingWhitespace: Int = 0) throws -> String {
        let json = String(repeating: " ", count: leadingWhitespace) + (try readyJSON(displayID: 9001))
        return "read request; printf '%s\\n' '\(json)'; while IFS= read -r line; do :; done"
    }

    private func readyJSON(displayID: CGDirectDisplayID) throws -> String {
        let response = VirtualDisplayHostResponse.ready(displayID: displayID, mode: .init(
            id: 1, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refreshRate: 60
        ))
        return String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
    }
}

@MainActor
private final class FakeModePreserver: VirtualDisplayModePreserving {
    var current: [CGDirectDisplayID: VirtualDisplayRuntimeDisplayMode] = [:]
    var available: [VirtualDisplayRuntimeDisplayMode] = []
    var suspendedCatalog = false
    var catalogReads = 0
    var rejectCommit = false
    var captured: [[PreservedVirtualDisplayMode]] = []
    var restored: [[PreservedVirtualDisplayMode]] = []
    var waitedSerialNumbers: [UInt32] = []
    private var disconnections: [UInt32: TestEventGate] = [:]

    func pauseDisconnection(_ serialNumber: UInt32) -> TestEventGate {
        let gate = TestEventGate("disconnection[\(serialNumber)]")
        disconnections[serialNumber] = gate
        return gate
    }

    func waitForDisconnection(serialNumber: UInt32) async throws {
        waitedSerialNumbers.append(serialNumber)
        try await disconnections.removeValue(forKey: serialNumber)?.pause()
    }

    func refresh(_ displays: [PreservedVirtualDisplayMode]) async throws {}

    func capture(_ displays: [PreservedVirtualDisplayMode]) throws -> [PreservedVirtualDisplayMode] {
        captured.append(displays)
        return displays.map {
            .init(displayID: $0.displayID, serialNumber: $0.serialNumber, mode: current[$0.displayID] ?? $0.mode)
        }
    }

    func availableModes(displayID: CGDirectDisplayID) -> [VirtualDisplayRuntimeDisplayMode] {
        catalogReads += 1
        return suspendedCatalog ? [] : available
    }

    func restore(_ displays: [PreservedVirtualDisplayMode]) throws -> [PreservedVirtualDisplayMode] {
        restored.append(displays)
        if rejectCommit && !displays.isEmpty { throw VirtualDisplayOperationError.creationFailed }
        for display in displays { current[display.displayID] = display.mode }
        return displays
    }
}
