import XCTest
@testable import ApartmentCore

final class QuickFinderTests: XCTestCase {
    private func site(_ id: String, _ name: String, _ address: String,
                      zip: String = "89118", other: [String] = [], aliases: [String] = []) -> Community {
        Community(id: id, name: name, address: address, zip: zip, deliveryAddresses: other,
                  aliases: aliases, sourceIDs: [], researchStatus: "", gapNotes: [],
                  latitude: nil, longitude: nil)
    }
    private var west: Community {
        site("west", "Coral Ridge Apartments", "7380 W Russell Rd",
             other: ["7340 West Russell Road"], aliases: ["Sunset Place"])
    }
    private var east: Community { site("east", "Coral Gardens", "131 E Sunset Rd", zip: "89014") }
    private var numeric: Community { site("vue", "Vue 5325", "195 Oasis Ave") }
    private func point(_ id: String, _ unit: String, site: String = "west",
                       street: String = "7380 W Russell Rd", building: String = "B") -> Place {
        Place(id: id, communityID: site, address: street, building: building, unit: unit,
              kind: .unitPosition, verification: .estimated,
              coordinate: Coordinate(latitude: 36, longitude: -115))
    }
    private func find(_ address: String, _ unit: String = "", selected: String? = nil) -> QuickFinder {
        let index = FinderSearch.CommunityIndex(communities: [west, east, numeric])
        return QuickFinder(address: address, unit: unit, selectedID: selected, index: index)
    }

    func testPinSummaryDistinguishesSharedCoordinatesStairsAndCheckedDoors() {
        var a = point("a", "101")
        var b = point("b", "102")
        a.identityUncertain = true
        XCTAssertEqual(a.finderPinCaption(in: [a]), "Estimated · Check unit and building")
        XCTAssertEqual(a.finderPinCaption(in: [a, b]), "Shared pin · Check unit and building")
        b.communityID = "east"
        XCTAssertEqual(a.finderPinCaption(in: [a, b]), a.finderEvidenceTitle)
        b.communityID = a.communityID
        b.unit = ""
        XCTAssertEqual(a.finderPinCaption(in: [a, b]), a.finderEvidenceTitle)
        b.unit = "102"
        b.coordinate.longitude += 0.00001
        XCTAssertEqual(a.finderPinCaption(in: [a, b]), a.finderEvidenceTitle)
        b.coordinate = a.coordinate
        a.entranceSideEstimate = EntranceSideEstimate(frontage: [], workingAllowanceMeters: 6,
            dwellingFloorEvidence: .historicalExplicit, dwellingFloor: "2",
            entryLevelDescription: "Private stairs start on floor 1 per plan", evidenceNotes: "Recorded")
        XCTAssertEqual(a.finderPinCaption(in: [a]), "Estimated · Private stairs start on floor 1 per plan")
        a.entranceSideEstimate?.entryLevelDescription = "Entry level unknown."
        XCTAssertEqual(a.finderPinCaption(in: [a, b]), "Shared pin · Check unit and building")
        a.entranceSideEstimate?.entryLevelDescription = String(repeating: "Stairs ", count: 40)
        XCTAssertEqual(a.finderPinCaption(in: [a]), a.finderEvidenceTitle)
        a.entranceSideEstimate = nil
        a.kind = .door
        a.identityUncertain = false
        a.verification = .fieldVerified
        XCTAssertEqual(a.finderPinCaption(in: [a, b]), "Checked door")
        a.identityUncertain = true
        XCTAssertFalse(a.isCheckedFinderDoor)
        XCTAssertNotEqual(a.finderPinCaption(in: [a, b]), "Checked door")
    }

    func testSearchTitlesDistinguishRecordedAndInferredFloorsFromKnownLevels() {
        var pin = point("tower", "221B")
        XCTAssertEqual(pin.finderUnitTitle, "Unit 221B · Bldg B")
        pin.floor = "1"
        XCTAssertEqual(pin.finderUnitTitle, "Unit 221B · Bldg B · Floor 1")
        pin.building = ""
        pin.floor = ""
        pin.entranceSideEstimate = EntranceSideEstimate(frontage: [], workingAllowanceMeters: 5,
            dwellingFloorEvidence: .historicalExplicit, dwellingFloor: "2", evidenceNotes: "Recorded plan")
        XCTAssertEqual(pin.finderUnitTitle, "Unit 221B · Floor 2 (historical)")
        pin.entranceSideEstimate?.dwellingFloorEvidence = .inferred
        XCTAssertEqual(pin.finderUnitTitle, "Unit 221B · Floor 2 (est.)")
        pin.entranceSideEstimate?.dwellingFloorEvidence = .currentExplicit
        XCTAssertEqual(pin.finderUnitTitle, "Unit 221B · Floor 2")
        pin.floor = "2"
        XCTAssertEqual(pin.finderUnitTitle, "Unit 221B · Floor 2")
        pin.floor = ""
        pin.entranceSideEstimate?.dwellingFloorEvidence = .unknown
        pin.entranceSideEstimate?.dwellingFloor = nil
        XCTAssertEqual(pin.finderUnitTitle, "Unit 221B")
    }

