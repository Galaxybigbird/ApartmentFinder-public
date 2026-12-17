import Foundation

/// Full per-package details extracted from the manifest CSV for review in Stops & Pay.
public struct PackageItemDetail: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let stopLabel: String
    public let barcode: String?
    public let recipientName: String?
    public let lastEvent: String?
    public let lastEventTime: String?
    public let rawAddress: String?
    public let notes: String?
    public let unit: String

    public init(
        id: String,
        stopLabel: String,
        barcode: String? = nil,
        recipientName: String? = nil,
        lastEvent: String? = nil,
        lastEventTime: String? = nil,
        rawAddress: String? = nil,
        notes: String? = nil,
        unit: String = ""
    ) {
        self.id = id
        self.stopLabel = stopLabel
        self.barcode = barcode
        self.recipientName = recipientName
        self.lastEvent = lastEvent
        self.lastEventTime = lastEventTime
        self.rawAddress = rawAddress
        self.notes = notes
        self.unit = unit
    }

    public init(stop: DeliveryStop) {
        self.id = stop.id
        self.stopLabel = stop.sequenceLabel
        self.barcode = stop.packageCode
        self.recipientName = stop.recipientName
        self.lastEvent = stop.lastEvent
        self.lastEventTime = stop.lastEventTime
        self.rawAddress = stop.rawAddress
        self.notes = stop.notes.isEmpty ? nil : stop.notes
        self.unit = stop.unit
    }

    /// Last 6 characters of the package barcode for fast visual label matching.
    public var shortBarcode: String? {
        guard let barcode, !barcode.isEmpty else { return nil }
        if barcode.count <= 8 { return barcode }
        return "…" + barcode.suffix(6)
    }
}

/// Driver decision on a non-apartment address with 2+ packages.
public enum MultiPackageResolution: String, Codable, Equatable, Hashable, Sendable {
    case pendingReview
    case singlePaidStop
    case multiPaidStops
    case unpaid

    public var label: String {
        switch self {
        case .pendingReview: return "Needs review"
        case .singlePaidStop: return "1 paid stop"
        case .multiPaidStops: return "Multi-paid stops"
        case .unpaid: return "Unpaid"
        }
    }
}

/// How a multi-package non-apartment address was classified (auto-detected vs. confirmed by driver).
public enum MultiPackageDetectionMethod: String, Codable, Equatable, Hashable, Sendable {
    /// Separate `Delivered` completion timestamps (`Last Event Time` >= 8s apart) -> multi-photo / multi-paid.
    case deliveryTimestampGap
    /// All packages delivered together in one batch timestamp (<= 5s apart) -> 1 photo / 1 paid stop.
    case singleBatchDelivery
    /// Multiple distinct stop numbers (`Seq No`) assigned by OnTrac at the same address.
    case distinctStopNumbers
    /// Multiple distinct recipient/contact names found in the manifest.
    case distinctRecipientNames
    /// Background GPS detected 2+ separate visits to this address.
    case separateGPSVisits
    /// Background GPS recorded long doorstep dwell suggesting multiple scan+photo cycles (review hint).
    case longDwellHint
    /// Manually confirmed by the driver (in-app or via interactive notification).
    case driverConfirmed
}

