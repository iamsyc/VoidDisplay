import Foundation
import IOKit.ps

package nonisolated enum DisplayHardwareFormFactor: String, Codable, Equatable, Hashable, Sendable {
    case macBookBuiltIn, desktopBuiltIn, externalMonitor, virtualCanvas
}

package nonisolated enum PhysicalDisplayClarityKind: String, Codable, Equatable, Hashable, Sendable {
    case nativeRetina, enhanceableNonRetina
}

package protocol HardwareBatteryDetecting: Sendable {
    func hasInternalBattery() -> Bool
}

package struct SystemHardwareBatteryDetector: HardwareBatteryDetecting {
    package init() {}

    package func hasInternalBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        return sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }
}

package enum HardwareDisplayClassifier {
    package static func classify(
        isBuiltIn: Bool, isManagedVirtual: Bool, hasInternalBattery: Bool
    ) -> DisplayHardwareFormFactor {
        if isManagedVirtual { return .virtualCanvas }
        guard isBuiltIn else { return .externalMonitor }
        return hasInternalBattery ? .macBookBuiltIn : .desktopBuiltIn
    }

    package static func clarityKind(
        isBuiltIn: Bool, backingScaleFactor: Double, nativePixelWidth: Int, logicalWidth: Int
    ) -> PhysicalDisplayClarityKind {
        let highDensity = logicalWidth > 0 && Double(nativePixelWidth) / Double(logicalWidth) >= 1.99
        return isBuiltIn || backingScaleFactor >= 1.99 || highDensity ? .nativeRetina : .enhanceableNonRetina
    }
}
