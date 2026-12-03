import XCTest
@testable import ApartmentCore

final class AddressLookupTests: XCTestCase {
    private let streets = ["9400 Bermuda Road", "9490 Bermuda Road"]
    private var community: Community {
        var value = Community(id: "copper-creek", name: "Copper Creek Apartments", address: "9490 Bermuda Road",
            zip: "89123", aliases: ["Copper Creek Condominiums"], sourceIDs: [], researchStatus: "publicSourceInventory", gapNotes: [])
        value.deliveryAddresses = streets
        return value
    }

    func testGluedUnitAfterKnownStreetSuffixPreservesLeadingZeros() {
        for (input, unit) in [("9400 BERMUDA RD255", "255"), ("9400 Bermuda Road0255", "0255")] {
            let parsed = DeliveryAddress.resolve(input, knownAddresses: streets)
            XCTAssertEqual(parsed.address, "9400 Bermuda Road")
            XCTAssertEqual(parsed.unit, unit)
            XCTAssertFalse(parsed.hasConflictingUnit)
        }
    }

    func testUnknownStreetAndExactLongerStreetAreNeverReassigned() {
        for input in ["9401 Bermuda Rd255", "9400 Unknown Rd255", "100 Route66"] {
            let parsed = DeliveryAddress.resolve(input, knownAddresses: streets + ["100 Route"])
            XCTAssertEqual(parsed.address, input)
            XCTAssertEqual(parsed.unit, "")
        }
        let parsed = DeliveryAddress.resolve("9400 Bermuda Rd255", knownAddresses: streets + ["9400 Bermuda Rd255"])
        XCTAssertEqual(parsed.address, "9400 Bermuda Rd255")
        XCTAssertEqual(parsed.unit, "")
    }

    func testGluedUnitCannotOverrideConflictingExplicitUnit() {
        let parsed = DeliveryAddress.resolve("9400 BERMUDA RD255", unit: "256", knownAddresses: streets)
        XCTAssertTrue(parsed.hasConflictingUnit)
    }

    func testReportedStreetFormatsRemainVisibleInApartmentRoute() throws {
        let original = [DeliveryStop(id: "first", sequence: 1, address: "9400 BERMUDA RD255"),
                        DeliveryStop(id: "second", sequence: 2, address: "9400 BERMUDA RD 126")]
        let plan = ApartmentRoutePlan.make(stops: original, communities: [community])
        XCTAssertEqual(plan.groups.map(\.id), ["copper-creek"])
        let group = try XCTUnwrap(plan.groups.first)
        XCTAssertEqual(group.stops.map(\.id), ["first", "second"])
        XCTAssertEqual(group.stops.map(\.address), ["9400 Bermuda Road", "9400 Bermuda Road"])
        XCTAssertEqual(group.stops.map(\.unit), ["255", "126"])
        XCTAssertTrue(plan.unmatched.isEmpty)
        XCTAssertEqual(original[0].address, "9400 BERMUDA RD255", "Route projection must not rewrite stored input")
    }

    func testCommunitySearchWithKnownAddressAndUnitRetainsStreetAndZIP() {
        for query in ["9400 BERMUDA RD255", "9400 Bermuda Road 126", "9400 Bermuda Rd255 89123"] {
            XCTAssertEqual(FinderSearch.communities(matching: query, in: [community]).map(\.id), ["copper-creek"], query)
        }
        XCTAssertTrue(FinderSearch.communities(matching: "9400 Bermuda Rd255 89014", in: [community]).isEmpty)
        XCTAssertTrue(FinderSearch.communities(matching: "9401 Bermuda Rd255", in: [community]).isEmpty)
        XCTAssertTrue(FinderSearch.communities(matching: "Apt 126", in: [community]).isEmpty)
        XCTAssertTrue(FinderSearch.communities(matching: "9401 Unknown Rd Apt 126", in: [community]).isEmpty)
    }

