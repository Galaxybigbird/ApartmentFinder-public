import Foundation

/// High-level delivery status derived from a manifest's `Last Event` column.
public enum ManifestEventKind: String, Codable, CaseIterable, Hashable, Sendable {
    case delivered
    case loaded
    case exception
    case other
    case notLoaded

    public var title: String {
        switch self {
        case .delivered: return "Delivered"
        case .loaded: return "On van / loaded"
        case .exception: return "Exception / attempted"
        case .other: return "Other status"
        case .notLoaded: return "Not loaded"
        }
    }

    public var sortRank: Int {
        switch self {
        case .delivered: return 0
        case .loaded: return 1
        case .exception: return 2
        case .other: return 3
        case .notLoaded: return 4
        }
    }

    public static func classify(_ rawEvent: String?) -> ManifestEventKind {
        let normalized = normalizeText(rawEvent)
        if normalized.isEmpty { return .notLoaded }

        // 1. Explicit not-loaded / unscanned markers must win over "loaded" / "scanned".
        let explicitNotLoaded = [
            "not loaded", "unloaded", "not scanned", "unscanned",
            "left behind", "not on van", "not on vehicle", "missing from van",
            "missing package", "shortage"
        ]
        if explicitNotLoaded.contains(where: { normalized.contains($0) }) {
            return .notLoaded
        }

        // 2. Exceptions / failed attempts / returns must win over "delivered" and "facility".
        let exceptionTerms = [
            "undeliver", "unable to deliver", "not delivered", "delivery attempt",
            "attempted", "attempt", "exception", "refus", "return", "rts",
            "damag", "business closed", "closed", "no access", "access problem",
            "bad address", "incorrect address", "address issue", "hold",
            "cancel", "fail", "reattempt", "missed", "could not", "utl", "uta"
        ]
        if exceptionTerms.contains(where: { normalized.contains($0) }) {
            return .exception
        }

        // 3. Warehouse / pre-load facility states.
        let warehouseExact: Set<String> = [
            "warehouse", "facility", "hub", "sort", "sorted", "staged",
            "manifested", "manifest", "pending", "assigned", "received",
            "created", "missing", "inbound", "arrived", "intake", "station",
            "at station", "at warehouse", "at facility", "at hub"
        ]
        let warehouseTerms = [
            "warehouse", "at facility", "facility", "sortation", "sorted",
            "staged", "manifested", "label created", "info received",
            "data received", "received at", "arrived at", "inbound",
            "pending", "assigned", "left behind", "at station", "at hub"
        ]
        if warehouseExact.contains(normalized) || warehouseTerms.contains(where: { normalized.contains($0) }) {
            return .notLoaded
        }

        // 4. Loaded / Out for Delivery must win over "delivered" ("out for delivery" contains "deliver").
        let loadedExact: Set<String> = [
            "ofd", "loaded", "load", "van", "van scan", "vanscan",
            "ld", "ldv", "on van", "on truck", "on vehicle", "in vehicle",
            "dispatched", "picked up", "pickup", "scanned", "en route", "in transit"
        ]
        let loadedTerms = [
            "out for delivery", "out-for-delivery", "van scan", "vanscan",
            "loaded", "on vehicle", "in vehicle", "on truck", "on van",
            "driver scan", "picked up", "pickup", "en route", "in transit",
            "dispatched", "scanned to", "vehicle load", "route load", "scan to van"
        ]
        if loadedExact.contains(normalized) || loadedTerms.contains(where: { normalized.contains($0) }) {
            return .loaded
        }

        // 5. Delivered states.
        let deliveredExact: Set<String> = [
            "delivered", "pod", "del", "dlv", "dlvd", "complete", "completed", "drop", "dropped"
        ]
        let deliveredTerms = [
            "deliver", "proof of delivery", "left at", "front door", "back door",
            "side door", "porch", "locker", "mailroom", "reception", "leasing office",
            "handed to", "signed by", "secure location"
        ]
        if deliveredExact.contains(normalized) || deliveredTerms.contains(where: { normalized.contains($0) }) {
            return .delivered
        }

        return .other
    }

    static func normalizeText(_ raw: String?) -> String {
        guard let raw else { return "" }
        return raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }
}

