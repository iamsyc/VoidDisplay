import AppKit
import CoreGraphics
import IOKit.graphics

package nonisolated struct PhysicalDisplaySnapshot: Codable, Equatable, Hashable, Sendable {
    package let displayID: CGDirectDisplayID
    package let displayName: String
    package let vendorNumber: UInt32
    package let modelNumber: UInt32
    package let serialNumber: UInt32
    package let isBuiltIn: Bool
    package let isMain: Bool
    package let hardwareFormFactor: DisplayHardwareFormFactor
    package let clarityKind: PhysicalDisplayClarityKind
    package let logicalWidth: Int
    package let logicalHeight: Int
    package let pixelWidth: Int
    package let pixelHeight: Int
    package let backingScaleFactor: Double
    package let refreshRateMilliHertz: Int?
    package let physicalDiagonalInches: Double?
    package let mirrorsDisplayID: CGDirectDisplayID?
    package let stableFingerprint: String
    package var connectionID = UUID()
    package var isActive = true
    package var modeID: Int32?
    package var originX = 0
    package var originY = 0
    package var hasUniqueSerial = true
    package var panelPixelWidth: Int?
    package var panelPixelHeight: Int?
    package var rotationDegrees: Int = 0

    package var preferenceKey: String? {
        guard serialNumber != 0, hasUniqueSerial, hardwareFormFactor != .virtualCanvas else { return nil }
        return stableFingerprint
    }
}

package protocol PhysicalDisplayCatalogProviding: Sendable {
    @MainActor func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot]
}

/// A display number can be reused on the next connection, including on the same port.
struct PhysicalDisplayConnections {
    private var online: [CGDirectDisplayID: PhysicalDisplaySnapshot] = [:]

    mutating func disconnect(_ id: CGDirectDisplayID) {
        online[id] = nil
    }

    mutating func update(
        _ readings: [PhysicalDisplaySnapshot],
        nativeSize: (CGDirectDisplayID) -> (width: Int, height: Int)? = { _ in nil }
    ) -> [PhysicalDisplaySnapshot] {
        let counts = Dictionary(grouping: readings, by: \.stableFingerprint)
        let current = readings.map { reading in
            var display = reading
            if let last = online[display.displayID], last.stableFingerprint == display.stableFingerprint {
                display.connectionID = last.connectionID
                display.hasUniqueSerial = last.hasUniqueSerial
                if display.rotationDegrees == last.rotationDegrees {
                    display.panelPixelWidth = last.panelPixelWidth
                    display.panelPixelHeight = last.panelPixelHeight
                }
            }
            if display.hardwareFormFactor != .virtualCanvas, display.mirrorsDisplayID == nil,
               display.panelPixelWidth == nil, let native = nativeSize(display.displayID) {
                display.panelPixelWidth = native.width
                display.panelPixelHeight = native.height
            }
            // A duplicate must not inherit the other panel's settings after one disconnects.
            if counts[reading.stableFingerprint]?.count != 1 { display.hasUniqueSerial = false }
            return display
        }
        online = Dictionary(uniqueKeysWithValues: current.map { ($0.displayID, $0) })
        return current
    }
}

package protocol PhysicalDisplayConnectionTracking: PhysicalDisplayCatalogProviding {
    @MainActor func disconnect(_ id: CGDirectDisplayID)
}

