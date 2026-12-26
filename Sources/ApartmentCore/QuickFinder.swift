import Foundation

/// An interactive lookup has two stages. Filter the small in-memory directory
/// first. Only fetch place records once the user has narrowed the property.
public struct QuickFinder: Sendable {
    public let property: String
    public let unit: String
    public let conflict: Bool
    public let communities: [Community]
    public let loadIDs: [String]
    private let streets: [String: Set<String>]
    private let displayStreet: [String: String]
    private let literalUnit: String
    private let needsUnitChoice: Bool

    public struct Units: Sendable {
        public let exact: [Place]
        public let labelSuggestions: [Place]
        public let prefixes: [Place]
        public var rows: [Place] { exact + labelSuggestions + prefixes }
        /// A keyboard submission may open only a unique, complete unit match.
        /// A visible prefix suggestion always needs an explicit tap.
        public let direct: Place?
        public let addressPins: [Place]
        public static let empty = Units(exact: [], labelSuggestions: [], prefixes: [], direct: nil, addressPins: [])
    }

    public init(address: String, unit: String = "", selectedID: String? = nil,
                index: FinderSearch.CommunityIndex) {
        // Foundation regular expressions and address normalization create
        // short-lived Objective-C objects. Drain them with each query, even
        // when the caller runs many lookups on one background task.
        let (input, separate) = withAutoreleasePool {
            (Self.parse(address, index: index), Self.cleanUnit(unit))
        }
        let suggesting = input.matches.isEmpty && input.unit.isEmpty && unit.isEmpty && selectedID == nil
        property = suggesting ? "" : input.property
        self.unit = separate.isEmpty ? input.unit : separate
        literalUnit = LocalSearch.normalized(separate.isEmpty ? input.unit : unit)
        needsUnitChoice = input.possibleZIP && separate.isEmpty
        conflict = input.conflict || (!separate.isEmpty && !input.unit.isEmpty &&
            LocalSearch.normalized(separate) != LocalSearch.normalized(input.unit))
        let matches: [Community]
        if let selectedID {
            matches = input.property.isEmpty ? [index.communitiesByID[selectedID]].compactMap { $0 }
                : input.matches.filter { $0.id == selectedID }
        } else {
            matches = suggesting ? index.suggestions(forPrefix: address) : input.matches
        }
        communities = matches
        // Never pick an arbitrary subset of a broad query. Show all properties
        // and let the user narrow before paying the cost of disk reads.
        let fetch = !suggesting && !conflict && (selectedID != nil || (!self.unit.isEmpty && matches.count <= 4))
        loadIDs = fetch ? matches.map(\.id) : []

        lazy var query = FinderSearch.Query(input.property)
        var restrictions: [String: Set<String>] = [:]
        var displays: [String: String] = [:]
        for id in input.exactStreet == nil ? loadIDs : matches.map(\.id) {
            guard let community = index.communitiesByID[id] else { continue }
            if let streetKey = input.exactStreet {
                displays[id] = streetKey
                restrictions[id] = index.equivalentStreetKeys[streetKey] ?? [streetKey]
            } else if !input.isLabel && !index.matchesNameOrAlias(query, communityID: id) {
                // Matching a house number or a street in a multi-address complex
                // must not silently return a unit at a neighboring street.
                var keys = Set<String>()
                for street in community.matchingAddresses {
                    if query.matches([street, community.name] + community.aliases) {
                        keys.insert(LocalSearch.addressKey(street))
                    }
                }
                if keys.count == 1 { displays[id] = keys.first }
                let literalKeys = keys
                for key in literalKeys {
                    if let variants = index.equivalentStreetKeys[key] { keys.formUnion(variants) }
                }
                restrictions[id] = keys
            }
        }
        displayStreet = displays
        streets = restrictions
    }

    /// Show the address that narrowed the search when the property has
    /// multiple streets. Keep the primary address for a property-wide query.
    public func displayAddress(for community: Community) -> String {
        guard let key = displayStreet[community.id] else {
            return community.address
        }
        return community.matchingAddresses.first { LocalSearch.addressKey($0) == key } ?? community.address
    }

