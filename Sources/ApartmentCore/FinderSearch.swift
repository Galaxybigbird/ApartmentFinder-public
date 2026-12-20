import Foundation

/// Finder queries are separate from exact manifest-address and door matching.
public enum FinderSearch {
    /// Pre-tokenized, pre-ordered search index for instant (<1 ms) community picker
    /// filtering and Finder lookups across 2,400+ communities.
    public struct CommunityIndex: Sendable {
        private struct Entry: Sendable {
            let community: Community
            let zips: Set<String>
            let words: [String]
            let wordSet: Set<String>
            let nameAndAliasWords: [String]
            let nameAndAliasWordSet: Set<String>
        }

        public let orderedCommunities: [Community]
        public let communitiesByID: [String: Community]
        public let communitiesByAddressKey: [String: [Community]]
        public let resolver: DeliveryAddress.Resolver
        public let knownAddresses: [String]
        internal let knownAddressSet: Set<String>
        internal let equivalentStreetKeys: [String: Set<String>]
        private let knownStreetKeys: Set<String>
        private let entries: [Entry]
        private let entryByID: [String: Int]
        private let entriesByLabel: [String: [Int]]

        public init(communities: [Community]) {
            let ordered = FinderCommunityOrder.ordered(communities)
            self.orderedCommunities = ordered
            var byID: [String: Community] = [:]
            byID.reserveCapacity(ordered.count)
            var byAddrKey: [String: [Community]] = [:]
            byAddrKey.reserveCapacity(ordered.count * 2)
            var allAddresses: [String] = []
            allAddresses.reserveCapacity(ordered.count * 2)
            var uniqueAddressPairs: [(address: String, key: String)] = []
            uniqueAddressPairs.reserveCapacity(ordered.count * 2)
            var addrSet = Set<String>()
            addrSet.reserveCapacity(ordered.count * 2)
            var streetKeys = Set<String>()
            streetKeys.reserveCapacity(ordered.count * 2)
            var labelIndex: [String: [Int]] = [:]
            var builtEntries: [Entry] = []
            builtEntries.reserveCapacity(ordered.count)
            var indexByID: [String: Int] = [:]
            indexByID.reserveCapacity(ordered.count)

            for community in ordered {
                if byID[community.id] == nil { byID[community.id] = community }
                // Deduplicate matching addresses + compute addressKey in a single pass.
                var localSeen = Set<String>()
                var matchingPairs: [(address: String, key: String)] = []
                let primaryKey = LocalSearch.addressKey(community.address)
                if !primaryKey.isEmpty && localSeen.insert(primaryKey).inserted {
                    matchingPairs.append((community.address, primaryKey))
                }
                if let aliases = community.deliveryAddresses {
                    for addr in aliases {
                        let k = LocalSearch.addressKey(addr)
                        if !k.isEmpty && localSeen.insert(k).inserted {
                            matchingPairs.append((addr, k))
                        }
                    }
                }
                for (addr, k) in matchingPairs {
                    if addrSet.insert(addr).inserted {
                        allAddresses.append(addr)
                        uniqueAddressPairs.append((addr, k))
                    }
                    streetKeys.insert(k)
                    byAddrKey[k, default: []].append(community)
                }
                let zips = Set(community.searchableZIPs)
                var words: [String] = []
                var wordSet = Set<String>()
                var nameWords: [String] = []
                var nameWordSet = Set<String>()
                func addKeyTokens(_ key: String, alsoName: Bool) {
                    for part in key.split(separator: " ") {
                        let w = String(part)
                        if wordSet.insert(w).inserted { words.append(w) }
                        if alsoName && nameWordSet.insert(w).inserted { nameWords.append(w) }
                    }
                }
                func addWords(_ raw: String, alsoName: Bool) {
                    addKeyTokens(LocalSearch.addressKey(raw, stripPostalCode: false), alsoName: alsoName)
                }
                addWords(community.name, alsoName: true)
                for z in community.searchableZIPs {
                    if !z.isEmpty && z.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) {
                        if wordSet.insert(z).inserted { words.append(z) }
                    } else {
                        addWords(z, alsoName: false)
                    }
                }
                for (addr, k) in matchingPairs {
                    // Reuse `k` directly unless `addr` is non-ASCII, contains a comma, or ends with a digit/whitespace.
                    let canReuseStrippedKey = addr.utf8.allSatisfy({ $0 < 0x80 }) &&
                        !addr.utf8.contains(44) &&
                        !(addr.utf8.last.map { ($0 >= 48 && $0 <= 57) || $0 <= 32 } ?? false)
                    if canReuseStrippedKey {
                        addKeyTokens(k, alsoName: false)
                    } else {
                        addWords(addr, alsoName: false)
                    }
                }
                for alias in community.aliases { addWords(alias, alsoName: true) }
                let idx = builtEntries.count
                for label in Set(([community.name] + community.aliases).map(LocalSearch.normalized)) where !label.isEmpty {
                    labelIndex[label, default: []].append(idx)
                }
                if indexByID[community.id] == nil { indexByID[community.id] = idx }
                builtEntries.append(Entry(
                    community: community,
                    zips: zips,
                    words: words,
                    wordSet: wordSet,
                    nameAndAliasWords: nameWords,
                    nameAndAliasWordSet: nameWordSet
                ))
            }
            self.communitiesByID = byID
            self.communitiesByAddressKey = byAddrKey
            self.equivalentStreetKeys = Self.equivalentStreets(byAddrKey)
            self.knownAddresses = allAddresses
            self.knownAddressSet = addrSet
            self.knownStreetKeys = streetKeys
            self.resolver = DeliveryAddress.Resolver(precomputedUniqueAddressKeys: uniqueAddressPairs)
            self.entries = builtEntries
            self.entryByID = indexByID
            self.entriesByLabel = labelIndex
        }