    func testOneFieldUnderstandsNamesAliasesAndExplicitUnitsWithoutMistakingApartmentsForAUnit() {
        for text in ["Coral Ridge 0105", "Sunset Place #0105", "coral rid Apt 0105",
                     "Coral Ridge Apartments Unit 0105", "Coral Ridge Apartments 0105"] {
            let q = find(text)
            XCTAssertEqual(q.communities.map(\.id), ["west"], text)
            XCTAssertEqual(q.unit, "0105", text)
            XCTAssertEqual(q.units(in: [point("a", "0105")]).direct?.id, "a", text)
        }
        XCTAssertEqual(find("Coral Ridge Apartments").unit, "")
        XCTAssertEqual(find("Coral Ridge Apartments", "#0105").unit, "0105")
        XCTAssertEqual(find("Coral Ridge#A-7").unit, "A-7")
        XCTAssertEqual(find("Coral Ridge 1-1008").unit, "1-1008")
    }

    func testPasteWithLocalitySpellingAndZIPKeepsOnlyTheDeliveryStreet() {
        let places = [point("a", "105"), point("b", "105", street: "7340 W Russell Rd")]
        for input in ["7380 West Russell Road Apt 105, Las Vegas, NV 89118",
                      "7380 W Russell Rd105", "7380 Russell 105", "7380 #105", "7380 Russell Rd #105"] {
            let q = find(input)
            XCTAssertEqual(q.unit, "105", input)
            XCTAssertEqual(q.units(in: places).direct?.id, "a", input)
        }
        XCTAssertTrue(find("7380 W Russell Rd #105, Las Vegas NV 89014").communities.isEmpty)
        XCTAssertTrue(find("7380 E Russell Rd 105").communities.isEmpty)
        XCTAssertEqual(find("7380 Russell", "105", selected: "west").units(in: places).direct?.id, "a")
        XCTAssertEqual(find("Coral Ridge", "105").units(in: places).exact.count, 2)
    }

    func testConflictsNeverOpenOrOfferAnotherDoor() {
        let q = find("7380 W Russell Rd #105", "0105")
        XCTAssertTrue(q.conflict)
        XCTAssertTrue(q.units(in: [point("a", "0105"), point("b", "105")]).rows.isEmpty)
        XCTAssertTrue(find("Coral Ridge 105", "106").conflict)
        XCTAssertTrue(find("7380 W Russell Rd #105 Apt 106").conflict)
        XCTAssertTrue(find("Coral Ridge #0105 #105").conflict)
        XCTAssertEqual(find("7380 W Russell Rd #105 Apt 105").units(in: [point("a", "105")]).direct?.id, "a")
        XCTAssertEqual(find("Coral Ridge 105, Las Vegas NV 89118").units(in: [point("a", "105")]).direct?.id, "a")
        XCTAssertTrue(find("Coral Ridge 105, Las Vegas NV 89014").communities.isEmpty)
        XCTAssertFalse(find("Coral Ridge A-7", "a-7").conflict)
        XCTAssertTrue(find("Coral Ridge", "105", selected: "missing").communities.isEmpty)
    }

    func testNumericPropertyNamesAndZIPDoNotBecomeUnitNumbers() {
        XCTAssertEqual(find("Vue 5325").communities.map(\.id), ["vue"])
        XCTAssertEqual(find("Vue 5325").unit, "")
        XCTAssertEqual(find("Vue 5325 207").units(in: [point("v", "207", site: "vue", street: "195 Oasis Ave")]).direct?.id, "v")
        XCTAssertEqual(find("Coral 89118").unit, "")
        XCTAssertEqual(find("Coral 89118").communities.map(\.id), ["west"])
        XCTAssertTrue(find("Coral 89119").communities.isEmpty)
        XCTAssertEqual(find("7380").unit, "")
        XCTAssertEqual(find("7380 W Russell Rd").unit, "")
        XCTAssertTrue(find("").communities.isEmpty)
    }

    func testOneLetterUnitSpellingsSuggestOnlyRealLabelsOnTheRequestedStreet() {
        let first = point("a", "A-0107", building: "A")
        let other = point("b", "A0107", street: "7340 West Russell Road", building: "A")
        let almost = point("prefix", "A01070", building: "A")
        for text in ["7380 W Russell Rd #A0107", "7380 W Russell Rd #A 0107"] {
            let hit = find(text).units(in: [other, first, almost, first])
            XCTAssertEqual(hit.labelSuggestions, [first], text)
            XCTAssertTrue(hit.exact.isEmpty, text)
            XCTAssertNil(hit.direct, text)
            XCTAssertEqual(hit.rows.first, first, text)
        }
        let literal = find("Coral Ridge A0107").units(in: [first, other, almost])
        XCTAssertEqual(literal.direct, other)
        XCTAssertEqual(literal.rows, [other, almost])
        XCTAssertTrue(literal.labelSuggestions.isEmpty)
        let suffix = point("c", "12-A")
        let suggestions = find("Coral Ridge 12a").units(in: [suffix])
        XCTAssertEqual(suggestions.labelSuggestions, [suffix])
        XCTAssertNil(suggestions.direct)
        XCTAssertTrue(find("Coral Ridge #A107").units(in: [first]).rows.isEmpty)
        XCTAssertTrue(find("Coral Ridge #A107", "A108").units(in: [point("d", "A-107")]).rows.isEmpty)
    }