    public func units(in places: [Place]) -> Units {
        guard !conflict, !loadIDs.isEmpty else { return .empty }
        let wanted = LocalSearch.normalized(unit)
        var exact: [Place] = [], alternate: [Place] = [], suggestions: [Place] = []
        var addressKeys: [String: String] = [:]
        var seen = Set<String>()
        func allowedAddress(_ place: Place) -> Bool {
            guard let allowed = streets[place.communityID] else { return true }
            let street = addressKeys[place.address] ?? LocalSearch.addressKey(place.address)
            addressKeys[place.address] = street
            return allowed.contains(street)
        }
        for place in places where place.referenceKind == nil && loadIDs.contains(place.communityID) {
            // Some properties also have group labels like building 72 or
            // section D. They remain available in Map tools, never as doors.
            guard place.kind == .unitPosition || place.kind == .door else { continue }
            let key = LocalSearch.normalized(place.unit)
            guard !key.isEmpty else { continue }
            let literal = key == literalUnit
            let fallback = !wanted.isEmpty && (key == wanted ||
                (Self.mayHavePrefix(key) && LocalSearch.normalized(Self.cleanUnit(key)) == wanted))
            guard literal || fallback || key.hasPrefix(wanted) else { continue }
            guard allowedAddress(place), seen.insert(place.id).inserted else { continue }
            if literal { exact.append(place) }
            else if fallback { alternate.append(place) }
            else { suggestions.append(place) }
        }
        // Prefer a printed label exactly as typed. El Parque, for example,
        // has both “136” and “APT 136” at the same physical location.
        if exact.isEmpty { exact = alternate }
        exact.sort(by: Self.precedes)
        suggestions.sort(by: Self.precedes)
        let direct = !needsUnitChoice && communities.count == 1 && exact.count == 1 && exact[0].identityUncertain != true
            ? exact.first : nil
        // Keep these separate from exact matches. A different spelling or
        // a missing building code always needs the driver's explicit tap.
        var labels: [Place] = []
        if exact.isEmpty && !wanted.isEmpty && !needsUnitChoice {
            let spellings = Self.unitSpellings(wanted)
            let digits = wanted.utf8.allSatisfy { (48...57).contains($0) }
            if digits || !spellings.isEmpty {
                for place in places where place.referenceKind == nil && loadIDs.contains(place.communityID) {
                    guard place.kind == .unitPosition || place.kind == .door else { continue }
                    let key = LocalSearch.normalized(place.unit)
                    if digits {
                        guard !place.building.isEmpty, key.hasSuffix(wanted) else { continue }
                        let building = LocalSearch.normalized(place.building)
                        guard !building.isEmpty, building.utf8.allSatisfy({
                            (48...57).contains($0) || (97...122).contains($0)
                        }) else { continue }
                        // Never split a plain numeric label like 1101 into 1 and 101.
                        guard key == building + "-" + wanted || key == building + " " + wanted ||
                              (building.utf8.allSatisfy({ (97...122).contains($0) }) && key == building + wanted)
                        else { continue }
                    } else if !spellings.contains(key) { continue }
                    guard allowedAddress(place), seen.insert(place.id).inserted else { continue }
                    labels.append(place)
                }
                labels.sort(by: Self.precedes)
            }
        }
        let references = exact.isEmpty && labels.isEmpty && suggestions.isEmpty ? addressPins(in: places) : []
        return Units(exact: exact, labelSuggestions: labels, prefixes: suggestions, direct: direct, addressPins: references)
    }

