import Foundation

/// Driver pay configuration persisted with `PersonalBackup`.
public struct DeliveryPaySettings: Codable, Equatable, Hashable, Sendable {
    /// Dollar pay per delivered stop.
    public var ratePerStop: Double
    /// First day of the pay week using `Calendar` weekday numbering (`1` = Sunday ... `7` = Saturday).
    public var weekStartWeekday: Int

    public init(ratePerStop: Double = 1.50, weekStartWeekday: Int = 1) {
        self.ratePerStop = (ratePerStop.isFinite && ratePerStop >= 0) ? ratePerStop : 0
        self.weekStartWeekday = (1...7).contains(weekStartWeekday) ? weekStartWeekday : 1
    }

    public var isValid: Bool {
        ratePerStop.isFinite && ratePerStop >= 0 && (1...7).contains(weekStartWeekday)
    }
}

/// One day's logged delivered stop and pay record derived from an exported manifest (or manual entry).
public struct DeliveryDayRecord: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum CountSource: String, Codable, Equatable, Hashable, Sendable {
        case gpsVerified
        case delivered
        case loaded
        case allStops
        case manual

        public var badgeLabel: String {
            switch self {
            case .gpsVerified: return "GPS Verified"
            case .delivered: return "Delivered"
            case .loaded: return "From Loaded"
            case .allStops: return "All stops"
            case .manual: return "Manual"
            }
        }
    }

    /// Local calendar date key in `YYYY-MM-DD` format so re-importing the same day updates it cleanly.
    public var id: String { dayKey }
    public var dayKey: String
    public var manifestName: String
    public var updatedAt: Date

    public var deliveredStops: Int
    public var deliveredPackages: Int
    public var totalManifestStops: Int
    public var totalManifestPackages: Int
    public var notLoadedStops: Int
    public var exceptionStops: Int
    public var remainingLoadedStops: Int

    /// Optional driver override for the exact paid stop count on this day.
    public var manualStopOverride: Int?
    /// Optional per-day pay rate override (if nil, uses `DeliveryPaySettings.ratePerStop`).
    public var ratePerStopOverride: Double?
    public var notes: String
    /// Full `Last Event` breakdown from the imported manifest (`included` indicates counted toward paid stops).
    public var statuses: [ManifestImportReport.StatusEntry]
    /// Which manifest status tier supplied `deliveredStops` (optional for legacy backup compatibility).
    public var countSource: CountSource?
    /// Same-address/unit stops with 2+ packages so the driver can add +1 for separate recipients.
    public var multiPackageStops: [ManifestMultiPackageStop]?
    /// Non-apartment multi-package house reviews with full package metadata (recipient names, barcodes, timestamps).
    public var multiPackageReviews: [MultiPackageReviewItem]?

    public init(
        dayKey: String,
        manifestName: String,
        updatedAt: Date = Date(),
        deliveredStops: Int,
        deliveredPackages: Int,
        totalManifestStops: Int = 0,
        totalManifestPackages: Int = 0,
        notLoadedStops: Int = 0,
        exceptionStops: Int = 0,
        remainingLoadedStops: Int = 0,
        manualStopOverride: Int? = nil,
        ratePerStopOverride: Double? = nil,
        notes: String = "",
        statuses: [ManifestImportReport.StatusEntry] = [],
        countSource: CountSource? = nil,
        multiPackageStops: [ManifestMultiPackageStop]? = nil,
        multiPackageReviews: [MultiPackageReviewItem]? = nil
    ) {
        self.dayKey = dayKey
        self.manifestName = manifestName
        self.updatedAt = updatedAt
        self.deliveredStops = max(0, deliveredStops)
        self.deliveredPackages = max(0, deliveredPackages)
        self.totalManifestStops = max(0, totalManifestStops)
        self.totalManifestPackages = max(0, totalManifestPackages)
        self.notLoadedStops = max(0, notLoadedStops)
        self.exceptionStops = max(0, exceptionStops)
        self.remainingLoadedStops = max(0, remainingLoadedStops)
        self.manualStopOverride = manualStopOverride.map { max(0, $0) }
        if let override = ratePerStopOverride, override.isFinite, override >= 0 {
            self.ratePerStopOverride = override
        } else {
            self.ratePerStopOverride = nil
        }
        self.notes = notes
        self.statuses = statuses
        self.countSource = countSource
        self.multiPackageStops = multiPackageStops
        self.multiPackageReviews = multiPackageReviews
    }

    public var extraRecipientStops: Int {
        (multiPackageStops ?? []).reduce(0) { $0 + max(0, $1.extraRecipients) }
    }

    public var pendingMultiPackageReviewCount: Int {
        (multiPackageReviews ?? []).filter { $0.resolution == .pendingReview }.count
    }

    public var effectiveDeliveredStops: Int {
        if let override = manualStopOverride { return max(0, override) }
        return max(0, deliveredStops + extraRecipientStops)
    }

    public func effectiveRate(defaultRate: Double) -> Double {
        let candidate = ratePerStopOverride ?? defaultRate
        return (candidate.isFinite && candidate >= 0) ? candidate : 0
    }

    public func earnings(defaultRate: Double) -> Double {
        Double(effectiveDeliveredStops) * effectiveRate(defaultRate: defaultRate)
    }

    public var isValid: Bool {
        DeliveryPayLog.date(fromDayKey: dayKey) != nil &&
        deliveredStops >= 0 && deliveredPackages >= 0 &&
        totalManifestStops >= 0 && totalManifestPackages >= 0 &&
        notLoadedStops >= 0 && exceptionStops >= 0 && remainingLoadedStops >= 0 &&
        (manualStopOverride == nil || manualStopOverride! >= 0) &&
        (ratePerStopOverride == nil || (ratePerStopOverride!.isFinite && ratePerStopOverride! >= 0)) &&
        (multiPackageStops ?? []).allSatisfy { $0.packageCount >= 2 && $0.extraRecipients >= 0 && $0.extraRecipients <= $0.maxExtraRecipients } &&
        (multiPackageReviews ?? []).allSatisfy(\.isValid)
    }

    /// Updates a non-apartment multi-package review item and adjusts `deliveredStops` by the exact delta.
    public mutating func resolveMultiPackageReview(
        id: String,
        resolution: MultiPackageResolution,
        paidStopCount: Int? = nil,
        method: MultiPackageDetectionMethod = .driverConfirmed
    ) {
        guard var list = multiPackageReviews, let idx = list.firstIndex(where: { $0.id == id }) else { return }
        let oldPaid = list[idx].paidStopCount
        let maxPkgs = list[idx].packageCount
        list[idx].resolution = resolution
        switch resolution {
        case .singlePaidStop: list[idx].paidStopCount = 1
        case .multiPaidStops: list[idx].paidStopCount = min(max(2, paidStopCount ?? max(2, oldPaid)), maxPkgs)
        case .unpaid: list[idx].paidStopCount = 0
        case .pendingReview:
            if let paidStopCount { list[idx].paidStopCount = min(max(0, paidStopCount), maxPkgs) }
        }
        if resolution != .pendingReview {
            list[idx].detectionMethod = method
            if method == .driverConfirmed {
                list[idx].detectionReason = "Confirmed by driver"
            }
        }
        let delta = list[idx].paidStopCount - oldPaid
        deliveredStops = max(0, deliveredStops + delta)
        multiPackageReviews = list
    }

    /// Recomputes `deliveredStops` and `deliveredPackages` from whichever `statuses` entries
    /// are marked `included == true` (useful when toggling a custom `Last Event` label on a logged day).
    public mutating func applyStatusInclusion(_ includedKeys: Set<String>) {
        statuses = statuses.map { entry in
            ManifestImportReport.StatusEntry(
                key: entry.key,
                label: entry.label,
                kind: entry.kind,
                uniqueStopCount: entry.uniqueStopCount,
                packageCount: entry.packageCount,
                included: includedKeys.contains(entry.key)
            )
        }
        deliveredStops = statuses.filter(\.included).reduce(0) { $0 + $1.uniqueStopCount }
        deliveredPackages = statuses.filter(\.included).reduce(0) { $0 + $1.packageCount }
    }
}

