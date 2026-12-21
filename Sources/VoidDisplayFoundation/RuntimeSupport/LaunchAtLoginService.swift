import Foundation
import ServiceManagement

package protocol LaunchAtLoginServing: Sendable {
    @MainActor var cachedStatus: Bool? { get }
    @MainActor var isEnabled: Bool { get }
    @MainActor func refreshStatus() async -> Bool
    @MainActor func setEnabled(_ enabled: Bool) throws
}

@MainActor
package final class SystemLaunchAtLoginService: LaunchAtLoginServing {
    private let statusProvider: @Sendable () -> Bool
    private let setEnabledHandler: @MainActor (Bool) throws -> Void
    private var cachedEnabled: Bool?
    private var stateVersion: UInt64 = 0

    package init(
        statusProvider: @escaping @Sendable () -> Bool = {
            SMAppService.mainApp.status == .enabled
        },
        setEnabledHandler: @escaping @MainActor (Bool) throws -> Void = { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        }
    ) {
        self.statusProvider = statusProvider
        self.setEnabledHandler = setEnabledHandler
    }

    package var cachedStatus: Bool? {
        cachedEnabled
    }

    package var isEnabled: Bool {
        cachedEnabled ?? false
    }

    package func refreshStatus() async -> Bool {
        let versionAtStart = stateVersion
        let observed = await Task.detached(priority: .utility) { [statusProvider] in
            statusProvider()
        }.value
        guard stateVersion == versionAtStart else {
            return cachedEnabled ?? observed
        }
        cachedEnabled = observed
        return observed
    }

    package func setEnabled(_ enabled: Bool) throws {
        try setEnabledHandler(enabled)
        stateVersion &+= 1
        cachedEnabled = enabled
    }
}

@MainActor
package final class StubLaunchAtLoginService: LaunchAtLoginServing {
    package private(set) var isEnabled: Bool

    package var cachedStatus: Bool? {
        isEnabled
    }

    package init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    package func refreshStatus() async -> Bool {
        isEnabled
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
