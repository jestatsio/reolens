import XCTest

/// 0.6.0 plan §D — XCUITest journey suite for the iOS app.
///
/// Without real Reolink hardware on a CI simulator, these check that every
/// section can be reached and shows its empty state.
///
/// Each test launches a fresh app instance so state from prior
/// scenarios doesn't bleed.
final class ReolensiOSUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-ReolensUITestMode", "1"]
        app.launch()
        return app
    }

    // MARK: - Sections

    @MainActor
    func testIPhoneKeepsFourTabsWhenTurned() throws {
        let app = launch()
        for name in ["Live", "Activity", "Recordings", "Settings"] {
            XCTAssertTrue(app.tabBars.buttons[name].waitForExistence(timeout: 15), "\(name) tab is missing")
        }
        XCTAssertFalse(app.tabBars.buttons["Devices"].exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let turned = expectation(for: NSPredicate { _, _ in
            MainActor.assumeIsolated { app.frame.width > app.frame.height }
        }, evaluatedWith: nil)
        wait(for: [turned], timeout: 10)
        XCTAssertTrue(app.tabBars.buttons["Activity"].waitForExistence(timeout: 5), "Turning the iPhone removed the tabs")
    }

    @MainActor
    func testActivityStartsEmpty() throws {
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["Activity"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Activity"].tap()
        XCTAssertTrue(app.staticTexts["No alerts yet"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testLiveOpensAddCamera() throws {
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["Live"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Live"].tap()
        app.buttons["Add Camera"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Add Camera"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testRecordingsWithoutCameraSaysSo() throws {
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["Recordings"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Recordings"].tap()
        // The day and Filter come with the first camera.
        XCTAssertTrue(app.staticTexts["No Cameras"].waitForExistence(timeout: 8))
    }

    // MARK: - Settings → Notifications

    @MainActor
    func testSettingsNotificationsSectionRenders() throws {
        let app = launch()

        guard let settings = waitForElement(app, label: "Settings", timeout: 15) else {
            XCTFail("Settings entry point not visible on launch")
            return
        }
        settings.tap()

        // The Notifications section header must appear within a few
        // seconds. A regression that renames it or moves it out of
        // the form fails this test immediately.
        let notificationsHeader = app.staticTexts["Notifications"]
        XCTAssertTrue(
            notificationsHeader.waitForExistence(timeout: 8),
            "Settings should expose a Notifications section header"
        )
    }

    // MARK: - Helpers

    /// Locate the first matching element across tab bars, buttons, and
    /// static text. iOS uses different element trees on iPhone (tab
    /// bar) vs iPad (sidebar) so the search has to be flexible.
    private func waitForElement(
        _ app: XCUIApplication,
        label: String,
        timeout: TimeInterval
    ) -> XCUIElement? {
        let candidates: [XCUIElement] = [
            app.tabBars.buttons[label],
            app.buttons[label],
            app.staticTexts[label]
        ]
        for candidate in candidates where candidate.waitForExistence(timeout: timeout) {
            return candidate
        }
        return nil
    }
}
