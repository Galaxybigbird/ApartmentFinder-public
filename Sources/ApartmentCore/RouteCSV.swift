import Foundation
public struct RouteImport: Sendable {
    public var stops: [DeliveryStop]
    public var errors: [String]
    public var warnings: [String] = []
    public var canImport: Bool { !stops.isEmpty && errors.isEmpty }
}
public enum RouteCSV {
    private struct OnTracNumber {
        let major: Int
        let subStop: Int?
        init?(_ label: String) {
            guard label.range(of: #"^[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
            let components = label.split(separator: ".")
            guard let major = Int(components[0]) else { return nil }
            let subStop = components.count == 2 ? Int(components[1]) : nil
            guard components.count == 1 || subStop != nil, major > 0 || (subStop ?? 0) > 0 else { return nil }
            self.major = major; self.subStop = subStop
        }
    }

    private static let recipientColumnNames: Set<String> = [
        "recipient", "recipient name", "contact", "contact name", "customer", "customer name",
        "consignee", "consignee name", "name", "full name", "receiver", "receiver name",
        "deliver to", "delivery name", "addressee", "attn", "attention", "company", "company name"
    ]
    private static let firstNameColumnNames: Set<String> = ["first name", "recipient first name", "contact first name"]
    private static let lastNameColumnNames: Set<String> = ["last name", "recipient last name", "contact last name"]
    private static let notesColumnNames: Set<String> = ["notes", "delivery notes", "instructions", "delivery instructions", "comments"]

    public static func parse(_ input: String, knownAddresses: [String] = []) throws -> RouteImport {
        guard input.utf8.count <= 5_000_000 else { throw CoreError("Route file is too large (maximum 5 MB).") }
        let text = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
        let chars = Array(text)
        struct ParsedRow { var fields: [String]; var physicalLine: Int }
        var rows: [ParsedRow] = [], row: [String] = [], field = "", quoted = false, closed = false, i = 0
        var physicalLine = 1, rowStartLine = 1
        func finishField() { row.append(field); field = ""; closed = false }
        func finishRow() {
            finishField()
            if row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                rows.append(ParsedRow(fields: row, physicalLine: rowStartLine))
            }
            row = []
        }
        while i < chars.count {
            let char = chars[i]
            if quoted {
                if char == "\"" {
                    if i + 1 < chars.count && chars[i+1] == "\"" { field.append("\""); i += 1 }
                    else { quoted = false; closed = true }
                } else {
                    field.append(char)
                    if char == "\n" { physicalLine += 1 }
                }
            } else if char == "," { finishField() }
            else if char == "\n" { finishRow(); physicalLine += 1; rowStartLine = physicalLine }
            else if char == "\"" && field.isEmpty && !closed { quoted = true }
            else {
                guard !closed && char != "\"" else { throw CoreError("Unexpected character after a quoted CSV field.") }
                field.append(char)
            }
            i += 1
        }
        guard !quoted else { throw CoreError("The CSV contains an unclosed quoted field.") }
        if !field.isEmpty || !row.isEmpty || closed { finishRow() }
        guard let header = rows.first else { throw CoreError("The CSV is empty.") }
        let columns = header.fields.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let columnSet = Set(columns)
        let required: Set<String> = ["sequence", "address", "unit", "notes"]
        let onTracCore: Set<String> = ["barcode", "last event", "last event time", "last gps location", "seq no", "address"]
        let isOnTrac = onTracCore.isSubset(of: columnSet)
        let isStandard = !isOnTrac && required.isSubset(of: columnSet)
        guard isOnTrac || isStandard else {
            throw CoreError("Choose a carrier manifest export or a CSV with sequence,address,unit,notes.")
        }

        let sequenceIndex = columns.firstIndex(of: isOnTrac ? "seq no" : "sequence")!
        let addressIndex = columns.firstIndex(of: "address")!
        let unitIndex = columns.firstIndex(of: "unit") ?? columns.firstIndex(of: "apt")
        let notesIndex = columns.firstIndex(where: { notesColumnNames.contains($0) })
        let barcodeIndex = columns.firstIndex(of: "barcode") ?? columns.firstIndex(of: "tracking") ?? columns.firstIndex(of: "tracking number")
        let lastEventIndex = columns.firstIndex(of: "last event")
        let lastEventTimeIndex = columns.firstIndex(of: "last event time")
        let lastGPSIndex = columns.firstIndex(of: "last gps location")
        let recipientIndex = columns.firstIndex(where: { recipientColumnNames.contains($0) })
        let firstNameIndex = columns.firstIndex(where: { firstNameColumnNames.contains($0) })
        let lastNameIndex = columns.firstIndex(where: { lastNameColumnNames.contains($0) })