        /// Collapse only the spellings the catalog actually declares. A
        /// second owner or opposing directions make the whole group unsafe.
        /// Keep literal keys untouched for delivery imports and display.
        private static func equivalentStreets(_ byStreet: [String: [Community]]) -> [String: Set<String>] {
            var directed: [String: [String]] = [:]
            for street in byStreet.keys {
                if let base = LocalSearch.directionalStrippedKey(street) {
                    directed[base, default: []].append(street)
                }
            }
            var safe: [String: Set<String>] = [:]
            for (base, directions) in directed {
                guard let first = directions.first,
                      directions.count > 1 || byStreet[base] != nil,
                      directions.allSatisfy({ LocalSearch.sameStreetIgnoringDirectional(first, $0) }) else { continue }
                var group = Set(directions)
                if byStreet[base] != nil { group.insert(base) }
                guard let owner = byStreet[first]?.first?.id,
                      group.allSatisfy({ byStreet[$0]?.count == 1 && byStreet[$0]?.first?.id == owner }) else { continue }
                for key in group { safe[key] = group }
            }
            return safe
        }

        /// Preserve literal property names such as “Pacific Harbor #1” before
        /// interpreting the suffix of a combined search as a delivery unit.
        func exactLabels(_ text: String) -> [Community] {
            (entriesByLabel[LocalSearch.normalized(text)] ?? []).map { entries[$0].community }
        }

        /// Partial house numbers and alphanumeric names are for suggestions
        /// only. Never feed a prefix into address or door resolution.
        func suggestions(forPrefix text: String) -> [Community] {
            let term = LocalSearch.normalized(text)
            guard term.count >= 2, term.contains(where: \.isNumber),
                  term.allSatisfy({ $0.isLetter || $0.isNumber }) else { return [] }
            return entries.compactMap { entry in
                entry.words.contains { $0.hasPrefix(term) } ? entry.community : nil
            }
        }