    func testBuildingOptionsUseTheRecordedPrefixAndNeverSplitNumericUnits() {
        let a = point("first", "A107", building: "A")
        let b = point("second", "B-107", building: "B")
        let c = point("third", "3-107", building: "3")
        let longer = point("prefix", "1071")
        var summary = point("summary", "A-107", building: "A")
        summary.kind = .building
        let distractors = [point("numeric", "1107", building: "1"), point("wrong", "A107", building: "X"),
                           point("other", "D107", site: "east", street: "131 E Sunset Rd", building: "D"), summary]
        let places = [a, b, c, longer] + distractors
        let q = find("Coral Ridge 107")
        let hits = q.units(in: places)
        XCTAssertNil(hits.direct)
        XCTAssertTrue(hits.exact.isEmpty)
        XCTAssertEqual(Set(hits.labelSuggestions.map(\.id)), ["first", "second", "third"])
        XCTAssertEqual(hits.prefixes, [longer])
        let exact = point("literal", "107")
        let complete = q.units(in: places + [exact])
        XCTAssertEqual(complete.direct, exact)
        XCTAssertEqual(complete.rows, [exact, longer])
        XCTAssertTrue(find("Coral Ridge 3107").units(in: places).rows.isEmpty)
        XCTAssertTrue(find("Coral Ridge #1070").units(in: places).rows.isEmpty)
        XCTAssertTrue(find("Coral Ridge #3-107").units(in: [point("x", "3107")]).rows.isEmpty)
    }

    func testResultAndMapKeepSharedPropertyAndBuildingReferencesExplicit() {
        var a = point("a", "2081")
        let neighbor = point("b", "2082")
        a.identityUncertain = true
        for (note, title) in [
            ("Property entrance only. Check the office.", "Property entrance only"),
            ("Building entrance only. Check the lobby.", "Building entrance only"),
            ("Shared property reference only. Verify on arrival.", "Property only · Check unit"),
            ("Shared property reference. Confirm with the office.", "Property only · Check unit"),
            ("Shared building area. Ask for directions.", "Building only · Check unit"),
            ("District building location only.", "Building only · Check unit")
        ] {
            a.notes = note
            XCTAssertEqual(a.finderEvidenceTitle, title)
            XCTAssertEqual(a.finderPinCaption(in: [a, neighbor]), title)
            XCTAssertNil(find("Coral Ridge 2081").units(in: [a, neighbor]).direct)
        }
        a.notes = "Estimated unit area. Check the posted door."
        XCTAssertEqual(a.finderPinCaption(in: [a, neighbor]), "Shared pin · Check unit and building")
        a.identityUncertain = false
        a.verification = .fieldVerified
        a.kind = .door
        a.notes = "Building only. Old note."
        XCTAssertTrue(a.isCheckedFinderDoor)
        XCTAssertFalse(a.finderEvidenceTitle.contains("Building only"))
    }

    func testPairedEntriesAreOrderedByRoleAndBothPlannedWarningsSurvive() {
        var side = point("a", "401")
        side.identityUncertain = true
        side.notes = "Side entrance. Check posted number."
        var main = side
        main.id = "z"
        main.notes = "Main entrance. Estimated position."
        main.coordinate.latitude -= 0.0001
        let hit = find("Coral Ridge 401").units(in: [side, main])
        XCTAssertNil(hit.direct)
        XCTAssertEqual(hit.exact, [main, side])
        XCTAssertEqual(main.finderPinCaption(in: hit.rows), "Main entrance · Estimated")
        XCTAssertEqual(side.finderPinCaption(in: hit.rows), "Side entrance · Estimated")
        side.notes = "Side entrance. Private access by the stairs."
        XCTAssertEqual(side.finderPinCaption(in: [side, main]), "Private · Use main entrance")
        for prefix in ["Planned unit.", "Planned location only."] {
            main.notes = prefix + " Clark County lists vacant land."
            XCTAssertEqual(main.finderEvidenceTitle, "Plan only · Check access")
            XCTAssertEqual(main.finderPinCaption(in: [side, main]), "South pin · Plan only")
        }
        main.notes = "Planned unit area, floor 1. Check foyer."
        XCTAssertFalse(main.finderEvidenceTitle.contains("Plan only"))
    }

    func testExactBeatsPrefixButAnIncompleteUnitNeverOpens() {
        let places = [point("long", "1050"), point("exact", "105"), point("zero", "0105"), point("other", "110")]
        let q = find("Coral Ridge", "105")
        XCTAssertEqual(q.units(in: places).rows.map(\.id), ["exact", "long"])
        XCTAssertEqual(q.units(in: places).direct?.id, "exact")
        XCTAssertNil(find("Coral Ridge", "1050A").units(in: places).direct)
        XCTAssertNil(find("Coral Ridge", "10").units(in: places).direct)
        XCTAssertNil(find("Coral Ridge").units(in: places).direct)
        XCTAssertEqual(find("Coral Ridge", "0105").units(in: places).direct?.id, "zero")
        XCTAssertEqual(find("Coral Ridge", "1-1").units(in: [point("a", "1-1008")]).rows.count, 1)
        XCTAssertEqual(find("Coral Ridge", "a-7").units(in: [point("a", "A-7")]).direct?.id, "a")
    }