        let sourceLabels = rows.dropFirst().map { row -> String in
            guard row.fields.count == columns.count else { return "" }
            return row.fields[sequenceIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let sourceNumbers = sourceLabels.map(OnTracNumber.init)
        // CSV rows are package/export order, not delivery order. Repeated labels and
        // sub-stops retain their source numbers; only absent numbers require a fallback.
        let fileOrder = isOnTrac && sourceLabels.contains("")
        let rankedOrder = isOnTrac && !fileOrder &&
            (sourceNumbers.contains { $0?.subStop != nil } || Set(sourceNumbers.compactMap { $0?.major }).count != sourceNumbers.count)
        let numberedOffsets = sourceNumbers.indices.filter { sourceNumbers[$0] != nil }.sorted { lhs, rhs in
            let left = sourceNumbers[lhs]!, right = sourceNumbers[rhs]!
            if left.major != right.major { return left.major < right.major }
            if (left.subStop ?? 0) != (right.subStop ?? 0) { return (left.subStop ?? 0) < (right.subStop ?? 0) }
            return lhs < rhs
        }
        let ranks = Dictionary(uniqueKeysWithValues: numberedOffsets.enumerated().map { ($0.element, $0.offset + 1) })
        var result = RouteImport(stops: [], errors: []), sequences = Set<Int>()
        let addresses = DeliveryAddress.Resolver(knownAddresses: knownAddresses)
        if fileOrder && rows.count > 1 { result.warnings.append("Some manifest stop numbers are missing. Using the file's order; it may not match your delivery route.") }

        for (offset, parsedRow) in rows.dropFirst().enumerated() {
            let row = parsedRow.fields, label = "Row \(parsedRow.physicalLine)"
            guard row.count == columns.count else { result.errors.append("\(label): wrong number of columns."); continue }
            let rawSequence = row[sequenceIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            if isOnTrac && !rawSequence.isEmpty && sourceNumbers[offset] == nil {
                result.errors.append("\(label): invalid stop number."); continue
            }
            let sequence = fileOrder ? offset + 1 : rankedOrder ? ranks[offset] : Int(rawSequence)
            let rawAddressCell = row[addressIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let sequence, sequence > 0, !rawAddressCell.isEmpty else { result.errors.append("\(label): positive sequence and address required."); continue }
            guard sequences.insert(sequence).inserted else { result.errors.append("\(label): duplicate sequence \(sequence)."); continue }

            let (addressForResolve, embeddedRecipient) = splitEmbeddedRecipient(from: rawAddressCell)
            let unit = unitIndex.map { row[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let parsed = addresses.resolve(addressForResolve, unit: unit)
            guard !parsed.hasConflictingUnit else { result.errors.append("\(label): address and unit columns name different apartments."); continue }
            let notes = notesIndex.map { row[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""

            let rawLastEvent = lastEventIndex.map { row[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let lastEvent: String? = rawLastEvent.isEmpty ? nil : rawLastEvent

            let rawPackageCode = barcodeIndex.map { row[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let packageCode: String? = rawPackageCode.isEmpty ? nil : rawPackageCode

            let rawEventTime = lastEventTimeIndex.map { row[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let lastEventTime: String? = rawEventTime.isEmpty ? nil : rawEventTime

            let manifestCoordinate = lastGPSIndex.flatMap { parseCoordinate(row[$0]) }

            var recipient: String? = nil
            if let recipientIndex {
                let candidate = row[recipientIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { recipient = candidate }
            }
            if recipient == nil, firstNameIndex != nil || lastNameIndex != nil {
                let first = firstNameIndex.map { row[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                let last = lastNameIndex.map { row[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                let combined = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
                if !combined.isEmpty { recipient = combined }
            }
            if recipient == nil {
                recipient = embeddedRecipient
            }

            let compactRawAddress = rawAddressCell
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")

            result.stops.append(DeliveryStop(
                sequence: sequence,
                address: parsed.address,
                unit: parsed.unit,
                notes: notes,
                sourceStopLabel: isOnTrac && !rawSequence.isEmpty ? rawSequence : nil,
                lastEvent: lastEvent,
                recipientName: recipient,
                packageCode: packageCode,
                lastEventTime: lastEventTime,
                rawAddress: isOnTrac ? compactRawAddress : (compactRawAddress != parsed.address ? compactRawAddress : nil),
                manifestCoordinate: manifestCoordinate
            ))
        }
        if rows.count > 2001 { throw CoreError("A route may contain at most 2,000 stops.") }

        // Clear duplicated hub/warehouse GPS coordinates shared across many distinct street addresses.
        stripWarehouseCoordinates(from: &result.stops)
        return result
    }

    /// Parses numeric `"lat, lon"` / `"lat lon"` strings from `Last GPS Location`.
    static func parseCoordinate(_ raw: String) -> Coordinate? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "()[]"))
        guard !cleaned.isEmpty else { return nil }
        let parts = cleaned
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
        guard parts.count == 2,
              let lat = Double(parts[0]),
              let lon = Double(parts[1]),
              lat.isFinite, lon.isFinite,
              !(abs(lat) < 0.0001 && abs(lon) < 0.0001) else {
            return nil
        }
        let coord = Coordinate(latitude: lat, longitude: lon)
        return coord.isValid ? coord : nil
    }

    /// Extracts an explicit recipient line (`ATTN:`, `C/O`, or a leading non-numeric name line before
    /// a numbered street line) from a multi-line address cell without disturbing street/unit parsing.
    static func splitEmbeddedRecipient(from rawAddress: String) -> (address: String, recipient: String?) {
        let lines = rawAddress
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else {
            // Single-line check for explicit "ATTN: Name" or "C/O Name" prefix separated by comma/pipe/semicolon.
            let trimmed = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            if let match = trimmed.range(of: #"(?i)^(?:attn|attention|c/o|care of)\s*[:.]?\s*([^,;|]+)[,;|]\s*(.+)$"#, options: .regularExpression) {
                let full = String(trimmed[match])
                if let sep = full.firstIndex(where: { $0 == "," || $0 == ";" || $0 == "|" }) {
                    let prefix = String(full[..<sep])
                        .replacingOccurrences(of: #"(?i)^(?:attn|attention|c/o|care of)\s*[:.]?\s*"#, with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let rest = String(full[full.index(after: sep)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !prefix.isEmpty, rest.first?.isNumber == true {
                        return (rest, prefix)
                    }
                }
            }
            return (rawAddress, nil)
        }
        let first = lines[0], second = lines[1]
        let lowerFirst = first.lowercased()
        let explicitPrefix = lowerFirst.hasPrefix("attn") || lowerFirst.hasPrefix("c/o") || lowerFirst.hasPrefix("care of")
        let startsWithDigit = first.first?.isNumber == true
        let secondStartsWithDigit = second.first?.isNumber == true
        let hasLetters = first.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) })
        let blockedKeywords = ["apt", "unit", "ste", "suite", "bldg", "building", "fl", "floor", "las vegas", "henderson", "north las vegas"]
        let looksLikeUnitOrCity = blockedKeywords.contains { lowerFirst.hasPrefix($0 + " ") || lowerFirst == $0 }
        if (explicitPrefix || (!startsWithDigit && hasLetters && !looksLikeUnitOrCity)) && secondStartsWithDigit {
            let cleanedName = first
                .replacingOccurrences(of: #"(?i)^(?:attn|attention|c/o|care of)\s*[:.]?\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let remainder = lines.dropFirst().joined(separator: "\n")
            return (remainder, cleanedName.isEmpty ? nil : cleanedName)
        }
        return (rawAddress, nil)
    }

    private static func stripWarehouseCoordinates(from stops: inout [DeliveryStop]) {
        // Bucket coordinates on a ~150 m grid (0.0015 deg). If >= 6 distinct street addresses share
        // one bucket, it is a warehouse/hub scan coordinate rather than individual customer locations.
        var addressesByBucket: [String: Set<String>] = [:]
        for stop in stops {
            guard let c = stop.manifestCoordinate else { continue }
            let bucket = "\(Int((c.latitude / 0.0015).rounded())),\(Int((c.longitude / 0.0015).rounded()))"
            addressesByBucket[bucket, default: []].insert(LocalSearch.addressKey(stop.address))
        }
        let hubBuckets = Set(addressesByBucket.filter { $0.value.count >= 6 }.keys)
        guard !hubBuckets.isEmpty else { return }
        for idx in stops.indices {
            guard let c = stops[idx].manifestCoordinate else { continue }
            let bucket = "\(Int((c.latitude / 0.0015).rounded())),\(Int((c.longitude / 0.0015).rounded()))"
            if hubBuckets.contains(bucket) {
                stops[idx].manifestCoordinate = nil
            }
        }
    }
}
