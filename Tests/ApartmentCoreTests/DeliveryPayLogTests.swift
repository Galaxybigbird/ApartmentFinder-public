import XCTest
@testable import ApartmentCore

final class DeliveryPayLogTests: XCTestCase {
    private let header = "Barcode,Last Event,Last Event Time,Last GPS Location,Seq No,Address\n"

    private var fixedCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    func testInferDayKeyParsesCommonExportFilenamesAndFallsBackToToday() {
        let cal = fixedCalendar
        let fallback = DeliveryPayLog.date(fromDayKey: "2026-12-07", calendar: cal)!
        XCTAssertEqual(DeliveryPayLog.inferDayKey(from: "2026-12-06.csv", fallbackDate: fallback, calendar: cal), "2026-12-06")
        XCTAssertEqual(DeliveryPayLog.inferDayKey(from: "export/manifest_20261205.csv", fallbackDate: fallback, calendar: cal), "2026-12-05")
        XCTAssertEqual(DeliveryPayLog.inferDayKey(from: "route-12-04-2026.csv", fallbackDate: fallback, calendar: cal), "2026-12-04")
        XCTAssertEqual(DeliveryPayLog.inferDayKey(from: "stops_12_3_26.csv", fallbackDate: fallback, calendar: cal), "2026-12-03")
        XCTAssertEqual(DeliveryPayLog.inferDayKey(from: "today.csv", fallbackDate: fallback, calendar: cal), "2026-12-07")
    }

    func testMakeRecordCountsUniqueDeliveredStopsAndSupportsStatusToggleAndOverrides() throws {
        let cal = fixedCalendar
        let csv = header + """
        p1,Delivered,14:00,private,1,100 Fictional Way Apt 101
        p2,Delivered,14:00,private,1,100 Fictional Way Apt 101
        p3,Delivered,14:15,private,2,200 Fictional Way
        p4,CUSTOM_DROPPED,14:30,private,3,300 Fictional Way
        p5,Delivery Attempted,15:00,private,4,400 Fictional Way
        p6,Warehouse,05:00,private,5,500 Fictional Way
        """
        let doc = ManifestDocument(name: "2026-12-06.csv", result: try RouteCSV.parse(csv))
        var record = DeliveryPayLog.makeRecord(from: doc, calendar: cal)

        XCTAssertEqual(record.dayKey, "2026-12-06")
        XCTAssertEqual(record.deliveredStops, 2)
        XCTAssertEqual(record.deliveredPackages, 3)
        XCTAssertEqual(record.totalManifestStops, 5)
        XCTAssertEqual(record.notLoadedStops, 1)
        XCTAssertEqual(record.exceptionStops, 1)
        XCTAssertEqual(record.earnings(defaultRate: 1.75), 3.50, accuracy: 0.001)

        // Driver toggles the custom status to also count toward paid stops.
        var included = Set(record.statuses.filter(\.included).map(\.key))
        included.insert("custom_dropped")
        record.applyStatusInclusion(included)
        XCTAssertEqual(record.deliveredStops, 3)
        XCTAssertEqual(record.deliveredPackages, 4)
        XCTAssertEqual(record.earnings(defaultRate: 1.75), 5.25, accuracy: 0.001)

        // Manual stop override & custom rate override take precedence cleanly.
        record.manualStopOverride = 4
        record.ratePerStopOverride = 2.00
        XCTAssertEqual(record.effectiveDeliveredStops, 4)
        XCTAssertEqual(record.earnings(defaultRate: 1.75), 8.00, accuracy: 0.001)
    }

    func testSameDayReimportUpdatesWithoutDoubleCountingAndPreservesNotes() {
        let midDay = DeliveryDayRecord(
            dayKey: "2026-12-07",
            manifestName: "2026-12-07.csv",
            updatedAt: Date(timeIntervalSince1970: 1_000),
            deliveredStops: 65,
            deliveredPackages: 74,
            ratePerStopOverride: 1.80,
            notes: "Heavy apartments"
        )
        let endOfDay = DeliveryDayRecord(
            dayKey: "2026-12-07",
            manifestName: "2026-12-07-eod.csv",
            updatedAt: Date(timeIntervalSince1970: 2_000),
            deliveredStops: 142,
            deliveredPackages: 168
        )
        let updated = DeliveryPayLog.upserting([endOfDay], into: [midDay])
        XCTAssertEqual(updated.count, 1)
        XCTAssertEqual(updated[0].deliveredStops, 142)
        XCTAssertEqual(updated[0].deliveredPackages, 168)
        XCTAssertEqual(updated[0].notes, "Heavy apartments")
        XCTAssertEqual(updated[0].ratePerStopOverride, 1.80)
    }

