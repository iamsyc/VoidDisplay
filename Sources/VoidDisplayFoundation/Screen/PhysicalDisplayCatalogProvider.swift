import AppKit
import CoreGraphics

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
}

package protocol PhysicalDisplayCatalogProviding: Sendable {
    @MainActor func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot]
}

package struct SystemPhysicalDisplayCatalogProvider: PhysicalDisplayCatalogProviding {
    private let batteryDetector: any HardwareBatteryDetecting
    private let managedDisplayIDs: @MainActor @Sendable () -> Set<CGDirectDisplayID>

    package init(
        batteryDetector: any HardwareBatteryDetecting = SystemHardwareBatteryDetector(),
        managedDisplayIDs: @escaping @MainActor @Sendable () -> Set<CGDirectDisplayID> = { [] }
    ) {
        self.batteryDetector = batteryDetector
        self.managedDisplayIDs = managedDisplayIDs
    }

    @MainActor
    package func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }

        let screens = NSScreen.screens
        let hasBattery = batteryDetector.hasInternalBattery()
        let managed = managedDisplayIDs()
        return ids.prefix(Int(count)).sorted().map { id in
            let screen = screens.first { $0.cgDirectDisplayID == id }
            let mode = CGDisplayCopyDisplayMode(id)
            let bounds = CGDisplayBounds(id)
            let logicalWidth = Int(screen?.frame.width ?? bounds.width)
            let logicalHeight = Int(screen?.frame.height ?? bounds.height)
            let pixelWidth = mode?.pixelWidth ?? CGDisplayPixelsWide(id)
            let pixelHeight = mode?.pixelHeight ?? CGDisplayPixelsHigh(id)
            let scale = screen?.backingScaleFactor ?? (logicalWidth > 0 ? Double(pixelWidth) / Double(logicalWidth) : 1)
            let builtIn = CGDisplayIsBuiltin(id) != 0
            let size = CGDisplayScreenSize(id)
            let vendor = CGDisplayVendorNumber(id)
            let model = CGDisplayModelNumber(id)
            let serial = CGDisplaySerialNumber(id)
            let identifier = serial == 0 ? "mm-\(size.width)x\(size.height)" : "serial-\(serial)"
            let mirror = CGDisplayMirrorsDisplay(id)
            let rate = mode?.refreshRate ?? 0
            return PhysicalDisplaySnapshot(
                displayID: id, displayName: screen?.localizedName ?? "Display \(id)",
                vendorNumber: vendor, modelNumber: model, serialNumber: serial,
                isBuiltIn: builtIn, isMain: CGDisplayIsMain(id) != 0,
                hardwareFormFactor: HardwareDisplayClassifier.classify(
                    isBuiltIn: builtIn, isManagedVirtual: managed.contains(id), hasInternalBattery: hasBattery
                ),
                clarityKind: HardwareDisplayClassifier.clarityKind(
                    isBuiltIn: builtIn, backingScaleFactor: scale, nativePixelWidth: pixelWidth, logicalWidth: logicalWidth
                ),
                logicalWidth: logicalWidth, logicalHeight: logicalHeight,
                pixelWidth: pixelWidth, pixelHeight: pixelHeight, backingScaleFactor: scale,
                refreshRateMilliHertz: rate > 0 ? Int((rate * 1_000).rounded()) : nil,
                physicalDiagonalInches: size.width > 0 && size.height > 0 ? hypot(size.width, size.height) / 25.4 : nil,
                mirrorsDisplayID: mirror == kCGNullDirectDisplay || mirror == .max ? nil : mirror,
                stableFingerprint: "\(vendor)-\(model)-\(identifier)"
            )
        }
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
