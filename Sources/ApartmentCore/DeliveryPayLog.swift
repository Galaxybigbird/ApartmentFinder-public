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
        statuses: [ManifestImportReport.StatusEntry] = []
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
    }

    public var effectiveDeliveredStops: Int {
        max(0, manualStopOverride ?? deliveredStops)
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
        (ratePerStopOverride == nil || (ratePerStopOverride!.isFinite && ratePerStopOverride! >= 0))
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

    /// Builds a `DeliveryDayRecord` from a parsed `ManifestDocument`, counting exact unique `Delivered` stops
    /// and preserving the full `Last Event` breakdown for inspection or toggling.
    public static func makeRecord(
        from document: ManifestDocument,
        dayKey overrideDayKey: String? = nil,
        fallbackDate: Date = Date(),
        calendar: Calendar = .current
    ) -> DeliveryDayRecord {
        let summary = ManifestEventSummary.summarize(document.result.stops)
        let key = overrideDayKey ?? inferDayKey(from: document.name, fallbackDate: fallbackDate, calendar: calendar)
        let statuses = summary.groups.map { group in
            ManifestImportReport.StatusEntry(
                key: group.key,
                label: group.label,
                kind: group.kind,
                uniqueStopCount: group.uniqueStopCount,
                packageCount: group.packageCount,
                included: group.kind == .delivered
            )
        }
        return DeliveryDayRecord(
            dayKey: key,
            manifestName: URL(fileURLWithPath: document.name).lastPathComponent,
            updatedAt: fallbackDate,
            deliveredStops: summary.deliveredUniqueStops,
            deliveredPackages: summary.deliveredPackages,
            totalManifestStops: summary.totalUniqueStops,
            totalManifestPackages: summary.totalPackages,
            notLoadedStops: summary.notLoadedUniqueStops,
            exceptionStops: summary.exceptionUniqueStops,
            remainingLoadedStops: summary.loadedUniqueStops,
            statuses: statuses
        )
    }

    /// Upserts incoming records by `dayKey`, preserving any existing notes/overrides unless replaced explicitly,
    /// and returns the log sorted newest-day-first.
    public static func upserting(_ incoming: [DeliveryDayRecord], into existing: [DeliveryDayRecord], preserveManualFields: Bool = true) -> [DeliveryDayRecord] {
        var byKey = Dictionary(existing.map { ($0.dayKey, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
        for var record in incoming {
            if preserveManualFields, let prior = byKey[record.dayKey] {
                if record.notes.isEmpty && !prior.notes.isEmpty { record.notes = prior.notes }
                if record.ratePerStopOverride == nil && prior.ratePerStopOverride != nil {
                    record.ratePerStopOverride = prior.ratePerStopOverride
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
