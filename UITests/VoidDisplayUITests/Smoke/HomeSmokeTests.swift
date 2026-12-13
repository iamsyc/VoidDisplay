import XCTest

final class HomeSmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testHomeCoreJourney() throws {
        let app = launchAppForSmoke(windowSize: (width: 600, height: 640))

        selectVirtualDisplayFixture(app)
        assertAllExist(
            app,
            identifiers: [
                "detail_home",
                "studio_hero_stage",
                "studio_switcher_rail",
                "studio_display_deck",
                "studio_selected_display_title",
                "studio_diagnostics_button",
                "home_sharing_settings_popover_button",
                "home_add_virtual_display_button",
                "home_virtual_display_toggle_button",
                "home_open_preview_button",
                "home_web_view_button",
                "home_virtual_display_more_button"
            ],
            timeout: 6
        )
        assertHomePageActionsAreInToolbar(app)

        // Single-window Studio layout has no sidebar.
        XCTAssertFalse(app.outlines.matching(identifier: "home_sidebar").firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["sidebar_home"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["sidebar_diagnostics"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["home_header_screen_recording_permission_status"].exists)

        performSmokeStep("Open and dismiss Diagnostics sheet") {
            tapIdentifier(app, identifier: "studio_diagnostics_button")
            assertExists(app, identifier: "studio_diagnostics_sheet", timeout: 3)
            tapIdentifier(app, identifier: "studio_diagnostics_close_button")
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "studio_diagnostics_sheet"), timeout: 2))
        }

        performSmokeStep("Open and dismiss Global Settings sheet") {
            tapIdentifier(app, identifier: "home_sharing_settings_popover_button")
            assertAllExist(
                app,
                identifiers: [
                    "settings_launch_at_login_toggle",
                    "home_rescan_displays_button",
                    "settings_arrange_displays_button",
                    "sharing_port_input",
                    "settings_diagnostics_section",
                    "settings_done_button"
                ],
                timeout: 3
            )
            tapIdentifier(app, identifier: "settings_done_button")
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "settings_done_button"), timeout: 2))
        }

        performSmokeStep("Switch displays in switcher rail and verify compact geometry") {
            let rail = assertExists(app, identifier: "studio_switcher_rail", timeout: 3)
            let pills = rail.buttons.allElementsBoundByIndex
            XCTAssertGreaterThanOrEqual(pills.count, 2)
            let initialTitle = smokeElement(app, identifier: "studio_selected_display_title").value as? String ?? ""
            selectVirtualDisplayFixture(app, inches: 14)
            XCTAssertTrue(
                waitForCondition(timeout: 2) {
                    (smokeElement(app, identifier: "studio_selected_display_title").value as? String ?? "") != initialTitle
                },
                "Selecting the other virtual screen did not update the selected display title."
            )
            selectVirtualDisplayFixture(app)

            let window = app.windows.firstMatch
            resizeWindow(window, to: CGSize(width: 600, height: 640))
            for identifier in [
                "home_virtual_display_toggle_button",
                "home_open_preview_button",
                "home_web_view_button",
                "home_virtual_display_more_button"
            ] {
                let element = assertExists(app, identifier: identifier, timeout: 4)
                XCTAssertTrue(waitForHittable(element), "Control is not hittable: \(identifier)")
                XCTAssertTrue(window.frame.contains(element.frame), "Control extends outside window: \(identifier)")
            }
        }
    }

    @MainActor
    func testScreenRecordingRecoveryActionsFitAtNarrowWindowSize() throws {
        let app = launchAppForSmoke(
            windowSize: (width: 720, height: 640),
            advanceFocus: true,
            scenario: "permission_denied",
            language: "zh-Hans"
        )
        let window = app.windows.firstMatch
        XCTAssertTrue(waitForExistenceIfNeeded(window, timeout: 6))
        assertAllExist(
            app,
            identifiers: [
                "home_header_screen_recording_permission_status",
                "home_open_privacy_settings_button",
                "home_check_screen_recording_permission_button"
            ],
            timeout: 6
        )

        XCTAssertEqual(window.frame.width, 720, accuracy: 6)
        resizeWindow(window, to: CGSize(width: 580, height: 640))

        for (identifier, title) in [
            ("home_open_privacy_settings_button", "打开系统设置"),
            ("home_check_screen_recording_permission_button", "重新检测")
        ] {
            let button = assertExists(app, identifier: identifier, timeout: 6)
            XCTAssertEqual(button.label, title)
            XCTAssertTrue(
                window.frame.contains(button.frame),
                "Permission recovery action extends outside the narrow Studio window: \(identifier)"
            )
            XCTAssertTrue(waitForHittable(button), "Permission recovery action is not usable: \(identifier)")
        }
    }

    @MainActor
    func testDisplayRescanJourney() throws {
        let app = launchAppForSmoke(windowSize: (width: 600, height: 640))
        tapIdentifier(app, identifier: "home_sharing_settings_popover_button", timeout: 6)
        let rescanButton = assertExists(app, identifier: "home_rescan_displays_button", timeout: 4)
        XCTAssertTrue(waitForHittable(rescanButton))
        rescanButton.click()
        XCTAssertTrue(waitForHittable(rescanButton))
        tapIdentifier(app, identifier: "settings_done_button")
        XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "settings_done_button"), timeout: 2))
        assertExists(app, identifier: "studio_display_deck", timeout: 3)
    }
}
