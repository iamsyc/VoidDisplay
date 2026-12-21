import XCTest

final class DiagnosticsSmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testDiagnosticsEvidenceJourney() throws {
        let app = launchAppForSmoke(scenario: "diagnostics_transaction_timeline", language: "en")

        let scrollView = try performSmokeStep("Open recovered warning evidence") {
            try expandDiagnosticsRecoveredWarningEvidence(app)
        }
        try performSmokeStep("Inspect recent events and transaction timeline") {
            try assertDiagnosticsRecentEventsAndTransactionTimeline(app, scrollView: scrollView)
        }
        tapIdentifier(app, identifier: "studio_diagnostics_close_button")
        XCTAssertTrue(waitForAbsence(smokeElement(app, identifier: "studio_diagnostics_sheet")))
    }

    @MainActor
    private func expandDiagnosticsRecoveredWarningEvidence(
        _ app: XCUIApplication
    ) throws -> XCUIElement {
        try checkEmptyExport(app)
        assertExists(
            app,
            identifier: "diagnostics_health_status_title",
            timeout: 6
        )

        let scrollView = try expandDiagnosticsTechnicalInformation(app)
        let warningTag = app.staticTexts
            .matching(identifier: "diagnostics_event_severity_warning")
            .firstMatch
        for _ in 0..<8 where warningTag.isHittable == false {
            scrollView.scroll(byDeltaX: 0, deltaY: -320)
        }
        XCTAssertTrue(
            waitForExistenceIfNeeded(warningTag, timeout: 5),
            "Recovered warning scenario did not inject warning evidence."
        )
        XCTAssertTrue(warningTag.isHittable)
        return scrollView
    }

    @MainActor
    private func assertDiagnosticsRecentEventsAndTransactionTimeline(
        _ app: XCUIApplication,
        scrollView: XCUIElement
    ) throws {
        let severityTag = app.staticTexts
            .matching(identifier: "diagnostics_event_severity_info")
            .firstMatch
        for _ in 0..<8 where severityTag.isHittable == false {
            scrollView.scroll(byDeltaX: 0, deltaY: -320)
        }
        assertExists(
            app,
            identifier: "diagnostics_recent_events",
            timeout: 5
        )
        XCTAssertTrue(waitForExistenceIfNeeded(severityTag, timeout: 5))
        XCTAssertTrue(severityTag.isHittable)
        XCTAssertFalse((severityTag.value as? String ?? "").isEmpty)

        let transactionDetails = app.descendants(matching: .any)
            .matching(identifier: "diagnostics_transaction_details")
            .firstMatch
        for _ in 0..<10 where transactionDetails.isHittable == false {
            scrollView.scroll(byDeltaX: 0, deltaY: -320)
        }
        XCTAssertTrue(waitForExistenceIfNeeded(transactionDetails, timeout: 5))
        XCTAssertTrue(transactionDetails.isHittable)
        transactionDetails.click()

        let phaseQuery = app.descendants(matching: .any)
            .matching(identifier: "diagnostics_transaction_phase")
        let phase = phaseQuery.firstMatch
        for _ in 0..<8 where phase.isHittable == false {
            scrollView.scroll(byDeltaX: 0, deltaY: -240)
        }
        let timestampQuery = app.descendants(matching: .any)
            .matching(identifier: "diagnostics_event_timestamp_milliseconds")
        let eventIDQuery = app.descendants(matching: .any)
            .matching(identifier: "diagnostics_event_id")
        let transactionID = app.descendants(matching: .any)
            .matching(identifier: "diagnostics_transaction_id")
            .firstMatch

        XCTAssertTrue(waitForExistenceIfNeeded(phase, timeout: 5))
        XCTAssertTrue(waitForExistenceIfNeeded(transactionID, timeout: 5))
        XCTAssertEqual((transactionID.value as? String)?.uppercased(), "00000000-0000-0000-0000-00000000D1A6")

        let phases = phaseQuery.allElementsBoundByIndex
        let timestamps = timestampQuery.allElementsBoundByIndex
        let eventIDs = eventIDQuery.allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(phases.count, 2)
        XCTAssertGreaterThanOrEqual(timestamps.count, 2)
        XCTAssertGreaterThanOrEqual(eventIDs.count, 2)
        let phaseValues = phases.prefix(2).map { $0.value as? String ?? "" }
        XCTAssertEqual(phaseValues, ["Queued", "Completed"])
        XCTAssertLessThan(phases[0].frame.minY, phases[1].frame.minY)
        for timestamp in timestamps.prefix(2) {
            XCTAssertFalse((timestamp.value as? String ?? "").isEmpty)
        }
        for eventID in eventIDs.prefix(2) {
            XCTAssertFalse((eventID.value as? String ?? "").isEmpty)
        }
    }

    @MainActor
    private func checkEmptyExport(_ app: XCUIApplication) throws {
        tapIdentifier(app, identifier: "studio_diagnostics_button", timeout: 6)
        assertExists(app, identifier: "studio_diagnostics_sheet", timeout: 4)
        tapIdentifier(app, identifier: "settings_open_diagnostics_button", timeout: 4)
        assertDiagnosticsBaseLayout(app)

        let exportButton = assertExists(app, identifier: "support_bundle_export_button", timeout: 3)
        let sheet = smokeElement(app, identifier: "studio_diagnostics_sheet")
        let scrollView = try XCTUnwrap(
            sheet.scrollViews.allElementsBoundByIndex.max { lhs, rhs in
                lhs.frame.width < rhs.frame.width
            }
        )
        for _ in 0..<5 where !exportButton.isHittable {
            scrollView.scroll(byDeltaX: 0, deltaY: -320)
        }
        XCTAssertTrue(exportButton.isHittable)
        exportButton.click()

        let validation = assertExists(app, identifier: "support_bundle_validation_message", timeout: 3)
        let happenedField = assertExists(app, identifier: "support_bundle_happened_field", timeout: 3)
        XCTAssertTrue(waitForCondition(timeout: 3) { validation.isHittable && happenedField.isHittable })
    }

    @MainActor
    private func assertDiagnosticsBaseLayout(_ app: XCUIApplication) {
        assertAllExist(
            app,
            identifiers: [
                "detail_diagnostics",
                "diagnostics_intro_text",
                "diagnostics_health_summary_panel",
                "diagnostics_refresh_button",
                "support_bundle_export_button",
                "support_bundle_draft_panel",
                "support_bundle_contents_summary",
                "support_bundle_local_storage_notice",
                "diagnostics_technical_disclosure"
            ],
            timeout: 4
        )
        XCTAssertTrue(app.switches["support_bundle_include_log_toggle"].exists)
        XCTAssertTrue(app.switches["support_bundle_include_crash_toggle"].exists)
        XCTAssertTrue(app.switches["support_bundle_include_configs_toggle"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["support_bundle_copy_summary_button"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["support_bundle_reveal_button"].exists)
    }

    @MainActor
    private func expandDiagnosticsTechnicalInformation(
        _ app: XCUIApplication
    ) throws -> XCUIElement {
        let sheet = smokeElement(app, identifier: "studio_diagnostics_sheet")
        let scrollView = try XCTUnwrap(
            sheet.scrollViews.allElementsBoundByIndex.max { lhs, rhs in
                lhs.frame.width < rhs.frame.width
            }
        )
        let disclosure = assertExists(
            app,
            identifier: "diagnostics_technical_disclosure",
            timeout: 5
        )
        for _ in 0..<8 where !disclosure.isHittable {
            scrollView.scroll(byDeltaX: 0, deltaY: -320)
        }
        XCTAssertTrue(disclosure.isHittable)
        // AppKit exposes the whole row, but only the leading disclosure triangle toggles it.
        disclosure.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 27, dy: 0))
            .click()
        assertExists(
            app,
            identifier: "diagnostics_open_data_directory_button",
            timeout: 5
        )
        return scrollView
    }
}
