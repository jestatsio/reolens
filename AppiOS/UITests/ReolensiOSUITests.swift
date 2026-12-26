import UIKit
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
        if UIDevice.current.userInterfaceIdiom != .pad {
            XCUIDevice.shared.orientation = .portrait
        }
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

    /// Walks the exact steps documented in App Review Notes so Apple reviewers
    /// without Reolink hardware can exercise Demo Home and reach the Privacy
    /// Policy and non-affiliation notices both inside and outside Demo.
    @MainActor
    func testReviewNotesPath() throws {
        let app = launch(setup: "never")
        XCTAssertTrue(app.staticTexts["Welcome to Reolens"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Try a Demo"].waitForExistence(timeout: 5))

        // 1. Enter Demo Home and verify Live feeds appear.
        app.buttons["Try a Demo"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["Live video, Front Door"].firstMatch.waitForExistence(timeout: 15),
            "Demo Home live grid should display Front Door"
        )

        // 2. Activity tab shows sample motion alerts.
        XCTAssertTrue(app.tabBars.buttons["Activity"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Activity"].tap()
        XCTAssertTrue(app.staticTexts["Person detected"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["No alerts yet"].exists)

        // 3. Recordings tab exposes Follow the Action.
        app.tabBars.buttons["Recordings"].tap()
        let followButton = app.buttons["Follow the Action"].firstMatch
        XCTAssertTrue(followButton.waitForExistence(timeout: 10), "Follow the Action should be reachable in Demo")
        followButton.tap()
        XCTAssertTrue(app.navigationBars["Follow the Action"].waitForExistence(timeout: 10))
        app.buttons["Close"].firstMatch.tap()

        // 4. Demo Settings tab shows Setup CTA plus Privacy Policy, Support, and disclaimer.
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Set Up Reolens"].waitForExistence(timeout: 5))
        let demoPrivacy = app.links["Privacy Policy"].exists ? app.links["Privacy Policy"].firstMatch : app.buttons["Privacy Policy"].firstMatch
        let demoSupport = app.links["Support"].exists ? app.links["Support"].firstMatch : app.buttons["Support"].firstMatch
        XCTAssertTrue(demoPrivacy.waitForExistence(timeout: 5))
        XCTAssertTrue(demoSupport.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(demoPrivacy.frame.height, 44.0, "Demo Privacy Policy tap target is below 44pt")
        XCTAssertGreaterThanOrEqual(demoSupport.frame.height, 44.0, "Demo Support tap target is below 44pt")
        let demoDisclaimer = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "not affiliated with Reolink")
        ).firstMatch
        XCTAssertTrue(demoDisclaimer.waitForExistence(timeout: 5), "Demo Settings should show non-affiliation notice")

        // 5. Leave Demo -> Skip Setup -> Settings -> About shows Privacy Policy, Support, and full notice.
        app.buttons["Leave Demo"].tap()
        XCTAssertTrue(app.buttons["Skip Setup"].waitForExistence(timeout: 8))
        app.buttons["Skip Setup"].tap()
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 8))
        app.tabBars.buttons["Settings"].tap()

        let about = app.descendants(matching: .any)["settings-about"].firstMatch
        if !about.waitForExistence(timeout: 5) || !about.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(about.waitForExistence(timeout: 5), "Settings should list About")
        about.tap()

        XCTAssertTrue(
            app.buttons["Privacy Policy"].waitForExistence(timeout: 5) || app.links["Privacy Policy"].waitForExistence(timeout: 5),
            "Settings > About should include Privacy Policy link"
        )
        XCTAssertTrue(
            app.buttons["Support"].waitForExistence(timeout: 5) || app.links["Support"].waitForExistence(timeout: 5),
            "Settings > About should include Support link"
        )
        let fullDisclaimer = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "J&E Stats")
        ).firstMatch
        XCTAssertTrue(fullDisclaimer.waitForExistence(timeout: 5), "Settings > About should include J&E Stats disclaimer")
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
    func testDemoSettingsLinksAccessibleAtLargestText() throws {
        let app = launch(setup: "never", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(app.buttons["Set Up"].waitForExistence(timeout: 15))
        app.swipeUp()
        let tryDemo = app.buttons["Try a Demo"]
        XCTAssertTrue(tryDemo.waitForExistence(timeout: 5))
        tryDemo.tap()

        guard let settings = waitForElement(app, label: "Settings", timeout: 15) else {
            XCTFail("Settings entry point not visible in Demo")
            return
        }
        settings.tap()
        XCTAssertTrue(app.buttons["Set Up Reolens"].waitForExistence(timeout: 10))

        // Rotate to landscape so compact vertical height exercises scrolling + vertical link stacking.
        XCUIDevice.shared.orientation = .landscapeLeft
        defer {
            XCUIDevice.shared.orientation = .portrait
            let portrait = expectation(for: NSPredicate { _, _ in
                MainActor.assumeIsolated { app.frame.height > app.frame.width }
            }, evaluatedWith: nil)
            _ = XCTWaiter.wait(for: [portrait], timeout: 5)
        }
        let turned = expectation(for: NSPredicate { _, _ in
            MainActor.assumeIsolated { app.frame.width > app.frame.height }
        }, evaluatedWith: nil)
        wait(for: [turned], timeout: 10)

        let scroller = app.scrollViews.firstMatch
        for label in ["Privacy Policy", "Support"] {
            for _ in 0..<6 {
                let candidate = app.links[label].exists ? app.links[label].firstMatch : app.buttons[label].firstMatch
                if candidate.exists && candidate.isHittable && candidate.frame.maxY <= app.frame.maxY {
                    break
                }
                if scroller.exists {
                    scroller.swipeUp()
                } else {
                    app.swipeUp()
                }
            }
            let resolved = app.links[label].exists ? app.links[label].firstMatch : app.buttons[label].firstMatch
            XCTAssertTrue(resolved.waitForExistence(timeout: 5), "\(label) missing in Demo Settings at Accessibility XXXL landscape")
            XCTAssertTrue(resolved.isHittable, "\(label) not hittable in Demo Settings at Accessibility XXXL landscape")
            XCTAssertLessThanOrEqual(
                resolved.frame.maxY,
                app.frame.maxY,
                "\(label) clipped below screen bottom in Accessibility XXXL landscape (\(resolved.frame.maxY) > \(app.frame.maxY))"
            )
            XCTAssertGreaterThanOrEqual(
                resolved.frame.height,
                44.0,
                "\(label) tap target height (\(resolved.frame.height)pt) is below 44pt minimum"
            )
        }
    }

    @MainActor
    func testFollowTheActionShowsAllDemoRowsUnclipped() throws {
        let app = launch(setup: "never")
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad {
            XCUIDevice.shared.orientation = .landscapeLeft
            let landscape = expectation(for: NSPredicate { _, _ in
                MainActor.assumeIsolated { app.frame.width > app.frame.height }
            }, evaluatedWith: nil)
            wait(for: [landscape], timeout: 10)
        }
        XCTAssertTrue(app.buttons["Try a Demo"].waitForExistence(timeout: 15))
        app.buttons["Try a Demo"].tap()

        guard let activity = waitForElement(app, label: "Activity", timeout: 15) else {
            XCTFail("Activity entry point not visible in Demo")
            return
        }
        activity.tap()
        XCTAssertTrue(app.staticTexts["Person detected"].waitForExistence(timeout: 10))

        let followButton = app.buttons["Follow the Action"].firstMatch
        XCTAssertTrue(followButton.waitForExistence(timeout: 10))
        followButton.tap()
        XCTAssertTrue(app.navigationBars["Follow the Action"].waitForExistence(timeout: 10))

        for rowName in ["Front Door", "Driveway", "Backyard", "Garage"] {
            let row = app.buttons[rowName].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "Follow row '\(rowName)' missing")
            XCTAssertLessThanOrEqual(
                row.frame.maxY,
                app.frame.maxY,
                "Follow row '\(rowName)' is clipped below screen bottom (\(row.frame.maxY) > \(app.frame.maxY))"
            )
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
