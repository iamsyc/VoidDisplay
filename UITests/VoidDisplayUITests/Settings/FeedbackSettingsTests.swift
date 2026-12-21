import XCTest

final class FeedbackSettingsTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testSettingsOpensDiagnosticsAndClosesSettingsWindow() throws {
        let app = XCUIApplication()
        configureAppForUITestLaunch(app)
        app.launchEnvironment["VOIDDISPLAY_UI_TEST_SCENARIO"] = "settings_feedback"
        app.launch()

        assertExists(app, identifier: "detail_home", timeout: 6)
        performSmokeStep("Open the Settings scene from the app menu") {
            let settingsItem = app.menuItems.matching(
                NSPredicate(format: "title IN %@", ["Settings…", "Settings...", "设置…", "设置..."])
            ).firstMatch
            XCTAssertTrue(waitForExistenceIfNeeded(settingsItem, timeout: 3))
            settingsItem.click()
        }

        assertAllExist(
            app,
            identifiers: [
                "settings_diagnostics_section",
                "settings_diagnostics_intro_text",
                "settings_open_diagnostics_button"
            ],
            timeout: 5
        )

        let settings = app.windows.containing(.button, identifier: "settings_open_diagnostics_button").firstMatch
        XCTAssertTrue(settings.exists)
        performSmokeStep("Open diagnostics from Settings") {
            tapIdentifier(app, identifier: "settings_open_diagnostics_button")
            assertExists(app, identifier: "detail_diagnostics", timeout: 4)
            XCTAssertTrue(waitForAbsence(settings, timeout: 3))
            XCTAssertTrue(waitForCondition(timeout: 3) { app.windows.count == 1 })
        }
    }
}
