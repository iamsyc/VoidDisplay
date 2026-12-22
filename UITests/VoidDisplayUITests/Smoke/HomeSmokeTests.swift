import XCTest

final class HomeSmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testHomeCoreJourney() throws {
        let app = launchAppForSmoke(windowSize: (width: 600, height: 640), language: "en")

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
        XCTAssertFalse(smokeElement(app, identifier: "home_header_screen_recording_permission_status").exists)

        performSmokeStep("Open and dismiss Global Settings sheet") {
            tapIdentifier(app, identifier: "home_sharing_settings_popover_button")
            assertAllExist(
                app,
                identifiers: [
                    "settings_launch_at_login_toggle",
                    "home_rescan_displays_button",
                    "settings_arrange_displays_button",
                    "sharing_port_input",
                    "sharing_port_apply_button",
                    "settings_performance_picker",
                    "settings_diagnostics_section",
                    "settings_done_button"
                ],
                timeout: 3
            )
            XCTAssertFalse(smokeElement(app, identifier: "sharing_port_apply_button").isEnabled)
            let rescan = smokeElement(app, identifier: "home_rescan_displays_button")
            let result = app.staticTexts["Display list is up to date."]
            XCTAssertFalse(result.exists)
            XCTAssertTrue(waitForHittable(rescan))
            rescan.click()
            XCTAssertTrue(waitForCondition(timeout: 5) { result.exists && rescan.isEnabled })
            tapIdentifier(app, identifier: "settings_done_button")
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "settings_done_button"), timeout: 2))
        }

        performSmokeStep("Switch displays in switcher rail and verify compact geometry") {
            let rail = assertExists(app, identifier: "studio_switcher_rail", timeout: 3)
            let pills = rail.buttons.allElementsBoundByIndex
            XCTAssertGreaterThanOrEqual(pills.count, 2)
            let title = smokeElement(app, identifier: "studio_selected_display_title")
            XCTAssertEqual(title.value as? String, "虚拟显示器 13 寸")
            selectVirtualDisplayFixture(app, inches: 14)
            XCTAssertTrue(waitForCondition(timeout: 2) { title.value as? String == "虚拟显示器 14 寸" })
            selectVirtualDisplayFixture(app)
            XCTAssertTrue(waitForCondition(timeout: 2) { title.value as? String == "虚拟显示器 13 寸" })
            let window = app.windows.firstMatch
            XCTAssertEqual(window.frame.width, 600, accuracy: 6)
            XCTAssertEqual(window.frame.height, 640, accuracy: 6)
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
        resizeWindow(window, of: app, to: CGSize(width: 560, height: 524))
        XCTAssertTrue(app.staticTexts["预览和共享需要录屏权限"].exists)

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
}
