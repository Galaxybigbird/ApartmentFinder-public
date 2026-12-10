import XCTest
@testable import ApartmentCore

final class ShiftStopVerifierTests: XCTestCase {
    private let baseHeader = "Barcode,Last Event,Last Event Time,Last GPS Location,Seq No,Address\n"

    func testExpandedCSVExtractsRecipientNamesBarcodesTimesAndStripsWarehouseGPS() throws {
        let header = "Barcode,Last Event,Last Event Time,Last GPS Location,Seq No,Address,Recipient Name\n"
        // 6 distinct houses share one warehouse GPS point (36.0500, -115.2000) -> must be stripped!
        // 1 house has its own distinct delivery GPS point (36.1200, -115.2800) -> kept!
        let csv = header + """
        TRK0001,Loaded,07:10:00,"36.0500, -115.2000",1,100 Alpha St,Alice Adams
        TRK0002,Loaded,07:10:05,"36.0501, -115.2001",2,200 Beta St,Bob Brown
        TRK0003,Loaded,07:10:10,"36.0500, -115.2000",3,300 Gamma St,Cara Cruz
        TRK0004,Loaded,07:10:15,"36.0500, -115.2000",4,400 Delta St,Dan Diaz
        TRK0005,Loaded,07:10:20,"36.0500, -115.2000",5,500 Echo St,Eva Evans
        TRK0006,Loaded,07:10:25,"36.0500, -115.2000",6,600 Foxtrot St,Frank Fox
        TRK0007,Delivered,14:22:11,"36.1200, -115.2800",7,700 Golf St,Grace Green
        """
        let parsed = try RouteCSV.parse(csv)
        XCTAssertTrue(parsed.canImport)
        XCTAssertEqual(parsed.stops.count, 7)
        XCTAssertEqual(parsed.stops[0].recipientName, "Alice Adams")
        XCTAssertEqual(parsed.stops[0].packageCode, "TRK0001")
        XCTAssertEqual(parsed.stops[0].lastEventTime, "07:10:00")
        XCTAssertNil(parsed.stops[0].manifestCoordinate, "Duplicated warehouse GPS must be stripped")
        XCTAssertEqual(parsed.stops[6].manifestCoordinate, Coordinate(latitude: 36.1200, longitude: -115.2800))

        // Embedded recipient name in multi-line or ATTN address cell also extracts cleanly.
        let embeddedCSV = baseHeader + """
        TRK9001,Loaded,08:00,private,1,"Jane Doe\n742 Evergreen Ter\nLas Vegas NV 89113"
        TRK9002,Loaded,08:01,private,2,"ATTN: John Smith, 742 Evergreen Ter, Las Vegas NV 89113"
        """
        let embedded = try RouteCSV.parse(embeddedCSV)
        XCTAssertTrue(embedded.canImport)
        XCTAssertEqual(embedded.stops[0].recipientName, "Jane Doe")
        XCTAssertEqual(embedded.stops[1].recipientName, "John Smith")
        XCTAssertEqual(LocalSearch.addressKey(embedded.stops[0].address), LocalSearch.addressKey(embedded.stops[1].address))
    }