public enum DeliveryPayPeriod: String, CaseIterable, Identifiable, Sendable {
    case thisWeek
    case lastWeek
    case thisMonth
    case allTime

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .thisWeek: return "This Week"
        case .lastWeek: return "Last Week"
        case .thisMonth: return "This Month"
        case .allTime: return "All Time"
        }
    }
}

public struct DeliveryPaySummary: Equatable, Sendable {
    public let period: DeliveryPayPeriod
    public let dayCount: Int
    public let deliveredStops: Int
    public let deliveredPackages: Int
    public let notLoadedStops: Int
    public let exceptionStops: Int
    public let totalEarnings: Double
    public let averageStopsPerDay: Double
    public let averageEarningsPerDay: Double
    public let records: [DeliveryDayRecord]
}

public struct DeliveryPayWeekGroup: Identifiable, Equatable, Sendable {
    /// Monday/Sunday start date key `YYYY-MM-DD`.
    public let weekStartDayKey: String
    public let weekStartDate: Date
    public let weekEndDate: Date
    public let records: [DeliveryDayRecord]
    public let deliveredStops: Int
    public let deliveredPackages: Int
    public let totalEarnings: Double

    public var id: String { weekStartDayKey }
}

public struct DeliveryWeekDayBar: Identifiable, Equatable, Sendable {
    public let dayKey: String
    public let date: Date
    public let weekdayShort: String
    public let stops: Int
    public let earnings: Double
    public let isToday: Bool