    func testPayWeekSummariesAndChartsRespectWeekStartWeekday() {
        let cal = fixedCalendar
        // 2026-12-07 is a Monday.
        // Sunday-start week: Sun Dec 6 .. Sat Dec 12. Last week: Sun Nov 29 .. Sat Dec 5.
        // Monday-start week: Mon Dec 7 .. Sun Dec 13. Last week: Mon Nov 30 .. Sun Dec 6.
        let refDate = DeliveryPayLog.date(fromDayKey: "2026-12-07", calendar: cal)!
        let records = [
            DeliveryDayRecord(dayKey: "2026-12-07", manifestName: "mon.csv", deliveredStops: 100, deliveredPackages: 110),
            DeliveryDayRecord(dayKey: "2026-12-06", manifestName: "sun.csv", deliveredStops: 80, deliveredPackages: 90),
            DeliveryDayRecord(dayKey: "2026-12-05", manifestName: "sat.csv", deliveredStops: 90, deliveredPackages: 95),
            DeliveryDayRecord(dayKey: "2026-11-28", manifestName: "nov.csv", deliveredStops: 70, deliveredPackages: 75)
        ]

        let sunSettings = DeliveryPaySettings(ratePerStop: 1.50, weekStartWeekday: 1)
        let sunThisWeek = DeliveryPayLog.summarize(records: records, period: .thisWeek, settings: sunSettings, referenceDate: refDate, calendar: cal)
        XCTAssertEqual(sunThisWeek.dayCount, 2) // Dec 6 + Dec 7
        XCTAssertEqual(sunThisWeek.deliveredStops, 180)
        XCTAssertEqual(sunThisWeek.totalEarnings, 270.0, accuracy: 0.001)

        let sunLastWeek = DeliveryPayLog.summarize(records: records, period: .lastWeek, settings: sunSettings, referenceDate: refDate, calendar: cal)
        XCTAssertEqual(sunLastWeek.dayCount, 1) // Dec 5
        XCTAssertEqual(sunLastWeek.deliveredStops, 90)

        let monSettings = DeliveryPaySettings(ratePerStop: 2.00, weekStartWeekday: 2)
        let monThisWeek = DeliveryPayLog.summarize(records: records, period: .thisWeek, settings: monSettings, referenceDate: refDate, calendar: cal)
        XCTAssertEqual(monThisWeek.dayCount, 1) // Dec 7 only
        XCTAssertEqual(monThisWeek.deliveredStops, 100)
        XCTAssertEqual(monThisWeek.totalEarnings, 200.0, accuracy: 0.001)

        let monLastWeek = DeliveryPayLog.summarize(records: records, period: .lastWeek, settings: monSettings, referenceDate: refDate, calendar: cal)
        XCTAssertEqual(monLastWeek.dayCount, 2) // Dec 5 + Dec 6
        XCTAssertEqual(monLastWeek.deliveredStops, 170)

        let thisMonth = DeliveryPayLog.summarize(records: records, period: .thisMonth, settings: sunSettings, referenceDate: refDate, calendar: cal)
        XCTAssertEqual(thisMonth.dayCount, 3)
        XCTAssertEqual(thisMonth.deliveredStops, 270)

        let allTime = DeliveryPayLog.summarize(records: records, period: .allTime, settings: sunSettings, referenceDate: refDate, calendar: cal)
        XCTAssertEqual(allTime.dayCount, 4)
        XCTAssertEqual(allTime.deliveredStops, 340)

        let bars = DeliveryPayLog.weekBars(records: records, period: .thisWeek, settings: sunSettings, referenceDate: refDate, calendar: cal)
        XCTAssertEqual(bars.count, 7)
        XCTAssertEqual(bars[0].dayKey, "2026-12-06")
        XCTAssertEqual(bars[0].stops, 80)
        XCTAssertEqual(bars[1].dayKey, "2026-12-07")
        XCTAssertEqual(bars[1].stops, 100)
        XCTAssertTrue(bars[1].isToday)
    }

