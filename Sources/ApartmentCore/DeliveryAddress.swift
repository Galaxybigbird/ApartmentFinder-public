import Foundation

/// Splits apartment identifiers only when explicit, or following a known street.
/// An unknown address is retained for manual correction instead of guessed.
public struct DeliveryAddress: Equatable, Sendable {
    public var address: String
    public var unit: String
    public var hasConflictingUnit: Bool

    private static let fullStreetSuffixes = ["rd": "road", "st": "street", "ave": "avenue",
        "dr": "drive", "ln": "lane", "blvd": "boulevard", "ct": "court", "wy": "way", "pkwy": "parkway",
        "hwy": "highway", "cir": "circle", "pl": "place", "ter": "terrace", "trl": "trail",
        "pt": "point", "cv": "cove", "sq": "square"]
    private static let trailingUnitRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:[,\s]+(?:apt|apartment|unit|suite|ste)\.?\s*|[,\s]*#\s*)([a-z0-9][a-z0-9-]*)$"#
    )
    private static let edgeTrimSet = CharacterSet(charactersIn: " ,.\t\r\n")

    @inline(__always)
    private static func isASCIIAlnumWithDigit(_ s: Substring) -> Bool {
        var hasDigit = false
        for b in s.utf8 {
            if b >= 48 && b <= 57 { hasDigit = true }
            else if b >= 97 && b <= 122 { continue }
            else { return false }
        }
        return hasDigit
    }

    @inline(__always)
    private static func isASCIIDigits(_ s: Substring) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    private struct KnownStreet: Sendable {
        let address: String
        let key: String
        let length: Int
        let firstToken: String
        let hasMultipleTokens: Bool
        let fullKey: String?
        let fullKeyLength: Int

        init(_ address: String) {
            self.init(address: address, key: LocalSearch.addressKey(address))
        }

        init(address: String, key: String) {
            self.address = address
            self.key = key
            self.length = key.count
            if let space = key.firstIndex(of: " ") {
                self.firstToken = String(key[..<space])
                self.hasMultipleTokens = true
            } else {
                self.firstToken = key
                self.hasMultipleTokens = false
            }
            if let lastSpace = key.lastIndex(of: " ") {
                let ending = String(key[key.index(after: lastSpace)...])
                if let fullSuffix = DeliveryAddress.fullStreetSuffixes[ending] {
                    let fk = String(key[...lastSpace]) + fullSuffix
                    self.fullKey = fk
                    self.fullKeyLength = fk.count
                } else {
                    self.fullKey = nil
                    self.fullKeyLength = 0
                }
            } else if let fullSuffix = DeliveryAddress.fullStreetSuffixes[key] {
                self.fullKey = fullSuffix
                self.fullKeyLength = fullSuffix.count
            } else {
                self.fullKey = nil
                self.fullKeyLength = 0
            }
        }
    }

    private struct StreetBucketIndex: Sendable {
        let exactByKey: [String: String]
        let byFirstToken: [String: [KnownStreet]]
        let singleToken: [KnownStreet]

        init(sortedEntries: [KnownStreet]) {
            var exact: [String: String] = [:]
            exact.reserveCapacity(sortedEntries.count)
            var buckets: [String: [KnownStreet]] = [:]
            buckets.reserveCapacity(sortedEntries.count)
            var singles: [KnownStreet] = []
            for entry in sortedEntries {
                guard !entry.key.isEmpty else { continue }
                if exact[entry.key] == nil { exact[entry.key] = entry.address }
                if entry.hasMultipleTokens {
                    buckets[entry.firstToken, default: []].append(entry)
                } else {
                    singles.append(entry)
                }
            }
            self.exactByKey = exact
            self.byFirstToken = buckets
            self.singleToken = singles
        }
    }

    /// Prepare the same street matches once for a batch of delivery rows.
    public struct Resolver: Sendable {
        private let knownIndex: StreetBucketIndex
        private let fallbackIndex: StreetBucketIndex

        public init(knownAddresses: [String]) {
            // The longest street wins, with a stable tie-break for equivalent labels.
            let entries = Set(knownAddresses).map(KnownStreet.init).sorted {
                $0.length == $1.length ? $0.address < $1.address : $0.length > $1.length
            }
            self.init(sortedEntries: entries)
        }

        internal init(precomputedUniqueAddressKeys pairs: [(address: String, key: String)]) {
            let entries = pairs.map { KnownStreet(address: $0.address, key: $0.key) }.sorted {
                $0.length == $1.length ? $0.address < $1.address : $0.length > $1.length
            }
            self.init(sortedEntries: entries)
        }

        private init(sortedEntries entries: [KnownStreet]) {
            knownIndex = StreetBucketIndex(sortedEntries: entries)
            let exactKeys = Set(entries.map(\.key))
            var byStripped: [String: [KnownStreet]] = [:]
            for entry in entries {
                if let stripped = LocalSearch.directionalStrippedKey(entry.key), !exactKeys.contains(stripped) {
                    byStripped[stripped, default: []].append(entry)
                }
            }
            // Only synthesize a directional-stripped fallback when exactly one street shares that core.
            let fallbackEntries = byStripped.compactMap { stripped, group -> KnownStreet? in
                let distinctKeys = Set(group.map(\.key))
                guard distinctKeys.count == 1, let first = group.first else { return nil }
                return KnownStreet(address: first.address, key: stripped)
            }.sorted { $0.length == $1.length ? $0.address < $1.address : $0.length > $1.length }
            fallbackIndex = StreetBucketIndex(sortedEntries: fallbackEntries)
        }

        public func resolve(_ input: String, unit: String = "") -> DeliveryAddress {
            DeliveryAddress.resolve(input, unit: unit, known: knownIndex, fallback: fallbackIndex)
        }
    }

    public static func resolve(_ input: String, unit supplied: String = "", knownAddresses: [String]) -> Self {
        Resolver(knownAddresses: knownAddresses).resolve(input, unit: supplied)
    }

    private static func resolve(_ input: String, unit supplied: String, known: StreetBucketIndex, fallback: StreetBucketIndex) -> Self {
        var street = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var embedded = ""
        let locality = LocalSearch.localitySuffixRange(in: street)
        let hadLocality = locality != nil
        // Keep repeated units and leading zeros before a recognized export locality suffix.
        let withoutLocality = (locality.map { String(street[..<$0.lowerBound]) } ?? street)
            .trimmingCharacters(in: edgeTrimSet)
        let withoutLocalityRange = NSRange(withoutLocality.startIndex..<withoutLocality.endIndex, in: withoutLocality)
        if let match = trailingUnitRegex.firstMatch(in: withoutLocality, range: withoutLocalityRange),
           let fullRange = Range(match.range, in: withoutLocality),
           let unitRange = Range(match.range(at: 1), in: withoutLocality) {
            embedded = String(withoutLocality[unitRange])
            street = String(withoutLocality[..<fullRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let rawForKey = embedded.isEmpty ? withoutLocality : street
        let keyInput = rawForKey.utf8.contains(44) ? rawForKey.replacingOccurrences(of: ",", with: " ") : rawForKey
        let key = LocalSearch.addressKey(keyInput, stripPostalCode: !hadLocality)
        let firstToken: String
        if let space = key.firstIndex(of: " ") {
            firstToken = String(key[..<space])
        } else {
            firstToken = key
        }
        func scan(_ candidates: [KnownStreet]) -> Bool {
            for entry in candidates {
                let candidate = entry.address, candidateKey = entry.key
                if key == candidateKey { street = candidate; return true }
                if embedded.isEmpty {
                    if key.hasPrefix(candidateKey) {
                        let rest = key.dropFirst(entry.length)
                        if rest.first == " " {
                            let suffix = rest.dropFirst()
                            let units = suffix.split(separator: " ")
                            if let unit = units.first, units.allSatisfy({ $0 == unit }),
                               isASCIIAlnumWithDigit(unit) {
                                street = candidate; embedded = unit.uppercased(); return true
                            }
                        } else if entry.fullKey != nil && isASCIIDigits(rest) {
                            street = candidate; embedded = String(rest); return true
                        }
                    }
                    if let fullKey = entry.fullKey, key.hasPrefix(fullKey) {
                        let rest = key.dropFirst(entry.fullKeyLength)
                        if isASCIIDigits(rest) {
                            street = candidate; embedded = String(rest); return true
                        }
                    }
                }
            }
            return false
        }
        func match(in index: StreetBucketIndex) -> Bool {
            guard !key.isEmpty else { return false }
            // Every non-exact prefix or glued match has strictly shorter candidateKey than key,
            // so an exact match always outranks every prefix match in longest-first order.
            if let exact = index.exactByKey[key] { street = exact; return true }
            guard embedded.isEmpty else { return false }
            let bucket = index.byFirstToken[firstToken] ?? []
            if index.singleToken.isEmpty {
                return bucket.isEmpty ? false : scan(bucket)
            }
            if bucket.isEmpty { return scan(index.singleToken) }
            let combined = (bucket + index.singleToken).sorted {
                $0.length == $1.length ? $0.address < $1.address : $0.length > $1.length
            }
            return scan(combined)
        }
        if !match(in: known) {
            _ = match(in: fallback)
        }
        let explicit = supplied.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(address: street, unit: explicit.isEmpty ? embedded : explicit,
                    hasConflictingUnit: !explicit.isEmpty && !embedded.isEmpty &&
                        LocalSearch.normalized(explicit) != LocalSearch.normalized(embedded))
    }
}