/// A non-apartment street address receiving 2+ packages, surfaced in the Pay tab for review.
public struct MultiPackageReviewItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    /// Normalized street address key (`LocalSearch.addressKey(address)`).
    public let id: String
    public var stopLabels: [String]
    public let address: String
    public let isApartment: Bool
    public var packages: [PackageItemDetail]
    public var resolution: MultiPackageResolution
    /// Number of paid stops assigned to this address (`0` unpaid, `1` single, `2...packages.count` multi-paid).
    public var paidStopCount: Int
    public var gpsVerified: Bool
    public var gpsVerifiedAt: Date?
    public var gpsDistanceM: Double?
    public var notes: String
    /// Optional auto-detection or confirmation source (nil on legacy saved backups).
    public var detectionMethod: MultiPackageDetectionMethod?
    /// Human-readable evidence summary (e.g. `"Auto: 2 separate deliveries (28s apart — multi-photo)"`).
    public var detectionReason: String?
    /// Measured doorstep dwell duration at this address during background GPS tracking.
    public var gpsDwellSeconds: Double?
    /// Number of separate background GPS visits recorded at this address.
    public var gpsVisitCount: Int?

    public struct AutoDetection: Equatable, Sendable {
        public let resolution: MultiPackageResolution
        public let paidStopCount: Int
        public let method: MultiPackageDetectionMethod?
        public let reason: String?
    }

    public init(
        id: String,
        stopLabels: [String],
        address: String,
        isApartment: Bool = false,
        packages: [PackageItemDetail],
        resolution: MultiPackageResolution? = nil,
        paidStopCount: Int? = nil,
        gpsVerified: Bool = false,
        gpsVerifiedAt: Date? = nil,
        gpsDistanceM: Double? = nil,
        notes: String = "",
        detectionMethod: MultiPackageDetectionMethod? = nil,
        detectionReason: String? = nil,
        gpsDwellSeconds: Double? = nil,
        gpsVisitCount: Int? = nil
    ) {
        self.id = id
        self.stopLabels = stopLabels
        self.address = address
        self.isApartment = isApartment
        self.packages = packages

        let auto = Self.detect(packages: packages, stopLabels: stopLabels)
        let effectiveResolution = resolution ?? auto.resolution
        self.resolution = effectiveResolution
        let chosen = paidStopCount ?? auto.paidStopCount
        self.paidStopCount = min(max(0, chosen), max(1, packages.count))
        self.gpsVerified = gpsVerified
        self.gpsVerifiedAt = gpsVerifiedAt
        self.gpsDistanceM = gpsDistanceM
        self.notes = notes
        self.detectionMethod = detectionMethod ?? (resolution == nil ? auto.method : nil)
        self.detectionReason = detectionReason ?? (resolution == nil ? auto.reason : nil)
        self.gpsDwellSeconds = gpsDwellSeconds
        self.gpsVisitCount = gpsVisitCount
    }

    public var packageCount: Int { packages.count }
    public var distinctRecipientNames: [String] { Self.uniqueRecipientNames(in: packages) }
    public var hasDistinctRecipientNames: Bool { distinctRecipientNames.count >= 2 }
    public var hasAnyRecipientName: Bool { packages.contains { !($0.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) } }
    public var extraPaidStops: Int { max(0, paidStopCount - 1) }

    public var isValid: Bool {
        !id.isEmpty && !address.isEmpty && packages.count >= 2 && paidStopCount >= 0 && paidStopCount <= packages.count &&
        (gpsDwellSeconds == nil || (gpsDwellSeconds!.isFinite && gpsDwellSeconds! >= 0)) &&
        (gpsVisitCount == nil || gpsVisitCount! >= 0)
    }

    /// Analyzes manifest package metadata (delivery completion timestamps, recipient names, and stop numbers)
    /// to automatically distinguish 1-photo batch drops from multi-photo / multi-paid stops.
    public static func detect(packages: [PackageItemDetail], stopLabels: [String]) -> AutoDetection {
        let pkgCount = max(1, packages.count)
        let distinctNames = uniqueRecipientNames(in: packages)
        let allHaveSameSingleName = distinctNames.count == 1 && packages.allSatisfy {
            !($0.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        let baseStopNumbers = Set(packages.compactMap { label -> String? in
            let trimmed = label.stopLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return String(trimmed.split(separator: ".").first ?? Substring(trimmed)).lowercased()
        })

        // 1. End-of-day `Delivered` timestamp clustering: directly distinguishes 1-photo batch vs. multi-photo deliveries!
        let deliveredPkgs = packages.filter { ManifestEventKind.classify($0.lastEvent) == .delivered }
        let parsedDeliveredTimes = deliveredPkgs.compactMap { parseEventTimeSeconds($0.lastEventTime) }
        if deliveredPkgs.count >= 2 && parsedDeliveredTimes.count == deliveredPkgs.count {
            let sortedTimes = parsedDeliveredTimes.sorted { $0.seconds < $1.seconds }
            let allHaveSeconds = sortedTimes.allSatisfy(\.hasSeconds)

            if allHaveSeconds {
                // Separate deliveries >= 8 seconds apart indicate separate scan + photo + submit cycles.
                var clusters = 1
                var maxGap: Double = 0
                var clusterAnchor = sortedTimes[0].seconds
                for idx in 1..<sortedTimes.count {
                    let gap = sortedTimes[idx].seconds - sortedTimes[idx - 1].seconds
                    if gap >= 8 {
                        clusters += 1
                        maxGap = max(maxGap, gap)
                        clusterAnchor = sortedTimes[idx].seconds
                    } else if sortedTimes[idx].seconds - clusterAnchor >= 12 {
                        clusters += 1
                        maxGap = max(maxGap, sortedTimes[idx].seconds - clusterAnchor)
                        clusterAnchor = sortedTimes[idx].seconds
                    }
                }
                let totalSpan = sortedTimes.last!.seconds - sortedTimes.first!.seconds
                if clusters >= 2 {
                    let count = min(pkgCount, clusters)
                    let gapText = formatDuration(maxGap)
                    return AutoDetection(
                        resolution: .multiPaidStops,
                        paidStopCount: count,
                        method: .deliveryTimestampGap,
                        reason: "Auto: \(count) separate deliveries (\(gapText) apart — multi-photo)"
                    )
                } else if totalSpan <= 5 && distinctNames.count <= 1 && baseStopNumbers.count <= 1 {
                    return AutoDetection(
                        resolution: .singlePaidStop,
                        paidStopCount: 1,
                        method: .singleBatchDelivery,
                        reason: "Auto: 1 batch delivery (same timestamp — 1 photo)"
                    )
                } else if totalSpan > 5 && totalSpan < 8 {
                    return AutoDetection(
                        resolution: .pendingReview,
                        paidStopCount: 1,
                        method: nil,
                        reason: "Delivered \(Int(totalSpan.rounded()))s apart — verify 1 photo vs. separate photos"
                    )
                }
            } else {
                // Minute-level timestamps only: >= 2 minutes apart is reliable proof of separate deliveries.
                var clusters = 1
                var maxGap: Double = 0
                for idx in 1..<sortedTimes.count {
                    let gap = sortedTimes[idx].seconds - sortedTimes[idx - 1].seconds
                    if gap >= 120 {
                        clusters += 1
                        maxGap = max(maxGap, gap)
                    }
                }
                let totalSpan = sortedTimes.last!.seconds - sortedTimes.first!.seconds
                if clusters >= 2 {
                    let count = min(pkgCount, clusters)
                    return AutoDetection(
                        resolution: .multiPaidStops,
                        paidStopCount: count,
                        method: .deliveryTimestampGap,
                        reason: "Auto: \(count) separate deliveries (\(formatDuration(maxGap)) apart — multi-photo)"
                    )
                } else if totalSpan >= 60 {
                    return AutoDetection(
                        resolution: .pendingReview,
                        paidStopCount: 1,
                        method: nil,
                        reason: "Delivered 1m apart — verify 1 photo vs. separate photos"
                    )
                }
            }
        }

        // 2. Distinct recipient/contact names -> multi-paid stops.
        if distinctNames.count >= 2 {
            let count = min(pkgCount, distinctNames.count)
            return AutoDetection(
                resolution: .multiPaidStops,
                paidStopCount: count,
                method: .distinctRecipientNames,
                reason: "Auto: \(count) recipient names (\(distinctNames.prefix(3).joined(separator: ", ")))"
            )
        }

        // 3. Distinct integer Seq No stop numbers (e.g. Stops 42 & 43, not sub-stops 4 & 4.1) when not contradicted by a single identical name.
        if baseStopNumbers.count >= 2 && !allHaveSameSingleName {
            let count = min(pkgCount, baseStopNumbers.count)
            let labelList = stopLabels.prefix(3).joined(separator: ", ")
            return AutoDetection(
                resolution: .multiPaidStops,
                paidStopCount: count,
                method: .distinctStopNumbers,
                reason: "Auto: \(count) separate stop #s in manifest (Stops \(labelList))"
            )
        }

        // 4. Otherwise pending review (background GPS dwell / interactive prompt or end-of-day timestamps will classify it).
        let distinctExactSeqs = Set(packages.map(\.stopLabel)).count
        let fallbackCount = (distinctExactSeqs >= 2 && !allHaveSameSingleName) ? min(pkgCount, distinctExactSeqs) : 1
        return AutoDetection(
            resolution: .pendingReview,
            paidStopCount: fallbackCount,
            method: nil,
            reason: nil
        )
    }

    /// Parses common OnTrac / courier `Last Event Time` strings into comparable seconds and precision metadata.
    public static func parseEventTimeSeconds(_ raw: String?) -> (seconds: Double, hasSeconds: Bool)? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Full ISO8601 timestamp (with or without fractional seconds / timezone).
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: trimmed) {
            return (d.timeIntervalSince1970, true)
        }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) {
            return (d.timeIntervalSince1970, true)
        }

        // 2. Date + time or time-only regex: captures optional date (YYYY-MM-DD or MM/DD/YY[YY]) + HH:MM[:SS] [AM|PM].
        let pattern = #"(?:(\d{4})[-/](\d{1,2})[-/](\d{1,2})[T\s]+|(\d{1,2})[-/](\d{1,2})[-/](\d{2,4})[\s,]+)?(\d{1,2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?\s*([AaPp][Mm])?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) else {
            return nil
        }

        func capture(_ index: Int) -> String? {
            let r = match.range(at: index)
            guard r.location != NSNotFound, let swiftRange = Range(r, in: trimmed) else { return nil }
            return String(trimmed[swiftRange])
        }

        guard let rawHourStr = capture(7), let rawMinStr = capture(8),
              var hour = Int(rawHourStr), let minute = Int(rawMinStr),
              (0...23).contains(hour), (0...59).contains(minute) else {
            return nil
        }

        let secStr = capture(9)
        let hasSeconds = secStr != nil
        let second = secStr.flatMap(Int.init) ?? 0
        guard (0...59).contains(second) else { return nil }

        if let ampm = capture(10)?.uppercased() {
            guard (1...12).contains(hour) else { return nil }
            if ampm == "AM" {
                if hour == 12 { hour = 0 }
            } else if ampm == "PM" {
                if hour != 12 { hour += 12 }
            }
        }

        var dayOffsetSeconds: Double = 0
        if let yStr = capture(1), let mStr = capture(2), let dStr = capture(3),
           let y = Int(yStr), let m = Int(mStr), let d = Int(dStr) {
            var comps = DateComponents()
            comps.year = y; comps.month = m; comps.day = d
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0)!
            if let dayDate = cal.date(from: comps) {
                dayOffsetSeconds = dayDate.timeIntervalSince1970
            }
        } else if let mStr = capture(4), let dStr = capture(5), let yStr = capture(6),
                  let m = Int(mStr), let d = Int(dStr), var y = Int(yStr) {
            if y < 100 { y += 2000 }
            var comps = DateComponents()
            comps.year = y; comps.month = m; comps.day = d
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0)!
            if let dayDate = cal.date(from: comps) {
                dayOffsetSeconds = dayDate.timeIntervalSince1970
            }
        }

        let timeSeconds = Double(hour * 3600 + minute * 60 + second)
        return (dayOffsetSeconds + timeSeconds, hasSeconds)
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let rounded = max(1, Int(seconds.rounded()))
        if rounded < 60 { return "\(rounded)s" }
        let mins = rounded / 60
        let rem = rounded % 60
        return rem == 0 ? "\(mins)m" : "\(mins)m \(rem)s"
    }

    public static func uniqueRecipientNames(in packages: [PackageItemDetail]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for pkg in packages {
            guard let raw = pkg.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { continue }
            let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let key = collapsed.lowercased()
            if seen.insert(key).inserted {
                ordered.append(collapsed)
            }
        }
        return ordered
    }
}

