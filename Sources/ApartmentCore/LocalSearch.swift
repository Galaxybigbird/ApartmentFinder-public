import Foundation
public enum LocalSearch {
    // A locality suffix needs a delimiter or state/ZIP context; city words can be street names.
    // Longer multi-word names (e.g. North Las Vegas) come before Las Vegas so "North" is never left dangling.
    static let localitySuffixPattern = #"(?i)(?:[,\.\r\n]+\s*(?:north\s+las\s+vegas|n\.?\s+las\s+vegas|las\s+vegas|henderson|boulder\s+city|blue\s+diamond|nellis\s+afb|spring\s+valley|sunrise\s+manor|enterprise|paradise|whitney|winchester|summerlin(?:\s+south)?)(?:[,\s.]+(?:nv|nevada))?(?:[,\s.]+\d{5}(?:-\d{4})?)?|[,\s.]+(?:north\s+las\s+vegas|n\.?\s+las\s+vegas|las\s+vegas|henderson|boulder\s+city|blue\s+diamond|nellis\s+afb|spring\s+valley|sunrise\s+manor|enterprise|paradise|whitney|winchester|summerlin(?:\s+south)?)[,\s.]+(?:(?:nv|nevada)(?:[,\s.]+\d{5}(?:-\d{4})?)?|\d{5}(?:-\d{4})?)|[,\s.]+(?:nv|nevada)(?:[,\s.]+\d{5}(?:-\d{4})?)?)[,\s.]*$"#
    private static let localitySuffixRegex = try! NSRegularExpression(pattern: localitySuffixPattern)
    private static let trailingPostalRegex = try! NSRegularExpression(pattern: #"\s+\d{5}(-\d{4})?$"#)
    private static let streetAliases = [
        "west":"w", "east":"e", "north":"n", "south":"s",
        "road":"rd", "street":"st", "avenue":"ave", "drive":"dr", "lane":"ln",
        "boulevard":"blvd", "court":"ct", "way":"wy", "parkway":"pkwy",
        "highway":"hwy", "circle":"cir", "place":"pl", "terrace":"ter",
        "trail":"trl", "point":"pt", "cove":"cv", "square":"sq"
    ]
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    @inline(__always)
    private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || (b >= 0x09 && b <= 0x0D)
    }
    @inline(__always)
    private static func isASCIIAlnum(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 97 && b <= 122)
    }
    @inline(__always)
    private static func lowerASCII(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? (b &+ 32) : b
    }
    @inline(__always)
    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 48 && b <= 57
    }
    /// Exact ASCII check for `\s+\d{5}(-\d{4})?$` ending at `end`.
    private static func endsWithWhitespacePostalASCII(_ bytes: String.UTF8View, end: String.UTF8View.Index) -> Bool {
        let count = bytes.distance(from: bytes.startIndex, to: end)
        guard count >= 6 else { return false }
        // Check <ws><5 digits>
        let d5 = bytes.index(before: end)
        guard isASCIIDigit(bytes[d5]) else { return false }
        let d4 = bytes.index(before: d5)
        let d3 = bytes.index(before: d4)
        let d2 = bytes.index(before: d3)
        let d1 = bytes.index(before: d2)
        if isASCIIDigit(bytes[d4]) && isASCIIDigit(bytes[d3]) && isASCIIDigit(bytes[d2]) {
            if isASCIIDigit(bytes[d1]) {
                let before5 = bytes.index(before: d1)
                if isASCIIWhitespace(bytes[before5]) { return true }
            } else if bytes[d1] == 45 /* '-' */, count >= 11 {
                // Check <ws><5 digits>-<4 digits>
                let z5 = bytes.index(before: d1)
                let z4 = bytes.index(before: z5)
                let z3 = bytes.index(before: z4)
                let z2 = bytes.index(before: z3)
                let z1 = bytes.index(before: z2)
                let ws = bytes.index(before: z1)
                if isASCIIDigit(bytes[z5]) && isASCIIDigit(bytes[z4]) &&
                   isASCIIDigit(bytes[z3]) && isASCIIDigit(bytes[z2]) &&
                   isASCIIDigit(bytes[z1]) && isASCIIWhitespace(bytes[ws]) {
                    return true
                }
            }
        }
        return false
    }
    /// Mathematical fast-skip for `localitySuffixPattern` on pure-ASCII strings.
    /// Branch 1 requires `,`, `.`, `\r`, or `\n`. Branches 2 & 3 require ending (ignoring trailing
    /// whitespace) in `<ws>\d{5}(-\d{4})?`, `<ws>nv`, or `<ws>nevada`.
    /// Whenever none of those hold, `localitySuffixRegex` is guaranteed not to match.
    private static func mayContainLocalitySuffixASCII(_ bytes: String.UTF8View) -> Bool {
        var end = bytes.endIndex
        while end > bytes.startIndex {
            let prev = bytes.index(before: end)
            if isASCIIWhitespace(bytes[prev]) { end = prev } else { break }
        }
        guard end > bytes.startIndex else { return false }
        for b in bytes {
            if b == 44 || b == 46 || b == 10 || b == 13 { return true } // ',' '.' '\n' '\r'
        }
        let lastIdx = bytes.index(before: end)
        let last = lowerASCII(bytes[lastIdx])
        if isASCIIDigit(last) {
            return endsWithWhitespacePostalASCII(bytes, end: end)
        }
        // Check trailing "<ws>nv" (3+ bytes)
        if last == 118 /* 'v' */ {
            let count = bytes.distance(from: bytes.startIndex, to: end)
            if count >= 3 {
                let p1 = bytes.index(before: lastIdx)
                let p2 = bytes.index(before: p1)
                if lowerASCII(bytes[p1]) == 110 /* 'n' */ && isASCIIWhitespace(bytes[p2]) { return true }
            }
            return false
        }
        // Check trailing "<ws>nevada" (7+ bytes)
        if last == 97 /* 'a' */ {
            let count = bytes.distance(from: bytes.startIndex, to: end)
            if count >= 7 {
                let i5 = bytes.index(before: lastIdx)
                let i4 = bytes.index(before: i5)
                let i3 = bytes.index(before: i4)
                let i2 = bytes.index(before: i3)
                let i1 = bytes.index(before: i2)
                let i0 = bytes.index(before: i1)
                if lowerASCII(bytes[i5]) == 100 /* 'd' */ &&
                   lowerASCII(bytes[i4]) == 97  /* 'a' */ &&
                   lowerASCII(bytes[i3]) == 118 /* 'v' */ &&
                   lowerASCII(bytes[i2]) == 101 /* 'e' */ &&
                   lowerASCII(bytes[i1]) == 110 /* 'n' */ &&
                   isASCIIWhitespace(bytes[i0]) { return true }
            }
            return false
        }
        return false
    }
    static func localitySuffixRange(in value: String) -> Range<String.Index>? {
        let bytes = value.utf8
        var allASCII = true
        for b in bytes where b >= 0x80 { allASCII = false; break }
        if allASCII && !mayContainLocalitySuffixASCII(bytes) { return nil }
        let fullRange = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = localitySuffixRegex.firstMatch(in: value, range: fullRange) else { return nil }
        return Range(match.range, in: value)
    }
    public static func normalized(_ value: String) -> String {
        if value.isEmpty { return "" }
        let bytes = value.utf8
        var hasUpper = false
        for b in bytes {
            if b >= 0x80 {
                return value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posixLocale)
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            if b >= 65 && b <= 90 { hasUpper = true }
        }
        var start = bytes.startIndex
        var end = bytes.endIndex
        while start < end && isASCIIWhitespace(bytes[start]) { start = bytes.index(after: start) }
        while end > start {
            let prev = bytes.index(before: end)
            if isASCIIWhitespace(bytes[prev]) { end = prev } else { break }
        }
        if start == end { return "" }
        if !hasUpper && start == bytes.startIndex && end == bytes.endIndex { return value }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.distance(from: start, to: end))
        var idx = start
        while idx < end {
            out.append(lowerASCII(bytes[idx]))
            idx = bytes.index(after: idx)
        }
        return String(decoding: out, as: UTF8.self)
    }
    public static func addressKey(_ address: String, stripPostalCode: Bool = true) -> String {
        var text = normalized(address)
        if text.isEmpty { return "" }
        var allASCII = true
        for b in text.utf8 where b >= 0x80 { allASCII = false; break }
        if !allASCII || mayContainLocalitySuffixASCII(text.utf8) {
            let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
            text = localitySuffixRegex.stringByReplacingMatches(in: text, range: fullRange, withTemplate: "")
        }
        if text.utf8.contains(44) /* ',' */, let comma = text.firstIndex(of: ",") {
            text = String(text[..<comma])
        }
        if stripPostalCode {
            if !allASCII {
                let postalRange = NSRange(text.startIndex..<text.endIndex, in: text)
                text = trailingPostalRegex.stringByReplacingMatches(in: text, range: postalRange, withTemplate: "")
            } else if endsWithWhitespacePostalASCII(text.utf8, end: text.utf8.endIndex) {
                let postalRange = NSRange(text.startIndex..<text.endIndex, in: text)
                text = trailingPostalRegex.stringByReplacingMatches(in: text, range: postalRange, withTemplate: "")
            }
        }
        if allASCII {
            let bytes = text.utf8
            var result = ""
            result.reserveCapacity(bytes.count)
            var idx = bytes.startIndex
            while idx < bytes.endIndex {
                while idx < bytes.endIndex && !isASCIIAlnum(bytes[idx]) { idx = bytes.index(after: idx) }
                let tokenStart = idx
                while idx < bytes.endIndex && isASCIIAlnum(bytes[idx]) { idx = bytes.index(after: idx) }
                if tokenStart < idx {
                    let token = String(decoding: bytes[tokenStart..<idx], as: UTF8.self)
                    if !result.isEmpty { result.append(" ") }
                    result.append(streetAliases[token] ?? token)
                }
            }
            return result
        }
        return text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            .map { streetAliases[$0] ?? $0 }.joined(separator: " ")
    }
    /// True when two normalized address keys refer to the exact same house number and street
    /// name, differing only by an omitted or repositioned cardinal directional (n/s/e/w), e.g.
    /// "7089 n aliante pkwy" == "7089 aliante pkwy" or "8445 las vegas blvd s" == "8445 s las vegas blvd".
    /// Strictly rejects different street numbers AND conflicting explicit directionals (e.g. E vs W).
    public static func sameStreetIgnoringDirectional(_ lhsKey: String, _ rhsKey: String) -> Bool {
        guard !lhsKey.isEmpty, !rhsKey.isEmpty else { return false }
        if lhsKey == rhsKey { return true }
        let a = lhsKey.split(separator: " ")
        let b = rhsKey.split(separator: " ")
        guard let firstA = a.first, let firstB = b.first, firstA == firstB,
              firstA.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) || firstA.rangeOfCharacter(from: .decimalDigits) != nil else { return false }
        @inline(__always) func isDir(_ s: Substring) -> Bool {
            s == "n" || s == "s" || s == "e" || s == "w"
        }
        var dirsA = Set<Substring>()
        var coreA: [Substring] = []
        for token in a.dropFirst() {
            if isDir(token) { dirsA.insert(token) } else { coreA.append(token) }
        }
        var dirsB = Set<Substring>()
        var coreB: [Substring] = []
        for token in b.dropFirst() {
            if isDir(token) { dirsB.insert(token) } else { coreB.append(token) }
        }
        if !dirsA.isEmpty && !dirsB.isEmpty && dirsA != dirsB { return false }
        return !coreA.isEmpty && coreA == coreB
    }
    /// Removes cardinal directional tokens (n/s/e/w) after the house number for safe fallback indexing.
    public static func directionalStrippedKey(_ key: String) -> String? {
        let parts = key.split(separator: " ")
        guard let first = parts.first,
              first.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) || first.rangeOfCharacter(from: .decimalDigits) != nil else { return nil }
        @inline(__always) func isDir(_ s: Substring) -> Bool {
            s == "n" || s == "s" || s == "e" || s == "w"
        }
        var core: [Substring] = []
        var strippedAny = false
        for token in parts.dropFirst() {
            if isDir(token) { strippedAny = true } else { core.append(token) }
        }
        guard strippedAny, !core.isEmpty else { return nil }
        var out = String(first)
        for token in core { out.append(" "); out.append(contentsOf: token) }
        return out
    }
    public static func locations(address: String, unit: String, building: String = "", places: [Place]) -> [Place] {
        let parsed = DeliveryAddress.resolve(address, unit: unit, knownAddresses: Array(Set(places.map(\.address))))
        guard !parsed.hasConflictingUnit else { return [] }
        let key = addressKey(parsed.address), unitKey = normalized(parsed.unit), buildingKey = normalized(building)
        guard !key.isEmpty else { return [] }
        var addressKeyCache: [String: String] = [:]
        return places.filter { place in
            guard (unitKey.isEmpty || normalized(place.unit) == unitKey) &&
                  (buildingKey.isEmpty || normalized(place.building) == buildingKey) else { return false }
            let placeKey: String
            if let cached = addressKeyCache[place.address] { placeKey = cached }
            else { placeKey = addressKey(place.address); addressKeyCache[place.address] = placeKey }
            return placeKey == key
        }.sorted {
            if $0.verification != $1.verification {
                let priority: [Verification: Int] = [.fieldVerified: 0, .sourceMapped: 1, .estimated: 2]
                return priority[$0.verification, default: 2] < priority[$1.verification, default: 2]
            }
            return $0.id < $1.id
        }
    }
    public static func merged(seed: [Place], overrides: [Place]) -> [Place] {
        if overrides.isEmpty {
            var seen = Set<String>()
            seen.reserveCapacity(seed.count)
            var unique: [Place] = []
            unique.reserveCapacity(seed.count)
            for value in seed.reversed() where seen.insert(value.id).inserted {
                unique.append(value)
            }
            return unique.sorted { $0.id < $1.id }
        }
        var overrideMap: [String: Place] = [:]
        overrideMap.reserveCapacity(overrides.count)
        for value in overrides { overrideMap[value.id] = value }
        var seen = Set<String>()
        seen.reserveCapacity(seed.count + overrideMap.count)
        var result: [Place] = []
        result.reserveCapacity(seed.count + overrideMap.count)
        for value in seed.reversed() where seen.insert(value.id).inserted {
            result.append(overrideMap.removeValue(forKey: value.id) ?? value)
        }
        for value in overrideMap.values { result.append(value) }
        return result.sorted { $0.id < $1.id }
    }
}