    public var id: String { dayKey }
}

public enum DeliveryPayLog {
    /// Formats a `Date` as a local `YYYY-MM-DD` key.
    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Parses a strict `YYYY-MM-DD` key into a local start-of-day `Date`.
    public static func date(fromDayKey key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (2000...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let candidate = calendar.date(from: comps) else { return nil }
        let verified = calendar.dateComponents([.year, .month, .day], from: candidate)
        guard verified.year == year, verified.month == month, verified.day == day else { return nil }
        return calendar.startOfDay(for: candidate)
    }

    /// Infers a `YYYY-MM-DD` day key from common exported manifest filenames (e.g. `2026-12-06.csv`,
    /// `manifest_20261206.csv`, `12-06-2026.csv`, `12_6_26.csv`), falling back to `fallbackDate`.
    public static func inferDayKey(from filename: String, fallbackDate: Date = Date(), calendar: Calendar = .current) -> String {
        let base = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent

        // 1. YYYY-MM-DD, YYYY_MM_DD, YYYY/MM/DD
        if let match = firstRegexMatch(#"(?:^|[^0-9])(20[2-9][0-9])[-_/](0?[1-9]|1[0-2])[-_/](0?[1-9]|[12][0-9]|3[01])(?:$|[^0-9])"#, in: base),
           let y = Int(match[1]), let m = Int(match[2]), let d = Int(match[3]) {
            let candidate = String(format: "%04d-%02d-%02d", y, m, d)
            if date(fromDayKey: candidate, calendar: calendar) != nil { return candidate }
        }

        // 2. Compact YYYYMMDD
        if let match = firstRegexMatch(#"(?:^|[^0-9])(20[2-9][0-9])(0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01])(?:$|[^0-9])"#, in: base),
           let y = Int(match[1]), let m = Int(match[2]), let d = Int(match[3]) {
            let candidate = String(format: "%04d-%02d-%02d", y, m, d)
            if date(fromDayKey: candidate, calendar: calendar) != nil { return candidate }
        }

        // 3. MM-DD-YYYY or MM_DD_YYYY
        if let match = firstRegexMatch(#"(?:^|[^0-9])(0?[1-9]|1[0-2])[-_/](0?[1-9]|[12][0-9]|3[01])[-_/](20[2-9][0-9])(?:$|[^0-9])"#, in: base),
           let m = Int(match[1]), let d = Int(match[2]), let y = Int(match[3]) {
            let candidate = String(format: "%04d-%02d-%02d", y, m, d)
            if date(fromDayKey: candidate, calendar: calendar) != nil { return candidate }
        }

        // 4. MM-DD-YY or MM_DD_YY
        if let match = firstRegexMatch(#"(?:^|[^0-9])(0?[1-9]|1[0-2])[-_/](0?[1-9]|[12][0-9]|3[01])[-_/]([2-9][0-9])(?:$|[^0-9])"#, in: base),
           let m = Int(match[1]), let d = Int(match[2]), let yy = Int(match[3]) {
            let candidate = String(format: "%04d-%02d-%02d", 2000 + yy, m, d)
            if date(fromDayKey: candidate, calendar: calendar) != nil { return candidate }
        }

        return dayKey(for: fallbackDate, calendar: calendar)
    }

    /// Builds a `DeliveryDayRecord` from a parsed `ManifestDocument`.
    /// Uses `Delivered` stops when present; if a manifest only contains `Loaded` statuses
    /// (common when exporting the morning after), counts `Loaded` stops automatically while
    /// excluding `Not loaded` / unscanned rows. Also captures multi-package same-address stops.
    public static func makeRecord(
        from document: ManifestDocument,
        apartmentPlan: ApartmentRoutePlan? = nil,
        dayKey overrideDayKey: String? = nil,
        fallbackDate: Date = Date(),
        calendar: Calendar = .current
    ) -> DeliveryDayRecord {
        makeRecord(
            fromStops: document.result.stops,
            manifestName: document.name,
            apartmentPlan: apartmentPlan,
            dayKey: overrideDayKey,
            fallbackDate: fallbackDate,
            calendar: calendar
        )
    }

    /// Builds a `DeliveryDayRecord` directly from a stop list (e.g., an active route still loaded on
    /// the Apartments tab the next morning).
    public static func makeRecord(
        fromStops stops: [DeliveryStop],
        manifestName: String,
        importReport: ManifestImportReport? = nil,
        apartmentPlan: ApartmentRoutePlan? = nil,
        dayKey overrideDayKey: String? = nil,
        fallbackDate: Date = Date(),
        calendar: Calendar = .current
    ) -> DeliveryDayRecord {
        let summary = ManifestEventSummary.summarize(stops)
        let key = overrideDayKey ?? inferDayKey(from: manifestName, fallbackDate: fallbackDate, calendar: calendar)

        let countSource: DeliveryDayRecord.CountSource
        let countedKinds: Set<ManifestEventKind>
        let countedStops: Int
        let countedPackages: Int

        if summary.hasDeliveredStops {
            countSource = .delivered
            countedKinds = [.delivered]
            countedStops = summary.deliveredUniqueStops
            countedPackages = summary.deliveredPackages
        } else if summary.hasLoadedStops {
            countSource = .loaded
            countedKinds = [.loaded]
            countedStops = summary.loadedUniqueStops
            countedPackages = summary.loadedPackages
        } else if summary.hasEventData {
            let nonBlankKinds = Set(summary.groups.filter { $0.kind != .notLoaded }.map(\.kind))
            if !nonBlankKinds.isEmpty {
                countSource = .allStops
                countedKinds = nonBlankKinds
                let matching = stops.filter { nonBlankKinds.contains(ManifestEventKind.classify($0.lastEvent)) }
                countedStops = ManifestEventSummary.uniqueStopCount(in: matching)
                countedPackages = matching.count
            } else {
                countSource = .allStops
                countedKinds = Set(ManifestEventKind.allCases)
                countedStops = summary.totalUniqueStops
                countedPackages = summary.totalPackages
            }
        } else {
            countSource = .allStops
            countedKinds = Set(ManifestEventKind.allCases)
            countedStops = summary.totalUniqueStops
            countedPackages = summary.totalPackages
        }

        let statuses: [ManifestImportReport.StatusEntry]
        if let importReport, !importReport.statuses.isEmpty, importReport.excludedPackages > 0 {
            statuses = importReport.statuses.map { entry in
                ManifestImportReport.StatusEntry(
                    key: entry.key,
                    label: entry.label,
                    kind: entry.kind,
                    uniqueStopCount: entry.uniqueStopCount,
                    packageCount: entry.packageCount,
                    included: countedKinds.contains(entry.kind)
                )
            }
        } else {
            statuses = summary.groups.map { group in
                ManifestImportReport.StatusEntry(
                    key: group.key,
                    label: group.label,
                    kind: group.kind,
                    uniqueStopCount: group.uniqueStopCount,
                    packageCount: group.packageCount,
                    included: countedKinds.contains(group.kind)
                )
            }
        }

        let multiPackage = ManifestEventSummary.multiPackageStops(in: stops, matchingKinds: countedKinds)

        // Build non-apartment multi-package review items with full package metadata (names, barcodes, timestamps).
        let apartmentStopIDs = Set((apartmentPlan?.groups ?? []).flatMap(\.stops).map(\.id))
        var nonAptOrder: [String] = []
        var nonAptByAddr: [String: [DeliveryStop]] = [:]
        for stop in stops.sorted(by: { $0.sequence < $1.sequence }) {
            guard countedKinds.contains(ManifestEventKind.classify(stop.lastEvent)) else { continue }
            guard !apartmentStopIDs.contains(stop.id) else { continue }
            // If no apartmentPlan was provided, exclude rows that have an explicit unit number (likely apartments).
            if apartmentPlan == nil && !stop.unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let addrKey = LocalSearch.addressKey(stop.address)
            guard !addrKey.isEmpty else { continue }
            if nonAptByAddr[addrKey] == nil { nonAptOrder.append(addrKey) }
            nonAptByAddr[addrKey, default: []].append(stop)
        }
        let nonAptReviews: [MultiPackageReviewItem] = nonAptOrder.compactMap { addrKey in
            guard let group = nonAptByAddr[addrKey], group.count >= 2, let first = group.first else { return nil }
            var labels: [String] = []
            for s in group where !labels.contains(s.sequenceLabel) { labels.append(s.sequenceLabel) }
            return MultiPackageReviewItem(
                id: addrKey,
                stopLabels: labels,
                address: first.address,
                isApartment: false,
                packages: group.map(PackageItemDetail.init(stop:))
            )
        }

        // Include any auto-detected extra multi-paid stops (e.g. separate delivery timestamps, distinct
        // recipient names, or distinct stop numbers sharing a Seq No) without double counting.
        var adjustedCountedStops = countedStops
        for review in nonAptReviews where review.resolution == .multiPaidStops || review.hasDistinctRecipientNames {
            let baseUnique = ManifestEventSummary.uniqueStopCount(in: nonAptByAddr[review.id] ?? [])
            if review.paidStopCount > baseUnique {
                adjustedCountedStops += (review.paidStopCount - baseUnique)
            }
        }

        let reportNotLoadedStops = importReport?.statuses
            .filter { $0.kind == .notLoaded }
            .reduce(0) { $0 + $1.uniqueStopCount } ?? 0
        let reportExceptionStops = importReport?.statuses
            .filter { $0.kind == .exception }
            .reduce(0) { $0 + $1.uniqueStopCount } ?? 0
        let excludedNotLoadedStops = (importReport?.statuses.isEmpty == false)
            ? min(importReport?.excludedStops ?? 0, reportNotLoadedStops)
            : (importReport?.excludedStops ?? 0)
        let excludedExceptionStops = (importReport?.statuses.isEmpty == false)
            ? min(importReport?.excludedStops ?? 0, reportExceptionStops)
            : 0

        return DeliveryDayRecord(
            dayKey: key,
            manifestName: URL(fileURLWithPath: manifestName).lastPathComponent,
            updatedAt: fallbackDate,
            deliveredStops: adjustedCountedStops,
            deliveredPackages: countedPackages,
            totalManifestStops: importReport?.totalManifestStops ?? summary.totalUniqueStops,
            totalManifestPackages: importReport?.totalManifestPackages ?? summary.totalPackages,
            notLoadedStops: max(summary.notLoadedUniqueStops, excludedNotLoadedStops),
            exceptionStops: max(summary.exceptionUniqueStops, excludedExceptionStops),
            remainingLoadedStops: countSource == .delivered ? summary.loadedUniqueStops : 0,
            statuses: statuses,
            countSource: countSource,
            multiPackageStops: multiPackage.isEmpty ? nil : multiPackage,
            multiPackageReviews: nonAptReviews.isEmpty ? nil : nonAptReviews
        )
    }

    /// Upserts incoming records by `dayKey`, preserving any existing notes/overrides/extra-recipient
    /// selections unless replaced explicitly, and returns the log sorted newest-day-first.
    public static func upserting(_ incoming: [DeliveryDayRecord], into existing: [DeliveryDayRecord], preserveManualFields: Bool = true) -> [DeliveryDayRecord] {
        var byKey = Dictionary(existing.map { ($0.dayKey, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
        for var record in incoming {
            if preserveManualFields, let prior = byKey[record.dayKey] {
                if record.notes.isEmpty && !prior.notes.isEmpty { record.notes = prior.notes }
                if record.ratePerStopOverride == nil && prior.ratePerStopOverride != nil {
                    record.ratePerStopOverride = prior.ratePerStopOverride
                }
                if let priorMulti = prior.multiPackageStops, let incomingMulti = record.multiPackageStops {
                    let priorExtra = Dictionary(priorMulti.map { ($0.id, $0.extraRecipients) }, uniquingKeysWith: { first, _ in first })
                    record.multiPackageStops = incomingMulti.map { stop in
                        var copy = stop
                        if copy.extraRecipients == 0, let savedExtra = priorExtra[stop.id], savedExtra > 0 {
                            copy.extraRecipients = min(savedExtra, copy.maxExtraRecipients)
                        }
                        return copy
                    }
                }
                if let priorReviews = prior.multiPackageReviews, let incomingReviews = record.multiPackageReviews {
                    let priorMap = Dictionary(priorReviews.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    var delta = 0
                    record.multiPackageReviews = incomingReviews.map { item in
                        guard let saved = priorMap[item.id] else { return item }
                        var updated = item
                        updated.gpsVerified = updated.gpsVerified || saved.gpsVerified
                        updated.gpsVerifiedAt = updated.gpsVerifiedAt ?? saved.gpsVerifiedAt
                        updated.gpsDistanceM = updated.gpsDistanceM ?? saved.gpsDistanceM
                        if let savedDwell = saved.gpsDwellSeconds {
                            updated.gpsDwellSeconds = max(updated.gpsDwellSeconds ?? 0, savedDwell)
                        }
                        if let savedVisits = saved.gpsVisitCount {
                            updated.gpsVisitCount = max(updated.gpsVisitCount ?? 0, savedVisits)
                        }
                        if updated.notes.isEmpty { updated.notes = saved.notes }
                        let driverConfirmedPrior = saved.detectionMethod == .driverConfirmed
                        let shouldPreservePrior = driverConfirmedPrior || (item.resolution == .pendingReview && saved.resolution != .pendingReview)
                        if shouldPreservePrior {
                            updated.resolution = saved.resolution
                            let clamped = min(max(0, saved.paidStopCount), updated.packageCount)
                            delta += (clamped - updated.paidStopCount)
                            updated.paidStopCount = clamped
                            updated.detectionMethod = saved.detectionMethod
                            updated.detectionReason = saved.detectionReason
                        } else if updated.detectionMethod == nil, saved.detectionMethod == .longDwellHint {
                            updated.detectionMethod = saved.detectionMethod
                            updated.detectionReason = saved.detectionReason
                        }
                        return updated
                    }
                    record.deliveredStops = max(0, record.deliveredStops + delta)
                }
            }
            byKey[record.dayKey] = record
        }
        return byKey.values.sorted { $0.dayKey > $1.dayKey }
    }

    /// Merges two logs (e.g. during backup restore), keeping the most recently updated record per `dayKey`.
    public static func merged(current: [DeliveryDayRecord], incoming: [DeliveryDayRecord]) -> [DeliveryDayRecord] {
        var byKey = Dictionary(current.map { ($0.dayKey, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
        for record in incoming {
            if let existing = byKey[record.dayKey] {
                if record.updatedAt >= existing.updatedAt { byKey[record.dayKey] = record }
            } else {
                byKey[record.dayKey] = record
            }
        }
        return byKey.values.sorted { $0.dayKey > $1.dayKey }
    }

    /// Computes the local start-of-day date for the pay week containing `date`.
    public static func startOfPayWeek(containing date: Date, weekStartWeekday: Int, calendar: Calendar = .current) -> Date {
        let startDay = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: startDay)
        let clampedStart = (1...7).contains(weekStartWeekday) ? weekStartWeekday : 1
        let delta = (weekday - clampedStart + 7) % 7
        return calendar.date(byAdding: .day, value: -delta, to: startDay) ?? startDay
    }

    /// Summarizes stops and earnings for the selected pay period.
    public static func summarize(
        records: [DeliveryDayRecord],
        period: DeliveryPayPeriod,
        settings: DeliveryPaySettings,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> DeliveryPaySummary {
        let thisWeekStart = startOfPayWeek(containing: referenceDate, weekStartWeekday: settings.weekStartWeekday, calendar: calendar)
        let nextWeekStart = calendar.date(byAdding: .day, value: 7, to: thisWeekStart) ?? thisWeekStart
        let lastWeekStart = calendar.date(byAdding: .day, value: -7, to: thisWeekStart) ?? thisWeekStart
        let refComps = calendar.dateComponents([.year, .month], from: referenceDate)

        let filtered = records.filter { record in
            guard let recordDate = date(fromDayKey: record.dayKey, calendar: calendar) else { return false }
            switch period {
            case .thisWeek:
                return recordDate >= thisWeekStart && recordDate < nextWeekStart
            case .lastWeek:
                return recordDate >= lastWeekStart && recordDate < thisWeekStart
            case .thisMonth:
                let comps = calendar.dateComponents([.year, .month], from: recordDate)
                return comps.year == refComps.year && comps.month == refComps.month
            case .allTime:
                return true
            }
        }.sorted { $0.dayKey > $1.dayKey }

        let stops = filtered.reduce(0) { $0 + $1.effectiveDeliveredStops }
        let packages = filtered.reduce(0) { $0 + $1.deliveredPackages }
        let notLoaded = filtered.reduce(0) { $0 + $1.notLoadedStops }
        let exceptions = filtered.reduce(0) { $0 + $1.exceptionStops }
        let earnings = filtered.reduce(0.0) { $0 + $1.earnings(defaultRate: settings.ratePerStop) }
        let count = filtered.count

        return DeliveryPaySummary(
            period: period,
            dayCount: count,
            deliveredStops: stops,
            deliveredPackages: packages,
            notLoadedStops: notLoaded,
            exceptionStops: exceptions,
            totalEarnings: earnings,
            averageStopsPerDay: count > 0 ? Double(stops) / Double(count) : 0,
            averageEarningsPerDay: count > 0 ? earnings / Double(count) : 0,
            records: filtered
        )
    }

    /// Groups records into pay weeks (newest week first) for history display.
    public static func groupedByWeek(
        records: [DeliveryDayRecord],
        settings: DeliveryPaySettings,
        calendar: Calendar = .current
    ) -> [DeliveryPayWeekGroup] {
        var buckets: [String: (start: Date, records: [DeliveryDayRecord])] = [:]
        for record in records {
            guard let recordDate = date(fromDayKey: record.dayKey, calendar: calendar) else { continue }
            let weekStart = startOfPayWeek(containing: recordDate, weekStartWeekday: settings.weekStartWeekday, calendar: calendar)
            let wKey = dayKey(for: weekStart, calendar: calendar)
            if var bucket = buckets[wKey] {
                bucket.records.append(record)
                buckets[wKey] = bucket
            } else {
                buckets[wKey] = (weekStart, [record])
            }
        }
        return buckets.map { wKey, bucket in
            let sorted = bucket.records.sorted { $0.dayKey > $1.dayKey }
            let endDate = calendar.date(byAdding: .day, value: 6, to: bucket.start) ?? bucket.start
            return DeliveryPayWeekGroup(
                weekStartDayKey: wKey,
                weekStartDate: bucket.start,
                weekEndDate: endDate,
                records: sorted,
                deliveredStops: sorted.reduce(0) { $0 + $1.effectiveDeliveredStops },
                deliveredPackages: sorted.reduce(0) { $0 + $1.deliveredPackages },
                totalEarnings: sorted.reduce(0.0) { $0 + $1.earnings(defaultRate: settings.ratePerStop) }
            )
        }.sorted { $0.weekStartDayKey > $1.weekStartDayKey }
    }

    /// Builds a 7-day bar series for `thisWeek` or `lastWeek` charts.
    public static func weekBars(
        records: [DeliveryDayRecord],
        period: DeliveryPayPeriod,
        settings: DeliveryPaySettings,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [DeliveryWeekDayBar] {
        guard period == .thisWeek || period == .lastWeek else { return [] }
        let baseStart = startOfPayWeek(containing: referenceDate, weekStartWeekday: settings.weekStartWeekday, calendar: calendar)
        let weekStart = period == .thisWeek ? baseStart : (calendar.date(byAdding: .day, value: -7, to: baseStart) ?? baseStart)
        let byKey = Dictionary(records.map { ($0.dayKey, $0) }, uniquingKeysWith: { a, _ in a })
        let todayKey = dayKey(for: referenceDate, calendar: calendar)
        let symbols = calendar.veryShortWeekdaySymbols

        return (0..<7).compactMap { offset in
            guard let dayDate = calendar.date(byAdding: .day, value: offset, to: weekStart) else { return nil }
            let key = dayKey(for: dayDate, calendar: calendar)
            let weekdayIdx = max(0, min(symbols.count - 1, calendar.component(.weekday, from: dayDate) - 1))
            let rec = byKey[key]
            return DeliveryWeekDayBar(
                dayKey: key,
                date: dayDate,
                weekdayShort: symbols[weekdayIdx],
                stops: rec?.effectiveDeliveredStops ?? 0,
                earnings: rec?.earnings(defaultRate: settings.ratePerStop) ?? 0,
                isToday: key == todayKey
            )
        }
    }

    private static func firstRegexMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        return (0..<match.numberOfRanges).map { idx in
            guard let range = Range(match.range(at: idx), in: text) else { return "" }
            return String(text[range])
        }
    }
}