    /// One letter alongside digits. Preserve zeros, fractions, punctuation
    /// between numbers and any compound delivery label.
    private static func unitSpellings(_ key: String) -> Set<String> {
        guard let first = key.first, let last = key.last else { return [] }
        let before = first.isASCII && first.isLetter
        guard before || (last.isASCII && last.isLetter) else { return [] }
        var digits = before ? key.dropFirst() : key.dropLast()
        if let separator = before ? digits.first : digits.last, "- ‐‑–".contains(separator) {
            digits = before ? digits.dropFirst() : digits.dropLast()
        }
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return [] }
        let left = before ? String(first) : String(digits)
        let right = before ? String(digits) : String(last)
        return Set(["", "-", " ", "‐", "‑", "–"].map { left + $0 + right })
    }

    /// A street-addressed home may legitimately have no apartment number.
    /// Offer a separately labeled map only if this exact scope has no units.
    /// Never let a building enter the exact/prefix lists or automatic selection.
    private func addressPins(in places: [Place]) -> [Place] {
        guard communities.count == 1, let id = loadIDs.first else { return [] }
        let allowed = streets[id]
        var addresses: [String: Place] = [:]
        var ambiguous = Set<String>()
        for place in places where place.communityID == id && place.referenceKind == nil {
            guard place.kind == .building || place.kind == .unitPosition || place.kind == .door else { continue }
            let street = LocalSearch.addressKey(place.address)
            if street.isEmpty || allowed?.contains(street) == false { continue }
            if !LocalSearch.normalized(place.unit).isEmpty {
                if place.kind != .building { return [] }
                continue
            }
            guard place.kind != .door, place.coordinate.isValid else { continue }
            if let previous = addresses[street], previous.coordinate != place.coordinate {
                ambiguous.insert(street)
            } else {
                addresses[street] = place
            }
        }
        return addresses.filter { !ambiguous.contains($0.key) }.map(\.value).sorted(by: Self.precedes)
    }

    private static func precedes(_ lhs: Place, _ rhs: Place) -> Bool {
        for (left, right) in [(lhs.unit, rhs.unit), (lhs.address, rhs.address),
                              (lhs.building, rhs.building), (lhs.floor, rhs.floor)] where left != right {
            let order = left.compare(right, options: [.caseInsensitive, .numeric])
            if order != .orderedSame { return order == .orderedAscending }
        }
        let left = lhs.finderEntrance?.rawValue ?? 2
        let right = rhs.finderEntrance?.rawValue ?? 2
        if left != right { return left < right }
        return lhs.id < rhs.id
    }

    public struct RouteChoice: Identifiable, Sendable {
        public let groupID: String
        public let stopID: String?
        public let name: String
        public let address: String
        public let detail: String
        public var id: String { groupID + "|" + (stopID ?? "") }
    }

    /// Each displayed unit is linked to that stop. A partial match in a group
    /// must not open the first unrelated delivery in the queue.
    public static func routeChoices(in groups: [ApartmentGroup], unit: String) -> [RouteChoice] {
        let key = LocalSearch.normalized(cleanUnit(unit))
        var exact: [RouteChoice] = [], prefix: [RouteChoice] = []
        for group in groups {
            let pending = group.stops.filter { !$0.completed }
            guard !pending.isEmpty else { continue }
            if key.isEmpty {
                let summary = pending.lazy.filter { !$0.unit.isEmpty }.prefix(4)
                    .map { "#\($0.unit)" }.joined(separator: "  ")
                exact.append(RouteChoice(groupID: group.id, stopID: nil, name: group.name,
                                         address: group.address, detail: summary))
            } else {
                for stop in pending {
                    let candidate = LocalSearch.normalized(cleanUnit(stop.unit))
                    guard candidate.hasPrefix(key) else { continue }
                    let item = RouteChoice(groupID: group.id, stopID: stop.id, name: group.name,
                                           address: stop.address, detail: "Unit \(stop.unit) · Stop \(stop.sequenceLabel)")
                    if candidate == key { exact.append(item) } else { prefix.append(item) }
                }
            }
        }
        return exact + prefix
    }

    private struct Input {
        var property: String
        var unit: String
        var matches: [Community]
        var exactStreet: String?
        var isLabel = false
        var conflict = false
        var possibleZIP = false
    }

    private static let unitPrefix = try! NSRegularExpression(
        pattern: #"(?i)^(?:(?:apt|apartment|unit|suite|ste)\.?(?:[\s#]+|(?=\d))|#\s*)(?=[a-z0-9])"#)
    private static let explicitSuffix = try! NSRegularExpression(
        pattern: #"(?i)(?:[,\s]+(?:apt|apartment|unit|suite|ste)(?:\.?[\s#]+|\.?(?=\d))|[,\s]*#\s*)([a-z0-9][a-z0-9_-]*(?:\s+[a-z]|\s+\d+(?:/\d+)?|/\d+)?)$"#)

    private static func mayHavePrefix(_ key: String) -> Bool {
        key.first == "#" || key.hasPrefix("apt") || key.hasPrefix("apartment") ||
            key.hasPrefix("unit") || key.hasPrefix("suite") || key.hasPrefix("ste")
    }

    private static func cleanUnit(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mayHavePrefix(LocalSearch.normalized(text)) else { return text }
        return unitPrefix.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                   withTemplate: "")
    }

    private static func parse(_ address: String, index: FinderSearch.CommunityIndex) -> Input {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return Input(property: "", unit: "", matches: []) }
        let names = index.exactLabels(text)
        if !names.isEmpty { return Input(property: text, unit: "", matches: names, isLabel: true) }
        // Already-canonical streets need no ZIP or suffix inference.
        if index.knownAddressSet.contains(text) {
            let key = LocalSearch.addressKey(text)
            if let sites = index.communitiesByAddressKey[key] {
                return Input(property: text, unit: "", matches: sites, exactStreet: key)
            }
        }
        let raw = FinderSearch.Query(text)
        guard !raw.terms.isEmpty || raw.postalCode != nil else {
            return Input(property: text, unit: "", matches: [])
        }
        let locality = LocalSearch.localitySuffixRange(in: text)
        let trimmed = String(text[..<(locality?.lowerBound ?? text.endIndex)])
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.\r\n\t"))
        func lookup(_ property: String, _ unit: String, zip: String?) -> Input {
            let exactNames = index.exactLabels(property)
            if !exactNames.isEmpty {
                let filtered = exactNames.filter { site in zip.map { site.searchableZIPs.contains($0) } ?? true }
                let display = zip.map { "\(property) \($0)" } ?? property
                return Input(property: display, unit: unit, matches: filtered, isLabel: true)
            }
            let withZIP = zip.map { property.hasSuffix($0) ? property : "\(property) \($0)" } ?? property
            let resolved = index.resolver.resolve(property)
            let key = LocalSearch.addressKey(resolved.address)
            if resolved.unit.isEmpty, let streetMatches = index.communitiesByAddressKey[key] {
                let valid = streetMatches.filter { community in zip.map { community.searchableZIPs.contains($0) } ?? true }
                return Input(property: withZIP, unit: unit, matches: valid, exactStreet: key)
            }
            let matches = property.isEmpty ? [] : index.matching(withZIP)
            return Input(property: withZIP, unit: unit, matches: matches)
        }
        if locality != nil && !index.exactLabels(trimmed).isEmpty {
            return lookup(trimmed, "", zip: raw.postalCode)
        }
        let split = trimmed.lastIndex { $0.isWhitespace || $0 == "," }
        let suffixToken = split.map { String(trimmed[trimmed.index(after: $0)...]) } ?? ""
        let prefix = split.map { String(trimmed[..<$0]).trimmingCharacters(in: CharacterSet(charactersIn: " ,\t\r\n")) } ?? ""
        let letter = suffixToken.count == 1 && suffixToken.allSatisfy(\.isLetter)
        let isToken = (letter || suffixToken.contains(where: \.isNumber)) &&
            suffixToken.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let zipCanBeUnit = locality == nil && raw.postalCode == suffixToken
        // Prioritize a whole name such as "Patio Homes Unit 3" before
        // applying a suffix to it. Avoid splitting a true local ZIP.
        if isToken, !prefix.isEmpty, !zipCanBeUnit, !index.exactLabels(prefix).isEmpty {
            return lookup(prefix, suffixToken, zip: raw.postalCode)
        }
        if let match = explicitSuffix.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let suffix = Range(match.range, in: trimmed), let value = Range(match.range(at: 1), in: trimmed) {
            var property = String(trimmed[..<suffix.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let label = String(trimmed[value])
            if index.exactLabels(property).isEmpty,
               let repeated = explicitSuffix.firstMatch(in: property, range: NSRange(property.startIndex..., in: property)),
               let previous = Range(repeated.range(at: 1), in: property),
               let part = Range(repeated.range, in: property) {
                guard LocalSearch.normalized(String(property[previous])) == LocalSearch.normalized(label) else {
                    return Input(property: property, unit: label, matches: [], conflict: true)
                }
                property = String(property[..<part.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !property.isEmpty, index.exactLabels(property).isEmpty {
                let prior = index.resolver.resolve(property)
                if !prior.unit.isEmpty, index.communitiesByAddressKey[LocalSearch.addressKey(prior.address)] != nil {
                    guard LocalSearch.normalized(prior.unit) == LocalSearch.normalized(label) else {
                        return Input(property: property, unit: label, matches: [], conflict: true)
                    }
                    property = prior.address
                }
            }
            // A marked five-digit unit is not a ZIP. A postal code in the
            // separately recognized city/state suffix still constrains the site.
            return lookup(property, label, zip: locality == nil ? nil : raw.postalCode)
        }
        let resolved = index.resolver.resolve(text)
        if !resolved.unit.isEmpty, resolved.unit.contains(where: \.isNumber),
           index.communitiesByAddressKey[LocalSearch.addressKey(resolved.address)] != nil {
            return lookup(resolved.address, resolved.unit, zip: raw.postalCode)
        }
        // Preserve numeric property names, house numbers and ZIPs before
        // considering a trailing token to be a shorthand unit.
        let whole = lookup(trimmed, "", zip: raw.postalCode)
        guard whole.matches.isEmpty, !prefix.isEmpty, isToken else { return whole }
        if zipCanBeUnit {
            // Some complexes have five-digit units such as 10304. Require
            // a full property or street and an explicit tap on the result.
            // Reserve Nevada ZIPs and never reinterpret an address locality.
            guard !suffixToken.hasPrefix("89"), !suffixToken.hasPrefix("889"),
                  !trimmed.contains(",") else { return whole }
            var candidate = lookup(prefix, suffixToken, zip: nil)
            guard candidate.exactStreet != nil || candidate.isLabel else { return whole }
            candidate.possibleZIP = true
            return candidate
        }
        guard raw.postalCode == nil || locality != nil else { return whole }
        let shorthand = lookup(prefix, suffixToken, zip: raw.postalCode)
        if letter, ["n", "s", "e", "w"].contains(suffixToken.lowercased()),
           !shorthand.isLabel, shorthand.exactStreet == nil { return whole }
        return shorthand.matches.isEmpty ? whole : shorthand
    }
}

public extension Place {
    /// Keep the floor's qualifier. A printed historical level or an
    /// inference does not certify a current entry on that level.
    var finderUnitTitle: String {
        var parts = ["Unit \(unit)"]
        if !building.isEmpty { parts.append("Bldg \(building)") }
        if let side = entranceSideEstimate, let value = side.dwellingFloor, !value.isEmpty {
            switch side.dwellingFloorEvidence {
            case .currentExplicit: parts.append("Floor \(value)")
            case .historicalExplicit: parts.append("Floor \(value) (historical)")
            case .inferred: parts.append("Floor \(value) (est.)")
            case .unknown: break
            }
        } else if !floor.isEmpty {
            parts.append("Floor \(floor)")
        }
        return parts.joined(separator: " · ")
    }
}

public extension Place {
    var isCheckedFinderDoor: Bool {
        kind == .door && verification == .fieldVerified && identityUncertain != true
    }
    private var finderPlanOnly: Bool {
        identityUncertain == true && (notes.hasPrefix("Planned location only.") || notes.hasPrefix("Planned unit."))
    }

    fileprivate enum FinderEntrance: Int { case main, side }

    fileprivate var finderEntrance: FinderEntrance? {
        guard identityUncertain == true, verification == .estimated, kind == .unitPosition else { return nil }
        if notes.hasPrefix("Main entrance.") { return .main }
        if notes.hasPrefix("Side entrance.") { return .side }
        return nil
    }

    /// Compare only like-for-like estimates. Two buildings or two streets
    /// with the same number are different destinations, never a pin toggle.
    func finderAlternate(in peers: [Place]) -> Place? {
        guard kind == .unitPosition, verification == .estimated, referenceKind == nil,
              identityUncertain == true, !unit.isEmpty else { return nil }
        var candidate: Place?
        for other in peers where other.id != id && other.unit == unit && other.communityID == communityID &&
            other.address == address && other.building == building && other.floor == floor &&
            other.finderUnitTitle == finderUnitTitle && other.referenceKind == nil &&
            (other.kind == .unitPosition || other.kind == .door) {
            guard candidate == nil, other.identityUncertain == true, other.kind == .unitPosition,
                  other.verification == .estimated, other.coordinate != coordinate else { return nil }
            candidate = other
        }
        return candidate
    }

    /// Relative position of the two markers. This says nothing about the
    /// direction that either door faces, or which entrance is usable.
    func finderChoiceCaption(comparedWith other: Place) -> String {
        if let entry = finderEntrance, let second = other.finderEntrance, entry != second {
            return finderEvidenceTitle
        }
        let dy = coordinate.latitude - other.coordinate.latitude
        let dx = (coordinate.longitude - other.coordinate.longitude) *
            cos((coordinate.latitude + other.coordinate.latitude) * .pi / 360)
        let direction = abs(dx) > abs(dy) ? (dx > 0 ? "East" : "West") : (dy > 0 ? "North" : "South")
        return direction + (finderPlanOnly ? " pin · Plan only" : " pin · Check entrance")
    }

    // A unit can be searchable even when its only known location is the
    // front office, a building, or a parcel. Keep that limit visible on
    // the result row and the map, even if multiple records share the point.
    private var finderReferenceWarning: String? {
        guard kind == .unitPosition, identityUncertain == true, verification == .estimated,
              entranceSideEstimate == nil else { return nil }
        if notes.hasPrefix("Property entrance only.") { return "Property entrance only" }
        if notes.hasPrefix("Building entrance only.") { return "Building entrance only" }
        if notes.hasPrefix("Shared property reference") { return "Property only · Check unit" }
        if notes.hasPrefix("Shared building reference") || notes.hasPrefix("Shared building estimate.") ||
            notes.hasPrefix("Shared building area.") || notes.hasPrefix("Shared building-area estimate.") ||
            notes.hasPrefix("Building only.") || notes.hasPrefix("Building only,") ||
            notes.hasPrefix("District building location only.") || notes.hasPrefix("Building reference shared by ") {
            return "Building only · Check unit"
        }
        return nil
    }

    var finderEvidenceTitle: String {
        if finderPlanOnly { return "Plan only · Check access" }
        if let warning = finderReferenceWarning { return warning }
        if let role = finderEntrance {
            if role == .main { return "Main entrance · Estimated" }
            return notes.hasPrefix("Side entrance. Private access") ? "Private · Use main entrance" : "Side entrance · Estimated"
        }
        guard identityUncertain == true else { return pinEvidenceLabel }
        return verification == .estimated ? "Estimated · Check unit and building" : "Check unit and building"
    }

    /// Preserve a short source instruction if the documented entry may be
    /// on a different floor. Coordinate sharing means the same point on the
    /// map, without inferring the number of doors or a common entrance.
    func finderPinCaption(in peers: [Place]) -> String {
        guard kind == .unitPosition else { return finderEvidenceTitle }
        if let other = finderAlternate(in: peers) { return finderChoiceCaption(comparedWith: other) }
        if finderPlanOnly { return finderEvidenceTitle }
        if let warning = finderReferenceWarning { return warning }
        if verification == .estimated, let side = entranceSideEstimate {
            let entry = side.entryLevelDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            if entry.count <= 64, !entry.contains(where: { $0.isNewline }),
               entry.localizedCaseInsensitiveContains("stair") {
                return "Estimated · " + entry
            }
        }
        if peers.contains(where: { other in
            other.id != id && other.communityID == communityID && !other.unit.isEmpty &&
            other.referenceKind == nil && other.coordinate == coordinate &&
            (other.kind == .unitPosition || other.kind == .door)
        }) {
            return "Shared pin · Check unit and building"
        }
        return finderEvidenceTitle
    }
}
