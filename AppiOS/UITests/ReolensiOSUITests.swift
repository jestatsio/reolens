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
    private func launch(setup: String = "finished", _ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // "-key value" acts as a saved setting for this launch only.
        app.launchArguments += ["-ReolensUITestMode", "1", "-com.reolens.setupProgress", setup] + more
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
        app.buttons["Add Camera…"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Add Camera"].waitForExistence(timeout: 8))
    }

    // MARK: - Setup and demo

    @MainActor
    func testFirstLaunchOffersSetup() throws {
        let app = launch(setup: "never")
        XCTAssertTrue(app.buttons["Set Up"].waitForExistence(timeout: 15))
        // The system's permission questions belong to the Home Screen's process. This
        // proves something only on a simulator that never answered one.
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.waitForExistence(timeout: 2))
        app.buttons["Set Up"].tap()
        XCTAssertTrue(app.staticTexts["Find Your Camera"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Sign In"].isEnabled)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Skip Setup"].tap()
        XCTAssertTrue(app.tabBars.buttons["Live"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testDemoIsLabeledAndCanBeLeft() throws {
        let app = launch(setup: "never")
        XCTAssertTrue(app.buttons["Try a Demo"].waitForExistence(timeout: 15))
        app.buttons["Try a Demo"].tap()
        for tab in ["Live", "Activity", "Recordings", "Settings"] {
            XCTAssertTrue(app.tabBars.buttons[tab].waitForExistence(timeout: 5))
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(app.buttons["Leave Demo"].waitForExistence(timeout: 5), "\(tab) isn't labeled")
        }
        XCTAssertTrue(app.buttons["Set Up Reolens"].waitForExistence(timeout: 5))
        app.buttons["Leave Demo"].tap()
        XCTAssertTrue(app.buttons["Set Up"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSetupFitsTheLargestText() throws {
        let app = launch(setup: "never", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(app.buttons["Set Up"].waitForExistence(timeout: 15))
        // At this size the text goes on behind the buttons, and the check finds the text there.
        app.swipeUp()
        for name in ["Set Up", "Try a Demo", "Skip Setup"] {
            XCTAssertTrue(app.buttons[name].isHittable, "\(name) is out of reach")
        }
    }

    @MainActor
    func testRecordingsWithoutCameraSaysSo() throws {
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["Recordings"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Recordings"].tap()
        // The day and Filter come with the first camera.
        XCTAssertTrue(app.staticTexts["No Cameras"].waitForExistence(timeout: 8))
    }

    // MARK: - Settings → Alerts

    @MainActor
    func testSettingsNotificationsSectionRenders() throws {
        let app = launch()

        guard let settings = waitForElement(app, label: "Settings", timeout: 15) else {
            XCTFail("Settings entry point not visible on launch")
            return
        }
        settings.tap()

        let alerts = app.descendants(matching: .any)["settings-alerts"].firstMatch
        XCTAssertTrue(alerts.waitForExistence(timeout: 8), "Settings should list Alerts")
        alerts.tap()

        XCTAssertTrue(
            app.staticTexts["Event Types"].waitForExistence(timeout: 8),
            "Alerts should show the event types"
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
