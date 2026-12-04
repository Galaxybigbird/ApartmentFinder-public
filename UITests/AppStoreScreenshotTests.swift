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

        // 3. Active satellite mini-route map at 2one5
        startBtn.tap()
        XCTAssertTrue(app.buttons["mini.delivered"].waitForExistence(timeout: 10))
        sleep(5) // allow MapKit hybrid satellite tiles & annotations to finish rendering
        try snap("03-active-mini-route-map.png")

        // 4. Finder tab with 2one5 map
        app.tabBars.buttons["Finder"].tap()
        let pickerBtn = app.buttons["finder.community"]
        XCTAssertTrue(pickerBtn.waitForExistence(timeout: 10))
        pickerBtn.tap()

        // 5. Community picker sheet
        let searchField = app.textFields["communityPicker.search"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 10))
        sleep(1)
        try snap("05-community-picker.png")

        searchField.tap()
        searchField.typeText("2one5")
        let targetRow = app.buttons["finder.community.2one5"]
        XCTAssertTrue(targetRow.waitForExistence(timeout: 10))
        targetRow.tap()

        XCTAssertTrue(app.otherElements["finder.map"].waitForExistence(timeout: 10) || app.buttons["finder.search"].waitForExistence(timeout: 10))
        // Switch Local map toggle off to showcase satellite pins if visible, or capture clean offline/online map
        sleep(3)
        try snap("04-finder-community.png")
    }
}
