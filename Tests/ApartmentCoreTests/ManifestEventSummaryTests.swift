import XCTest
@testable import ApartmentCore

final class ManifestEventSummaryTests: XCTestCase {
    private let header = "Barcode,Last Event,Last Event Time,Last GPS Location,Seq No,Address\n"

    func testEventKindClassificationPrecedenceAndEdgeCases() {
        for loaded in ["Out for Delivery", "OFD", "Loaded", "Van Scan", "On Vehicle", "Picked Up", "Dispatched", "In Transit"] {
            XCTAssertEqual(ManifestEventKind.classify(loaded), .loaded, loaded)
        }
        for delivered in ["Delivered", "Delivered - Front Door", "POD", "DEL", "Left at Porch", "Completed"] {
            XCTAssertEqual(ManifestEventKind.classify(delivered), .delivered, delivered)
        }
        for notLoaded in [nil, "", "   ", "Warehouse", "At Facility", "Not Loaded", "Unloaded", "Manifested", "Sorted", "Pending", "Not Scanned"] {
            XCTAssertEqual(ManifestEventKind.classify(notLoaded), .notLoaded, notLoaded ?? "<nil>")
        }
        for exception in ["Unable to Deliver", "Delivery Attempted", "Not Delivered", "Refused", "Returned to Facility", "Exception", "Business Closed", "RTS"] {
            XCTAssertEqual(ManifestEventKind.classify(exception), .exception, exception)
        }
        XCTAssertEqual(ManifestEventKind.classify("CUSTOM_SCAN_42"), .other)
    }

    func testMorningVanExportExcludesUnloadedByDefaultAndCountsUniqueStops() throws {
        let csv = header + """
        pkg1,Out for Delivery,08:01,private,1,100 Fictional Way Apt 101
        pkg2,Out for Delivery,08:02,private,2,100 Fictional Way Apt 102
        pkg3,Out for Delivery,08:02,private,2,100 Fictional Way Apt 102
        pkg4,Warehouse,05:15,private,3,200 Fictional Way
        pkg5,, ,private,4,300 Fictional Way
        """
        let parsed = try RouteCSV.parse(csv)
        XCTAssertTrue(parsed.canImport)
        XCTAssertEqual(parsed.stops.count, 5)
        XCTAssertEqual(parsed.stops.map(\.lastEvent), ["Out for Delivery", "Out for Delivery", "Out for Delivery", "Warehouse", nil])
        XCTAssertTrue(parsed.stops.allSatisfy { !$0.completed && $0.notes.isEmpty })

        let summary = ManifestEventSummary.summarize(parsed.stops)
        XCTAssertTrue(summary.hasEventData)
        XCTAssertTrue(summary.hasMultipleStatuses)
        XCTAssertEqual(summary.totalUniqueStops, 4)
        XCTAssertEqual(summary.totalPackages, 5)
        XCTAssertEqual(summary.loadedUniqueStops, 2)
        XCTAssertEqual(summary.loadedPackages, 3)
        XCTAssertEqual(summary.notLoadedUniqueStops, 2)
        XCTAssertEqual(summary.notLoadedPackages, 2)

        // Morning default excludes unloaded/blank statuses automatically.
        let doc = ManifestDocument(name: "morning.csv", result: parsed)
        let filtered = doc.filtered(by: summary.defaultSelectedKeys)
        XCTAssertEqual(filtered.document.result.stops.count, 3)
        XCTAssertEqual(filtered.report.totalManifestStops, 4)
        XCTAssertEqual(filtered.report.totalManifestPackages, 5)
        XCTAssertEqual(filtered.report.importedStops, 2)
        XCTAssertEqual(filtered.report.importedPackages, 3)
        XCTAssertEqual(filtered.report.excludedStops, 2)
        XCTAssertEqual(filtered.report.excludedPackages, 2)
        XCTAssertEqual(filtered.report.importedStops + filtered.report.excludedStops, filtered.report.totalManifestStops)
        XCTAssertEqual(filtered.report.importedPackages + filtered.report.excludedPackages, filtered.report.totalManifestPackages)
    }

