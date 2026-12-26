import UIKit
import XCTest

/// Captures App Store screenshots of Demo Home on iPhone (6.9") and iPad (13" landscape).
///
/// Skipped during regular CI runs unless `REOLENS_CAPTURE_STORE_SHOTS=1` is set
/// (via `TEST_RUNNER_REOLENS_CAPTURE_STORE_SHOTS=1` in `Scripts/ios-store-shots.sh`).
final class StoreShotsTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["REOLENS_CAPTURE_STORE_SHOTS"] == "1",
            "Run via Scripts/ios-store-shots.sh"
        )
    }

    @MainActor
    func testCaptureStoreScreenshots() throws {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let app = XCUIApplication()
        app.launchArguments += [
            "-ReolensUITestMode", "1",
            "-com.reolens.setupProgress", "never",
            "-ReolensHideDemoBar", "1"
        ]
        app.launch()

        if isPad {
            XCUIDevice.shared.orientation = .landscapeLeft
            let landscape = expectation(for: NSPredicate { _, _ in
                MainActor.assumeIsolated { app.frame.width > app.frame.height }
            }, evaluatedWith: nil)
            wait(for: [landscape], timeout: 10)
        } else {
            XCUIDevice.shared.orientation = .portrait
        }

        XCTAssertTrue(app.buttons["Try a Demo"].waitForExistence(timeout: 15))
        app.buttons["Try a Demo"].tap()

        let frontDoor = app.buttons["Front Door"].firstMatch
        XCTAssertTrue(frontDoor.waitForExistence(timeout: 15), "Demo Home Live grid did not appear")
        waitForSpinnersToClear(in: app, timeout: 15)
        Thread.sleep(forTimeInterval: 1.5)

        if isPad {
            capture("01-ipad-live")

            // Open Driveway camera in the detail pane.
            let driveway = app.buttons["Driveway"].firstMatch
            XCTAssertTrue(driveway.waitForExistence(timeout: 10))
            driveway.tap()
            XCTAssertTrue(app.navigationBars["Driveway"].waitForExistence(timeout: 10))
            waitForSpinnersToClear(in: app, timeout: 15)
            Thread.sleep(forTimeInterval: 1.5)
            capture("02-ipad-camera")

            // Activity feed.
            tapSection(app, named: "Activity")
            XCTAssertTrue(app.staticTexts["Person detected"].waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 1.5)
            capture("03-ipad-activity")

            // Follow the Action from the recent multi-camera walk in Activity.
            let followFromActivity = app.buttons["Follow the Action"].firstMatch
            XCTAssertTrue(followFromActivity.waitForExistence(timeout: 10))
            followFromActivity.tap()
            XCTAssertTrue(app.navigationBars["Follow the Action"].waitForExistence(timeout: 10))
            waitForSpinnersToClear(in: app, timeout: 10)
            Thread.sleep(forTimeInterval: 2.0)
            capture("04-ipad-follow")
        } else {
            capture("01-iphone-live")

            // Tap Driveway tile to open single-camera detail view.
            let driveway = app.buttons["Driveway"].firstMatch
            XCTAssertTrue(driveway.waitForExistence(timeout: 10))
            driveway.tap()
            XCTAssertTrue(app.navigationBars["Driveway"].waitForExistence(timeout: 10))
            waitForSpinnersToClear(in: app, timeout: 15)
            Thread.sleep(forTimeInterval: 1.5)
            capture("02-iphone-camera")

            // Activity feed.
            XCTAssertTrue(app.tabBars.buttons["Activity"].waitForExistence(timeout: 5))
            app.tabBars.buttons["Activity"].tap()
            XCTAssertTrue(app.staticTexts["Person detected"].waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 1.5)
            capture("03-iphone-activity")

            // Follow the Action from the recent multi-camera walk in Activity.
            let followFromActivity = app.buttons["Follow the Action"].firstMatch
            XCTAssertTrue(followFromActivity.waitForExistence(timeout: 10))
            followFromActivity.tap()
            XCTAssertTrue(app.navigationBars["Follow the Action"].waitForExistence(timeout: 10))
            waitForSpinnersToClear(in: app, timeout: 10)
            Thread.sleep(forTimeInterval: 2.0)
            capture("05-iphone-follow")
            app.buttons["Close"].firstMatch.tap()

            // Recordings day view.
            app.tabBars.buttons["Recordings"].tap()
            XCTAssertTrue(app.buttons["Follow the Action"].firstMatch.waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 1.5)
            capture("04-iphone-recordings")
        }
    }

    @MainActor
    private func waitForSpinnersToClear(in app: XCUIApplication, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.activityIndicators.count == 0 {
                return
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    @MainActor
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func tapSection(_ app: XCUIApplication, named label: String) {
        let candidates: [XCUIElement] = [
            app.tabBars.buttons[label],
            app.buttons[label],
            app.staticTexts[label]
        ]
        for candidate in candidates where candidate.waitForExistence(timeout: 5) {
            candidate.tap()
            return
        }
        XCTFail("Could not locate navigation section '\(label)'")
    }
}