        /// Exact equivalent of `FinderCommunityOrder.ordered(FinderSearch.communities(matching: query, in: communities))`.
        public func matching(_ rawQuery: String) -> [Community] {
            if rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return orderedCommunities
            }
            let parsed = resolver.resolve(rawQuery)
            let knownStreet = !parsed.unit.isEmpty && !parsed.hasConflictingUnit &&
                knownStreetKeys.contains(LocalSearch.addressKey(parsed.address))
            let rawPostal = Query(rawQuery).postalCode
            let query = Query(knownStreet ? parsed.address : rawQuery, postalCode: rawPostal)
            if query.terms.isEmpty && query.postalCode == nil {
                return orderedCommunities
            }
            var result: [Community] = []
            for entry in entries {
                if let zip = query.postalCode, !entry.zips.contains(zip) { continue }
                if query.matches(words: entry.words, wordSet: entry.wordSet) {
                    result.append(entry.community)
                }
            }
            return result
        }

        /// Exact O(1) equivalent of `FinderSearch.community(for: place, in: communities)`.
        public func community(for place: Place) -> Community? {
            let key = LocalSearch.addressKey(place.address)
            let owned = communitiesByID[place.communityID]
            if let owned, owned.matchingAddresses.contains(where: { LocalSearch.addressKey($0) == key }) { return owned }
            let matches = communitiesByAddressKey[key] ?? []
            guard matches.count == 1, var display = matches.first else {
                guard matches.isEmpty, var custom = owned else { return nil }
                custom.address = place.address; custom.deliveryAddresses = [place.address]; custom.countyZIPs = nil
                return custom
            }
            display.id = place.communityID; display.address = place.address
            return display
        }

        fileprivate func resolveForLocations(_ address: String, unit: String, places: [Place]) -> DeliveryAddress {
            var extraAddresses: [String] = []
            var seenExtra = Set<String>()
            for p in places where !knownAddressSet.contains(p.address) {
                if seenExtra.insert(p.address).inserted { extraAddresses.append(p.address) }
            }
            if extraAddresses.isEmpty {
                return resolver.resolve(address, unit: unit)
            }
            return DeliveryAddress.Resolver(knownAddresses: knownAddresses + extraAddresses).resolve(address, unit: unit)
        }

        func matchesNameOrAlias(_ query: Query, communityID: String) -> Bool {
            guard let idx = entryByID[communityID] else { return false }
            let entry = entries[idx]
            return query.matches(words: entry.nameAndAliasWords, wordSet: entry.nameAndAliasWordSet)
        }
    }

    public static func community(for place: Place, in communities: [Community]) -> Community? {
        let key = LocalSearch.addressKey(place.address)
        let owned = communities.first(where: { $0.id == place.communityID })
        if let owned, owned.matchingAddresses.contains(where: { LocalSearch.addressKey($0) == key }) { return owned }
        let matches = communities.filter { $0.matchingAddresses.contains { LocalSearch.addressKey($0) == key } }
        guard matches.count == 1, var display = matches.first else {
            guard matches.isEmpty, var custom = owned else { return nil }
            custom.address = place.address; custom.deliveryAddresses = [place.address]; custom.countyZIPs = nil
            return custom
        }
        // Display a known directory context using the saved owner's identity.
        // Neither the checked pin nor its paths are reassigned or persisted here.
        display.id = place.communityID; display.address = place.address
        return display
    }
    public static func communities(matching query: String, in communities: [Community]) -> [Community] {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return communities }
        let addresses = communities.flatMap(\.matchingAddresses)
        let parsed = DeliveryAddress.resolve(query, knownAddresses: addresses)
        let knownStreet: Bool
        if !parsed.unit.isEmpty && !parsed.hasConflictingUnit {
            let targetKey = LocalSearch.addressKey(parsed.address)
            knownStreet = addresses.contains { LocalSearch.addressKey($0) == targetKey }
        } else {
            knownStreet = false
        }
        let query = Query(knownStreet ? parsed.address : query, postalCode: Query(query).postalCode)
        return communities.filter { community in
            query.acceptsZIPs(community.searchableZIPs) && query.matches(
                [community.name] + community.searchableZIPs + community.matchingAddresses + community.aliases)
        }
    }

    public static func locations(address: String, unit: String, building: String = "",
                                 places: [Place], communities: [Community]) -> [Place] {
        let parsed = DeliveryAddress.resolve(address, unit: unit,
            knownAddresses: communities.flatMap(\.matchingAddresses) + places.map(\.address))
        guard !parsed.hasConflictingUnit else { return [] }
        let query = Query(parsed.address, postalCode: Query(address).postalCode)
        guard !query.terms.isEmpty || query.postalCode != nil else { return [] }
        let directory = Dictionary(grouping: communities.flatMap { community in
            community.matchingAddresses.map { (LocalSearch.addressKey($0), community) }
        }, by: { $0.0 }).mapValues { $0.map { $0.1 } }
        return resolveLocations(parsed: parsed, query: query, building: building, places: places,
                                directory: directory, nameMatches: { community in
            query.matches([community.name] + community.aliases)
        })
    }

    public static func locations(address: String, unit: String, building: String = "",
                                 places: [Place], communityIndex: CommunityIndex) -> [Place] {
        let parsed = communityIndex.resolveForLocations(address, unit: unit, places: places)
        guard !parsed.hasConflictingUnit else { return [] }
        let query = Query(parsed.address, postalCode: Query(address).postalCode)
        guard !query.terms.isEmpty || query.postalCode != nil else { return [] }
        return resolveLocations(parsed: parsed, query: query, building: building, places: places,
                                directory: communityIndex.communitiesByAddressKey, nameMatches: { community in
            communityIndex.matchesNameOrAlias(query, communityID: community.id)
        })
    }

    private static func resolveLocations(parsed: DeliveryAddress, query: Query, building: String,
                                         places: [Place], directory: [String: [Community]],
                                         nameMatches: (Community) -> Bool) -> [Place] {
        var addressKeyCache: [String: String] = [:]
        var byAddress: [String: [Place]] = [:]
        for place in places where place.referenceKind == nil {
            let key: String
            if let cached = addressKeyCache[place.address] { key = cached }
            else { key = LocalSearch.addressKey(place.address); addressKeyCache[place.address] = key }
            byAddress[key, default: []].append(place)
        }
        let priority: [Verification: Int] = [.fieldVerified: 0, .sourceMapped: 1, .estimated: 2]
        return byAddress.flatMap { key, records -> [Place] in
            let related = directory[key] ?? []
            if let zip = query.postalCode, !related.contains(where: { $0.searchableZIPs.contains(zip) }) { return [] }
            let addressMatches = query.matches([key])
            let matchedByName = !query.hasNumber && related.contains(where: nameMatches)
            guard addressMatches || matchedByName else { return [] }
            return LocalSearch.locations(address: key, unit: parsed.unit, building: building, places: records)
        }.sorted {
            if $0.verification != $1.verification {
                return priority[$0.verification, default: 2] < priority[$1.verification, default: 2]
            }
            return $0.id < $1.id
        }
    }

    private static let trailingQueryPostalRegex = try! NSRegularExpression(pattern: #"\b\d{5}(?:-\d{4})?\s*$"#)

    struct Query {
        let terms: [String]
        let exactTerms: [Bool]
        let postalCode: String?
        let hasNumber: Bool
        init(_ value: String, postalCode supplied: String? = nil) {
            let normalized = LocalSearch.normalized(value)
            let postalRange: Range<String.Index>?
            if let last = normalized.utf8.last, last >= 48 && last <= 57, normalized.utf8.count >= 5 {
                let nsRange = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
                postalRange = FinderSearch.trailingQueryPostalRegex.firstMatch(in: normalized, range: nsRange)
                    .flatMap { Range($0.range, in: normalized) }
            } else if normalized.utf8.contains(where: { $0 >= 0x80 }) {
                let nsRange = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
                postalRange = FinderSearch.trailingQueryPostalRegex.firstMatch(in: normalized, range: nsRange)
                    .flatMap { Range($0.range, in: normalized) }
            } else {
                postalRange = nil
            }
            let postal = supplied ?? postalRange.map { String(normalized[$0].prefix(5)) }
            postalCode = postal
            // Remove the complete postal suffix before tokenizing, including a ZIP+4 extension.
            let streetQuery = postalRange.map { String(normalized[..<$0.lowerBound]) } ?? normalized
            let splitTerms = LocalSearch.addressKey(streetQuery, stripPostalCode: false).split(separator: " ").map(String.init)
            terms = splitTerms
            var anyDigit = false
            exactTerms = splitTerms.map { term in
                let hasDigit = term.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) || term.rangeOfCharacter(from: .decimalDigits) != nil
                if hasDigit { anyDigit = true }
                return term.count == 1 || hasDigit
            }
            hasNumber = anyDigit
        }
        func acceptsZIPs(_ zips: [String]) -> Bool { postalCode == nil || zips.contains(postalCode!) }
        func matches(words: [String], wordSet: Set<String>) -> Bool {
            for i in terms.indices {
                let term = terms[i]
                if exactTerms[i] {
                    if !wordSet.contains(term) { return false }
                } else {
                    if !wordSet.contains(term) && !words.contains(where: { $0.hasPrefix(term) }) { return false }
                }
            }
            return true
        }
        func matches(_ values: [String]) -> Bool {
            var words: [String] = []
            var wordSet = Set<String>()
            for value in values {
                for part in LocalSearch.addressKey(value, stripPostalCode: false).split(separator: " ") {
                    let w = String(part)
                    if wordSet.insert(w).inserted { words.append(w) }
                }
            }
            return matches(words: words, wordSet: wordSet)
        }
    }
}