    func testPersonalBackupPersistsAndMergesDeliveryLogAndDecodesLegacyBackups() throws {
        var backup = PersonalBackup(
            deliveryLog: [
                DeliveryDayRecord(dayKey: "2026-12-07", manifestName: "2026-12-07.csv", updatedAt: Date(timeIntervalSince1970: 2_000), deliveredStops: 140, deliveredPackages: 162)
            ],
            paySettings: DeliveryPaySettings(ratePerStop: 1.75, weekStartWeekday: 2)
        )
        let roundTrip = try PersonalBackup.read(backup.data())
        XCTAssertEqual(roundTrip.deliveryLog, backup.deliveryLog)
        XCTAssertEqual(roundTrip.paySettings, backup.paySettings)

        // Legacy backup JSON without `deliveryLog` / `paySettings` decodes with clean defaults.
        let legacyJSON = #"{"schemaVersion":1,"createdAt":0,"places":[],"paths":[],"stops":[]}"#
        let decodedLegacy = try PersonalBackup.read(Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.deliveryLog.isEmpty)
        XCTAssertEqual(decodedLegacy.paySettings, DeliveryPaySettings(ratePerStop: 1.50, weekStartWeekday: 1))

        // Backup merge retains newest updatedAt per dayKey.
        let older = DeliveryDayRecord(dayKey: "2026-12-07", manifestName: "mid.csv", updatedAt: Date(timeIntervalSince1970: 1_000), deliveredStops: 50, deliveredPackages: 55)
        let otherDay = DeliveryDayRecord(dayKey: "2026-12-06", manifestName: "prev.csv", updatedAt: Date(timeIntervalSince1970: 1_500), deliveredStops: 120, deliveredPackages: 135)
        let merged = DeliveryPayLog.merged(current: backup.deliveryLog, incoming: [older, otherDay])
        XCTAssertEqual(merged.map(\.dayKey), ["2026-12-07", "2026-12-06"])
        XCTAssertEqual(merged[0].deliveredStops, 140)
        XCTAssertEqual(merged[1].deliveredStops, 120)

        // Replacing active manifest never wipes deliveryLog or paySettings.
        let freshDoc = ManifestDocument(name: "next-day.csv", result: try RouteCSV.parse("sequence,address,unit,notes\n1,100 Fictional Way,101,\n"))
        backup = try backup.replacingManifest(freshDoc)
        XCTAssertEqual(backup.deliveryLog.count, 1)
        XCTAssertEqual(backup.paySettings.ratePerStop, 1.75)
    }

