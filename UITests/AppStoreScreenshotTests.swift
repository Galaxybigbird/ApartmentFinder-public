import XCTest

final class AppStoreScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["CAPTURE_APPSTORE_SCREENSHOTS"] == "1",
            "App Store screenshot capture runs only when CAPTURE_APPSTORE_SCREENSHOTS=1."
        )
        continueAfterFailure = false
    }

    func testCaptureAppStoreScreenshots() throws {
        let outDir = ProcessInfo.processInfo.environment["APPSTORE_SCREENSHOT_DIR"] ?? "/tmp/appstore-screenshots"
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        func snap(_ name: String) throws {
            let shot = XCUIScreen.main.screenshot()
            let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
            try shot.pngRepresentation.write(to: url)
            let att = XCTAttachment(screenshot: shot)
            att.name = name
            att.lifetime = .keepAlways
            add(att)
        }

        let app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Location Permission") { alert in
            for label in ["Allow While Using App", "Allow Once", "Allow"] {
                if alert.buttons[label].exists {
                    alert.buttons[label].tap()
                    return true
                }
            }
            return false
        }
        app.launch()
        XCTAssertTrue(app.buttons["apartments.import"].waitForExistence(timeout: 30))

        // Wait briefly for any initial catalog sync to settle if running online
        let loadSample = app.buttons["apartments.loadSample"]
        XCTAssertTrue(loadSample.waitForExistence(timeout: 15))
        loadSample.tap()

        // 1. Apartments route list (2one5, ARCA Apartments, Evora)
        let firstApt = app.buttons["apartment.2one5"]
        XCTAssertTrue(firstApt.waitForExistence(timeout: 15))
        sleep(2)
        try snap("01-apartments-route.png")

        // 2. Mini-route overview for 2one5
        firstApt.tap()
        let startBtn = app.buttons["mini.start"]
        XCTAssertTrue(startBtn.waitForExistence(timeout: 10))
        sleep(1)
        try snap("02-mini-route-overview.png")

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func dismissSystemAlerts(timeout: TimeInterval = 3) {
            let deadline = Date().addingTimeInterval(timeout)
            repeat {
                let alert = springboard.alerts.firstMatch
                if alert.exists {
                    for label in ["Allow While Using App", "Allow Once", "Allow", "OK"] {
                        let btn = alert.buttons[label]
                        if btn.exists {
                            btn.tap()
                            sleep(1)
                            break
                        }
                    }
                } else {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
                }
            } while Date() < deadline
        }

        // 3. Active satellite mini-route map at 2one5
        startBtn.tap()
        dismissSystemAlerts(timeout: 4)
        XCTAssertTrue(app.buttons["mini.delivered"].waitForExistence(timeout: 10))
        dismissSystemAlerts(timeout: 2)
        sleep(5) // allow MapKit hybrid satellite tiles & annotations to finish rendering
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "Unexpected system alert visible during screenshot 03")
        try snap("03-active-mini-route-map.png")

        // Show the live property list and the unit pin from the production search sheet.
        let finder = app.buttons["apartments.finder"]
        XCTAssertTrue(finder.waitForExistence(timeout: 10))
        finder.tap()
        let searchField = app.textFields["finder.quick.address"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 10))
        searchField.typeText("2one5")
        let site = app.buttons["finder.site.2one5"]
        XCTAssertTrue(site.waitForExistence(timeout: 10))
        try snap("05-community-picker.png")
        site.tap()
        let unit = app.textFields["finder.quick.unit"]
        XCTAssertTrue(unit.waitForExistence(timeout: 10))
        unit.typeText("1011")
        app.buttons["finder.quick.search"].tap()
        XCTAssertTrue(app.staticTexts["finder.pin.title"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.maps.firstMatch.waitForExistence(timeout: 10))
        sleep(3) // Allow satellite tiles to render for the store screenshot.
        try snap("04-finder-community.png")
    }
}
