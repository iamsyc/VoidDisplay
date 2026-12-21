@testable import VoidDisplayFoundation
import Dispatch
import Synchronization
import Testing
import VoidDisplayTestingSupport

struct HardwareDisplayClassifierTests {
    @Test(arguments: [
        (true, false, true, DisplayHardwareFormFactor.macBookBuiltIn),
        (true, false, false, .desktopBuiltIn),
        (false, false, true, .externalMonitor),
        (false, false, false, .externalMonitor),
        (true, true, true, .virtualCanvas),
        (false, true, false, .virtualCanvas)
    ])
    func formFactor(builtIn: Bool, managed: Bool, battery: Bool, expected: DisplayHardwareFormFactor) {
        #expect(HardwareDisplayClassifier.classify(
            isBuiltIn: builtIn, isManagedVirtual: managed, hasInternalBattery: battery
        ) == expected)
    }

    @Test(arguments: [
        (true, 1.0, 100, 100, PhysicalDisplayClarityKind.nativeRetina),
        (false, 1.99, 100, 100, .nativeRetina),
        (false, 1.0, 199, 100, .nativeRetina),
        (false, 1.98, 198, 100, .enhanceableNonRetina),
        (false, 1.0, 200, 0, .enhanceableNonRetina)
    ])
    func clarity(builtIn: Bool, scale: Double, pixels: Int, logical: Int, expected: PhysicalDisplayClarityKind) {
        #expect(HardwareDisplayClassifier.clarityKind(
            isBuiltIn: builtIn, backingScaleFactor: scale, nativePixelWidth: pixels, logicalWidth: logical
        ) == expected)
    }

    @Test @MainActor func launchAtLoginUsesAnIndependentInMemoryServiceForTests() throws {
        for environment in [[UITestRuntime.modeEnvironmentKey: "1"], ["XCTestConfigurationFilePath": "test"]] {
            let service = LaunchAtLoginServiceFactory.makeDefault(environment: environment)
            try #require(service is StubLaunchAtLoginService)
            #expect(service.cachedStatus == false)
            #expect(!service.isEnabled)
            try service.setEnabled(true)
            #expect(service.cachedStatus == true)
            #expect(service.isEnabled)
            try service.setEnabled(false)
            #expect(service.cachedStatus == false)
            #expect(!service.isEnabled)
        }
    }

    @Test @MainActor func systemLaunchAtLoginStaleRefreshDoesNotOverwriteNewerWrite() async throws {
        let started = Mutex(false)
        let releaseGate = DispatchSemaphore(value: 0)
        var writtenValues: [Bool] = []

        let service = SystemLaunchAtLoginService(
            statusProvider: {
                started.withLock { $0 = true }
                if releaseGate.wait(timeout: .now() + .seconds(3)) != .success {
                    Issue.record("Login status query did not receive a release")
                }
                return false
            },
            setEnabledHandler: { enabled in
                writtenValues.append(enabled)
            }
        )

        #expect(service.cachedStatus == nil)
        #expect(!service.isEnabled)

        let refreshTask = Task { await service.refreshStatus() }
        defer { releaseGate.signal() }
        try #require(await waitUntil { started.withLock { $0 } })

        try service.setEnabled(true)
        #expect(writtenValues == [true])
        #expect(service.cachedStatus == true)
        #expect(service.isEnabled)

        releaseGate.signal()
        let refreshedValue = await refreshTask.value
        #expect(refreshedValue)
        #expect(service.cachedStatus == true)
        #expect(service.isEnabled)
    }

    @Test @MainActor func systemLaunchAtLoginRefreshPopulatesCachedStatus() async {
        let service = SystemLaunchAtLoginService(
            statusProvider: { true },
            setEnabledHandler: { _ in }
        )

        #expect(service.cachedStatus == nil)
        let refreshed = await service.refreshStatus()
        #expect(refreshed)
        #expect(service.cachedStatus == true)
        #expect(service.isEnabled)
    }
}