    func testBackgroundGPSRejectsDriveByAndVerifiesDwellQuickDropAndRetroactiveGeocoding() throws {
        let csv = baseHeader + """
        P1,Loaded,07:00,,1,100 DriveBy Ln
        P2,Loaded,07:01,,2,200 Dwell Way
        P3,Loaded,07:02,,3,300 QuickDrop Ct
        P4,Loaded,07:03,,4,400 Retroactive Ave
        """
        let parsed = try RouteCSV.parse(csv)
        let plan = ApartmentRoutePlan.make(stops: parsed.stops, communities: [])
        var session = ShiftTrackingSession.make(manifestID: "shift-1", manifestName: "2026-12-10.csv", stops: parsed.stops, apartmentPlan: plan)

        let driveByCoord = Coordinate(latitude: 36.0700, longitude: -115.2600)
        let dwellCoord = Coordinate(latitude: 36.0750, longitude: -115.2600)
        let quickCoord = Coordinate(latitude: 36.0800, longitude: -115.2600)
        let retroCoord = Coordinate(latitude: 36.0850, longitude: -115.2600)

        _ = session.assignCoordinate(driveByCoord, precision: .houseAddress, forStopIDs: [session.stops[0].id])
        _ = session.assignCoordinate(dwellCoord, precision: .houseAddress, forStopIDs: [session.stops[1].id])
        _ = session.assignCoordinate(quickCoord, precision: .houseAddress, forStopIDs: [session.stops[2].id])
        // Deliberately leave stop[3] (Retroactive Ave) WITHOUT a coordinate yet!

        let t0 = Date(timeIntervalSince1970: 1_765_360_000)

        // 1. Drive past stop 1 at 15 m/s (~34 mph) -> must NOT verify!
        XCTAssertTrue(session.processLocationSample(.init(coordinate: driveByCoord, accuracy: 8, speed: 15, timestamp: t0)).isEmpty)
        XCTAssertTrue(session.processLocationSample(.init(coordinate: driveByCoord, accuracy: 8, speed: 15, timestamp: t0.addingTimeInterval(3))).isEmpty)
        XCTAssertEqual(session.stops[0].verification, .unverified)

        // 2. Poor GPS accuracy (50m) at stop 2 -> must NOT verify!
        XCTAssertTrue(session.processLocationSample(.init(coordinate: dwellCoord, accuracy: 50, speed: 0, timestamp: t0.addingTimeInterval(20))).isEmpty)
        XCTAssertEqual(session.stops[1].verification, .unverified)

        // 3. Normal slow dwell at stop 2 (~25m away, 13s, speed -1 unknown -> inferred stationary) -> VERIFIED!
        let nearDwell = Coordinate(latitude: 36.0752, longitude: -115.2600) // ~22 m north
        _ = session.processLocationSample(.init(coordinate: nearDwell, accuracy: 8, speed: -1, timestamp: t0.addingTimeInterval(30)))
        let hit2 = session.processLocationSample(.init(coordinate: nearDwell, accuracy: 8, speed: -1, timestamp: t0.addingTimeInterval(43)))
        XCTAssertEqual(hit2, [session.stops[1].id])
        XCTAssertEqual(session.stops[1].verification, .gpsVerified)

        // 4. Fast doorstep drop at stop 3 (~10m away, 1.2 m/s walking, 5s, accuracy 10m) -> VERIFIED!
        let doorstep = Coordinate(latitude: 36.08008, longitude: -115.2600) // ~9 m
        _ = session.processLocationSample(.init(coordinate: doorstep, accuracy: 10, speed: 1.2, timestamp: t0.addingTimeInterval(100)))
        let hit3 = session.processLocationSample(.init(coordinate: doorstep, accuracy: 10, speed: 0.5, timestamp: t0.addingTimeInterval(105)))
        XCTAssertEqual(hit3, [session.stops[2].id])
        XCTAssertEqual(session.stops[2].verification, .gpsVerified)

        // 5. Visit stop 4 BEFORE geocoder resolves its coordinate, then drive away.
        _ = session.processLocationSample(.init(coordinate: retroCoord, accuracy: 7, speed: 0.4, timestamp: t0.addingTimeInterval(200)))
        _ = session.processLocationSample(.init(coordinate: retroCoord, accuracy: 7, speed: 0.1, timestamp: t0.addingTimeInterval(215)))
        // Drive away fast so breadcrumb commits.
        _ = session.processLocationSample(.init(coordinate: Coordinate(latitude: 36.0950, longitude: -115.2600), accuracy: 8, speed: 14, timestamp: t0.addingTimeInterval(240)))
        XCTAssertEqual(session.stops[3].verification, .unverified)

        // Geocoder resolves stop 4 two minutes later -> retroactive breadcrumb match verifies it immediately!
        let retroHits = session.assignCoordinate(retroCoord, precision: .houseAddress, forStopIDs: [session.stops[3].id])
        XCTAssertEqual(retroHits, [session.stops[3].id])
        XCTAssertEqual(session.stops[3].verification, .gpsVerified)

        let stats = session.accounting
        XCTAssertEqual(stats.gpsVerifiedStops, 3)
        XCTAssertEqual(stats.verifiedPaidStops, 3)
        XCTAssertEqual(stats.unverifiedStops, 1) // Stop 1 drive-by still unverified
    }

