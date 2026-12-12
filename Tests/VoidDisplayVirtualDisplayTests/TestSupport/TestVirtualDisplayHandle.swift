import VoidDisplayCapabilities
import CoreGraphics
import VoidDisplayVirtualDisplay

@MainActor
final class TestVirtualDisplayHandle: VirtualDisplayRuntimeHandling {
    let serialNum: UInt32
    let displayID: CGDirectDisplayID
    private(set) var descriptor: VirtualDisplayRuntimeDescriptor
    var beforeUpdate: (() throws -> Void)?

    init(descriptor: VirtualDisplayRuntimeDescriptor, serialNum: UInt32, displayID: CGDirectDisplayID) {
        self.descriptor = descriptor
        self.serialNum = serialNum
        self.displayID = displayID
    }

    func updateModes(_ next: VirtualDisplayRuntimeDescriptor) async throws -> VirtualDisplayRuntimeDisplayMode {
        try beforeUpdate?()
        descriptor = next
        let mode = next.modes[0]
        let scale = mode.isHiDPI ? 2 : 1
        return .init(id: 1, width: mode.width, height: mode.height,
                     pixelWidth: mode.width * scale, pixelHeight: mode.height * scale, refreshRate: mode.refreshRate)
    }
}