    func testAmbiguityAndUncertainIdentityRequireAChoice() {
        let a = point("a", "105")
        let b = point("b", "105", building: "C")
        let q = find("Coral Ridge 105")
        XCTAssertNil(q.units(in: [a, b]).direct)
        XCTAssertEqual(q.units(in: [a, b]).exact.count, 2)
        XCTAssertNil(find("Coral 105").units(in: [a]).direct)
        var uncertain = a
        uncertain.identityUncertain = true
        XCTAssertNil(q.units(in: [uncertain]).direct)
        XCTAssertEqual(q.units(in: [uncertain]).rows.count, 1)
        XCTAssertTrue(q.units(in: [point("other", "105", site: "east"), point("none", "")]).rows.isEmpty)
        XCTAssertTrue(find("Unknown 333").units(in: [a]).rows.isEmpty)
    }

    func testTwoEstimatesForOneUnitHaveDistinctReversiblePinChoices() throws {
        var one = point("a", "401")
        one.identityUncertain = true
        var two = one
        two.id = "b"
        two.coordinate.longitude -= 0.00015
        let result = find("Coral Ridge 401").units(in: [two, one])
        XCTAssertNil(result.direct)
        XCTAssertEqual(one.finderAlternate(in: result.rows), two)
        XCTAssertEqual(two.finderAlternate(in: result.rows), one)
        XCTAssertEqual(one.finderPinCaption(in: result.rows), "East pin · Check entrance")
        XCTAssertEqual(two.finderPinCaption(in: result.rows), "West pin · Check entrance")
        two.coordinate.latitude += 0.0004
        two.notes = "Planned location only. Building completion and access unconfirmed."
        XCTAssertEqual(one.finderPinCaption(in: [one,two]), "South pin · Check entrance")
        XCTAssertEqual(two.finderPinCaption(in: [one,two]), "North pin · Plan only")
        XCTAssertEqual(two.finderEvidenceTitle, "Plan only · Check access")
        var third = one
        third.id = "three"
        third.coordinate.latitude -= 0.0001
        XCTAssertNil(one.finderAlternate(in: [one,two,third]))
        third.building = "C"
        XCTAssertEqual(one.finderAlternate(in: [one,two,third]), two)
        third.building = one.building
        third.address = "7340 W Russell Rd"
        XCTAssertNil(one.finderAlternate(in: [one,third]))
        two.coordinate = one.coordinate
        XCTAssertNil(one.finderAlternate(in: [one,two]))
        two.coordinate.latitude += 0.0001
        two.verification = .fieldVerified
        two.kind = .door
        XCTAssertNil(one.finderAlternate(in: [one,two]))
        XCTAssertNil(two.finderAlternate(in: [one,two]))
    }

    func testBroadSearchNeverRequiresLoadingTheWholeCatalogAndSelectedPropertyHasNoResultCap() {
        let sites = (1...150).map { site("s\($0)", "Park \($0)", "\($0) Main St") }
        let index = FinderSearch.CommunityIndex(communities: sites)
        let broad = QuickFinder(address: "Park", unit: "201", selectedID: nil, index: index)
        XCTAssertEqual(broad.communities.count, 150)
        XCTAssertTrue(broad.loadIDs.isEmpty)
        let focused = QuickFinder(address: "Park", unit: "", selectedID: "s149", index: index)
        XCTAssertEqual(focused.loadIDs, ["s149"])
        let rows = (1...315).map { point("u\($0)", "\($0)", site: "s149", street: "149 Main St") }
        let result = focused.units(in: rows)
        XCTAssertEqual(result.rows.count, 315)
        XCTAssertEqual(result.rows.prefix(4).map(\.unit), ["1", "2", "3", "4"])
        XCTAssertEqual(QuickFinder(address: "Park", unit: "315", selectedID: "s149", index: index)
            .units(in: rows).direct?.id, "u315")
    }

    func testEntireCatalogNameWithUnitOrHashInItsNameWinsBeforeExtractingTheActualUnit() {
        for name in ["Rock Springs Vista #10", "Ventana Canyon Patio Homes Unit 3", "Pacific Harbor #1",
                     "2one5", "Vue 5325 Apartments (5325 E Tropicana Ave)", "Summit 89123"] {
            let index = FinderSearch.CommunityIndex(communities: [
                site("other", "Ventana Canyon Patio Homes Unit 4", "102 Other St"),
                site("home", name, "125 Sunset Rd")
            ])
            let first = QuickFinder(address: name, index: index)
            XCTAssertEqual(first.unit, "", name)
            XCTAssertEqual(first.communities.map(\.id), ["home"], name)
            for suffix in [" 105", " #105", " Apt 105"] {
                let q = QuickFinder(address: name + suffix, index: index)
                XCTAssertEqual(q.unit, "105", name + suffix)
                XCTAssertEqual(q.communities.map(\.id), ["home"], name + suffix)
                XCTAssertEqual(q.units(in: [point("z", "105", site: "home", street: "125 Sunset Rd")]).direct?.id,
                               "z", name + suffix)
            }
        }
    }

