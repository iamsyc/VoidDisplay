@testable import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport
import Testing

@MainActor
struct ScreenCapturePermissionProviderTests {
    @Test func acceptanceCanOnlyQueryExistingAuthorization() {
        let role = ScreenCapturePermissionProviderFactory.makeDefault(
            environment: [:], bundleIdentifier: PersistenceContext.acceptanceBundleIdentifier
        )
        #expect(role is PreflightOnlyScreenCapturePermissionProvider)
        var checks = 0
        let provider = PreflightOnlyScreenCapturePermissionProvider {
            checks += 1
            return checks == 2
        }
        #expect(!provider.request())
        #expect(provider.preflight())
        #expect(checks == 2)
        #expect(ScreenCapturePermissionProviderFactory.makeDefault(
            environment: [:], bundleIdentifier: PersistenceContext.defaultBundleIdentifier
        ) is SystemScreenCapturePermissionProvider)
    }

    @Test func makeDefaultUsesUITestScenarioProviderWhenUITestModeIsEnabled() {
        let provider = ScreenCapturePermissionProviderFactory.makeDefault(
            environment: [
                UITestRuntime.modeEnvironmentKey: "1",
                UITestRuntime.scenarioEnvironmentKey: UITestScenario.permissionDenied.rawValue
            ]
        )

        #expect(provider.preflight() == false)
        #expect(provider.request() == false)
    }

    @Test func makeDefaultUsesNonInteractiveProviderWhenRunningUnderXCTest() {
        let provider = ScreenCapturePermissionProviderFactory.makeDefault(
            environment: [
                PersistenceContext.xCTestConfigurationEnvironmentKey: "/tmp/test.xctestconfiguration"
            ]
        )

        #expect(provider.preflight() == false)
        #expect(provider.request() == false)
    }
}