    func testNonApartmentMultiPackageReviewExcludesApartmentsAndTracksPaidVsUnpaidWithoutDoubleCounting() throws {
        let header = "Barcode,Last Event,Last Event Time,Last GPS Location,Seq No,Address,Recipient Name\n"
        let apartmentCommunity = Community(
            id: "test-apts",
            name: "Test Apartments",
            address: "7960 Rafael Rivera Way",
            zip: "89113",
            aliases: [],
            sourceIDs: [],
            researchStatus: "test",
            gapNotes: [],
            latitude: 36.0675,
            longitude: -115.2630
        )
        let csv = header + """
        A1,Loaded,08:00,,1,7960 Rafael Rivera Way Apt 1011,Apt Person One
        A2,Loaded,08:00,,1,7960 Rafael Rivera Way Apt 1011,Apt Person Two
        H1,Loaded,08:01,,2,100 Single House Rd,Solo Sam
        M1,Loaded,08:02,,3,200 TwoRecipient House Dr,John Smith
        M2,Loaded,08:02,,3,200 TwoRecipient House Dr,Maria Garcia
        S1,Loaded,08:03,,4,300 SameRecipient House Dr,Alex Kim
        S2,Loaded,08:03,,4.1,300 SameRecipient House Dr,Alex Kim
        U1,Loaded,08:04,,5,400 Unpaid House Dr,Chris Lee
        U2,Loaded,08:04,,5,400 Unpaid House Dr,Chris Lee
        """
        let parsed = try RouteCSV.parse(csv, knownAddresses: [apartmentCommunity.address])
        let plan = ApartmentRoutePlan.make(stops: parsed.stops, communities: [apartmentCommunity])
        var session = ShiftTrackingSession.make(manifestID: "m-2", manifestName: "2026-12-10.csv", stops: parsed.stops, apartmentPlan: plan)

        // Apartment multi-package stop MUST NOT appear in non-apartment review queue!
        let reviewAddresses = session.nonApartmentMultiPackageReviews.map(\.address)
        XCTAssertEqual(reviewAddresses.count, 3)
        XCTAssertFalse(reviewAddresses.contains { $0.contains("Rafael Rivera") })

        // Verify recipient-name intelligence on 200 TwoRecipient House Dr.
        let twoRec = try XCTUnwrap(session.nonApartmentMultiPackageReviews.first { $0.address.contains("200 TwoRecipient") })
        XCTAssertTrue(twoRec.hasDistinctRecipientNames)
        XCTAssertEqual(twoRec.distinctRecipientNames, ["John Smith", "Maria Garcia"])
        XCTAssertEqual(twoRec.paidStopCount, 2) // Suggested 2 paid stops!
        XCTAssertEqual(twoRec.packages.map(\.barcode), ["M1", "M2"])

        // Verify same-recipient split-Seq house (300 SameRecipient) captures BOTH packages & Seq labels.
        let sameRec = try XCTUnwrap(session.nonApartmentMultiPackageReviews.first { $0.address.contains("300 SameRecipient") })
        XCTAssertFalse(sameRec.hasDistinctRecipientNames)
        XCTAssertEqual(sameRec.stopLabels, ["4", "4.1"])
        XCTAssertEqual(sameRec.packages.count, 2)

        // Verify apartment stop manually delivered + solo house GPS verified.
        XCTAssertTrue(session.markPackageDelivered(stopID: parsed.stops[0].id, delivered: true))
        XCTAssertTrue(session.setStopStatus(stopID: session.stops.first(where: { $0.address.contains("100 Single") })!.id, verification: .gpsVerified))

        // Resolve all 3 non-apartment multi-package houses:
        // - 200 TwoRecipient -> Multi-Paid (2 stops)
        // - 300 SameRecipient -> 1 Paid Stop (1 stop from 2 pkgs)
        // - 400 Unpaid -> Unpaid (0 stops)
        XCTAssertTrue(session.resolveMultiPackageReview(id: twoRec.id, resolution: .multiPaidStops, paidStopCount: 2))
        XCTAssertTrue(session.resolveMultiPackageReview(id: sameRec.id, resolution: .singlePaidStop, paidStopCount: 1))
        let unpaidHouse = try XCTUnwrap(session.nonApartmentMultiPackageReviews.first { $0.address.contains("400 Unpaid") })
        XCTAssertTrue(session.resolveMultiPackageReview(id: unpaidHouse.id, resolution: .unpaid, paidStopCount: 0))

        // Accounting: Apt(1) + SoloHouse(1) + TwoRec(2) + SameRec(1) + Unpaid(0) = 5 paid stops! Zero double counting!
        let stats = session.accounting
        XCTAssertEqual(stats.verifiedPaidStops, 5)
        XCTAssertEqual(stats.pendingMultiPackageReviews, 0)
        XCTAssertEqual(stats.singlePaidFromMultiPackages, 1)
        XCTAssertEqual(stats.multiPaidAddressesCount, 1)
        XCTAssertEqual(stats.extraPaidStopsFromMultiPackages, 1)
        XCTAssertEqual(stats.unpaidStops, 1)

        // PersonalBackup JSON round-trip preserves activeShiftSession and pay log cleanly.
        let dayRecord = session.toDeliveryDayRecord()
        XCTAssertEqual(dayRecord.effectiveDeliveredStops, 5)
        XCTAssertEqual(dayRecord.countSource, .gpsVerified)
        let backup = PersonalBackup(deliveryLog: [dayRecord], activeShiftSession: session)
        let reloaded = try PersonalBackup.read(backup.data())
        XCTAssertEqual(reloaded.activeShiftSession?.accounting, stats)
        XCTAssertEqual(reloaded.deliveryLog.first?.multiPackageReviews?.count, 3)
    }
}