    func testExplicitFiveDigitUnitIsNotASecondZIPAndNumericPrefixesAreSuggestionsOnly() {
        let records = [point("z", "10123")]
        for input in ["7380 West Russell Rd #10123", "7380 Russell Apt 10123", "Coral Ridge #10123",
                      "7380 W Russell Rd #10123, Las Vegas NV 89118"] {
            let q = find(input)
            XCTAssertEqual(q.unit, "10123", input)
            XCTAssertEqual(q.units(in: records).direct?.id, "z", input)
        }
        XCTAssertTrue(find("7380 W Russell Rd #10123, Las Vegas NV 89014").communities.isEmpty)
        let few = find("738")
        XCTAssertEqual(few.communities.map(\.id), ["west"])
        XCTAssertTrue(few.loadIDs.isEmpty)
        XCTAssertNil(find("738", "10123").units(in: records).direct)
        XCTAssertEqual(find("", "10123", selected: "west").units(in: records).direct?.id, "z")
    }

    func testChoosingACommunityRespectsItsSecondaryStreetAndThenAllowsSwitchingBackToAllUnits() {
        let records = [point("north", "203"), point("south", "203", street: "7340 W Russell Rd")]
        let street = find("7340", "203", selected: "west")
        XCTAssertEqual(street.units(in: records).direct?.id, "south")
        XCTAssertEqual(street.displayAddress(for: west), "7340 West Russell Road")
        XCTAssertEqual(find("7340 W Russell Rd").displayAddress(for: west), "7340 West Russell Road")
        XCTAssertEqual(find("7340 West Russell Road", "203").units(in: records).direct?.id, "south")
        XCTAssertEqual(find("Coral Ridge", "203").displayAddress(for: west), west.address)
        let name = find("", "203", selected: "west")
        XCTAssertEqual(name.units(in: records).exact.count, 2)
        XCTAssertNil(name.units(in: records).direct)
        XCTAssertEqual(find("Coral", "203", selected: "west").units(in: records).exact.count, 2)
    }

    func testIdentityWarningsAndAddressNumbersCannotBeBypassedBySearchingAnotherAlias() {
        let index = FinderSearch.CommunityIndex(communities: [
            site("a", "South", "300 West Camellia Ave", aliases: ["Courts"]),
            site("b", "North", "300 East Camellia Ave", aliases: ["Courts"])
        ])
        let records = [point("a", "003", site: "a", street: "300 West Camellia Ave"),
                       point("b", "003", site: "b", street: "300 East Camellia Ave")]
        for title in ["Courts", "300 Camellia", "300 Camellia Ave"] {
            let q = QuickFinder(address: title, unit: "003", index: index)
            XCTAssertEqual(q.units(in: records).rows.count, 2)
            XCTAssertNil(q.units(in: records).direct)
        }
        let q = QuickFinder(address: "300 W Camellia Ave #003", index: index)
        XCTAssertEqual(q.units(in: records).direct?.id, "a")
    }

    func testDeclaredStreetVariantsOpenTheSamePinButKeepTheTypedStreet() throws {
        let a = site("bryan", "Richard Bryan", "2651 Searles Ave",
                     other: ["2651 E Searles Ave", "2701 E Searles Ave"])
        let b = site("strip", "Strip", "8445 Las Vegas Blvd S", other: ["8445 S Las Vegas Blvd"])
        let index = FinderSearch.CommunityIndex(communities: [a, b])
        let records = [point("a", "1001", site: a.id, street: a.address),
                       point("b", "1001", site: b.id, street: b.address),
                       point("neighbor", "1001", site: a.id, street: "2701 E Searles Ave")]
        for (street, expected, group) in [("2651 E Searles Ave", "a", a),
                                          ("2701 E Searles Ave", "neighbor", a),
                                          ("8445 S Las Vegas Blvd", "b", b)] {
            for query in [QuickFinder(address: street, unit: "1001", index: index),
                          QuickFinder(address: street + " #1001", index: index),
                          QuickFinder(address: street + " #1001", selectedID: group.id, index: index)] {
                let result = query.units(in: records)
                XCTAssertEqual(query.displayAddress(for: group), street)
                XCTAssertEqual(result.exact.map(\.id), [expected])
                XCTAssertEqual(result.direct?.id, expected)
            }
        }
        let conflict = QuickFinder(address: "2651 E Searles Ave #1001", unit: "1200", index: index)
        XCTAssertTrue(conflict.units(in: records).rows.isEmpty)
        let partial = QuickFinder(address: "2651 E Searles", unit: "1001", selectedID: a.id, index: index)
        XCTAssertEqual(partial.units(in: records).exact.map(\.id), ["a"])
    }

