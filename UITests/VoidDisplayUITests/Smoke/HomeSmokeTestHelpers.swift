import XCTest

extension XCTestCase {
    @MainActor
    func assertHomePageActionsAreInToolbar(
        _ app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let toolbar = app.toolbars.firstMatch
        XCTAssertTrue(
            waitForExistenceIfNeeded(toolbar, timeout: 2),
            "Missing window toolbar",
            file: file,
            line: line
        )

        XCTAssertTrue(
            waitForCondition(timeout: 6) {
                homePageActionIdentifiers.allSatisfy { identifier in
                    toolbar.descendants(matching: .any)
                        .matching(identifier: identifier)
                        .firstMatch
                        .exists
                }
            },
            "Studio toolbar actions did not finish entering the toolbar.",
            file: file,
            line: line
        )

        for identifier in homePageActionIdentifiers {
            let element = toolbar.descendants(matching: .any)
                .matching(identifier: identifier)
                .firstMatch
            XCTAssertTrue(
                element.exists,
                "Page action is outside the toolbar: \(identifier)",
                file: file,
                line: line
            )
        }
    }

    var homePageActionIdentifiers: [String] {
        [
            "studio_diagnostics_button",
            "home_sharing_settings_popover_button",
            "home_add_virtual_display_button"
        ]
    }

    @MainActor
    func assertSingleFormLabel(
        _ app: XCUIApplication,
        english: String,
        chinese: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let labels = app.staticTexts.matching(
            NSPredicate(format: "value == %@ OR value == %@", english, chinese)
        )
        XCTAssertEqual(labels.count, 1, "Duplicate form label: \(english)", file: file, line: line)
    }
}
