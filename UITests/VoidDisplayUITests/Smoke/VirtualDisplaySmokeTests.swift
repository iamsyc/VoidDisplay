import XCTest

final class VirtualDisplaySmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCreateEditAndRebuildJourney() throws {
        let app = launchAppForSmoke(windowSize: (width: 600, height: 680))

        performSmokeStep("Inline Create form and cancel") {
            tapIdentifier(app, identifier: "home_add_virtual_display_button", timeout: 6)
            assertAllExist(
                app,
                identifiers: [
                    "virtual_display_create_form",
                    "virtual_display_create_cancel_button",
                    "studio_create_name_field",
                    "studio_create_hidpi_toggle",
                    "studio_orientation_button",
                    "studio_color_mode_picker",
                    "studio_automatic_hidpi_toggle",
                    "studio_create_only_button",
                    "studio_create_enable_button"
                ],
                timeout: 4
            )
            let width = assertExists(app, identifier: "studio_create_width_field")
            let height = assertExists(app, identifier: "studio_create_height_field")
            let initialWidth = width.value as? String
            let initialHeight = height.value as? String
            XCTAssertNotEqual(initialWidth, initialHeight)
            tapIdentifier(app, identifier: "studio_orientation_button")
            XCTAssertEqual(width.value as? String, initialHeight)
            XCTAssertEqual(height.value as? String, initialWidth)
            tapIdentifier(app, identifier: "studio_automatic_hidpi_toggle")
            XCTAssertFalse(smokeElement(app, identifier: "studio_create_hidpi_toggle").isEnabled)
            tapIdentifier(app, identifier: "virtual_display_create_cancel_button")
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "virtual_display_create_form"), timeout: 2))
        }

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
            let applyButton = smokeElement(app, identifier: "virtual_display_edit_save_and_rebuild_button")
            if applyButton.exists {
                applyButton.click()
            } else {
                tapIdentifier(app, identifier: "virtual_display_edit_save_only_button")
            }
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "edit_virtual_display_form"), timeout: 4))
            assertExists(app, identifier: "studio_display_deck", timeout: 4)
        }
    }
}