    func testBuildingPrefixedUnitRemainsDistinctWithoutAnExplicitCrosswalk() {
        let parsed = DeliveryAddress.resolve("9400 BERMUDA RD 126", unit: "D 126", knownAddresses: streets)
        XCTAssertEqual(parsed.unit, "D 126")
        XCTAssertTrue(parsed.hasConflictingUnit, "A building prefix must not be silently discarded")
    }

    func testFastAddressKeyAndNormalizedMatchReferenceRegexImplementation() throws {
        let localityRegex = try NSRegularExpression(pattern: LocalSearch.localitySuffixPattern)
        let postalRegex = try NSRegularExpression(pattern: #"\s+\d{5}(-\d{4})?$"#)
        let aliases = [
            "west": "w", "east": "e", "north": "n", "south": "s",
            "road": "rd", "street": "st", "avenue": "ave", "drive": "dr", "lane": "ln",
            "boulevard": "blvd", "court": "ct", "way": "wy", "parkway": "pkwy",
            "highway": "hwy", "circle": "cir", "place": "pl", "terrace": "ter",
            "trail": "trl", "point": "pt", "cove": "cv", "square": "sq"
        ]
        let posix = Locale(identifier: "en_US_POSIX")
        func referenceNormalized(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        func referenceAddressKey(_ address: String, stripPostalCode: Bool) -> String {
            var text = referenceNormalized(address)
            let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
            text = localityRegex.stringByReplacingMatches(in: text, range: fullRange, withTemplate: "")
            if let comma = text.firstIndex(of: ",") { text = String(text[..<comma]) }
            if stripPostalCode {
                let postalRange = NSRange(text.startIndex..<text.endIndex, in: text)
                text = postalRegex.stringByReplacingMatches(in: text, range: postalRange, withTemplate: "")
            }
            return text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
                .map { aliases[$0] ?? $0 }.joined(separator: " ")
        }
        let samples = [
            "", "   ", "\t\r\n", "89123", " 89123 ",
            "7075 W Gowan Rd", "7075 West Gowan Road", "3300 N Tenaya Way",
            "7075 W. Gowan Rd.", "7075 W Gowan Rd, Las Vegas, NV 89129",
            "7075 W Gowan Rd, Las Vegas, NV 89129-1234",
            "4425 W ROME BLVD 111 NORTH LAS VEGAS, NV 89084",
            "4425 W Rome Blvd, N. Las Vegas, NV 89084",
            "100 Main St Las Vegas NV 89101", "100 Main St Las Vegas 89101",
            "100 Main St Henderson 89052", "100 Main St Summerlin South NV",
            "100 Main St Summerlin South, Nevada 89135-4321",
            "100 Main St\nLas Vegas", "100 Main St\r\nHenderson, NV",
            "100 Las Vegas Blvd", "100 S Las Vegas Blvd", "100 Henderson Rd",
            "100 Paradise Rd NV", "100 Paradise Rd Nevada", "100 Nevada Way",
            "100 Tenaya Way", "100 W Tropicana Ave", "100 Sierra Vista Dr",
            "100 Main St\tNV", "100 Main St 89123", "100 Main St 89123-4567",
            "100 Main St 1234", "100 Main St, Unit 101", "100 Main St 89123,",
            "100 Main St.", "100 Inv", "100 Avenida", "100 Café Rd",
            "100 Señor Dr, Las Vegas NV 89101", "9400 BERMUDA RD255",
            "9400 Bermuda Road0255", "123 Blue Diamond Rd, Blue Diamond, NV 89004",
            "500 Nellis Blvd, Sunrise Manor NV 89110", "500 Boulder Hwy, Boulder City NV",
            "7089 N Aliante Pkwy", "7089 Aliante Pkwy", "  UNIT 105-A  "
        ]
        for sample in samples {
            XCTAssertEqual(LocalSearch.normalized(sample), referenceNormalized(sample), "normalized mismatch for \(sample)")
            XCTAssertEqual(LocalSearch.addressKey(sample, stripPostalCode: true),
                           referenceAddressKey(sample, stripPostalCode: true), "addressKey(strip:true) mismatch for \(sample)")
            XCTAssertEqual(LocalSearch.addressKey(sample, stripPostalCode: false),
                           referenceAddressKey(sample, stripPostalCode: false), "addressKey(strip:false) mismatch for \(sample)")
        }
    }

    func testCommunityIndexAndDirectoryIndexMatchLegacyBehaviorAtScale() throws {
        var list: [Community] = [community]
        let zips = ["89113", "89148", "89129", "89084", "89123", "89052", "89117"]
        for i in 1...2_460 {
            let zip = zips[i % zips.count]
            var c = Community(
                id: "comm-\(i)",
                name: i == 777 ? "Bloom Apartment Homes" : "Valley Villas \(i)",
                address: i == 777 ? "7075 W Gowan Rd" : "\(1000 + i) W Sample \(i % 2 == 0 ? "Rd" : "Blvd")",
                zip: zip,
                aliases: i == 777 ? ["Bloom on Tenaya"] : ["Villas \(i)"],
                sourceIDs: ["src-1"],
                researchStatus: "sourceMapped",
                gapNotes: []
            )
            if i == 777 { c.deliveryAddresses = ["3300 N Tenaya Way"] }
            list.append(c)
        }
        let index = FinderSearch.CommunityIndex(communities: list)
        let queries = [
            "", "   ", "bloom", "bloo", "7075", "7075 gowan", "3300 tenaya", "89129",
            "9400 BERMUDA RD255", "9400 Bermuda Road 126", "9400 Bermuda Rd255 89123",
            "9400 Bermuda Rd255 89014", "villas 1234", "89113-1234", "copper creek",
            "nonexistent-xyz"
        ]
        for q in queries {
            let expected = FinderCommunityOrder.ordered(FinderSearch.communities(matching: q, in: list)).map(\.id)
            let actual = index.matching(q).map(\.id)
            XCTAssertEqual(actual, expected, "CommunityIndex mismatch for query '\(q)'")
        }

        // Verify DirectoryIndex matches ApartmentRoutePlan.make(stops:communities:) identically.
        let stops = [
            DeliveryStop(id: "s1", sequence: 1, address: "7075 W GOWAN RD 2059"),
            DeliveryStop(id: "s2", sequence: 2, address: "3300 TENAYA WAY", unit: "1124"),
            DeliveryStop(id: "s3", sequence: 3, address: "9400 BERMUDA RD255"),
            DeliveryStop(id: "s4", sequence: 4, address: "9999 UNKNOWN ST", unit: "10")
        ]
        let dirIndex = ApartmentRoutePlan.DirectoryIndex(communities: list, precomputedResolver: index.resolver)
        let legacyPlan = ApartmentRoutePlan.make(stops: stops, communities: list)
        let fastPlan = ApartmentRoutePlan.make(stops: stops, directory: dirIndex)
        XCTAssertEqual(fastPlan.groups.map(\.id), legacyPlan.groups.map(\.id))
        XCTAssertEqual(fastPlan.groups.map { $0.stops.map(\.unit) }, legacyPlan.groups.map { $0.stops.map(\.unit) })
        XCTAssertEqual(fastPlan.unmatched.map(\.id), legacyPlan.unmatched.map(\.id))
        XCTAssertEqual(fastPlan.excluded.map(\.id), legacyPlan.excluded.map(\.id))

        // Keystroke latency check across 2,461 communities (even in Debug builds, must stay super fast).
        let start = Date()
        for _ in 0..<25 {
            _ = index.matching("bloom")
            _ = index.matching("7075 gowan")
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.5, "50 indexed picker queries across 2,461 communities took \(elapsed)s")
    }
}