public enum StopCoordinatePrecision: String, Codable, Equatable, Hashable, Sendable {
    case unitPin
    case houseAddress
    case communityCentroid
}

public enum StopVerificationSource: String, Codable, Equatable, Hashable, Sendable {
    case unverified
    case gpsVerified
    case manifestDelivered
    case manualDelivered
    case unpaidExcluded

    public var label: String {
        switch self {
        case .unverified: return "Not visited yet"
        case .gpsVerified: return "GPS verified"
        case .manifestDelivered: return "Manifest delivered"
        case .manualDelivered: return "Marked delivered"
        case .unpaidExcluded: return "Unpaid / excluded"
        }
    }

    public var isVerifiedPaidStatus: Bool {
        switch self {
        case .gpsVerified, .manifestDelivered, .manualDelivered: return true
        case .unverified, .unpaidExcluded: return false
        }
    }
}

/// One delivery door/stop tracked during a live background shift.
public struct TrackedShiftStop: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let stopLabel: String
    public let address: String
    public let addressKey: String
    public let unit: String
    public let isApartment: Bool
    public let packageCount: Int
    public let packages: [PackageItemDetail]
    public var coordinate: Coordinate?
    public var coordinatePrecision: StopCoordinatePrecision?
    public var verification: StopVerificationSource
    public var verifiedAt: Date?
    public var closestDistanceM: Double?
    public var dwellSeconds: Double
    public var paidStopCount: Int

    public init(
        id: String,
        stopLabel: String,
        address: String,
        addressKey: String? = nil,
        unit: String = "",
        isApartment: Bool,
        packageCount: Int,
        packages: [PackageItemDetail],
        coordinate: Coordinate? = nil,
        coordinatePrecision: StopCoordinatePrecision? = nil,
        verification: StopVerificationSource = .unverified,
        verifiedAt: Date? = nil,
        closestDistanceM: Double? = nil,
        dwellSeconds: Double = 0,
        paidStopCount: Int = 1
    ) {
        self.id = id
        self.stopLabel = stopLabel
        self.address = address
        self.addressKey = addressKey ?? LocalSearch.addressKey(address)
        self.unit = unit
        self.isApartment = isApartment
        self.packageCount = max(1, packageCount)
        self.packages = packages
        self.coordinate = coordinate
        self.coordinatePrecision = coordinatePrecision
        self.verification = verification
        self.verifiedAt = verifiedAt
        self.closestDistanceM = closestDistanceM
        self.dwellSeconds = max(0, dwellSeconds.isFinite ? dwellSeconds : 0)
        self.paidStopCount = max(0, paidStopCount)
    }

    public var isPaid: Bool {
        verification.isVerifiedPaidStatus && paidStopCount > 0
    }

    public var isValid: Bool {
        !id.isEmpty && !address.isEmpty && packageCount >= 1 && paidStopCount >= 0 &&
        dwellSeconds.isFinite && dwellSeconds >= 0 &&
        (coordinate == nil || coordinate!.isValid)
    }
}

/// Compact dwell breadcrumb recorded during a shift so stops geocoded a minute later still verify retroactively.
public struct ShiftDwellBreadcrumb: Codable, Equatable, Hashable, Sendable {
    public var coordinate: Coordinate
    public var startedAt: Date
    public var lastSeenAt: Date
    public var dwellSeconds: Double
    public var minSpeedMPS: Double
    public var bestAccuracyM: Double

    public init(coordinate: Coordinate, startedAt: Date, lastSeenAt: Date, dwellSeconds: Double, minSpeedMPS: Double, bestAccuracyM: Double) {
        self.coordinate = coordinate
        self.startedAt = startedAt
        self.lastSeenAt = lastSeenAt
        self.dwellSeconds = max(0, dwellSeconds.isFinite ? dwellSeconds : 0)
        self.minSpeedMPS = max(0, minSpeedMPS.isFinite ? minSpeedMPS : 0)
        self.bestAccuracyM = max(0, bestAccuracyM.isFinite ? bestAccuracyM : 35)
    }

    public var isValid: Bool {
        coordinate.isValid && dwellSeconds.isFinite && dwellSeconds >= 0 && minSpeedMPS.isFinite && bestAccuracyM.isFinite
    }
}

/// Single GPS location observation fed into `ShiftTrackingSession`.
public struct ShiftLocationSample: Equatable, Sendable {
    public let coordinate: Coordinate
    public let accuracy: Double
    /// Speed in m/s (`< 0` when CoreLocation does not report speed).
    public let speed: Double
    public let timestamp: Date

    public init(coordinate: Coordinate, accuracy: Double, speed: Double = -1, timestamp: Date = Date()) {
        self.coordinate = coordinate
        self.accuracy = accuracy
        self.speed = speed
        self.timestamp = timestamp
    }
}

/// Complete, non-overlapping paid vs. unpaid accounting for a shift.
public struct ShiftAccountingSummary: Equatable, Sendable {
    public let totalStops: Int
    public let mappedStops: Int
    public let verifiedPaidStops: Int
    public let gpsVerifiedStops: Int
    public let manualOrManifestVerifiedStops: Int
    public let unverifiedStops: Int
    public let unpaidStops: Int
    public let pendingMultiPackageReviews: Int
    public let singlePaidFromMultiPackages: Int
    public let multiPaidAddressesCount: Int
    public let extraPaidStopsFromMultiPackages: Int
    public let totalPackages: Int
}

/// Persistent background GPS verification + multi-package house review state for the active shift.
public struct ShiftTrackingSession: Codable, Equatable, Sendable {
    public let manifestID: String
    public let manifestName: String
    public let dayKey: String
    public var startedAt: Date
    public var lastUpdatedAt: Date
    public var stops: [TrackedShiftStop]
    public var nonApartmentMultiPackageReviews: [MultiPackageReviewItem]
    public var dwellBreadcrumbs: [ShiftDwellBreadcrumb]
    public var excludedUnloadedStopCount: Int

    /// Transient in-memory dwell tracking state (not persisted in JSON).
    private var activeDwellByStopID: [String: Date] = [:]
    private var lastSample: ShiftLocationSample? = nil
    private var openBreadcrumb: ShiftDwellBreadcrumb? = nil
    private var reviewActiveDwellStart: [String: Date] = [:]
    private var departedReviewAddresses: Set<String> = []
    private var reviewSecondVisitStart: [String: Date] = [:]

    private enum CodingKeys: String, CodingKey {
        case manifestID, manifestName, dayKey, startedAt, lastUpdatedAt, stops
        case nonApartmentMultiPackageReviews, dwellBreadcrumbs, excludedUnloadedStopCount
    }

    public init(
        manifestID: String,
        manifestName: String,
        dayKey: String,
        startedAt: Date = Date(),
        lastUpdatedAt: Date = Date(),
        stops: [TrackedShiftStop],
        nonApartmentMultiPackageReviews: [MultiPackageReviewItem],
        dwellBreadcrumbs: [ShiftDwellBreadcrumb] = [],
        excludedUnloadedStopCount: Int = 0
    ) {
        self.manifestID = manifestID
        self.manifestName = manifestName
        self.dayKey = dayKey
        self.startedAt = startedAt
        self.lastUpdatedAt = lastUpdatedAt
        self.stops = stops
        self.nonApartmentMultiPackageReviews = nonApartmentMultiPackageReviews
        self.dwellBreadcrumbs = dwellBreadcrumbs
        self.excludedUnloadedStopCount = max(0, excludedUnloadedStopCount)
    }