    func testOmittedDirectionCannotBridgeConflictingStreetsWithinOrBetweenProperties() {
        let both = site("both", "Crossing", "121 Creek Way", other: ["121 E Creek Way", "121 W Creek Way"])
        let sameOwner = FinderSearch.CommunityIndex(communities: [both])
        let records = [point("unknown", "2", site: both.id, street: both.address),
                       point("east", "2", site: both.id, street: "121 East Creek Way"),
                       point("west", "2", site: both.id, street: "121 West Creek Way")]
        for row in records {
            let query = QuickFinder(address: row.address, unit: "2", index: sameOwner)
            XCTAssertEqual(query.units(in: records).exact.map(\.id), [row.id])
        }
        let hidden = QuickFinder(address: "121 Creek Way", unit: "2", index: sameOwner)
        XCTAssertTrue(hidden.units(in: Array(records.dropFirst())).rows.isEmpty)
        let groups = [site("both", "Maple", "121 Creek Way", other: ["121 East Creek Way"]),
                      site("other", "Pear", "121 West Creek Way")]
        let different = FinderSearch.CommunityIndex(communities: groups)
        let query = QuickFinder(address: "121 E Creek Way #2", index: different)
        XCTAssertTrue(query.units(in: [records[0]]).rows.isEmpty)
    }

    func testAddressOnlyResultsRequireATapAndCanNeverBeADoorOrRouteStop() {
        let a = site("a", "Oak Estate", "201 Cedar Ave", other: ["203 Cedar Ave"])
        let index = FinderSearch.CommunityIndex(communities: [a])
        var x = point("x", "", site: a.id, street: a.address)
        x.kind = .building
        let y = point("y", "", site: a.id, street: "203 Cedar Ave")
        let another = point("other", "", site: "other", street: a.address)
        let records = [y, x, another]
        let query = QuickFinder(address: "201 Cedar Ave #123", index: index)
        let result = query.units(in: records)
        XCTAssertNil(result.direct)
        XCTAssertTrue(result.rows.isEmpty)
        XCTAssertEqual(result.addressPins.map(\.id), ["x"])
        let numbered = point("z", "223", site: a.id, street: a.address)
        XCTAssertTrue(query.units(in: records + [numbered]).addressPins.isEmpty)
        let blank = QuickFinder(address: "", selectedID: a.id, index: index)
        XCTAssertEqual(Set(blank.units(in: records).addressPins.map(\.id)), ["x", "y"])
        var letter = x
        letter.unit = "A"
        XCTAssertTrue(query.units(in: [letter]).addressPins.isEmpty)
        let conflict = QuickFinder(address: "201 Cedar Ave #128", unit: "4", index: index)
        XCTAssertTrue(conflict.units(in: records).addressPins.isEmpty)
    }

    func testLiteralUnitSpellingsResolveToTheirOwnRecordsAndBuildingSummariesAreNotUnits() {
        let printed = point("source", "APT 136")
        let numeric = point("number", "136")
        let display = find("", "APT 136", selected: "west")
        XCTAssertEqual(display.units(in: [printed, numeric]).exact.map(\.id), ["source"])
        XCTAssertEqual(display.units(in: [numeric]).direct?.id, "number")
        XCTAssertEqual(find("Coral Ridge", "136").units(in: [printed]).direct?.id, "source")
        XCTAssertEqual(find("Coral Ridge", "136").units(in: [printed, numeric]).exact.map(\.id), ["number"])
        let variants = [point("x", "1_112"), point("y", "1-112"), point("z", "112")]
        XCTAssertEqual(find("Coral Ridge 1_112").units(in: variants).direct?.id, "x")
        XCTAssertEqual(find("Coral Ridge #1-112").units(in: variants).direct?.id, "y")
        var section = point("section", "136")
        section.kind = .building
        XCTAssertTrue(display.units(in: [section]).rows.isEmpty)
        XCTAssertEqual(display.units(in: [section, numeric]).direct?.id, "number")
    }

    func testSingleLineWorksForLettersSpacedUnitsAndFractionsWithoutRedefiningAHouseNumber() {
        for (text, label) in [
            ("Coral Ridge Apartments B", "B"), ("Coral Ridge B", "B"),
            ("7380 W Russell Rd A", "A"), ("Coral Ridge #1114 B", "1114 B"),
            ("7380 W Russell Rd Unit 94 1/2", "94 1/2"), ("Coral Ridge #1/2", "1/2"),
            ("Coral Ridge #134 2", "134 2"), ("Coral Ridge Apt U 46", "U 46"),
            ("Coral Ridge Apartments 10304", "10304"), ("7380 W Russell Rd 10304", "10304")
        ] {
            let q = find(text)
            XCTAssertEqual(q.unit, label, text)
            XCTAssertEqual(q.units(in: [point("hit", label)]).exact.map(\.id), ["hit"], text)
        }
        XCTAssertEqual(find("7380 W").unit, "")
        XCTAssertEqual(find("Coral Ridge Apartments 89118").unit, "")
        XCTAssertTrue(find("Coral Ridge Apartments 89119").communities.isEmpty)
        XCTAssertTrue(find("7380 W Russell Rd, Las Vegas, NV 10304").communities.isEmpty)
        XCTAssertNil(find("7380 W Russell Rd 10304").units(in: [point("zip", "10304")]).direct)
        XCTAssertEqual(find("7380 W Russell Rd #10304").units(in: [point("marked", "10304")]).direct?.id, "marked")
    }