@MainActor
package final class SystemPhysicalDisplayCatalogProvider: PhysicalDisplayConnectionTracking {
    package typealias ManagedMode = (
        serialNumber: UInt32, modeID: Int32, pixelWidth: Int, pixelHeight: Int,
        refreshRate: Double, sizeInMillimeters: CGSize
    )
    private var connections = PhysicalDisplayConnections()

    package func disconnect(_ id: CGDirectDisplayID) {
        connections.disconnect(id)
    }

    private let batteryDetector: any HardwareBatteryDetecting
    private lazy var hasInternalBattery = batteryDetector.hasInternalBattery()
    private let isManagedDisplay: @Sendable (UInt32, UInt32) -> Bool
    private let managedMode: @MainActor (CGDirectDisplayID, UInt32) -> ManagedMode?

    package init(
        batteryDetector: any HardwareBatteryDetecting = SystemHardwareBatteryDetector(),
        isManagedDisplay: @escaping @Sendable (UInt32, UInt32) -> Bool = { _, _ in false },
        managedMode: @escaping @MainActor (CGDirectDisplayID, UInt32) -> ManagedMode? = { _, _ in nil }
    ) {
        self.batteryDetector = batteryDetector
        self.isManagedDisplay = isManagedDisplay
        self.managedMode = managedMode
    }

    // A peer host replacement can invalidate only this process's CoreGraphics mode table.
    // Never apply another connection's measurement to a reused display number.
    func peerMode(
        id: CGDirectDisplayID, serial: UInt32, isManaged: Bool, hasLocalMode: Bool
    ) -> ManagedMode? {
        guard isManaged, !hasLocalMode, let reading = managedMode(id, serial),
              serial == 0 || reading.serialNumber == serial else { return nil }
        return reading
    }

    @MainActor
    package func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }

        let screens = NSScreen.screens
        let readings = ids.prefix(Int(count)).sorted().map { id in
            let screen = screens.first { $0.cgDirectDisplayID == id }
            let mode = CGDisplayCopyDisplayMode(id)
            let vendor = CGDisplayVendorNumber(id)
            let model = CGDisplayModelNumber(id)
            let managed = isManagedDisplay(vendor, model)
            let localSerial = CGDisplaySerialNumber(id)
            let peer = peerMode(id: id, serial: localSerial, isManaged: managed, hasLocalMode: mode != nil)
            let serial = peer?.serialNumber ?? localSerial
            let bounds = CGDisplayBounds(id)
            let logicalWidth = Int(screen?.frame.width ?? bounds.width)
            let logicalHeight = Int(screen?.frame.height ?? bounds.height)
            let pixelWidth = mode?.pixelWidth ?? peer?.pixelWidth ?? CGDisplayPixelsWide(id)
            let pixelHeight = mode?.pixelHeight ?? peer?.pixelHeight ?? CGDisplayPixelsHigh(id)
            let scale = screen?.backingScaleFactor ?? (logicalWidth > 0 ? Double(pixelWidth) / Double(logicalWidth) : 1)
            let builtIn = CGDisplayIsBuiltin(id) != 0
            let size = peer?.sizeInMillimeters ?? CGDisplayScreenSize(id)
            let mirror = CGDisplayMirrorsDisplay(id)
            let rate = mode?.refreshRate ?? peer?.refreshRate ?? 0
            return PhysicalDisplaySnapshot(
                displayID: id, displayName: screen?.localizedName ?? "Display \(id)",
                vendorNumber: vendor, modelNumber: model, serialNumber: serial,
                isBuiltIn: builtIn, isMain: CGDisplayIsMain(id) != 0,
                hardwareFormFactor: HardwareDisplayClassifier.classify(
                    isBuiltIn: builtIn, isManagedVirtual: managed, hasInternalBattery: builtIn && hasInternalBattery
                ),
                clarityKind: HardwareDisplayClassifier.clarityKind(
                    isBuiltIn: builtIn, backingScaleFactor: scale, nativePixelWidth: pixelWidth, logicalWidth: logicalWidth
                ),
                logicalWidth: logicalWidth, logicalHeight: logicalHeight,
                pixelWidth: pixelWidth, pixelHeight: pixelHeight, backingScaleFactor: scale,
                refreshRateMilliHertz: rate > 0 ? Int((rate * 1_000).rounded()) : nil,
                physicalDiagonalInches: size.width > 0 && size.height > 0 ? hypot(size.width, size.height) / 25.4 : nil,
                mirrorsDisplayID: mirror == kCGNullDirectDisplay || mirror == .max ? nil : mirror,
                stableFingerprint: "\(vendor)-\(model)-serial-\(serial)",
                isActive: CGDisplayIsActive(id) != 0,
                modeID: mode?.ioDisplayModeID ?? peer?.modeID,
                originX: Int(bounds.origin.x), originY: Int(bounds.origin.y),
                rotationDegrees: Int(CGDisplayRotation(id))
            )
        }
        return connections.update(readings, nativeSize: Self.nativeSize)
    }

    /// CoreGraphics reports modes in the current display orientation. A larger
    /// supersampled framebuffer does not establish the panel's native dimensions.
    private static func nativeSize(_ id: CGDirectDisplayID) -> (width: Int, height: Int)? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard CGDisplayIsInMirrorSet(id) == 0,
              let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode],
              let native = modes.first(where: { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 }),
              native.pixelWidth > 0, native.pixelHeight > 0 else { return nil }
        return (native.pixelWidth, native.pixelHeight)
    }
}

package protocol DisplayWallpaperProviding: Sendable {
    @MainActor func wallpaperURL(for displayID: CGDirectDisplayID) -> URL?
}

package struct SystemDisplayWallpaperProvider: DisplayWallpaperProviding {
    package init() {}

    @MainActor
    package func wallpaperURL(for displayID: CGDirectDisplayID) -> URL? {
        guard !UITestRuntime.isEnabled,
              let screen = NSScreen.screens.first(where: { $0.cgDirectDisplayID == displayID }) else { return nil }
        return NSWorkspace.shared.desktopImageURL(for: screen)
    }
}
