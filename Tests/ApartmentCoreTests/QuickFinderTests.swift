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
}