    func testMarkerCannotReplaceAConflictingUnmarkedUnitInAPastedAddress() {
        for text in ["7380 W Russell Rd 105 Apt 106", "7380 West Russell Road 105 #106",
                     "7380 W Russell Rd 105, Unit 106, Las Vegas NV 89118"] {
            let q = find(text)
            XCTAssertTrue(q.conflict, text)
            XCTAssertTrue(q.units(in: [point("wrong", "106")]).rows.isEmpty, text)
        }
        let duplicate = find("7380 W Russell Rd 105 Apt 105")
        XCTAssertFalse(duplicate.conflict)
        XCTAssertEqual(duplicate.units(in: [point("a", "105")]).direct?.id, "a")
    }

    func testRouteShortcutsSelectTheDisplayedUnitEvenWhenItIsNotNext() {
        let first = DeliveryStop(id: "first", sequence: 2, address: west.address, unit: "2066")
        let second = DeliveryStop(id: "second", sequence: 3, address: west.address, unit: "2137")
        var done = DeliveryStop(id: "done", sequence: 4, address: west.address, unit: "2138")
        done.completed = true
        let other = DeliveryStop(id: "other", sequence: 5, address: east.address, unit: "213")
        let groups = [ApartmentGroup(id: "west", name: west.name, address: west.address,
                                     coordinate: nil, stops: [first, second, done]),
                      ApartmentGroup(id: "east", name: east.name, address: east.address,
                                     coordinate: nil, stops: [other])]
        let empty = QuickFinder.routeChoices(in: groups, unit: "")
        XCTAssertEqual(empty.map(\.groupID), ["west", "east"])
        XCTAssertTrue(empty.allSatisfy { $0.stopID == nil })
        let candidates = QuickFinder.routeChoices(in: groups, unit: "#213")
        XCTAssertEqual(candidates.compactMap(\.stopID), ["other", "second"])
        XCTAssertEqual(candidates.last?.groupID, "west")
        XCTAssertEqual(QuickFinder.routeChoices(in: groups, unit: "2137").first?.stopID, second.id)
        XCTAssertTrue(QuickFinder.routeChoices(in: groups, unit: "2138").isEmpty)
        XCTAssertTrue(QuickFinder.routeChoices(in: groups, unit: "02137").isEmpty)
        XCTAssertEqual(groups[0].nextStop?.id, first.id)
    }

