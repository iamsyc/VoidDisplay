import XCTest

final class VirtualDisplaySmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCreateEditAndRebuildJourney() throws {
        let app = launchAppForSmoke(windowSize: (width: 600, height: 680), language: "en")

        performSmokeStep("Inline Edit form and cancel") {
            selectVirtualDisplayFixture(app)
            tapIdentifier(app, identifier: "home_virtual_display_more_button")
            tapIdentifier(app, identifier: "virtual_display_edit_button", timeout: 3)
            assertAllExist(
                app,
                identifiers: [
                    "edit_virtual_display_form",
                    "virtual_display_edit_cancel_button",
                    "studio_edit_name_field",
                    "studio_edit_serial_field",
                    "studio_target_width",
                    "studio_target_height",
                    "studio_orientation_button",
                    "studio_color_mode_picker",
                    "studio_automatic_hidpi_toggle",
                    "virtual_display_edit_mode_hidpi_toggle"
                ],
                timeout: 4
            )
            assertSingleFormLabel(app, english: "Screen Size", chinese: "屏幕尺寸")
            assertSingleFormLabel(app, english: "Serial Number", chinese: "序列号")
            tapIdentifier(app, identifier: "virtual_display_edit_cancel_button")
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "edit_virtual_display_form"), timeout: 2))
        }

        performSmokeStep("Save edited mode, reopen it, and apply") {
            tapIdentifier(app, identifier: "home_virtual_display_more_button")
            tapIdentifier(app, identifier: "virtual_display_edit_button", timeout: 3)
            let form = assertExists(app, identifier: "edit_virtual_display_form", timeout: 3)
            let hiDPI = assertExists(app, identifier: "virtual_display_edit_mode_hidpi_toggle", timeout: 3)
            let beforeValue = (hiDPI.value as? NSNumber)?.boolValue
            XCTAssertNotNil(beforeValue)
            XCTAssertTrue(waitForHittable(hiDPI))
            hiDPI.click()
            let afterValue = (hiDPI.value as? NSNumber)?.boolValue
            XCTAssertEqual(afterValue, beforeValue.map { !$0 })

            tapIdentifier(app, identifier: "virtual_display_edit_save_only_button")
            XCTAssertTrue(waitForAbsence(form, timeout: 3))

            tapIdentifier(app, identifier: "home_virtual_display_more_button")
            tapIdentifier(app, identifier: "virtual_display_edit_button", timeout: 3)
            XCTAssertEqual(
                (assertExists(app, identifier: "virtual_display_edit_mode_hidpi_toggle").value as? NSNumber)?.boolValue,
                afterValue,
                "Save Only must persist the edited HiDPI mode before reopening the form."
            )
            tapIdentifier(app, identifier: "virtual_display_edit_save_and_rebuild_button")
            let trial = assertExists(app, identifier: "studio_trial_target", timeout: 8)
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "edit_virtual_display_form"), timeout: 4))
            assertExists(app, identifier: "studio_display_deck", timeout: 4)
            let title = assertExists(app, identifier: "studio_selected_display_title")
            XCTAssertNotNil(title.value as? String)
            XCTAssertEqual(trial.value as? String, title.value as? String)
            tapIdentifier(app, identifier: "safety_net_revert_button", timeout: 8)
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "studio_safety_net_overlay"), timeout: 6))
            assertExists(app, identifier: "studio_pending_changes")
        }

        performSmokeStep("Keep the saved mode after a second trial") {
            tapIdentifier(app, identifier: "home_virtual_display_more_button")
            tapIdentifier(app, identifier: "virtual_display_edit_button", timeout: 3)
            tapIdentifier(app, identifier: "virtual_display_edit_save_and_rebuild_button")
            tapIdentifier(app, identifier: "safety_net_keep_button", timeout: 8)
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "studio_safety_net_overlay"), timeout: 6))
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "studio_pending_changes")))
        }

        try performSmokeStep("Create and enable a third virtual display") {
            let rail = smokeElement(app, identifier: "studio_switcher_rail")
            let previous = rail.buttons.count
            let title = smokeElement(app, identifier: "studio_selected_display_title")
            let selected = try XCTUnwrap(title.value as? String)
            let window = app.windows.firstMatch
            resizeWindow(window, of: app, to: CGSize(width: 560, height: 524))
            tapIdentifier(app, identifier: "home_add_virtual_display_button")
            for id in ["virtual_display_create_cancel_button", "studio_create_only_button", "studio_create_enable_button"] {
                let action = assertExists(app, identifier: id)
                XCTAssertTrue(waitForHittable(action), id)
                XCTAssertTrue(window.frame.contains(action.frame), "Editor action extends outside the window: \(id)")
            }
            XCTAssertFalse(smokeElement(app, identifier: "home_add_virtual_display_button").isEnabled)
            tapIdentifier(app, identifier: "virtual_display_create_cancel_button")
            resizeWindow(window, of: app, to: CGSize(width: 600, height: 680))
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "virtual_display_create_form")))
            XCTAssertEqual(rail.buttons.count, previous)
            XCTAssertEqual(title.value as? String, selected)
            tapIdentifier(app, identifier: "home_add_virtual_display_button", timeout: 6)
            assertAllExist(
                app,
                identifiers: [
                    "virtual_display_create_form",
                    "virtual_display_create_cancel_button",
                    "studio_create_name_field",
                    "studio_create_restore_on_login",
                    "studio_create_hidpi_toggle",
                    "studio_target_width",
                    "studio_target_height",
                    "studio_recommended_workspaces",
                    "studio_orientation_button",
                    "studio_color_mode_picker",
                    "studio_automatic_hidpi_toggle",
                    "studio_create_only_button",
                    "studio_create_enable_button"
                ],
                timeout: 4
            )
            let restore = assertExists(app, identifier: "studio_create_restore_on_login")
            XCTAssertEqual((restore.value as? NSNumber)?.boolValue, false)
            tapIdentifier(app, identifier: "studio_create_restore_on_login")
            XCTAssertEqual((restore.value as? NSNumber)?.boolValue, true)
            XCTAssertTrue(smokeElement(app, identifier: "studio_create_only_button").isEnabled)
            XCTAssertTrue(smokeElement(app, identifier: "studio_create_enable_button").isEnabled)
            let width = assertExists(app, identifier: "studio_create_width_field")
            let height = assertExists(app, identifier: "studio_create_height_field")
            let targetWidth = assertExists(app, identifier: "studio_target_width")
            let targetHeight = assertExists(app, identifier: "studio_target_height")
            XCTAssertEqual(targetWidth.value as? String, "1440")
            XCTAssertEqual(targetHeight.value as? String, "900")
            tapIdentifier(app, identifier: "studio_recommended_workspaces")
            tapIdentifier(app, identifier: "studio_workspace_option_1200_750", timeout: 3)
            XCTAssertEqual(width.value as? String, "1200")
            XCTAssertEqual(height.value as? String, "750")
            XCTAssertEqual(targetWidth.value as? String, "1440")
            XCTAssertEqual(targetHeight.value as? String, "900")
            let initialWidth = width.value as? String
            let initialHeight = height.value as? String
            XCTAssertNotEqual(initialWidth, initialHeight)
            tapIdentifier(app, identifier: "studio_orientation_button")
            XCTAssertEqual(width.value as? String, initialHeight)
            XCTAssertEqual(height.value as? String, initialWidth)
            XCTAssertEqual(targetWidth.value as? String, "900")
            XCTAssertEqual(targetHeight.value as? String, "1440")
            tapIdentifier(app, identifier: "studio_automatic_hidpi_toggle")
            XCTAssertFalse(smokeElement(app, identifier: "studio_create_hidpi_toggle").isEnabled)
            let name = smokeElement(app, identifier: "studio_create_name_field").value as? String
            XCTAssertFalse(name?.isEmpty ?? true)
            tapIdentifier(app, identifier: "studio_create_enable_button")
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "virtual_display_create_form"), timeout: 5))
            let toggle = smokeElement(app, identifier: "home_virtual_display_toggle_button")
            XCTAssertTrue(waitForCondition(timeout: 6) {
                rail.buttons.count == previous + 1 && title.value as? String == name && toggle.value as? String == "Enabled"
            })
        }
    }

    @MainActor
    func testReorderDoesNotChangePrimaryOrRunningState() throws {
        let app = launchAppForSmoke(windowSize: (width: 900, height: 680), language: "en")
        let prefix = "studio_rail_pill_virtual-00000000-0000-0000-0000-0000000000"
        let first = assertExists(app, identifier: prefix + "13", timeout: 6)
        let second = assertExists(app, identifier: prefix + "14", timeout: 6)
        selectVirtualDisplayFixture(app, inches: 14)
        let toggle = assertExists(app, identifier: "home_virtual_display_toggle_button")
        XCTAssertTrue(waitForCondition(timeout: 6) { toggle.isEnabled && toggle.value as? String == "Enabled" })
        tapIdentifier(app, identifier: "studio_quick_set_primary_button")
        let preferred = assertExists(app, identifier: "studio_preferred_primary")
        XCTAssertTrue(waitForCondition(timeout: 5) { toggle.isEnabled && first.isHittable && second.isHittable })
        let center = CGVector(dx: 0.5, dy: 0.5)
        XCTAssertLessThan(first.frame.midX, second.frame.midX)
        second.coordinate(withNormalizedOffset: center)
            .click(forDuration: 0.4, thenDragTo: first.coordinate(withNormalizedOffset: center))
        XCTAssertTrue(waitForCondition(timeout: 4) { second.frame.midX < first.frame.midX })
        selectVirtualDisplayFixture(app, inches: 14)
        XCTAssertTrue(preferred.exists)
        XCTAssertEqual(toggle.value as? String, "Enabled")
        selectVirtualDisplayFixture(app)
        XCTAssertFalse(preferred.exists)
        XCTAssertEqual(toggle.value as? String, "Enabled")
        first.coordinate(withNormalizedOffset: center)
            .click(forDuration: 0.4, thenDragTo: second.coordinate(withNormalizedOffset: center))
        XCTAssertTrue(waitForCondition(timeout: 4) { first.frame.midX < second.frame.midX })
        selectVirtualDisplayFixture(app, inches: 14)
        XCTAssertTrue(preferred.exists)
        XCTAssertEqual(toggle.value as? String, "Enabled")
        XCTAssertFalse(smokeElement(app, identifier: "studio_quick_set_primary_button").exists)
    }

    @MainActor
    func testLastOutputWarningCancelsWithoutDisablingDisplay() throws {
        let app = launchAppForSmoke(windowSize: (width: 600, height: 680), language: "en")
        selectVirtualDisplayFixture(app, inches: 14)
        let toggle = assertExists(app, identifier: "home_virtual_display_toggle_button")
        // Startup can publish the instance before its topology check releases the controls.
        func isReady(_ value: String) -> Bool {
            toggle.value as? String == value && toggle.isEnabled && toggle.isHittable
        }
        func assertStopped(file: StaticString = #filePath, line: UInt = #line) {
            // The host stops before the topology check releases the controls.
            XCTAssertTrue(waitForCondition(timeout: 5) { toggle.value as? String == "Off" },
                          "Display did not stop", file: file, line: line)
            XCTAssertTrue(waitForCondition(timeout: 5) { isReady("Off") },
                          "Stopped display did not become interactive", file: file, line: line)
        }
        XCTAssertTrue(waitForCondition(timeout: 5) { isReady("Enabled") })
        performSmokeStep("Set the second display as preferred without disabling it") {
            let primary = assertExists(app, identifier: "studio_quick_set_primary_button")
            XCTAssertEqual(app.buttons.matching(identifier: "home_virtual_display_toggle_button").count, 1)
            XCTAssertEqual(app.buttons.matching(identifier: "studio_quick_set_primary_button").count, 1)
            XCTAssertTrue(waitForHittable(primary))
            XCTAssertFalse(smokeElement(app, identifier: "studio_preferred_primary").exists)
            primary.click()
            assertExists(app, identifier: "studio_preferred_primary")
            XCTAssertTrue(waitForCondition(timeout: 5) { isReady("Enabled") })
        }
        toggle.click()
        assertStopped()

        selectVirtualDisplayFixture(app)
        XCTAssertTrue(waitForCondition(timeout: 3) { isReady("Enabled") })
        toggle.click()
        tapIdentifier(app, identifier: "studio_removal_cancel", timeout: 5)
        XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "studio_removal_warning")))
        XCTAssertTrue(waitForCondition(timeout: 3) { isReady("Enabled") })
        XCTAssertEqual(toggle.value as? String, "Enabled")

        performSmokeStep("Only explicit approval can disable the last fixture") {
            toggle.click()
            tapIdentifier(app, identifier: "studio_removal_confirm", timeout: 5)
            assertStopped()
        }

        performSmokeStep("Enable the selected display from its screen illustration") {
            let enable = assertExists(app, identifier: "studio_hero_enable_button")
            XCTAssertEqual(enable.value as? String, "虚拟显示器 13 寸")
            XCTAssertTrue(waitForHittable(enable))
            enable.click()
            XCTAssertTrue(waitForCondition(timeout: 5) { isReady("Enabled") && !enable.exists })
        }
    }
}
