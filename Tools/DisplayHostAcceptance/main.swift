import VoidDisplayCapabilities
import AppKit
import CoreGraphics
import Darwin
import Foundation
import VoidDisplayCGVirtualDisplay
import VoidDisplayFoundation
import VoidDisplayVirtualDisplay

/// Explicit native acceptance only. Ordinary tests never launch this executable.
@main @MainActor
struct DisplayHostAcceptance {
    struct Display: Codable, Equatable {
        let id: CGDirectDisplayID
        let vendor: UInt32
        let product: UInt32
        let serial: UInt32
        let isMain: Bool
        let mode: VirtualDisplayRuntimeDisplayMode?
    }

    struct Scenario: Codable {
        let hiDPI: Bool
        let closingFirst: Bool
        let unexpectedExit: Bool
        let before: [Display]
        let after: [Display]
    }

    struct Reading: Codable {
        let observerPID: Int32
        let displays: [Display]
        let wideGamut: Bool
        let edr: CGFloat
        let potential: CGFloat
        let reference: CGFloat
    }

    struct Capability: Codable {
        let hostPID: Int32
        let id: CGDirectDisplayID
        let descriptor: VirtualDisplayRuntimeDescriptor
        let reading: Reading
    }

    struct Evidence: Codable {
        var status = "failed"
        var failure: String?
        let baseline: [Display]
        var scenarios: [Scenario] = []
        var updates: [Capability] = []
        var colors: [Capability] = []
        var final: [Display] = []
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func inspect() -> [Display] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count) + 1)
        var actual: UInt32 = 0
        guard CGGetOnlineDisplayList(count + 1, &ids, &actual) == .success, actual == count else { return [] }
        ids.removeLast()
        let main = CGMainDisplayID()
        let serial = CGDisplaySerialNumber(main)
        guard Set(ids).count == ids.count, ids.filter({ CGDisplayIsMain($0) != 0 }) == [main],
              serial != 0, ids.filter({ CGDisplaySerialNumber($0) == serial }).count == 1 else { return [] }
        return ids.prefix(Int(count)).map {
            Display(id: $0, vendor: CGDisplayVendorNumber($0), product: CGDisplayModelNumber($0), serial: CGDisplaySerialNumber($0), isMain: CGDisplayIsMain($0) != 0,
                    mode: CGDisplayCopyDisplayMode($0).map(SystemVirtualDisplayModePreserver.snapshot))
        }.sorted { $0.id < $1.id }
    }

    static func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw Failure("Native state did not converge: \(inspect())") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    static func boundedOutput(_ process: Process, _ output: Pipe) throws -> Data {
        let deadline = ContinuousClock.now + .seconds(15)
        process.standardOutput = output
        try process.run()
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                let end = ContinuousClock.now + .seconds(2)
                while process.isRunning, ContinuousClock.now < end { usleep(10000) }
            }
        }
        var data = Data()
        var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while ContinuousClock.now < deadline, data.count < 1_048_576 {
            let status = poll(&descriptor, 1, 50)
            if status < 0, errno != EINTR { throw Failure("Observer channel failed") }
            if status > 0 {
                if let part = try output.fileHandleForReading.read(upToCount: 4096), !part.isEmpty {
                    data.append(part)
                } else if !process.isRunning {
                    return data
                }
            }
        }
        throw Failure("Observer did not exit with a bounded response")
    }

    static func validateOwner(host: String? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        if let host {
            process.arguments = ["scripts/dev/verify_display_host.sh", "--validate-host", host]
        } else {
            process.arguments = ["scripts/lib/ui_test_session.sh", "validate-session"]
        }
        _ = try boundedOutput(process, Pipe())
        guard process.terminationStatus == 0 else { throw Failure("Unverified desktop owner or signed host") }
    }

    static func checkAvailable(_ serial: UInt32) throws {
        try validateOwner(host: CommandLine.arguments[1])
        try requireFreeSerial(serial)
    }

    static func requireFreeSerial(_ serial: UInt32) throws {
        let daily = PersistenceContext.resolve(environment: [:], bundleIdentifier: PersistenceContext.defaultBundleIdentifier)
        let saved: Set<UInt32>
        do {
            saved = try JSONDecoder().decode(VirtualDisplaySettings.self, from: Data(contentsOf: daily.virtualDisplayConfigsURL)).reservedSerialNumbers
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            saved = []
        }
        let outputs = inspect()
        guard serial > 0, !outputs.isEmpty, !ExternalHiDPICompanionCoordinator.reservedSerials.contains(serial),
              !saved.contains(serial),
              !outputs.contains(where: { $0.serial == serial || ($0.serial == 0 &&
                  $0.vendor == ManagedVirtualDisplayIdentity.vendorID && $0.product == ManagedVirtualDisplayIdentity.productID) }) else {
            throw Failure("Unavailable acceptance serial")
        }
    }

    static func childPIDs() throws -> Set<Int32> {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-P", String(getpid()), "-x", "VoidDisplayHost"]
        let text = try String(decoding: boundedOutput(process, output), as: UTF8.self)
        guard process.terminationStatus <= 1 else { throw Failure("Could not identify owned test host") }
        return Set(text.split(separator: "\n").compactMap { Int32($0) })
    }

    // A fresh process reads WindowServer independently of both the host and the driver.
    static func readDisplay(_ id: CGDirectDisplayID) throws -> Reading {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { throw Failure("No AppKit screen for display \(id)") }
        return Reading(observerPID: getpid(), displays: inspect(), wideGamut: CGDisplayCopyColorSpace(id).isWideGamutRGB,
                       edr: screen.maximumExtendedDynamicRangeColorComponentValue,
                       potential: screen.maximumPotentialExtendedDynamicRangeColorComponentValue,
                       reference: screen.maximumReferenceExtendedDynamicRangeColorComponentValue)
    }

    static func independentReading<T: Decodable>(_ id: CGDirectDisplayID, command: String) throws -> T {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = [command, String(id)]
        let data = try boundedOutput(process, output)
        guard process.terminationStatus == 0 else { throw Failure("Independent display read failed for \(id)") }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func verify(_ handle: any VirtualDisplayRuntimeHandling, pid: Int32, peers: [Display],
                       committed: VirtualDisplayRuntimeDisplayMode? = nil) throws -> Capability {
        let id = handle.displayID
        let descriptor = handle.descriptor
        let request = descriptor.modes[0]
        let scale = request.isHiDPI ? 2 : 1
        let reading: Reading = try independentReading(id, command: "--inspect")
        guard try childPIDs().contains(pid),
              let actual = reading.displays.first(where: { $0.id == id }), actual.serial == descriptor.serialNumber,
              let mode = actual.mode, mode.width == request.width, mode.height == request.height,
              mode.pixelWidth == request.width * scale, mode.pixelHeight == request.height * scale,
              mode.refreshRate.rounded() == request.refreshRate.rounded(), committed == nil || committed == mode,
              reading.displays.filter({ $0.id != id }) == peers, !actual.isMain,
              reading.wideGamut == (descriptor.colorMode != .sRGB),
              (reading.potential > 1) == descriptor.colorMode.isHDR,
              (reading.reference > 1) == (descriptor.colorMode == .referenceHDR) else {
            throw Failure("Independent readback mismatch for \(descriptor) on \(id), committed \(String(describing: committed)): \(reading)")
        }
        return Capability(hostPID: pid, id: id, descriptor: descriptor, reading: reading)
    }

    static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--list-capabilities"] {
            for capability in VirtualDisplayCapability.allCases {
                print("\(capability.access.rawValue)\t\(capability.rawValue)\t\(capability.entryPoint)")
            }
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--inspect", let id = UInt32(CommandLine.arguments[2]) {
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(readDisplay(id)))
            return
        }
        try validateOwner()
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--check-serial", let serial = UInt32(CommandLine.arguments[2]) {
            do { try requireFreeSerial(serial) }
            catch { exit(1) }
            return
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--inspect-scale", let id = UInt32(CommandLine.arguments[2]) {
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(readScale(id)))
            return
        }
        Task {
            if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--verify-skylight-scale" {
                await runScaleAcceptance()
            } else {
                await runAcceptance()
            }
        }
        NSApplication.shared.run()
    }

    static func runAcceptance() async {
        guard CommandLine.arguments.count == 3 else {
            print("Usage: DisplayHostAcceptance --list-capabilities | --verify-skylight-scale <evidence.json> | <signed-host-path> <evidence.json>")
            exit(2)
        }
        var evidence = Evidence(baseline: inspect())
        var handles: [Int: any VirtualDisplayRuntimeHandling] = [:]
        do {
            guard !evidence.baseline.isEmpty, !evidence.baseline.contains(where: { [4_000_932, 4_000_933].contains($0.serial) }) else {
                throw Failure("Acceptance serial already in use")
            }
            for hiDPI in [false, true] {
                for closingFirst in [false, true] {
                    for unexpectedExit in [false, true] {
                        let driver = CGVirtualDisplayRuntimeDriver(executableURL: URL(fileURLWithPath: CommandLine.arguments[1]))
                        var terminated: Set<Int> = []
                        var pids: [Int: Int32] = [:]
                        var expected = evidence.baseline
                        for index in 0...1 {
                            let previousPIDs = try childPIDs()
                            let descriptor = VirtualDisplayRuntimeDescriptor(
                                name: "VoidDisplay native acceptance", serialNumber: 4_000_932 + UInt32(index),
                                physicalSize: CGSize(width: 310, height: 174),
                                maximumPixelDimensions: .init(width: hiDPI ? 3840 : 1920, height: hiDPI ? 2160 : 1080),
                                modes: [.init(width: 1920, height: 1080, refreshRate: 60, isHiDPI: hiDPI)]
                            )
                            try checkAvailable(descriptor.serialNumber)
                            handles[index] = try await driver.createRuntimeDisplay(
                                descriptor: descriptor, onTermination: { terminated.insert(index) }
                            )
                            let newPIDs = try childPIDs().subtracting(previousPIDs)
                            guard newPIDs.count == 1, let pid = newPIDs.first else { throw Failure("Ambiguous test host") }
                            pids[index] = pid
                            let actual = inspect()
                            guard let added = actual.first(where: { $0.id == handles[index]?.displayID }),
                                  added.serial == descriptor.serialNumber,
                                  added.vendor == ManagedVirtualDisplayIdentity.vendorID,
                                  added.product == ManagedVirtualDisplayIdentity.productID,
                                  added.mode?.width == 1920, added.mode?.height == 1080,
                                  added.mode?.pixelWidth == (hiDPI ? 3840 : 1920),
                                  added.mode?.pixelHeight == (hiDPI ? 2160 : 1080),
                                  actual.filter({ $0.id != added.id }) == expected else {
                                throw Failure("Creation changed a peer or selected the wrong mode: \(actual)")
                            }
                            expected = actual
                        }
                        if hiDPI && closingFirst && !unexpectedExit, let handle = handles[0], let pid = pids[0] {
                            let initial = handle.descriptor
                            let peers = expected.filter { $0.id != handle.displayID }
                            for (width, height, rate, retina) in [(1920, 1080, 60, false), (1920, 1080, 60, true),
                                                                   (800, 1000, 30, true), (1920, 1080, 60, true)] {
                                let next = VirtualDisplayRuntimeDescriptor(
                                    name: initial.name, serialNumber: initial.serialNumber, physicalSize: initial.physicalSize,
                                    maximumPixelDimensions: initial.maximumPixelDimensions,
                                    modes: [.init(width: width, height: height, refreshRate: Double(rate), isHiDPI: retina)]
                                )
                                let mode = try await handle.updateModes(next)
                                guard handle.descriptor == next else { throw Failure("Native update kept stale descriptor") }
                                let step = try verify(handle, pid: pid, peers: peers, committed: mode)
                                evidence.updates.append(step)
                                expected = step.reading.displays
                            }
                        }
                        let closing = closingFirst ? 0 : 1
                        let closingID = handles[closing]?.displayID
                        if unexpectedExit, let pid = pids[closing] {
                            guard try childPIDs().contains(pid), kill(pid, SIGTERM) == 0 else { throw Failure("Could not terminate owned test host") }
                        } else {
                            handles[closing] = nil
                        }
                        try await waitUntil { terminated.contains(closing) }
                        let survivors = expected.filter { $0.id != closingID }
                        try await waitUntil { inspect() == survivors }
                        evidence.scenarios.append(.init(hiDPI: hiDPI, closingFirst: closingFirst,
                                                        unexpectedExit: unexpectedExit, before: expected, after: inspect()))
                        handles.removeAll()
                        try await waitUntil { terminated.count == 2 && inspect() == evidence.baseline }
                    }
                }
            }
            for color in VirtualDisplayColorMode.allCases {
                // With a 2400 × 1600 envelope these physical sizes straddle the strict 160 PPI cutoff.
                let high = color != .sRGB
                let descriptor = VirtualDisplayRuntimeDescriptor(
                    name: "VoidDisplay native acceptance", serialNumber: 4_000_932,
                    physicalSize: high ? CGSize(width: 378, height: 252) : CGSize(width: 381, height: 254),
                    maximumPixelDimensions: .init(width: 2400, height: 1600),
                    modes: [.init(width: 1200, height: 800, refreshRate: 60, isHiDPI: high)],
                    colorMode: color, automaticHiDPI: true
                )
                let driver = CGVirtualDisplayRuntimeDriver(executableURL: URL(fileURLWithPath: CommandLine.arguments[1]))
                var terminated = false
                try checkAvailable(descriptor.serialNumber)
                handles[0] = try await driver.createRuntimeDisplay(descriptor: descriptor, onTermination: { terminated = true })
                let pids = try childPIDs()
                guard pids.count == 1, let pid = pids.first else { throw Failure("Expected one active host") }
                evidence.colors.append(try verify(handles[0]!, pid: pid, peers: evidence.baseline))
                handles.removeAll()
                try await waitUntil { terminated && inspect() == evidence.baseline }
            }
            evidence.status = "passed"
        } catch {
            evidence.failure = String(describing: error)
        }
        handles.removeAll()
        do { try await waitUntil { inspect() == evidence.baseline } }
        catch { evidence.status = "failed"; evidence.failure = "\(evidence.failure ?? ""); cleanup: \(error)" }
        evidence.final = inspect()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(evidence).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
        } catch { print(error); exit(1) }
        print("Native driver acceptance: \(evidence.scenarios.count)/8 lifecycle, \(evidence.updates.count)/4 updates, " +
              "\(evidence.colors.count)/4 color/Auto. \(evidence.status). \(evidence.failure ?? "")")
        exit(evidence.status == "passed" ? 0 : 1)
    }
}