    /// Called by the existing opt-in live feed benchmark. Walk one community
    /// at a time, just as the app does, without retaining a second valley index.
    static func checkLiveDirectory(_ index: FinderSearch.CommunityIndex,
                                   load: (String) -> [Place]) throws {
        let started = Date()
        var numbered = 0, populated = 0, colliding = 0, missing = 0, nameMisses = 0
        var samples: [Double] = []
        var streetChecks = 0, streetMisses = 0, wrongDirect = 0, differingChoices = 0
        var oneLineChecks = 0, oneLineMisses = 0
        var variantChecks = 0, variantMisses = 0
        for community in index.orderedCommunities {
            let byName = QuickFinder(address: community.name, index: index)
            if !byName.communities.contains(where: { $0.id == community.id }) || !byName.unit.isEmpty {
                nameMisses += 1
                if nameMisses < 5 { print("Finder name missed \(community.id)") }
            }
            let records = load(community.id)
            let expected = records.filter {
                ($0.kind == .unitPosition || $0.kind == .door) &&
                    $0.referenceKind == nil && !LocalSearch.normalized($0.unit).isEmpty
            }
            guard !expected.isEmpty else { continue }
            populated += 1
            numbered += expected.count
            let query = QuickFinder(address: "", selectedID: community.id, index: index)
            let browsable = query.units(in: records)
            if Set(browsable.rows.map(\.id)) != Set(expected.map(\.id)) || browsable.rows.count != expected.count {
                missing += 1
                if missing < 5 { print("Finder list mismatch \(community.id)") }
            }
            // Exercise each distinct typed label and all its competing IDs.
            for (key, rows) in Dictionary(grouping: expected, by: { LocalSearch.normalized($0.unit) }) {
                let typed = QuickFinder(address: "", unit: key, selectedID: community.id, index: index)
                let resolved = typed.units(in: records)
                let ambiguous = rows.count > 1 || rows[0].identityUncertain == true
                if rows.count > 1 { colliding += 1 }
                let target = ambiguous ? nil : rows[0].id
                if Set(resolved.exact.map(\.id)) != Set(rows.map(\.id)) || resolved.direct?.id != target {
                    missing += 1
                    if missing < 5 { print("Finder unit mismatch \(community.id), \(key)") }
                }
            }

            for (street, streetRows) in Dictionary(grouping: expected, by: \.address) {
                for (key, expectedAtStreet) in Dictionary(grouping: streetRows, by: { LocalSearch.normalized($0.unit) }) {
                    streetChecks += 1
                    let typed = QuickFinder(address: street, unit: key, index: index)
                    let scoped = typed.loadIDs.isEmpty ?
                        QuickFinder(address: street, unit: key, selectedID: community.id, index: index) : typed
                    let result = scoped.units(in: records)
                    let targets = Set(expectedAtStreet.map(\.id))
                    if expectedAtStreet.count == 2,
                       expectedAtStreet.allSatisfy({ $0.identityUncertain == true && $0.verification == .estimated }),
                       Set(expectedAtStreet.map(\.finderUnitTitle)).count == 1,
                       expectedAtStreet[0].coordinate != expectedAtStreet[1].coordinate {
                        let first = expectedAtStreet[0], second = expectedAtStreet[1]
                        XCTAssertNil(result.direct)
                        XCTAssertEqual(first.finderAlternate(in: result.rows)?.id, second.id)
                        XCTAssertEqual(second.finderAlternate(in: result.rows)?.id, first.id)
                        XCTAssertNotEqual(first.finderPinCaption(in: records), second.finderPinCaption(in: records))
                        differingChoices += 1
                    }
                    if !targets.isSubset(of: Set(result.exact.map(\.id))) {
                        streetMisses += 1
                        if streetMisses <= 8 { print("Finder street mismatch \(community.id), \(street), \(key)") }
                    }
                    if let direct = result.direct, !targets.contains(direct.id) {
                        wrongDirect += 1
                    }
                }
            }
            // Enumerate declared postal spellings that differ only in a
            // directional. Build expectations from the live records, never
            // from the index being tested. Do not combine conflicting streets.
            let declared = Set(community.matchingAddresses.map { LocalSearch.addressKey($0) })
            let postal = Dictionary(grouping: expected, by: { LocalSearch.addressKey($0.address) })
            for alias in community.matchingAddresses {
                let aliasKey = LocalSearch.addressKey(alias)
                guard postal[aliasKey] == nil else { continue }
                let keys = postal.keys.filter { LocalSearch.sameStreetIgnoringDirectional($0, aliasKey) }
                guard keys.count == 1, let street = keys.first, declared.contains(street),
                      let compatible = postal[street] else { continue }
                for (key, group) in Dictionary(grouping: compatible, by: { LocalSearch.normalized($0.unit) }) {
                    variantChecks += 1
                    let lookup = QuickFinder(address: alias, unit: key, index: index)
                    let matches = lookup.units(in: records)
                    let expectedIDs = Set(group.map(\.id))
                    if Set(matches.exact.map(\.id)) != expectedIDs ||
                        (matches.direct != nil && (group.count != 1 || group.first?.identityUncertain == true ||
                            matches.direct?.id != group.first?.id)) {
                        variantMisses += 1
                        if variantMisses <= 8 { print("Finder variant missed \(alias) \(key) at \(community.id)") }
                    }
                }
            }
            let sample = expected[expected.count / 2]
            // Test both paste formats with an actual printed label from
            // each property. An explicit marker avoids a bare number that
            // forms a valid property name or a postal code.
            for source in [community.name, sample.address] {
                let text = "\(source) #\(sample.unit)"
                let typed = QuickFinder(address: text, index: index)
                let narrowed = typed.loadIDs.isEmpty ?
                    QuickFinder(address: text, selectedID: community.id, index: index) : typed
                let found = narrowed.units(in: records)
                oneLineChecks += 1
                if !found.exact.contains(where: { $0.id == sample.id }) ||
                    (found.direct != nil && found.direct?.id != sample.id) {
                    oneLineMisses += 1
                    if oneLineMisses <= 10 { print("Finder combined mismatch \(community.id), \(text)") }
                }
            }
            let before = Date()
            let address = QuickFinder(address: sample.address, unit: sample.unit, index: index)
            _ = address.units(in: records)
            samples.append(Date().timeIntervalSince(before) * 1_000)
        }
        samples.sort()
        print("FINDER COVERAGE properties=\(index.orderedCommunities.count) populated=\(populated) numbered=\(numbered) multi=\(colliding) missing=\(missing) nameMisses=\(nameMisses)")
        print("FINDER STREET checks=\(streetChecks) missed=\(streetMisses) wrongDirect=\(wrongDirect) distinctChoices=\(differingChoices)")
        print("FINDER COMBINED checks=\(oneLineChecks) missed=\(oneLineMisses)")
        print("FINDER VARIANTS checks=\(variantChecks) missed=\(variantMisses)")
        XCTAssertGreaterThan(variantChecks, 0)
        XCTAssertEqual(variantMisses, 0)
        XCTAssertEqual(oneLineMisses, 0)
        XCTAssertEqual(oneLineChecks, populated * 2)
        XCTAssertEqual(streetMisses, 0)
        XCTAssertEqual(wrongDirect, 0)
        XCTAssertGreaterThan(numbered, 0)
        XCTAssertEqual(missing, 0)
        XCTAssertEqual(nameMisses, 0)
        if !samples.isEmpty {
            print(String(format: "FINDER LOOKUP warm street and unit p50=%.2f ms p95=%.2f ms p99=%.2f ms | sweep %.2fs",
                         samples[samples.count / 2], samples[samples.count * 95 / 100],
                         samples[samples.count * 99 / 100], Date().timeIntervalSince(started)))
        }
    }
}
