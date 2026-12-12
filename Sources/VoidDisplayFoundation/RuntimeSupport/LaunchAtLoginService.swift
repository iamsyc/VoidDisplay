import Foundation
import ServiceManagement

package protocol LaunchAtLoginServing: Sendable {
    @MainActor var isEnabled: Bool { get }
    @MainActor func setEnabled(_ enabled: Bool) throws
}

@MainActor
package final class SystemLaunchAtLoginService: LaunchAtLoginServing {
    package init() {}

    package var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    package func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

@MainActor
package final class StubLaunchAtLoginService: LaunchAtLoginServing {
    package private(set) var isEnabled: Bool

    package init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    package func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
    }
}

package enum LaunchAtLoginServiceFactory {
    @MainActor
    package static func makeDefault(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> any LaunchAtLoginServing {
        if environment[UITestRuntime.modeEnvironmentKey] == "1"
            || environment[PersistenceContext.xCTestConfigurationEnvironmentKey] != nil {
            return StubLaunchAtLoginService()
        }
        return SystemLaunchAtLoginService()
    }
}
