import VoidDisplayCapabilities
import CGVirtualDisplayPrivate
import CoreGraphics
import Darwin
import Foundation
import VoidDisplayVirtualDisplay

/// One process owns one display. CoreGraphics mode queries must follow creation in this process;
/// after a mode switch, process exit is also required to reliably reclaim the native display.
@MainActor
public enum VirtualDisplayHost {
    public static func run() async {
        do {
            if CommandLine.arguments.dropFirst().first == ManagedDisplayReadbackCommand.argument {
                guard CommandLine.arguments.count == 3, let data = Data(base64Encoded: CommandLine.arguments[2]) else {
                    throw VirtualDisplayOperationError.creationFailed
                }
                let command = try JSONDecoder().decode(ManagedDisplayReadbackCommand.self, from: data)
                try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(command.execute()))
                return
            }
            var input = FileHandle.standardInput.bytes.lines.makeAsyncIterator()
            guard let line = try await input.next() else { return }
            let request = try JSONDecoder().decode(VirtualDisplayHostRequest.self, from: Data(line.utf8))
            let color = request.descriptor.colorMode
            let descriptor = try makeDescriptor(request.descriptor)
            guard let display = CGVirtualDisplay(descriptor: descriptor), display.displayID != 0,
                  display.apply(makeSettings(.init(request.descriptor), color: color)) else {
                throw VirtualDisplayOperationError.creationFailed
            }
            let mode = try selectMode(displayID: display.displayID, requested: request.descriptor.modes,
                                      preserving: request.preservedModes)
            try respond(.ready(displayID: display.displayID, mode: mode))

            // Later CG queries in this process can still see the previous mode table.
            // The AppKit parent selects and verifies updates. EOF releases this display.
            while let line = try await input.next() {
                let update = try JSONDecoder().decode(VirtualDisplayHostModeUpdate.self, from: Data(line.utf8))
                let applied = display.apply(makeSettings(update, color: color))
                try respond(applied ? .applied(displayID: display.displayID) : .failed("applySettings rejected mode update"))
            }
        } catch {
            try? respond(.failed(String(describing: error)))
            exit(EXIT_FAILURE)
        }
    }

    private static func respond(_ response: VirtualDisplayHostResponse) throws {
        var data = try JSONEncoder().encode(response)
        data.append(0x0A)
        try FileHandle.standardOutput.write(contentsOf: data)
    }

    static func makeDescriptor(_ request: VirtualDisplayRuntimeDescriptor) throws -> CGVirtualDisplayDescriptor {
        if request.colorMode.isHDR && !VDHasHDRModeSignature(request.colorMode == .referenceHDR) {
            throw VirtualDisplayOperationError.creationFailed
        }
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.setDispatchQueue(.main)
        descriptor.terminationHandler = { _, _ in exit(EXIT_FAILURE) }
        descriptor.name = request.name
        descriptor.maxPixelsWide = request.maximumPixelDimensions.width
        descriptor.maxPixelsHigh = request.maximumPixelDimensions.height
        descriptor.sizeInMillimeters = request.physicalSize
        descriptor.productID = ManagedVirtualDisplayIdentity.productID
        descriptor.vendorID = ManagedVirtualDisplayIdentity.vendorID
        descriptor.serialNum = request.serialNumber
        if let year = request.displayInfo.manufactureYear {
            descriptor.setDisplayInfoValue(NSNumber(value: year), forKey: "DisplayYearManufacture")
        }
        if let week = request.displayInfo.manufactureWeek {
            descriptor.setDisplayInfoValue(NSNumber(value: week), forKey: "DisplayWeekManufacture")
        }
        if request.colorMode != .sRGB {
            let p3 = VirtualDisplayChromaticities.displayP3
            descriptor.redPrimary = p3.red
            descriptor.greenPrimary = p3.green
            descriptor.bluePrimary = p3.blue
            descriptor.whitePoint = p3.white
        }
        return descriptor
    }

    static func makeSettings(_ update: VirtualDisplayHostModeUpdate, color: VirtualDisplayColorMode) -> CGVirtualDisplaySettings {
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = update.automaticHiDPI ? 2 : (update.modes.contains(where: \.isHiDPI) ? 1 : 0)
        if update.timing != .init() {
            settings.rotation = update.timing.rotation.rawValue
            settings.refreshDeadline = update.timing.refreshDeadline
        }
        if color == .referenceHDR { settings.isReference = true }
        settings.modes = update.modes.flatMap { mode in
            func native(scale: Int) -> CGVirtualDisplayMode {
                let width = UInt32(mode.width * scale)
                let height = UInt32(mode.height * scale)
                if color.isHDR {
                    return CGVirtualDisplayMode(width: width, height: height, refreshRate: mode.refreshRate, transferFunction: 1)
                }
                return CGVirtualDisplayMode(width: width, height: height, refreshRate: mode.refreshRate)
            }
            return mode.isHiDPI ? [native(scale: 2), native(scale: 1)] : [native(scale: 1)]
        }
        return settings
    }

    private static func selectMode(
        displayID: CGDirectDisplayID,
        requested: [VirtualDisplayRuntimeMode],
        preserving: [VirtualDisplayHostRequest.PreservedMode]
    ) throws -> VirtualDisplayRuntimeDisplayMode {
        let preserver = SystemVirtualDisplayModePreserver()
        let current = CGDisplayCopyDisplayMode(displayID).map(SystemVirtualDisplayModePreserver.snapshot)
        let available = preserver.availableModes(displayID: displayID)
        guard let selected = VirtualDisplayModeSelection.select(current: current, available: available, requested: requested) else {
            throw VirtualDisplayOperationError.creationFailed
        }
        // Native creation can change another virtual display's logical size or HiDPI scale.
        let selectedMode = PreservedVirtualDisplayMode(
            displayID: displayID, serialNumber: CGDisplaySerialNumber(displayID), mode: selected
        )
        try preserver.restoreLocally([selectedMode] + preserving)
        return selectedMode.mode
    }
}