/// Aggregated stop and package count for one distinct `Last Event` value.
public struct ManifestEventGroup: Identifiable, Codable, Equatable, Hashable, Sendable {
    /// Stable normalized key (`""` for missing/blank `Last Event`).
    public let key: String
    /// Human-readable display label (preserves CSV casing, or `"No status (unscanned)"`).
    public let label: String
    public let kind: ManifestEventKind
    public let uniqueStopCount: Int
    public let packageCount: Int

    public var id: String { key }

    public init(key: String, label: String, kind: ManifestEventKind, uniqueStopCount: Int, packageCount: Int) {
        self.key = key
        self.label = label
        self.kind = kind
        self.uniqueStopCount = uniqueStopCount
        self.packageCount = packageCount
    }
}

/// Snapshot persisted with `ActiveManifest` describing what was imported vs. excluded.
public struct ManifestImportReport: Codable, Equatable, Hashable, Sendable {
    public struct StatusEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
        public let key: String
        public let label: String
        public let kind: ManifestEventKind
        public let uniqueStopCount: Int
        public let packageCount: Int
        public let included: Bool
        public var id: String { key }

        public init(key: String, label: String, kind: ManifestEventKind, uniqueStopCount: Int, packageCount: Int, included: Bool) {
            self.key = key
            self.label = label
            self.kind = kind
            self.uniqueStopCount = uniqueStopCount
            self.packageCount = packageCount
            self.included = included
        }
    }

    public let totalManifestStops: Int
    public let totalManifestPackages: Int
    public let importedStops: Int
    public let importedPackages: Int
    public let excludedStops: Int
    public let excludedPackages: Int
    public let deliveredStops: Int
    public let deliveredPackages: Int
    public let hasEventData: Bool
    public let statuses: [StatusEntry]

    public init(
        totalManifestStops: Int,
        totalManifestPackages: Int,
        importedStops: Int,
        importedPackages: Int,
        excludedStops: Int,
        excludedPackages: Int,
        deliveredStops: Int,
        deliveredPackages: Int,
        hasEventData: Bool,
        statuses: [StatusEntry]
    ) {
        self.totalManifestStops = totalManifestStops
        self.totalManifestPackages = totalManifestPackages
        self.importedStops = importedStops
        self.importedPackages = importedPackages
        self.excludedStops = excludedStops
        self.excludedPackages = excludedPackages
        self.deliveredStops = deliveredStops
        self.deliveredPackages = deliveredPackages
        self.hasEventData = hasEventData
        self.statuses = statuses
    }
}

/// A single address/unit stop that received 2+ packages in the manifest CSV.
/// Because OnTrac CSV exports omit recipient names, drivers can mark extra recipients (+1 stop) here.
public struct ManifestMultiPackageStop: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let stopLabel: String
    public let address: String
    public let unit: String
    public let packageCount: Int
    public var extraRecipients: Int

    public var maxExtraRecipients: Int { max(0, packageCount - 1) }

    public init(id: String, stopLabel: String, address: String, unit: String, packageCount: Int, extraRecipients: Int = 0) {
        self.id = id
        self.stopLabel = stopLabel
        self.address = address
        self.unit = unit
        self.packageCount = max(2, packageCount)
        self.extraRecipients = min(max(0, extraRecipients), max(0, packageCount - 1))
    }
}

/// Full manifest stop-count and `Last Event` breakdown used by Preview & Route Summary.
public struct ManifestEventSummary: Equatable, Sendable {
    public static let blankEventLabel = "No status (unscanned)"

    public let totalUniqueStops: Int
    public let totalPackages: Int
    public let deliveredUniqueStops: Int
    public let deliveredPackages: Int
    public let loadedUniqueStops: Int
    public let loadedPackages: Int
    public let notLoadedUniqueStops: Int
    public let notLoadedPackages: Int
    public let exceptionUniqueStops: Int
    public let exceptionPackages: Int
    public let otherUniqueStops: Int
    public let otherPackages: Int
    public let groups: [ManifestEventGroup]

    /// True if at least one stop carries a non-empty `Last Event` value.
    public var hasEventData: Bool { groups.contains { !$0.key.isEmpty } }
    public var hasMultipleStatuses: Bool { groups.count > 1 }
    public var hasDeliveredStops: Bool { deliveredPackages > 0 }
    public var hasLoadedStops: Bool { loadedPackages > 0 }
    public var hasNotLoadedStops: Bool { notLoadedPackages > 0 }