    func testPartialStopExclusionPreservesStopAndPackageAccounting() throws {
        // Stop 44 Apt 4102 has 2 packages (1 loaded, 1 warehouse -> same door).
        // Stop 44 Apt 4108 shares Seq No 44 at a DIFFERENT unit -> counts as its own distinct stop!
        let csv = header + """
        pkg1,Loaded,08:00,private,44,100 Fictional Way Apt 4102
        pkg2,Warehouse,05:00,private,44,100 Fictional Way Apt 4102
        pkg3,Loaded,08:01,private,44,100 Fictional Way Apt 4108
        pkg4,Warehouse,05:00,private,45,200 Fictional Way
        """
        let parsed = try RouteCSV.parse(csv)
        let summary = ManifestEventSummary.summarize(parsed.stops)
        XCTAssertEqual(summary.totalUniqueStops, 3) // 44/4102, 44/4108, 45/200
        XCTAssertEqual(summary.loadedUniqueStops, 2) // 44/4102 + 44/4108
        let doc = ManifestDocument(name: "partial.csv", result: parsed)
        let filtered = doc.filtered(by: summary.defaultSelectedKeys)
        XCTAssertEqual(filtered.report.totalManifestStops, 3)
        XCTAssertEqual(filtered.report.importedStops, 2)
        XCTAssertEqual(filtered.report.excludedStops, 1) // Stop 45 only; 44/4102 is still on route
        XCTAssertEqual(filtered.report.importedPackages, 2)
        XCTAssertEqual(filtered.report.excludedPackages, 2)
    }

    func testEndOfDayExportCountsDeliveredAndMarksDeliveredCompleteOnReplace() throws {
        let csv = header + """
        pkg1,Delivered,14:10,private,1,100 Fictional Way Apt 101
        pkg2,Delivered,14:10,private,1,100 Fictional Way Apt 101
        pkg3,Delivered,14:25,private,2,200 Fictional Way
        pkg4,Delivery Attempted,15:00,private,3,300 Fictional Way
        pkg5,Not Loaded,06:00,private,4,400 Fictional Way
        """
        let parsed = try RouteCSV.parse(csv)
        let summary = ManifestEventSummary.summarize(parsed.stops)
        XCTAssertEqual(summary.deliveredUniqueStops, 2)
        XCTAssertEqual(summary.deliveredPackages, 3)
        XCTAssertEqual(summary.exceptionUniqueStops, 1)
        XCTAssertEqual(summary.notLoadedUniqueStops, 1)

        let doc = ManifestDocument(name: "eod.csv", result: parsed)
        let filtered = doc.filtered(by: summary.defaultSelectedKeys)
        let backup = try PersonalBackup().replacingManifest(
            filtered.document,
            preserveDeliveredCompletion: true,
            report: filtered.report
        )

        XCTAssertEqual(backup.stops.count, 4) // 3 delivered pkgs + 1 attempted pkg; 1 not-loaded excluded
        XCTAssertEqual(backup.stops.filter(\.completed).count, 3)
        XCTAssertEqual(backup.stops.filter { !$0.completed }.count, 1)
        XCTAssertEqual(backup.activeManifest?.importReport?.deliveredStops, 2)
        XCTAssertEqual(backup.activeManifest?.importReport?.deliveredPackages, 3)
        XCTAssertEqual(backup.activeManifest?.importReport?.excludedStops, 1)

        // Verify PersonalBackup JSON round-trip preserves lastEvent and importReport.
        let reloaded = try PersonalBackup.read(backup.data())
        XCTAssertEqual(reloaded.activeManifest?.importReport, filtered.report)
        XCTAssertEqual(reloaded.stops.map(\.lastEvent), backup.stops.map(\.lastEvent))
        XCTAssertEqual(reloaded.stops.map(\.completed), backup.stops.map(\.completed))
    }

    func testBlankLastEventsAndLegacyBackupDecodeCleanly() throws {
        let csv = header + ",,,,1,100 Fictional Way\n,,,,2,200 Fictional Way\n"
        let parsed = try RouteCSV.parse(csv)
        let summary = ManifestEventSummary.summarize(parsed.stops)
        XCTAssertFalse(summary.hasEventData)
        XCTAssertEqual(summary.defaultSelectedKeys, Set([""]))
        XCTAssertEqual(summary.applySelection(summary.defaultSelectedKeys, to: parsed.stops).stops.count, 2)

        // Legacy JSON without `lastEvent` or `importReport` still decodes cleanly.
        let legacyStopJSON = #"{"id":"s1","sequence":1,"address":"100 Fictional Way","unit":"","notes":"","completed":false}"#
        let decodedStop = try JSONDecoder().decode(DeliveryStop.self, from: Data(legacyStopJSON.utf8))
        XCTAssertNil(decodedStop.lastEvent)

        let legacyManifestJSON = #"{"id":"m1","name":"old.csv","sharedThrough":0}"#
        let decodedManifest = try JSONDecoder().decode(ActiveManifest.self, from: Data(legacyManifestJSON.utf8))
        XCTAssertNil(decodedManifest.importReport)
    }
}
