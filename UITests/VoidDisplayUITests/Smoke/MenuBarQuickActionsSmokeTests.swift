import AppKit
import XCTest

final class MenuBarQuickActionsSmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPanelActions() throws {
        let port = try XCTUnwrap(TestPortAllocator.availableCandidate())
        let app = launchAppForSmoke(
            preferredPort: port,
            scenario: "menu_bar_quick_actions",
            language: "en"
        )
        let mainWindow = app.windows.firstMatch
        XCTAssertTrue(waitForExistenceIfNeeded(mainWindow, timeout: 6))
        mainWindow.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(waitForAbsence(mainWindow, timeout: 2))
        openQuickActionsPanel(app)

        assertAllExist(
            app,
            identifiers: [
                "menu_bar_quick_actions_panel",
                "menu_bar_runtime_summary",
                "menu_bar_open_main_window_button",
                "menu_bar_virtual_display_row",
                "menu_bar_virtual_display_toggle_button"
            ],
            timeout: 6
        )

        let panel = smokeElement(app, identifier: "menu_bar_quick_actions_panel")
        XCTAssertLessThanOrEqual(panel.frame.width, 340)
        XCTAssertLessThanOrEqual(panel.frame.height, 260)

        let summary = smokeElement(app, identifier: "menu_bar_runtime_summary")
        XCTAssertGreaterThan(panel.frame.height, summary.frame.height)

        let rows = app.descendants(matching: .any)
            .matching(identifier: "menu_bar_virtual_display_row")
            .allElementsBoundByIndex
        XCTAssertEqual(rows.count, 2)
        XCTAssertFalse(smokeElement(app, identifier: "display_scene_menu").exists)
        XCTAssertTrue(rows.allSatisfy { $0.frame.height <= 80 })
        XCTAssertLessThan(rows[0].frame.minY, rows[1].frame.minY)

        XCTAssertEqual(app.buttons.matching(identifier: "menu_bar_web_view_button").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "menu_bar_open_preview_button").count, 1)
        XCTAssertTrue(rows[0].buttons["menu_bar_open_preview_button"].isHittable)
        XCTAssertTrue(rows[0].buttons["menu_bar_web_view_button"].isHittable)
        XCTAssertFalse(rows[1].buttons["menu_bar_open_preview_button"].exists)
        XCTAssertFalse(rows[1].buttons["menu_bar_web_view_button"].exists)

        performSmokeStep("Start the offline display, stop it, then start it again") {
            let toggleButton = rows[1].buttons["menu_bar_virtual_display_toggle_button"]
            XCTAssertTrue(waitForHittable(toggleButton))
            // B is configured for login restoration but has no running instance in this session.
            XCTAssertTrue(waitForToggleState(toggleButton, enabled: false))
            toggleButton.click()
            XCTAssertTrue(waitForToggleState(toggleButton, enabled: true))
            XCTAssertTrue(waitForExistenceIfNeeded(rows[1].buttons["menu_bar_set_primary_button"], timeout: 4))
            toggleButton.click()
            XCTAssertTrue(
                waitForToggleState(toggleButton, enabled: false),
                "The virtual display did not reach the disabled state."
            )

            XCTAssertTrue(waitForAbsence(rows[1].buttons["menu_bar_open_preview_button"], timeout: 4))
            toggleButton.click()
            XCTAssertTrue(
                waitForToggleState(toggleButton, enabled: true),
                "The virtual display did not return to the enabled state."
            )
            XCTAssertTrue(
                waitForCondition(timeout: 8) {
                    rows[1].buttons["menu_bar_open_preview_button"].exists
                        && rows[1].buttons["menu_bar_web_view_button"].exists
                },
                "Runtime actions did not appear after the virtual display started."
            )
        }

        let previewButton = rows[0].buttons["menu_bar_open_preview_button"]
        XCTAssertTrue(waitForHittable(previewButton))
        previewButton.click()

        let previewContent = assertExists(app, identifier: "capture_preview_content", timeout: 6)
        XCTAssertTrue(previewContent.exists)

        openQuickActionsPanel(app)
        tapIdentifier(app, identifier: "menu_bar_open_main_window_button")
        assertAllExist(
            app,
            identifiers: ["detail_home", "studio_switcher_rail", "studio_display_deck"],
            timeout: 4
        )
        XCTAssertFalse(smokeElement(app, identifier: "capture_preview_waiting_for_identity").exists)

        performSmokeStep("Inline LAN share started from menu bar appears in Studio window") {
            openQuickActionsPanel(app)
            rows[0].buttons["menu_bar_web_view_button"].click()
            assertExists(app, identifier: "menu_bar_sharing_details_button", timeout: 10)
            let code = smokeElement(app, identifier: "menu_bar_qr_details")
            XCTAssertFalse(code.exists)
            tapIdentifier(app, identifier: "menu_bar_sharing_details_button")
            XCTAssertTrue(waitForExistenceIfNeeded(code, timeout: 3))
            tapIdentifier(app, identifier: "menu_bar_sharing_details_button")
            XCTAssertTrue(waitForAbsence(code))
            tapIdentifier(app, identifier: "menu_bar_open_main_window_button")
            selectVirtualDisplayFixture(app)
            assertAllExist(
                app,
                identifiers: ["studio_inline_share_bar", "home_copy_share_address_button"],
                timeout: 6
            )
            let address = smokeElement(app, identifier: "studio_share_address")
            XCTAssertTrue(waitForCondition(timeout: 5) {
                address.exists && (address.value as? String ?? address.label).contains(":\(port)/")
            }, "The sharing link did not report the requested listener port.")
            XCTAssertFalse((address.value as? String ?? address.label).contains("/display/"))
            tapIdentifier(app, identifier: "studio_share_qr_button")
            assertExists(app, identifier: "studio_qr_copy_button")
            tapIdentifier(app, identifier: "studio_qr_done_button")
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "studio_qr_done_button")))
            XCTAssertTrue(smokeElement(app, identifier: "studio_inline_share_bar").exists)
            tapIdentifier(app, identifier: "home_web_view_button")
            XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "studio_inline_share_bar"), timeout: 5))
        }
    }

    @MainActor
    private func waitForToggleState(_ button: XCUIElement, enabled: Bool) -> Bool {
        let expectedLabels = enabled ? ["Disable", "停用"] : ["Enable", "启用"]
        return waitForCondition(timeout: 15, pollInterval: 0.2) {
            button.exists && button.isEnabled && expectedLabels.contains(button.label)
        }
    }

    @MainActor
    private func openQuickActionsPanel(_ app: XCUIApplication) {
        let panel = smokeElement(app, identifier: "menu_bar_quick_actions_panel")
        if panel.exists { return }
        let statusItem = app.menuBars.statusItems.firstMatch
        XCTAssertTrue(waitForHittable(statusItem, timeout: 6))
        statusItem.click()
        XCTAssertTrue(waitForExistenceIfNeeded(panel, timeout: 6))
    }
}