    /// Stable delivery-door stop identity: combines `Seq No` with normalized street + unit so
    /// different apartment units sharing one `Seq No` count as distinct stops, while multiple
    /// packages to the exact same door (`Seq No` + address + unit) group as 1 multi-package stop.
    public static func stopKey(for stop: DeliveryStop) -> String {
        if let label = stop.sourceStopLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            let addr = LocalSearch.addressKey(stop.address)
            let unit = LocalSearch.normalized(stop.unit)
            return "seq:\(label.lowercased())|addr:\(addr)|unit:\(unit)"
        }
        return "row:\(stop.sequence)"
    }

    public static func uniqueStopCount(in stops: [DeliveryStop]) -> Int {
        Set(stops.map(stopKey)).count
    }

    /// Returns every `(Seq No, address, unit)` stop that has 2+ packages among stops whose
    /// `Last Event` matches `matchingKinds` (or all stops when `matchingKinds == nil`).
    public static func multiPackageStops(
        in stops: [DeliveryStop],
        matchingKinds: Set<ManifestEventKind>? = nil
    ) -> [ManifestMultiPackageStop] {
        struct Bucket {
            var first: DeliveryStop
            var count: Int
        }
        var buckets: [String: Bucket] = [:]
        for stop in stops {
            if let matchingKinds, !matchingKinds.contains(ManifestEventKind.classify(stop.lastEvent)) {
                continue
            }
            let key = stopKey(for: stop)
            if var existing = buckets[key] {
                existing.count += 1
                buckets[key] = existing
            } else {
                buckets[key] = Bucket(first: stop, count: 1)
            }
        }
        return buckets.compactMap { key, bucket in
            guard bucket.count >= 2 else { return nil }
            return ManifestMultiPackageStop(
                id: key,
                stopLabel: bucket.first.sequenceLabel,
                address: bucket.first.address,
                unit: bucket.first.unit,
                packageCount: bucket.count
            )
        }.sorted { lhs, rhs in
            let lSeq = Int(lhs.stopLabel.split(separator: ".").first ?? "") ?? Int.max
            let rSeq = Int(rhs.stopLabel.split(separator: ".").first ?? "") ?? Int.max
            if lSeq != rSeq { return lSeq < rSeq }
            if lhs.address != rhs.address { return lhs.address < rhs.address }
            return lhs.unit < rhs.unit
        }
    }

    public static func eventKey(for rawEvent: String?) -> String {
        ManifestEventKind.normalizeText(rawEvent)
    }

    public static func displayLabel(for rawEvent: String?) -> String {
        guard let rawEvent else { return blankEventLabel }
        let collapsed = rawEvent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed.isEmpty ? blankEventLabel : collapsed
    }

    public static func summarize(_ stops: [DeliveryStop]) -> ManifestEventSummary {
        var allStopKeys = Set<String>()
        allStopKeys.reserveCapacity(stops.count)

        var kindStopKeys: [ManifestEventKind: Set<String>] = [:]
        var kindPackages: [ManifestEventKind: Int] = [:]

        struct GroupAccumulator {
            var label: String
            var kind: ManifestEventKind
            var stopKeys: Set<String>
            var packages: Int
        }
        var grouped: [String: GroupAccumulator] = [:]

        for stop in stops {
            let sKey = stopKey(for: stop)
            allStopKeys.insert(sKey)

            let eKey = eventKey(for: stop.lastEvent)
            let kind = ManifestEventKind.classify(stop.lastEvent)
            kindStopKeys[kind, default: []].insert(sKey)
            kindPackages[kind, default: 0] += 1

            if var existing = grouped[eKey] {
                existing.stopKeys.insert(sKey)
                existing.packages += 1
                grouped[eKey] = existing
            } else {
                grouped[eKey] = GroupAccumulator(
                    label: displayLabel(for: stop.lastEvent),
                    kind: kind,
                    stopKeys: [sKey],
                    packages: 1
                )
            }
        }

        let groups = grouped.map { key, acc in
            ManifestEventGroup(
                key: key,
                label: acc.label,
                kind: acc.kind,
                uniqueStopCount: acc.stopKeys.count,
                packageCount: acc.packages
            )
        }.sorted { lhs, rhs in
            if lhs.kind.sortRank != rhs.kind.sortRank { return lhs.kind.sortRank < rhs.kind.sortRank }
            if lhs.uniqueStopCount != rhs.uniqueStopCount { return lhs.uniqueStopCount > rhs.uniqueStopCount }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }

        return ManifestEventSummary(
            totalUniqueStops: allStopKeys.count,
            totalPackages: stops.count,
            deliveredUniqueStops: kindStopKeys[.delivered]?.count ?? 0,
            deliveredPackages: kindPackages[.delivered] ?? 0,
            loadedUniqueStops: kindStopKeys[.loaded]?.count ?? 0,
            loadedPackages: kindPackages[.loaded] ?? 0,
            notLoadedUniqueStops: kindStopKeys[.notLoaded]?.count ?? 0,
            notLoadedPackages: kindPackages[.notLoaded] ?? 0,
            exceptionUniqueStops: kindStopKeys[.exception]?.count ?? 0,
            exceptionPackages: kindPackages[.exception] ?? 0,
            otherUniqueStops: kindStopKeys[.other]?.count ?? 0,
            otherPackages: kindPackages[.other] ?? 0,
            groups: groups
        )
    }

    /// Smart default selection for Preview Manifest:
    /// - If the CSV has no `Last Event` data or only 1 status, select everything.
    /// - If both active/loaded/delivered rows and not-loaded rows exist, automatically
    ///   exclude `.notLoaded` rows so unloaded packages don't inflate stop counts.
    /// - Never returns an empty set when `groups` is non-empty.
    public var defaultSelectedKeys: Set<String> {
        let allKeys = Set(groups.map(\.key))
        guard hasEventData, hasMultipleStatuses else { return allKeys }

        // If we have active route statuses (loaded / delivered / other non-blank),
        // exclude `.notLoaded` by default while keeping everything else selected.
        let activeKeys = Set(groups.filter { $0.kind != .notLoaded }.map(\.key))
        if !activeKeys.isEmpty && activeKeys.count < allKeys.count {
            return activeKeys
        }
        return allKeys
    }

    /// Filter stops by chosen `Last Event` keys and build a `ManifestImportReport`
    /// whose stop counts satisfy `importedStops + excludedStops == totalManifestStops`.
    public func applySelection(_ includedKeys: Set<String>, to stops: [DeliveryStop]) -> (stops: [DeliveryStop], report: ManifestImportReport) {
        let selected = stops.filter { includedKeys.contains(Self.eventKey(for: $0.lastEvent)) }
        let selectedStopKeys = Set(selected.map(Self.stopKey))
        let allStopKeys = Set(stops.map(Self.stopKey))
        let excludedOnlyStops = allStopKeys.subtracting(selectedStopKeys).count
        let excludedPackages = stops.count - selected.count

        let entries = groups.map { group in
            ManifestImportReport.StatusEntry(
                key: group.key,
                label: group.label,
                kind: group.kind,
                uniqueStopCount: group.uniqueStopCount,
                packageCount: group.packageCount,
                included: includedKeys.contains(group.key)
            )
        }

        let report = ManifestImportReport(
            totalManifestStops: totalUniqueStops,
            totalManifestPackages: totalPackages,
            importedStops: selectedStopKeys.count,
            importedPackages: selected.count,
            excludedStops: excludedOnlyStops,
            excludedPackages: excludedPackages,
            deliveredStops: deliveredUniqueStops,
            deliveredPackages: deliveredPackages,
            hasEventData: hasEventData,
            statuses: entries
        )
        return (selected, report)
    }
}

public struct ManifestImportSubmission: Sendable {
    public let document: ManifestDocument
    public let report: ManifestImportReport
    public let markDeliveredCompleted: Bool
    public let payRecord: DeliveryDayRecord?
    public init(document: ManifestDocument, report: ManifestImportReport, markDeliveredCompleted: Bool = false, payRecord: DeliveryDayRecord? = nil) {
        self.document = document
        self.report = report
        self.markDeliveredCompleted = markDeliveredCompleted
        self.payRecord = payRecord
    }
}

extension ManifestDocument {
    /// Returns a filtered copy of this manifest document together with an accurate
    /// import report for the selected `Last Event` keys.
    public func filtered(by includedEventKeys: Set<String>) -> (document: ManifestDocument, report: ManifestImportReport) {
        let summary = ManifestEventSummary.summarize(result.stops)
        let applied = summary.applySelection(includedEventKeys, to: result.stops)
        let filteredResult = RouteImport(stops: applied.stops, errors: result.errors, warnings: result.warnings)
        return (ManifestDocument(id: id, name: name, result: filteredResult), applied.report)
    }
}