    public var isValid: Bool {
        !manifestID.isEmpty &&
        DeliveryPayLog.date(fromDayKey: dayKey) != nil &&
        excludedUnloadedStopCount >= 0 &&
        stops.allSatisfy(\.isValid) &&
        Set(stops.map(\.id)).count == stops.count &&
        nonApartmentMultiPackageReviews.allSatisfy(\.isValid) &&
        Set(nonApartmentMultiPackageReviews.map(\.id)).count == nonApartmentMultiPackageReviews.count &&
        dwellBreadcrumbs.allSatisfy(\.isValid)
    }

    /// Builds a fresh (or updated) shift tracking session from the active manifest stops and apartment plan.
    public static func make(
        manifestID: String,
        manifestName: String,
        stops: [DeliveryStop],
        apartmentPlan: ApartmentRoutePlan,
        importReport: ManifestImportReport? = nil,
        existing: ShiftTrackingSession? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ShiftTrackingSession {
        let dayKey = DeliveryPayLog.inferDayKey(from: manifestName, fallbackDate: now, calendar: calendar)
        let apartmentStopIDs = Set(apartmentPlan.groups.flatMap(\.stops).map(\.id))

        let priorByStopID: [String: TrackedShiftStop] = (existing?.dayKey == dayKey)
            ? Dictionary((existing?.stops ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            : [:]
        let priorReviewByAddress: [String: MultiPackageReviewItem] = (existing?.dayKey == dayKey)
            ? Dictionary((existing?.nonApartmentMultiPackageReviews ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            : [:]

        // 1. Group stops by unique door key (`ManifestEventSummary.stopKey(for:)`).
        var orderedStopKeys: [String] = []
        var groupedStops: [String: [DeliveryStop]] = [:]
        for stop in stops.sorted(by: { $0.sequence < $1.sequence }) {
            let key = ManifestEventSummary.stopKey(for: stop)
            if groupedStops[key] == nil { orderedStopKeys.append(key) }
            groupedStops[key, default: []].append(stop)
        }

        var trackedStops: [TrackedShiftStop] = []
        trackedStops.reserveCapacity(orderedStopKeys.count)
        for key in orderedStopKeys {
            guard let group = groupedStops[key], let first = group.first else { continue }
            let isApt = group.contains { apartmentStopIDs.contains($0.id) }
            let details = group.map(PackageItemDetail.init(stop:))
            let prior = priorByStopID[key]

            let allNotLoaded = group.allSatisfy { ManifestEventKind.classify($0.lastEvent) == .notLoaded && !($0.lastEvent?.isEmpty ?? true) }
            let anyDeliveredEvent = group.contains { ManifestEventKind.classify($0.lastEvent) == .delivered }
            let anyCompleted = group.contains(where: \.completed)

            var verification: StopVerificationSource
            var verifiedAt = prior?.verifiedAt
            if let prior, prior.verification == .gpsVerified || prior.verification == .unpaidExcluded || prior.verification == .manualDelivered {
                verification = prior.verification
            } else if allNotLoaded {
                verification = .unpaidExcluded
            } else if anyDeliveredEvent {
                verification = .manifestDelivered
                verifiedAt = verifiedAt ?? now
            } else if anyCompleted {
                verification = .manualDelivered
                verifiedAt = verifiedAt ?? now
            } else {
                verification = .unverified
            }

            let manifestCoord = group.compactMap(\.manifestCoordinate).first
            let coord = prior?.coordinate ?? manifestCoord
            let precision: StopCoordinatePrecision? = prior?.coordinatePrecision ?? (manifestCoord != nil ? (isApt ? .unitPin : .houseAddress) : nil)

            trackedStops.append(TrackedShiftStop(
                id: key,
                stopLabel: first.sequenceLabel,
                address: first.address,
                addressKey: LocalSearch.addressKey(first.address),
                unit: first.unit,
                isApartment: isApt,
                packageCount: group.count,
                packages: details,
                coordinate: coord,
                coordinatePrecision: precision,
                verification: verification,
                verifiedAt: verifiedAt,
                closestDistanceM: prior?.closestDistanceM,
                dwellSeconds: prior?.dwellSeconds ?? 0,
                paidStopCount: verification == .unpaidExcluded ? 0 : (prior?.paidStopCount ?? 1)
            ))
        }

        // 2. Build the Non-Apartment Multi-Package Review Queue (2+ packages at any non-apartment street address).
        var orderedNonAptKeys: [String] = []
        var nonAptByAddr: [String: [DeliveryStop]] = [:]
        for stop in stops.sorted(by: { $0.sequence < $1.sequence }) {
            guard !apartmentStopIDs.contains(stop.id) else { continue }
            let addrKey = LocalSearch.addressKey(stop.address)
            guard !addrKey.isEmpty else { continue }
            if nonAptByAddr[addrKey] == nil { orderedNonAptKeys.append(addrKey) }
            nonAptByAddr[addrKey, default: []].append(stop)
        }

        var reviews: [MultiPackageReviewItem] = []
        for addrKey in orderedNonAptKeys {
            guard let group = nonAptByAddr[addrKey], group.count >= 2, let first = group.first else { continue }
            let details = group.map(PackageItemDetail.init(stop:))
            var labels: [String] = []
            for s in group where !labels.contains(s.sequenceLabel) { labels.append(s.sequenceLabel) }

            let matchingTracked = trackedStops.filter { !$0.isApartment && $0.addressKey == addrKey }
            let gpsHit = matchingTracked.first { $0.verification == .gpsVerified }
            let prior = priorReviewByAddress[addrKey]
            let priorDriverConfirmed = prior?.detectionMethod == .driverConfirmed
            let keepPriorResolution = priorDriverConfirmed || (prior != nil && prior!.resolution != .pendingReview)
            let auto = MultiPackageReviewItem.detect(packages: details, stopLabels: labels)
            // Always prefer explicit driver decisions; otherwise let new end-of-day timestamp auto-detection
            // upgrade a morning pending item cleanly!
            let chosenResolution: MultiPackageResolution? = priorDriverConfirmed
                ? prior?.resolution
                : (auto.resolution != .pendingReview ? auto.resolution : (keepPriorResolution ? prior?.resolution : nil))
            let chosenPaidCount: Int? = priorDriverConfirmed
                ? prior?.paidStopCount
                : (auto.resolution != .pendingReview ? auto.paidStopCount : (keepPriorResolution ? prior?.paidStopCount : nil))
            let chosenMethod: MultiPackageDetectionMethod? = priorDriverConfirmed
                ? .driverConfirmed
                : (auto.method ?? prior?.detectionMethod)
            let chosenReason: String? = priorDriverConfirmed
                ? (prior?.detectionReason ?? "Confirmed by driver")
                : (auto.reason ?? prior?.detectionReason)

            var item = MultiPackageReviewItem(
                id: addrKey,
                stopLabels: labels,
                address: first.address,
                isApartment: false,
                packages: details,
                resolution: chosenResolution,
                paidStopCount: chosenPaidCount,
                gpsVerified: (prior?.gpsVerified ?? false) || (gpsHit != nil),
                gpsVerifiedAt: gpsHit?.verifiedAt ?? prior?.gpsVerifiedAt,
                gpsDistanceM: gpsHit?.closestDistanceM ?? prior?.gpsDistanceM,
                notes: prior?.notes ?? "",
                detectionMethod: chosenMethod,
                detectionReason: chosenReason,
                gpsDwellSeconds: prior?.gpsDwellSeconds ?? gpsHit?.dwellSeconds,
                gpsVisitCount: prior?.gpsVisitCount ?? (gpsHit != nil ? 1 : nil)
            )
            // Keep paidStopCount clamped cleanly if package count changed on re-import.
            if item.resolution == .singlePaidStop { item.paidStopCount = 1 }
            else if item.resolution == .unpaid { item.paidStopCount = 0 }
            else if item.resolution == .multiPaidStops { item.paidStopCount = max(2, min(item.paidStopCount, item.packageCount)) }
            reviews.append(item)
        }

        let breadcrumbs = (existing?.dayKey == dayKey) ? (existing?.dwellBreadcrumbs ?? []) : []
        return ShiftTrackingSession(
            manifestID: manifestID,
            manifestName: manifestName,
            dayKey: dayKey,
            startedAt: (existing?.dayKey == dayKey ? existing?.startedAt : nil) ?? now,
            lastUpdatedAt: now,
            stops: trackedStops,
            nonApartmentMultiPackageReviews: reviews,
            dwellBreadcrumbs: breadcrumbs,
            excludedUnloadedStopCount: importReport?.excludedStops ?? (existing?.dayKey == dayKey ? existing?.excludedUnloadedStopCount ?? 0 : 0)
        )
    }

    /// Processes a live (or background) GPS fix. Returns IDs of stops newly verified as GPS-paid.
    @discardableResult
    public mutating func processLocationSample(_ sample: ShiftLocationSample) -> [String] {
        guard sample.coordinate.isValid, sample.accuracy.isFinite, sample.accuracy >= 0, sample.accuracy <= 35 else {
            return []
        }

        let previousSample = lastSample
        // Estimate movement speed when CoreLocation omits speed (< 0).
        let effectiveSpeed: Double
        if sample.speed >= 0 && sample.speed.isFinite {
            effectiveSpeed = sample.speed
        } else if let prev = previousSample {
            let dt = sample.timestamp.timeIntervalSince(prev.timestamp)
            if dt > 0.2 && dt <= 60 {
                effectiveSpeed = Geometry.distance(prev.coordinate, sample.coordinate) / dt
            } else {
                effectiveSpeed = 0
            }
        } else {
            effectiveSpeed = 0
        }
        lastSample = sample
        lastUpdatedAt = sample.timestamp

        // 1. Maintain compact dwell breadcrumbs (for retroactive matching when stops finish geocoding).
        updateDwellBreadcrumb(with: sample, previous: previousSample, speed: effectiveSpeed)

        // 2. Match against all unverified stops that already have a coordinate.
        var newlyVerified: [String] = []
        for idx in stops.indices {
            guard stops[idx].verification == .unverified, let coord = stops[idx].coordinate else { continue }
            let dist = Geometry.distance(sample.coordinate, coord)
            let precision = stops[idx].coordinatePrecision ?? (stops[idx].isApartment ? .communityCentroid : .houseAddress)
            let thresholds = Self.thresholds(for: precision)

            if dist <= thresholds.outerRadiusM {
                if let existingClosest = stops[idx].closestDistanceM {
                    if dist < existingClosest { stops[idx].closestDistanceM = dist }
                } else {
                    stops[idx].closestDistanceM = dist
                }

                // Driving past at highway/arterial speed never accumulates delivery dwell.
                if effectiveSpeed <= thresholds.maxSlowSpeedMPS {
                    let start: Date
                    if let existingStart = activeDwellByStopID[stops[idx].id] {
                        start = existingStart
                    } else if let prev = previousSample,
                              Geometry.distance(prev.coordinate, coord) <= thresholds.outerRadiusM,
                              sample.timestamp.timeIntervalSince(prev.timestamp) >= 0,
                              sample.timestamp.timeIntervalSince(prev.timestamp) <= 60 {
                        // Driver arrived at `prev` (possibly while braking or with unknown speed) and stayed inside radius.
                        start = prev.timestamp
                        activeDwellByStopID[stops[idx].id] = start
                    } else {
                        start = sample.timestamp
                        activeDwellByStopID[stops[idx].id] = start
                    }
                    let dwell = max(stops[idx].dwellSeconds, sample.timestamp.timeIntervalSince(start))
                    stops[idx].dwellSeconds = dwell

                    let metStandardDwell = dwell >= thresholds.dwellSeconds
                    let metQuickDrop = dist <= thresholds.quickDropRadiusM && effectiveSpeed <= thresholds.quickDropSpeedMPS && dwell >= thresholds.quickDropDwellSeconds
                    let metDoorstep = dist <= thresholds.doorstepRadiusM && sample.accuracy <= 20 && effectiveSpeed <= thresholds.doorstepSpeedMPS && dwell >= thresholds.doorstepDwellSeconds

                    if metStandardDwell || metQuickDrop || metDoorstep {
                        stops[idx].verification = .gpsVerified
                        stops[idx].verifiedAt = sample.timestamp
                        if stops[idx].paidStopCount == 0 { stops[idx].paidStopCount = 1 }
                        activeDwellByStopID.removeValue(forKey: stops[idx].id)
                        newlyVerified.append(stops[idx].id)
                        markReviewGPSVerified(
                            addressKey: stops[idx].addressKey,
                            at: sample.timestamp,
                            distanceM: stops[idx].closestDistanceM ?? dist,
                            dwellSeconds: dwell,
                            startedAt: start
                        )
                    }
                } else {
                    // Reset dwell clock if passing quickly.
                    activeDwellByStopID.removeValue(forKey: stops[idx].id)
                }
            } else {
                // Departure-anchored dwell inference for lightweight distance-filtered background GPS:
                // When the driver parks at a house (0 callbacks while stationary) and then drives away,
                // infer stationary dwell at `previousSample` if `avgSpeed` is slow and drive time cannot explain `dt`.
                if let prev = previousSample {
                    let prevDist = Geometry.distance(prev.coordinate, coord)
                    let dt = sample.timestamp.timeIntervalSince(prev.timestamp)
                    let distMoved = Geometry.distance(prev.coordinate, sample.coordinate)
                    let prevSlowEnough = prev.speed < 0 || prev.speed <= 9.0
                    if prevDist <= thresholds.outerRadiusM && prevSlowEnough && dt >= 6 && dt <= 600 {
                        let avgSpeed = distMoved / dt
                        let inferredDwell = dt - (distMoved / 8.0)
                        let metStandard = avgSpeed <= thresholds.maxSlowSpeedMPS && inferredDwell >= thresholds.dwellSeconds
                        let metQuick = prevDist <= thresholds.quickDropRadiusM && avgSpeed <= 2.5 && inferredDwell >= thresholds.quickDropDwellSeconds
                        if metStandard || metQuick {
                            stops[idx].verification = .gpsVerified
                            stops[idx].verifiedAt = prev.timestamp.addingTimeInterval(max(0, inferredDwell))
                            stops[idx].closestDistanceM = min(stops[idx].closestDistanceM ?? prevDist, prevDist)
                            stops[idx].dwellSeconds = max(stops[idx].dwellSeconds, inferredDwell)
                            if stops[idx].paidStopCount == 0 { stops[idx].paidStopCount = 1 }
                            activeDwellByStopID.removeValue(forKey: stops[idx].id)
                            newlyVerified.append(stops[idx].id)
                            markReviewGPSVerified(
                                addressKey: stops[idx].addressKey,
                                at: stops[idx].verifiedAt ?? sample.timestamp,
                                distanceM: stops[idx].closestDistanceM ?? prevDist,
                                dwellSeconds: inferredDwell,
                                startedAt: prev.timestamp
                            )
                            continue
                        }
                    }
                }
                if dist > thresholds.outerRadiusM + 25 {
                    activeDwellByStopID.removeValue(forKey: stops[idx].id)
                }
            }
        }

        // 3. Track ongoing doorstep dwell duration & separate return visits on non-apartment multi-package houses.
        updateMultiPackageReviewMotion(with: sample, previous: previousSample, speed: effectiveSpeed)

        return newlyVerified
    }

    /// Returns any still-pending non-apartment multi-package reviews matching the given tracked stop IDs
    /// (used to trigger 1-tap interactive Lock-Screen prompts right after finishing a multi-package house).
    public func pendingMultiPackageReviews(forStopIDs stopIDs: [String]) -> [MultiPackageReviewItem] {
        guard !stopIDs.isEmpty, !nonApartmentMultiPackageReviews.isEmpty else { return [] }
        let idSet = Set(stopIDs)
        let matchedAddressKeys = Set(stops.filter { idSet.contains($0.id) && !$0.isApartment }.map(\.addressKey))
        guard !matchedAddressKeys.isEmpty else { return [] }
        return nonApartmentMultiPackageReviews.filter {
            matchedAddressKeys.contains($0.id) && $0.resolution == .pendingReview
        }
    }

    /// Assigns a resolved coordinate to one or more stops and retroactively checks recorded shift
    /// dwell breadcrumbs so stops delivered before geocoding completed still verify cleanly.
    @discardableResult
    public mutating func assignCoordinate(
        _ coordinate: Coordinate,
        precision: StopCoordinatePrecision,
        forStopIDs stopIDs: Set<String>
    ) -> [String] {
        guard coordinate.isValid else { return [] }
        var retroactivelyVerified: [String] = []
        let allBreadcrumbs = dwellBreadcrumbs + (openBreadcrumb.map { [$0] } ?? [])

        for idx in stops.indices where stopIDs.contains(stops[idx].id) {
            stops[idx].coordinate = coordinate
            stops[idx].coordinatePrecision = precision
            guard stops[idx].verification == .unverified else { continue }

            let thresholds = Self.thresholds(for: precision)
            for crumb in allBreadcrumbs {
                let dist = Geometry.distance(crumb.coordinate, coordinate)
                guard dist <= thresholds.outerRadiusM else { continue }
                let metStandard = crumb.dwellSeconds >= thresholds.dwellSeconds
                let metQuick = dist <= thresholds.quickDropRadiusM && crumb.minSpeedMPS <= thresholds.quickDropSpeedMPS && crumb.dwellSeconds >= thresholds.quickDropDwellSeconds
                let metDoorstep = dist <= thresholds.doorstepRadiusM && crumb.bestAccuracyM <= 20 && crumb.minSpeedMPS <= thresholds.doorstepSpeedMPS && crumb.dwellSeconds >= thresholds.doorstepDwellSeconds
                if metStandard || metQuick || metDoorstep {
                    stops[idx].verification = .gpsVerified
                    stops[idx].verifiedAt = crumb.lastSeenAt
                    stops[idx].closestDistanceM = dist
                    stops[idx].dwellSeconds = max(stops[idx].dwellSeconds, crumb.dwellSeconds)
                    if stops[idx].paidStopCount == 0 { stops[idx].paidStopCount = 1 }
                    retroactivelyVerified.append(stops[idx].id)
                    markReviewGPSVerified(
                        addressKey: stops[idx].addressKey,
                        at: crumb.lastSeenAt,
                        distanceM: dist,
                        dwellSeconds: crumb.dwellSeconds,
                        startedAt: crumb.startedAt
                    )
                    break
                }
            }
        }
        return retroactivelyVerified
    }

    /// Marks any tracked stop matching a `DeliveryStop.id` as manually delivered (e.g. from ApartmentMiniRouteView).
    @discardableResult
    public mutating func markPackageDelivered(stopID deliveryStopID: String, delivered: Bool, at now: Date = Date()) -> Bool {
        guard let idx = stops.firstIndex(where: { $0.packages.contains(where: { $0.id == deliveryStopID }) }) else {
            return false
        }
        if delivered {
            if stops[idx].verification == .unverified {
                stops[idx].verification = .manualDelivered
                stops[idx].verifiedAt = now
                if stops[idx].paidStopCount == 0 { stops[idx].paidStopCount = 1 }
                lastUpdatedAt = now
                return true
            }
        } else if stops[idx].verification == .manualDelivered {
            stops[idx].verification = .unverified
            stops[idx].verifiedAt = nil
            lastUpdatedAt = now
            return true
        }
        return false
    }

    /// Updates a driver's review decision on a non-apartment multi-package address.
    @discardableResult
    public mutating func resolveMultiPackageReview(
        id addressKey: String,
        resolution: MultiPackageResolution,
        paidStopCount: Int? = nil,
        notes: String? = nil,
        method: MultiPackageDetectionMethod = .driverConfirmed,
        at now: Date = Date()
    ) -> Bool {
        guard let idx = nonApartmentMultiPackageReviews.firstIndex(where: { $0.id == addressKey }) else { return false }
        let maxPkgs = nonApartmentMultiPackageReviews[idx].packageCount
        nonApartmentMultiPackageReviews[idx].resolution = resolution
        switch resolution {
        case .singlePaidStop:
            nonApartmentMultiPackageReviews[idx].paidStopCount = 1
        case .multiPaidStops:
            let requested = paidStopCount ?? max(2, nonApartmentMultiPackageReviews[idx].paidStopCount)
            nonApartmentMultiPackageReviews[idx].paidStopCount = min(max(2, requested), maxPkgs)
        case .unpaid:
            nonApartmentMultiPackageReviews[idx].paidStopCount = 0
        case .pendingReview:
            if let paidStopCount {
                nonApartmentMultiPackageReviews[idx].paidStopCount = min(max(0, paidStopCount), maxPkgs)
            }
        }
        if resolution != .pendingReview {
            nonApartmentMultiPackageReviews[idx].detectionMethod = method
            if method == .driverConfirmed {
                nonApartmentMultiPackageReviews[idx].detectionReason = "Confirmed by driver"
            }
        }
        if let notes { nonApartmentMultiPackageReviews[idx].notes = notes }

        // Keep underlying tracked stops synced for unpaid / explicitly verified houses.
        for sIdx in stops.indices where !stops[sIdx].isApartment && stops[sIdx].addressKey == addressKey {
            switch resolution {
            case .unpaid:
                stops[sIdx].verification = .unpaidExcluded
                stops[sIdx].paidStopCount = 0
            case .singlePaidStop, .multiPaidStops:
                if stops[sIdx].verification == .unpaidExcluded {
                    stops[sIdx].verification = .manualDelivered
                    stops[sIdx].verifiedAt = now
                }
                if stops[sIdx].paidStopCount == 0 { stops[sIdx].paidStopCount = 1 }
            case .pendingReview:
                break
            }
        }
        lastUpdatedAt = now
        return true
    }

    /// Manually overrides a single stop's paid / unpaid status from the Shift Stops breakdown sheet.
    @discardableResult
    public mutating func setStopStatus(stopID: String, verification: StopVerificationSource, paidStopCount: Int? = nil, at now: Date = Date()) -> Bool {
        guard let idx = stops.firstIndex(where: { $0.id == stopID }) else { return false }
        stops[idx].verification = verification
        switch verification {
        case .gpsVerified, .manifestDelivered, .manualDelivered:
            stops[idx].verifiedAt = stops[idx].verifiedAt ?? now
            stops[idx].paidStopCount = max(1, paidStopCount ?? max(1, stops[idx].paidStopCount))
        case .unpaidExcluded:
            stops[idx].paidStopCount = 0
        case .unverified:
            stops[idx].verifiedAt = nil
            stops[idx].paidStopCount = max(1, paidStopCount ?? 1)
        }
        lastUpdatedAt = now
        return true
    }

    /// Authoritative, non-overlapping paid vs. unpaid accounting across the shift.
    public var accounting: ShiftAccountingSummary {
        let reviewByAddress = Dictionary(nonApartmentMultiPackageReviews.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let reviewedHouseKeys = Set(reviewByAddress.keys)

        var mapped = 0
        var verifiedPaid = 0
        var gpsVerified = 0
        var manualOrManifest = 0
        var unverified = 0
        var unpaid = excludedUnloadedStopCount
        var totalPackages = 0

        for stop in stops {
            if stop.coordinate != nil { mapped += 1 }
            totalPackages += stop.packageCount
            if !stop.isApartment && reviewedHouseKeys.contains(stop.addressKey) {
                continue // Accounted authoritatively via `reviewByAddress` below to prevent double counting.
            }
            switch stop.verification {
            case .gpsVerified:
                verifiedPaid += max(1, stop.paidStopCount)
                gpsVerified += 1
            case .manifestDelivered, .manualDelivered:
                verifiedPaid += max(1, stop.paidStopCount)
                manualOrManifest += 1
            case .unverified:
                unverified += 1
            case .unpaidExcluded:
                unpaid += 1
            }
        }

        var pendingReviews = 0
        var singlePaidFromMulti = 0
        var multiPaidAddresses = 0
        var extraPaidFromMulti = 0

        for item in nonApartmentMultiPackageReviews {
            let matchingStops = stops.filter { !$0.isApartment && $0.addressKey == item.id }
            let hasGPS = item.gpsVerified || matchingStops.contains { $0.verification == .gpsVerified }
            let hasOtherVerified = matchingStops.contains { $0.verification == .manifestDelivered || $0.verification == .manualDelivered }
            let anyVerified = hasGPS || hasOtherVerified

            switch item.resolution {
            case .unpaid:
                unpaid += 1
            case .singlePaidStop:
                singlePaidFromMulti += 1
                verifiedPaid += 1
                if hasGPS { gpsVerified += 1 } else { manualOrManifest += 1 }
            case .multiPaidStops:
                let count = max(2, item.paidStopCount)
                multiPaidAddresses += 1
                extraPaidFromMulti += (count - 1)
                verifiedPaid += count
                if hasGPS { gpsVerified += 1 } else { manualOrManifest += 1 }
            case .pendingReview:
                pendingReviews += 1
                if anyVerified {
                    let count = max(1, item.paidStopCount)
                    verifiedPaid += count
                    if count >= 2 { extraPaidFromMulti += (count - 1) }
                    if hasGPS { gpsVerified += 1 } else { manualOrManifest += 1 }
                } else {
                    unverified += 1
                }
            }
        }

        return ShiftAccountingSummary(
            totalStops: stops.count,
            mappedStops: mapped,
            verifiedPaidStops: verifiedPaid,
            gpsVerifiedStops: gpsVerified,
            manualOrManifestVerifiedStops: manualOrManifest,
            unverifiedStops: unverified,
            unpaidStops: unpaid,
            pendingMultiPackageReviews: pendingReviews,
            singlePaidFromMultiPackages: singlePaidFromMulti,
            multiPaidAddressesCount: multiPaidAddresses,
            extraPaidStopsFromMultiPackages: extraPaidFromMulti,
            totalPackages: totalPackages
        )
    }

    /// Exports this live shift session into a `DeliveryDayRecord` for the Stops & Pay history log.
    public func toDeliveryDayRecord(at now: Date = Date()) -> DeliveryDayRecord {
        let stats = accounting
        let verifiedPackages = stops.filter(\.isPaid).reduce(0) { $0 + $1.packageCount }
        return DeliveryDayRecord(
            dayKey: dayKey,
            manifestName: manifestName,
            updatedAt: now,
            deliveredStops: stats.verifiedPaidStops,
            deliveredPackages: max(stats.verifiedPaidStops, verifiedPackages),
            totalManifestStops: stats.totalStops + excludedUnloadedStopCount,
            totalManifestPackages: stats.totalPackages,
            notLoadedStops: excludedUnloadedStopCount,
            exceptionStops: max(0, stats.unpaidStops - excludedUnloadedStopCount),
            remainingLoadedStops: stats.unverifiedStops,
            statuses: [],
            countSource: stats.gpsVerifiedStops > 0 ? .gpsVerified : .delivered,
            multiPackageStops: nil,
            multiPackageReviews: nonApartmentMultiPackageReviews.isEmpty ? nil : nonApartmentMultiPackageReviews
        )
    }

    // MARK: - Private GPS Helpers

    private struct VerificationThresholds {
        let outerRadiusM: Double
        let dwellSeconds: Double
        let maxSlowSpeedMPS: Double
        let quickDropRadiusM: Double
        let quickDropSpeedMPS: Double
        let quickDropDwellSeconds: Double
        let doorstepRadiusM: Double
        let doorstepSpeedMPS: Double
        let doorstepDwellSeconds: Double
    }

    private static func thresholds(for precision: StopCoordinatePrecision) -> VerificationThresholds {
        switch precision {
        case .unitPin, .houseAddress:
            return VerificationThresholds(
                outerRadiusM: 45,
                dwellSeconds: 12,
                maxSlowSpeedMPS: 4.5,
                quickDropRadiusM: 30,
                quickDropSpeedMPS: 2.5,
                quickDropDwellSeconds: 6,
                doorstepRadiusM: 18,
                doorstepSpeedMPS: 3.5,
                doorstepDwellSeconds: 4
            )
        case .communityCentroid:
            return VerificationThresholds(
                outerRadiusM: 110,
                dwellSeconds: 25,
                maxSlowSpeedMPS: 6.0,
                quickDropRadiusM: 75,
                quickDropSpeedMPS: 3.0,
                quickDropDwellSeconds: 15,
                doorstepRadiusM: 35,
                doorstepSpeedMPS: 3.5,
                doorstepDwellSeconds: 8
            )
        }
    }

    private mutating func updateDwellBreadcrumb(with sample: ShiftLocationSample, previous: ShiftLocationSample?, speed: Double) {
        if speed <= 4.5 {
            if var open = openBreadcrumb {
                let dist = Geometry.distance(open.coordinate, sample.coordinate)
                let gap = sample.timestamp.timeIntervalSince(open.lastSeenAt)
                if dist <= 35 && gap >= 0 && gap <= 90 {
                    open.lastSeenAt = sample.timestamp
                    open.dwellSeconds = max(open.dwellSeconds, sample.timestamp.timeIntervalSince(open.startedAt))
                    open.minSpeedMPS = min(open.minSpeedMPS, speed)
                    if sample.accuracy < open.bestAccuracyM {
                        open.bestAccuracyM = sample.accuracy
                        open.coordinate = sample.coordinate
                    }
                    openBreadcrumb = open
                    return
                } else {
                    commitOpenBreadcrumbIfSignificant()
                }
            }
            if let prev = previous,
               Geometry.distance(prev.coordinate, sample.coordinate) <= 35,
               sample.timestamp.timeIntervalSince(prev.timestamp) >= 0,
               sample.timestamp.timeIntervalSince(prev.timestamp) <= 60 {
                openBreadcrumb = ShiftDwellBreadcrumb(
                    coordinate: sample.accuracy <= prev.accuracy ? sample.coordinate : prev.coordinate,
                    startedAt: prev.timestamp,
                    lastSeenAt: sample.timestamp,
                    dwellSeconds: sample.timestamp.timeIntervalSince(prev.timestamp),
                    minSpeedMPS: speed,
                    bestAccuracyM: min(sample.accuracy, prev.accuracy)
                )
            } else {
                openBreadcrumb = ShiftDwellBreadcrumb(
                    coordinate: sample.coordinate,
                    startedAt: sample.timestamp,
                    lastSeenAt: sample.timestamp,
                    dwellSeconds: 0,
                    minSpeedMPS: speed,
                    bestAccuracyM: sample.accuracy
                )
            }
        } else {
            // Also record departure-anchored dwell breadcrumb when distance-filtered GPS jumps away after a stop!
            if let prev = previous {
                let dt = sample.timestamp.timeIntervalSince(prev.timestamp)
                let distMoved = Geometry.distance(prev.coordinate, sample.coordinate)
                let prevSlowEnough = prev.speed < 0 || prev.speed <= 9.0
                if prevSlowEnough && dt >= 8 && dt <= 600 {
                    let avgSpeed = distMoved / dt
                    let inferredDwell = dt - (distMoved / 8.0)
                    if avgSpeed <= 4.5 && inferredDwell >= 6 {
                        if dwellBreadcrumbs.count >= 500 {
                            dwellBreadcrumbs.removeFirst(dwellBreadcrumbs.count - 499)
                        }
                        dwellBreadcrumbs.append(ShiftDwellBreadcrumb(
                            coordinate: prev.coordinate,
                            startedAt: prev.timestamp,
                            lastSeenAt: prev.timestamp.addingTimeInterval(inferredDwell),
                            dwellSeconds: inferredDwell,
                            minSpeedMPS: min(avgSpeed, prev.speed >= 0 ? prev.speed : avgSpeed),
                            bestAccuracyM: prev.accuracy
                        ))
                    }
                }
            }
            commitOpenBreadcrumbIfSignificant()
        }
    }

    private mutating func commitOpenBreadcrumbIfSignificant() {
        guard let open = openBreadcrumb else { return }
        openBreadcrumb = nil
        guard open.dwellSeconds >= 4 else { return }
        if dwellBreadcrumbs.count >= 500 {
            dwellBreadcrumbs.removeFirst(dwellBreadcrumbs.count - 499)
        }
        dwellBreadcrumbs.append(open)
    }

    private mutating func markReviewGPSVerified(
        addressKey: String,
        at timestamp: Date,
        distanceM: Double,
        dwellSeconds: Double? = nil,
        startedAt: Date? = nil
    ) {
        guard let rIdx = nonApartmentMultiPackageReviews.firstIndex(where: { $0.id == addressKey }) else { return }
        nonApartmentMultiPackageReviews[rIdx].gpsVerified = true
        if nonApartmentMultiPackageReviews[rIdx].gpsVerifiedAt == nil {
            nonApartmentMultiPackageReviews[rIdx].gpsVerifiedAt = timestamp
        }
        if nonApartmentMultiPackageReviews[rIdx].gpsVisitCount == nil {
            nonApartmentMultiPackageReviews[rIdx].gpsVisitCount = 1
        }
        if let prev = nonApartmentMultiPackageReviews[rIdx].gpsDistanceM {
            nonApartmentMultiPackageReviews[rIdx].gpsDistanceM = min(prev, distanceM)
        } else {
            nonApartmentMultiPackageReviews[rIdx].gpsDistanceM = distanceM
        }
        if let dwellSeconds, dwellSeconds.isFinite, dwellSeconds > 0 {
            nonApartmentMultiPackageReviews[rIdx].gpsDwellSeconds = max(nonApartmentMultiPackageReviews[rIdx].gpsDwellSeconds ?? 0, dwellSeconds)
            applyLongDwellHintIfApplicable(at: rIdx, dwellSeconds: nonApartmentMultiPackageReviews[rIdx].gpsDwellSeconds ?? dwellSeconds)
        }
        if let startedAt, reviewActiveDwellStart[addressKey] == nil {
            reviewActiveDwellStart[addressKey] = startedAt
        }
    }

    private mutating func applyLongDwellHintIfApplicable(at rIdx: Int, dwellSeconds: Double) {
        let item = nonApartmentMultiPackageReviews[rIdx]
        guard item.resolution == .pendingReview, item.detectionMethod == nil || item.detectionMethod == .longDwellHint else { return }
        let threshold = Double(30 + 15 * max(1, item.packageCount - 1)) // 45s for 2 pkgs, 60s for 3 pkgs
        if dwellSeconds >= threshold {
            nonApartmentMultiPackageReviews[rIdx].detectionMethod = .longDwellHint
            nonApartmentMultiPackageReviews[rIdx].detectionReason = "Dwell \(Int(dwellSeconds.rounded()))s at door — likely multi-photo"
        }
    }

    private mutating func updateMultiPackageReviewMotion(with sample: ShiftLocationSample, previous: ShiftLocationSample?, speed: Double) {
        guard !nonApartmentMultiPackageReviews.isEmpty else { return }
        let thresholds = Self.thresholds(for: .houseAddress)

        for rIdx in nonApartmentMultiPackageReviews.indices {
            guard nonApartmentMultiPackageReviews[rIdx].gpsVerified else { continue }
            let addrKey = nonApartmentMultiPackageReviews[rIdx].id
            guard let coord = stops.first(where: { !$0.isApartment && $0.addressKey == addrKey && $0.coordinate != nil })?.coordinate else { continue }

            let dist = Geometry.distance(sample.coordinate, coord)
            if dist <= thresholds.outerRadiusM {
                if speed <= thresholds.maxSlowSpeedMPS {
                    if departedReviewAddresses.contains(addrKey) {
                        let start = reviewSecondVisitStart[addrKey] ?? sample.timestamp
                        reviewSecondVisitStart[addrKey] = start
                        let returnDwell = sample.timestamp.timeIntervalSince(start)
                        if returnDwell >= 10 {
                            let visits = max(1, nonApartmentMultiPackageReviews[rIdx].gpsVisitCount ?? 1) + 1
                            nonApartmentMultiPackageReviews[rIdx].gpsVisitCount = visits
                            departedReviewAddresses.remove(addrKey)
                            reviewSecondVisitStart.removeValue(forKey: addrKey)
                            reviewActiveDwellStart[addrKey] = start
                            if nonApartmentMultiPackageReviews[rIdx].resolution == .pendingReview &&
                               nonApartmentMultiPackageReviews[rIdx].detectionMethod != .driverConfirmed {
                                let paid = min(nonApartmentMultiPackageReviews[rIdx].packageCount, visits)
                                nonApartmentMultiPackageReviews[rIdx].resolution = .multiPaidStops
                                nonApartmentMultiPackageReviews[rIdx].paidStopCount = max(2, paid)
                                nonApartmentMultiPackageReviews[rIdx].detectionMethod = .separateGPSVisits
                                nonApartmentMultiPackageReviews[rIdx].detectionReason = "Auto: \(visits) separate GPS visits"
                            }
                        }
                    } else if let visitStart = reviewActiveDwellStart[addrKey] {
                        let dwell = sample.timestamp.timeIntervalSince(visitStart)
                        if dwell > 0 && dwell <= 900 {
                            nonApartmentMultiPackageReviews[rIdx].gpsDwellSeconds = max(nonApartmentMultiPackageReviews[rIdx].gpsDwellSeconds ?? 0, dwell)
                            applyLongDwellHintIfApplicable(at: rIdx, dwellSeconds: nonApartmentMultiPackageReviews[rIdx].gpsDwellSeconds ?? dwell)
                        }
                    }
                }
            } else if dist > thresholds.outerRadiusM + 30 {
                // Credit departure-anchored dwell duration before marking departed.
                if !departedReviewAddresses.contains(addrKey),
                   let prev = previous,
                   let visitStart = reviewActiveDwellStart[addrKey],
                   Geometry.distance(prev.coordinate, coord) <= thresholds.outerRadiusM {
                    let dt = sample.timestamp.timeIntervalSince(prev.timestamp)
                    let distMoved = Geometry.distance(prev.coordinate, sample.coordinate)
                    if dt >= 0 && dt <= 600 {
                        let extraStationary = max(0, dt - (distMoved / 8.0))
                        let totalDwell = prev.timestamp.timeIntervalSince(visitStart) + extraStationary
                        if totalDwell > 0 && totalDwell <= 900 {
                            nonApartmentMultiPackageReviews[rIdx].gpsDwellSeconds = max(nonApartmentMultiPackageReviews[rIdx].gpsDwellSeconds ?? 0, totalDwell)
                            applyLongDwellHintIfApplicable(at: rIdx, dwellSeconds: nonApartmentMultiPackageReviews[rIdx].gpsDwellSeconds ?? totalDwell)
                        }
                    }
                }
                departedReviewAddresses.insert(addrKey)
                reviewActiveDwellStart.removeValue(forKey: addrKey)
                reviewSecondVisitStart.removeValue(forKey: addrKey)
            }
        }
    }
}
