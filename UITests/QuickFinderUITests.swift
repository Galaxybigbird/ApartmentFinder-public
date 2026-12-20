import XCTest

final class QuickFinderUITests: XCTestCase {
    private var app: XCUIApplication!
    private let pin66 = "tuscano-unit-county-2187653-2066"
    private let pin67 = "tuscano-unit-county-2187654-2067"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--test-store", UUID().uuidString, "--reset-test-inbox",
                               "--tuscano-manifest", "--synthetic-map-location"]
        app.launch()
        XCTAssertTrue(app.buttons["apartments.finder"].waitForExistence(timeout: 30))
    }

    override func tearDown() {
        if (testRun?.totalFailureCount ?? 0) > 0 { capture("Failure") }
        app.terminate()
        super.tearDown()
    }

    private func capture(_ title: String) {
        let screen = app.screenshot()
        if ProcessInfo.processInfo.environment["QUICK_FINDER_SCREENSHOTS"] == "1" {
            let folder = URL(fileURLWithPath: "/tmp/quick-finder-screens", isDirectory: true)
            let name = title == "Failure" ? "Failure-" + UUID().uuidString : title
            try? screen.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
        }
        let attachment = XCTAttachment(screenshot: screen)
        attachment.name = "QuickFinder-" + title
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertTrue(element.isHittable, file: file, line: line)
        element.tap()
    }

    private func open() {
        tap(app.buttons["apartments.finder"])
        let field = app.textFields["finder.quick.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertFalse(app.maps.firstMatch.exists)
        XCTAssertFalse(app.buttons["finder.addPin"].exists)
        XCTAssertFalse(app.textFields["finder.building"].exists)
        XCTAssertTrue(app.textFields["finder.quick.unit"].isHittable)
        XCTAssertTrue(field.value as? String != "9314 W Russell Rd")
    }

    private func assertPin(_ id: String, unit: String, sequence: Int = 1) {
        let title = app.staticTexts["finder.pin.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(title.label.contains(unit), title.label)
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 8))
        let pin = app.buttons["mini.pin.\(sequence).\(id)"]
        XCTAssertTrue(pin.waitForExistence(timeout: 10))
        let onMap = NSPredicate { _, _ in
            let frame = pin.frame
            return !frame.isEmpty && map.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        let found = expectation(for: onMap, evaluatedWith: pin)
        wait(for: [found], timeout: 8)
        XCTAssertTrue(app.staticTexts["finder.pin.evidence"].exists)
    }

    func testShorthandSearchShowsPinWithoutImportingOrEditing() {
        open()
        let field = app.textFields["finder.quick.address"]
        capture("Search")
        field.typeText("Tuscano 2066")
        let row = app.buttons["finder.quick.result." + pin66]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.isHittable)
        capture("Results")
        tap(app.buttons["finder.quick.search"])
        assertPin(pin66, unit: "2066")
        capture("Pin")
        tap(app.buttons["finder.pin.done"])
        XCTAssertTrue(app.buttons["apartments.finder"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["apartment.tuscano"].exists)
        open()
        let recent = app.buttons["finder.recent." + pin66]
        tap(recent)
        assertPin(pin66, unit: "2066")
        tap(app.buttons["finder.pin.done"])
        open()
        tap(app.buttons["finder.clearHistory"])
        XCTAssertTrue(recent.waitForNonExistence(timeout: 5))
    }

    func testPropertyFirstThenAddAnotherUnitWithoutChangingManifest() {
        open()
        app.textFields["finder.quick.address"].typeText("Tusc")
        tap(app.buttons["finder.site.tuscano"])
        app.textFields["finder.quick.unit"].typeText("2066")
        tap(app.buttons["finder.quick.result." + pin66])
        assertPin(pin66, unit: "2066")
        tap(app.buttons["finder.pin.addUnit"])
        let unit = app.textFields["finder.quick.unit"]
        XCTAssertTrue(unit.waitForExistence(timeout: 6))
        unit.tap()
        unit.typeText("2067")
        tap(app.buttons["finder.quick.result." + pin67])
        assertPin(pin67, unit: "2067", sequence: 2)
        let left = app.buttons["mini.pin.1." + pin66]
        let right = app.buttons["mini.pin.2." + pin67]
        XCTAssertTrue(left.exists && right.exists)
        // These adjacent pins projected almost on top of each other. Only the
        // label may move away from the geographically fixed anchor.
        let separated = NSPredicate { _, _ in
            let a = left.frame, b = right.frame
            return abs(a.midX - b.midX) >= min(a.width, b.width) * 0.72 || abs(a.midY - b.midY) >= 36
        }
        wait(for: [expectation(for: separated, evaluatedWith: left)], timeout: 6)
        tap(app.buttons["finder.pin.unit." + pin66])
        assertPin(pin66, unit: "2066")
        capture("MiniRoute")
        tap(app.buttons["finder.pin.options"])
        tap(app.buttons["finder.pin.remove"])
        XCTAssertTrue(left.waitForNonExistence(timeout: 6))
        assertPin(pin67, unit: "2067")
        XCTAssertFalse(app.buttons["finder.pin.unit." + pin66].exists)
        tap(app.buttons["finder.pin.done"])
        XCTAssertTrue(app.buttons["apartments.finder"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["apartment.tuscano"].exists)
    }

    func testMissingAndConflictingUnitsDoNotLeaveAStaleResult() {
        open()
        let address = app.textFields["finder.quick.address"]
        address.typeText("7255 W Sunset Rd Apt 2066")
        let row = app.buttons["finder.quick.result." + pin66]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let unit = app.textFields["finder.quick.unit"]
        unit.tap()
        unit.typeText("9999")
        XCTAssertTrue(app.staticTexts["Two different units"].waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)
        tap(app.buttons["finder.quick.search"])
        XCTAssertFalse(app.maps.firstMatch.exists)
        tap(app.buttons["finder.clearAddress"])
        address.typeText("Tuscano")
        XCTAssertTrue(app.staticTexts["Unit 9999 not found"].waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)
        tap(app.buttons["finder.clearUnit"])
        unit.typeText("2066")
        tap(row)
        assertPin(pin66, unit: "2066")
    }

    func testOpenActualMiniRouteAtRequestedStopInsteadOfNext() {
        tap(app.buttons["test.mixed"])
        tap(app.buttons["manifest.import"])
        XCTAssertTrue(app.buttons["apartment.tuscano"].waitForExistence(timeout: 12))
        open()
        app.textFields["finder.quick.address"].typeText("Tuscano 2137")
        tap(app.buttons["finder.quick.search"])
        let route = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "finder.pin.route.")).firstMatch
        tap(route)
        let delivery = app.buttons["mini.delivered"]
        XCTAssertTrue(delivery.waitForExistence(timeout: 10))
        XCTAssertTrue(delivery.label.contains("2137"), delivery.label)
        XCTAssertTrue(app.buttons["mini.pin.2." + pin66].exists)
        capture("ActiveStop")
    }

    func testMapToolsRemainReachable() {
        open()
        tap(app.buttons["finder.more"])
        tap(app.buttons["finder.tools"])
        XCTAssertTrue(app.buttons["finder.community"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.textFields["finder.building"].exists)
        XCTAssertTrue(app.textFields["finder.address"].exists)
        XCTAssertFalse(app.textFields["finder.quick.address"].exists)
        XCTAssertFalse(app.textFields["finder.quick.unit"].exists)
        XCTAssertFalse(app.buttons["finder.quick.search"].exists)
        tap(app.buttons["finder.tools.close"])
        XCTAssertTrue(app.buttons["finder.quick.search"].waitForExistence(timeout: 5))
    }
}
