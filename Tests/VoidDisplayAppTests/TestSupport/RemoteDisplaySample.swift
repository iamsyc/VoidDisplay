import CoreGraphics
import Foundation
import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

/// R14A and R14B deliberately have identical physical dimensions and modes.
enum RemoteDisplaySample: UInt32, CaseIterable {
    case r13 = 1300
    case r14A = 1401
    case r14B = 1402
    case r27 = 2700

    var id: UUID {
        UUID(uuidString: "00000000-0000-4000-8000-00000000\(rawValue)")!
    }

    var config: VirtualDisplayConfig {
        let spec: (name: String, millimeters: (Int, Int), workspace: (Int, Int)) = switch self {
        case .r13: ("R13", (286, 179), (1440, 900))
        case .r14A: ("R14A", (310, 174), (1920, 1080))
        case .r14B: ("R14B", (310, 174), (1920, 1080))
        case .r27: ("R27", (598, 336), (2560, 1440))
        }
        return VirtualDisplayConfig(
            id: id,
            displayName: spec.name,
            serialNum: rawValue,
            physicalWidth: spec.millimeters.0,
            physicalHeight: spec.millimeters.1,
            modes: [.init(width: spec.workspace.0, height: spec.workspace.1, refreshRate: 60, enableHiDPI: true)],
            restoreOnLogin: self == .r13
        )
    }

    @MainActor static func makeFacade(
        online: [Self: CGDirectDisplayID] = [.r13: 301, .r14A: 302, .r14B: 303]
    ) -> MockVirtualDisplayFacade {
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = allCases.map(\.config)
        facade.currentRunningConfigIds = Set(online.keys.map(\.id))
        for (sample, displayID) in online {
            facade.runtimeDisplayIDByConfigId[sample.id] = displayID
            facade.activeConfigs[sample.id] = sample.config
            facade.currentModes[sample.id] = sample.config.modes[0]
            facade.generations[sample.id] = 1
        }
        return facade
    }
}
