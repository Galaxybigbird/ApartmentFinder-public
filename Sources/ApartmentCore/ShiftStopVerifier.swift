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

    public init(
        id: String,
        stopLabels: [String],
        address: String,
        isApartment: Bool = false,
        packages: [PackageItemDetail],
        resolution: MultiPackageResolution = .pendingReview,
        paidStopCount: Int? = nil,
        gpsVerified: Bool = false,
        gpsVerifiedAt: Date? = nil,
        gpsDistanceM: Double? = nil,
        notes: String = ""
    ) {
        self.id = id
        self.stopLabels = stopLabels
        self.address = address
        self.isApartment = isApartment
        self.packages = packages
        self.resolution = resolution
        let distinctNames = Self.uniqueRecipientNames(in: packages)
        let distinctSeqs = Set(packages.map(\.stopLabel)).count
        let defaultCount: Int
        if distinctNames.count >= 2 {
            defaultCount = min(packages.count, distinctNames.count)
        } else if distinctSeqs >= 2 {
            defaultCount = min(packages.count, distinctSeqs)
        } else {
            defaultCount = 1
        }
        let chosen = paidStopCount ?? defaultCount
        self.paidStopCount = min(max(0, chosen), max(1, packages.count))
        self.gpsVerified = gpsVerified
        self.gpsVerifiedAt = gpsVerifiedAt
        self.gpsDistanceM = gpsDistanceM
        self.notes = notes
    }

    public var packageCount: Int { packages.count }
    public var distinctRecipientNames: [String] { Self.uniqueRecipientNames(in: packages) }
    public var hasDistinctRecipientNames: Bool { distinctRecipientNames.count >= 2 }
    public var hasAnyRecipientName: Bool { packages.contains { !($0.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) } }
    public var extraPaidStops: Int { max(0, paidStopCount - 1) }

    public var isValid: Bool {
        !id.isEmpty && !address.isEmpty && packages.count >= 2 && paidStopCount >= 0 && paidStopCount <= packages.count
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

            var item = MultiPackageReviewItem(
                id: addrKey,
                stopLabels: labels,
                address: first.address,
                isApartment: false,
                packages: details,
                resolution: prior?.resolution ?? .pendingReview,
                paidStopCount: prior?.paidStopCount,
                gpsVerified: (prior?.gpsVerified ?? false) || (gpsHit != nil),
                gpsVerifiedAt: gpsHit?.verifiedAt ?? prior?.gpsVerifiedAt,
                gpsDistanceM: gpsHit?.closestDistanceM ?? prior?.gpsDistanceM,
                notes: prior?.notes ?? ""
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
                        markReviewGPSVerified(addressKey: stops[idx].addressKey, at: sample.timestamp, distanceM: stops[idx].closestDistanceM ?? dist)
                    }
                } else {
                    // Reset dwell clock if passing quickly.
                    activeDwellByStopID.removeValue(forKey: stops[idx].id)
                }
            } else if dist > thresholds.outerRadiusM + 25 {
                activeDwellByStopID.removeValue(forKey: stops[idx].id)
            }
        }
        return newlyVerified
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
                    markReviewGPSVerified(addressKey: stops[idx].addressKey, at: crumb.lastSeenAt, distanceM: dist)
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

    private mutating func markReviewGPSVerified(addressKey: String, at timestamp: Date, distanceM: Double) {
        guard let rIdx = nonApartmentMultiPackageReviews.firstIndex(where: { $0.id == addressKey }) else { return }
        nonApartmentMultiPackageReviews[rIdx].gpsVerified = true
        if nonApartmentMultiPackageReviews[rIdx].gpsVerifiedAt == nil {
            nonApartmentMultiPackageReviews[rIdx].gpsVerifiedAt = timestamp
        }
        if let prev = nonApartmentMultiPackageReviews[rIdx].gpsDistanceM {
            nonApartmentMultiPackageReviews[rIdx].gpsDistanceM = min(prev, distanceM)
        } else {
            nonApartmentMultiPackageReviews[rIdx].gpsDistanceM = distanceM
        }
    }
}