    func testNextDayLoadedManifestCountsDistinctUnitsAndSupportsExtraRecipients() throws {
        let cal = fixedCalendar
        let nextDayMorning = DeliveryPayLog.date(fromDayKey: "2026-12-09", calendar: cal)!
        let csv = header + """
        p1,Loaded,08:00,private,44,100 Fictional Way Apt 4102
        p2,Loaded,08:00,private,44,100 Fictional Way Apt 4108
        p3,Loaded,08:01,private,12,500 Oak St
        p4,Loaded,08:01,private,12,500 Oak St
        p5,,,private,99,900 Unloaded Ln
        """
        let parsed = try RouteCSV.parse(csv)
        let doc = ManifestDocument(name: "OnTrac OnRoute_347367_manifest_2026-12-08.csv", result: parsed)
        var record = DeliveryPayLog.makeRecord(from: doc, fallbackDate: nextDayMorning, calendar: cal)

        // Infers yesterday's date from filename even when imported the next morning.
        XCTAssertEqual(record.dayKey, "2026-12-08")
        XCTAssertEqual(record.countSource, .loaded)
        // 44/4102 + 44/4108 + 12/500 Oak St = 3 loaded stops (99 unloaded excluded!).
        XCTAssertEqual(record.deliveredStops, 3)
        XCTAssertEqual(record.deliveredPackages, 4)
        XCTAssertEqual(record.notLoadedStops, 1)

        // Only 500 Oak St (2 pkgs at exact same address/unit) appears in multiPackageStops.
        let multi = try XCTUnwrap(record.multiPackageStops)
        XCTAssertEqual(multi.count, 1)
        XCTAssertEqual(multi[0].stopLabel, "12")
        XCTAssertEqual(multi[0].packageCount, 2)
        XCTAssertEqual(multi[0].maxExtraRecipients, 1)

        // Driver marks 2 different recipients at 500 Oak St (+1 stop -> 4 total paid stops).
        record.multiPackageStops?[0].extraRecipients = 1
        XCTAssertEqual(record.extraRecipientStops, 1)
        XCTAssertEqual(record.effectiveDeliveredStops, 4)
        XCTAssertEqual(record.earnings(defaultRate: 1.50), 6.00, accuracy: 0.001)

        // Re-importing the same day preserves the driver's +1 recipient selection!
        let freshAgain = DeliveryPayLog.makeRecord(from: doc, fallbackDate: nextDayMorning, calendar: cal)
        let upserted = DeliveryPayLog.upserting([freshAgain], into: [record])
        XCTAssertEqual(upserted.count, 1)
        XCTAssertEqual(upserted[0].extraRecipientStops, 1)
        XCTAssertEqual(upserted[0].effectiveDeliveredStops, 4)

        // Persists cleanly through PersonalBackup JSON round-trip.
        let backup = PersonalBackup(deliveryLog: upserted)
        let reloaded = try PersonalBackup.read(backup.data())
        XCTAssertEqual(reloaded.deliveryLog, upserted)
    }

    func testImportReportExcludedExceptionsDoNotInflateNotLoadedAndUpsertingPreservesGPSBadges() throws {
        let cal = fixedCalendar
        let csv = header + """
        p1,Loaded,08:00,private,1,500 Oak St
        p2,Loaded,08:00,private,1,500 Oak St
        p3,Delivery Attempted,09:00,private,2,600 Pine St
        """
        let doc = ManifestDocument(name: "2026-12-14.csv", result: try RouteCSV.parse(csv))
        let summary = ManifestEventSummary.summarize(doc.result.stops)
        let loadedOnlyKeys = Set(summary.groups.filter { $0.kind == .loaded }.map(\.key))
        let filtered = doc.filtered(by: loadedOnlyKeys)

        var record = DeliveryPayLog.makeRecord(
            fromStops: filtered.document.result.stops,
            manifestName: doc.name,
            importReport: filtered.report,
            calendar: cal
        )
        XCTAssertEqual(record.dayKey, "2026-12-14")
        XCTAssertEqual(record.countSource, .loaded)
        XCTAssertEqual(record.deliveredStops, 1)
        XCTAssertEqual(record.notLoadedStops, 0)
        XCTAssertEqual(record.exceptionStops, 1)
        XCTAssertEqual(record.statuses.count, 2)

        // GPS verification metadata on a pending review survives same-day re-import.
        XCTAssertEqual(record.multiPackageReviews?.count, 1)
        let visitTime = Date(timeIntervalSince1970: 1_797_264_000)
        record.multiPackageReviews?[0].gpsVerified = true
        record.multiPackageReviews?[0].gpsVerifiedAt = visitTime
        record.multiPackageReviews?[0].gpsDistanceM = 11.5

        let reimported = DeliveryPayLog.makeRecord(
            fromStops: filtered.document.result.stops,
            manifestName: doc.name,
            importReport: filtered.report,
            calendar: cal
        )
        let merged = DeliveryPayLog.upserting([reimported], into: [record])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].multiPackageReviews?.first?.gpsVerified, true)
        XCTAssertEqual(merged[0].multiPackageReviews?.first?.gpsVerifiedAt, visitTime)
        XCTAssertEqual(merged[0].multiPackageReviews?.first?.gpsDistanceM, 11.5)
    }
}
