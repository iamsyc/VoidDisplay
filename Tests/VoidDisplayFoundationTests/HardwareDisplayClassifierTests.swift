@testable import VoidDisplayFoundation
import Testing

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
            #expect(!service.isEnabled)
            try service.setEnabled(true)
            #expect(service.isEnabled)
            try service.setEnabled(false)
            #expect(!service.isEnabled)
        }
    }
}
