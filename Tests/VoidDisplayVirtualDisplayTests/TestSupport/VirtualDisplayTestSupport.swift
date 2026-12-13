@testable import VoidDisplayFoundation
@testable import VoidDisplayVirtualDisplay
import Foundation

final class FakeVirtualDisplayStore: VirtualDisplayStoring {
    var loadCallCount = 0
    var saveCallCount = 0
    var resetCallCount = 0

    var loadError: Error?
    var saveError: Error?
    var scriptedSaveErrors: [Error?] = []
    var resetError: Error?

    var nextLoadConfigs: [VirtualDisplayConfig]?
    var savedSettings: [VirtualDisplaySettings] = []
    var savedConfigs: [[VirtualDisplayConfig]] { savedSettings.map(\.configs) }
    var diagnosticsValue = VirtualDisplayStoreDiagnostics(
        primaryStoreURL: URL(fileURLWithPath: "/tmp/fake-virtual-displays.json"),
        isTestIsolatedPath: true
    )

    func load() throws -> VirtualDisplaySettings {
        loadCallCount += 1
        if let loadError {
            throw loadError
        }
        return nextLoadConfigs.map { .init(configs: $0) } ?? savedSettings.last ?? .init()
    }

    func save(_ settings: VirtualDisplaySettings) throws {
        saveCallCount += 1
        if !scriptedSaveErrors.isEmpty {
            let scriptedError = scriptedSaveErrors.removeFirst()
            if let scriptedError {
                throw scriptedError
            }
            savedSettings.append(settings)
            return
        }
        if let saveError {
            throw saveError
        }
        savedSettings.append(settings)
    }

    func reset() throws {
        resetCallCount += 1
        if let resetError {
            throw resetError
        }
        savedSettings.removeAll()
    }

    func diagnostics() -> VirtualDisplayStoreDiagnostics {
        diagnosticsValue
    }
}
