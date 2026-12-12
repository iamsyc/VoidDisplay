import VoidDisplayCapabilities
import AppKit
import CoreGraphics
import Darwin
import Foundation
import VoidDisplayCGVirtualDisplay
import VoidDisplayVirtualDisplay

/// Explicit native acceptance only. Ordinary tests never launch this executable.
@main @MainActor
struct DisplayHostAcceptance {
    struct Display: Codable, Equatable {
        let id: CGDirectDisplayID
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
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return ids.prefix(Int(count)).map {
            Display(id: $0, serial: CGDisplaySerialNumber($0), isMain: CGDisplayIsMain($0) != 0,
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

    static func childPIDs() throws -> Set<Int32> {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-P", String(getpid()), "-x", "VoidDisplayHost"]
        process.standardOutput = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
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
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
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
            guard !evidence.baseline.contains(where: { [4_000_932, 4_000_933].contains($0.serial) }) else {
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
                            handles[index] = try await driver.createRuntimeDisplay(
                                descriptor: descriptor, onTermination: { terminated.insert(index) }
                            )
                            let newPIDs = try childPIDs().subtracting(previousPIDs)
                            guard newPIDs.count == 1, let pid = newPIDs.first else { throw Failure("Ambiguous test host") }
                            pids[index] = pid
                            let actual = inspect()
                            guard let added = actual.first(where: { $0.id == handles[index]?.displayID }),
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
                            guard kill(pid, SIGTERM) == 0 else { throw Failure("Could not terminate owned test host") }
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
