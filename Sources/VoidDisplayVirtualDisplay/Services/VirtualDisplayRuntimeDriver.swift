import VoidDisplayCapabilities
import VoidDisplayFoundation
import VoidDisplayObservability
import CoreGraphics
import Foundation

@MainActor
package protocol VirtualDisplayRuntimeHandling: AnyObject, Sendable {
    var serialNum: UInt32 { get }
    var displayID: CGDirectDisplayID { get }
    var descriptor: VirtualDisplayRuntimeDescriptor { get }
    func switchMode(_ mode: VirtualDisplayRuntimeMode) async throws
    func release() async throws
    func updateModes(_ descriptor: VirtualDisplayRuntimeDescriptor) async throws -> VirtualDisplayRuntimeDisplayMode
}

@MainActor
package protocol VirtualDisplayRuntimeDriving: AnyObject {
    func createRuntimeDisplay(
        descriptor: VirtualDisplayRuntimeDescriptor,
        onTermination: @escaping @MainActor () -> Void
    ) async throws -> any VirtualDisplayRuntimeHandling
}

package struct VirtualDisplayHostRequest: Codable, Sendable {
    package struct PreservedMode: Codable, Equatable, Sendable {
        package let displayID: CGDirectDisplayID
        package let serialNumber: UInt32
        package let mode: VirtualDisplayRuntimeDisplayMode

        package init(displayID: CGDirectDisplayID, serialNumber: UInt32, mode: VirtualDisplayRuntimeDisplayMode) {
            self.displayID = displayID
            self.serialNumber = serialNumber
            self.mode = mode
        }
    }

    package let descriptor: VirtualDisplayRuntimeDescriptor
    package let preservedModes: [PreservedMode]

    package init(descriptor: VirtualDisplayRuntimeDescriptor, preservedModes: [PreservedMode]) {
        self.descriptor = descriptor
        self.preservedModes = preservedModes
    }
}

/// Mutable settings sent to the existing host. Identity and displayInfo stay on the creation request.
package struct VirtualDisplayHostModeUpdate: Codable, Sendable {
    package let modes: [VirtualDisplayRuntimeMode]
    package let automaticHiDPI: Bool
    package let timing: VirtualDisplayTiming

    package init(_ descriptor: VirtualDisplayRuntimeDescriptor) {
        modes = descriptor.modes
        automaticHiDPI = descriptor.automaticHiDPI
        timing = descriptor.timing
    }
}

extension VirtualDisplayRuntimeDescriptor {
    package func applying(_ update: VirtualDisplayHostModeUpdate) -> Self {
        Self(name: name, serialNumber: serialNumber, physicalSize: physicalSize,
             maximumPixelDimensions: maximumPixelDimensions, modes: update.modes,
             colorMode: colorMode, automaticHiDPI: update.automaticHiDPI,
             timing: update.timing, displayInfo: displayInfo)
    }
}

/// Initial readiness includes selection. Updates require selection and readback in the AppKit parent.
package enum VirtualDisplayHostResponse: Codable, Sendable {
    case ready(displayID: CGDirectDisplayID, mode: VirtualDisplayRuntimeDisplayMode)
    case applied(displayID: CGDirectDisplayID)
    case failed(String)
}

package struct VirtualDisplayRuntimeDisplayMode: Equatable, Codable, Sendable {
    package let id: Int32
    package let width: Int
    package let height: Int
    package let pixelWidth: Int
    package let pixelHeight: Int
    package let refreshRate: Double

    package init(id: Int32, width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refreshRate: Double) {
        self.id = id
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
    }
}
