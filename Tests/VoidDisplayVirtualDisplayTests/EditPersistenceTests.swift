@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport
@testable import VoidDisplayFoundation
import Foundation
import Testing

@Suite(.serialized)
@MainActor
struct EditPersistenceTests {
    @Test func updateFailureLeavesPersistenceAlertForEditFlow() {
        let facade = MockVirtualDisplayFacade()
        let config = VirtualDisplayConfig(
            displayName: "Display",
            serialNum: 7,
            physicalWidth: 300,
            physicalHeight: 200,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            restoreOnLogin: true
        )
        facade.currentDisplayConfigs = [config]
        facade.updateConfigError = VirtualDisplayOperationError.creationFailed
        let controller = makeController(facade: facade)

        #expect(throws: Error.self) {
            try controller.updateConfig(config, expectedConfigFingerprint: config.editRebuildFingerprint)
        }
        #expect(controller.persistenceAlert?.title == String(localized: "Save Failed"))
        #expect(controller.persistenceAlert?.message.isEmpty == false)
    }

    private func makeController(
        facade: MockVirtualDisplayFacade = MockVirtualDisplayFacade()
    ) -> VirtualDisplayController {
        VirtualDisplayController(
            virtualDisplayFacade: facade,
            runtimeExecutors: testVirtualDisplayRuntimeExecutors(facade: facade),
            appliedBadgeDisplayDuration: .seconds(0.1)
        )
    }
}
