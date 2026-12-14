import Foundation
import Combine
import CoreLocation
import ApartmentCore

/// Coordinates background GPS stop verification, local address geocoding, retroactive dwell matching,
/// and non-apartment multi-package review persistence for the active shift.
@MainActor
final class ShiftTrackingCoordinator: ObservableObject {
    @Published private(set) var isTracking = false
    @Published private(set) var isGeocoding = false
    @Published private(set) var geocodeCompleted = 0
    @Published private(set) var geocodeTotal = 0
    @Published private(set) var lastVerifiedSummary: String?

    private weak var store: AppStore?
    private weak var location: LocationService?
    private let geocoder = StopGeocodingService()
    private var sampleCancellable: AnyCancellable?
    private var geocodeTask: Task<Void, Never>?
    private var lastPersistAt: Date = .distantPast
    private var boundManifestID: String?

    func bind(store: AppStore, location: LocationService) {
        self.store = store
        self.location = location
        if sampleCancellable == nil {
            sampleCancellable = location.shiftSampleUpdates
                .receive(on: DispatchQueue.main)
                .sink { [weak self] sample in
                    self?.handleLocationSample(sample)
                }
        }
        syncWithActiveManifest(autoGeocode: isTracking)
    }

    /// Starts or stops background GPS shift verification.
    func setTracking(_ enabled: Bool) {
        guard let location else { return }
        if enabled {
            syncWithActiveManifest(autoGeocode: true)
            isTracking = true
            location.setShiftTracking(true)
        } else {
            isTracking = false
            location.setShiftTracking(false)
            geocodeTask?.cancel()
            geocodeTask = nil
            isGeocoding = false
            persistSessionNow(syncMode: .backgroundGPS)
        }
    }

    /// Ensures `store.personal.activeShiftSession` exists and is mapped for the current active manifest.
    func syncWithActiveManifest(autoGeocode: Bool = false) {
        guard let store else { return }
        guard !store.personal.stops.isEmpty,
              !store.isShowingSampleRoute,
              let manifest = store.personal.activeManifest else {
            geocodeTask?.cancel()
            geocodeTask = nil
            isGeocoding = false
            boundManifestID = nil
            return
        }

        var session: ShiftTrackingSession
        if let existing = store.personal.activeShiftSession, existing.manifestID == manifest.id {
            session = existing
        } else {
            session = ShiftTrackingSession.make(
                manifestID: manifest.id,
                manifestName: manifest.name,
                stops: store.personal.stops,
                apartmentPlan: store.apartmentPlan,
                importReport: manifest.importReport,
                existing: store.personal.activeShiftSession
            )
            // Hydrate any already-reviewed multi-package decisions saved on the same day's pay log.
            if let loggedDay = store.personal.deliveryLog.first(where: { $0.dayKey == session.dayKey }),
               let loggedReviews = loggedDay.multiPackageReviews {
                let loggedByID = Dictionary(loggedReviews.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for item in session.nonApartmentMultiPackageReviews where item.resolution == .pendingReview {
                    if let saved = loggedByID[item.id], saved.resolution != .pendingReview {
                        _ = session.resolveMultiPackageReview(
                            id: item.id,
                            resolution: saved.resolution,
                            paidStopCount: saved.paidStopCount,
                            notes: saved.notes
                        )
                    }
                }
            }
            boundManifestID = manifest.id
        }

        // Map all apartment stops immediately (0 ms offline from catalog & unit pins!).
        applyOfflineApartmentCoordinates(to: &session, using: store)
        store.setActiveShiftSession(session, persist: true, syncMode: .none)

        if autoGeocode || isTracking {
            startGeocodingUnmappedStops(for: manifest.id)
        } else {
            // Still apply any already-cached house coordinates instantly offline!
            applyCachedHouseCoordinatesOnly(for: manifest.id)
        }
    }

    /// Manually triggers background geocoding for any unmapped house/business stops in the active shift.
    func mapRemainingStopsNow() {
        guard let manifestID = store?.personal.activeManifest?.id else { return }
        startGeocodingUnmappedStops(for: manifestID)
    }

    /// Resolves a non-apartment multi-package house review in the active shift and syncs pay log.
    func resolveMultiPackageReview(id addressKey: String, resolution: MultiPackageResolution, paidStopCount: Int? = nil, notes: String? = nil) {
        guard let store, var session = store.personal.activeShiftSession else { return }
        guard session.resolveMultiPackageReview(id: addressKey, resolution: resolution, paidStopCount: paidStopCount, notes: notes) else { return }
        store.applyShiftMultiPackageReview(
            session: session,
            addressKey: addressKey,
            resolution: resolution,
            paidStopCount: paidStopCount,
            notes: notes
        )
    }

    /// Manually sets a single shift stop's paid / unpaid status and syncs pay log.
    func setStopStatus(stopID: String, verification: StopVerificationSource, paidStopCount: Int? = nil) {
        guard let store, var session = store.personal.activeShiftSession else { return }
        guard let oldStop = session.stops.first(where: { $0.id == stopID }) else { return }
        guard session.setStopStatus(stopID: stopID, verification: verification, paidStopCount: paidStopCount),
              let newStop = session.stops.first(where: { $0.id == stopID }) else { return }
        store.applyShiftStopStatus(session: session, oldStop: oldStop, newStop: newStop)
    }

    /// Explicitly saves today's live shift GPS-verified counts into the Stops & Pay history log.
    func saveSessionToPayLog() {
        persistSessionNow(syncMode: .forceGPSRecord)
    }

    // MARK: - Private

    private func handleLocationSample(_ sample: ShiftLocationSample) {
        guard isTracking, let store, var session = store.personal.activeShiftSession else { return }
        let newlyVerified = session.processLocationSample(sample)
        if !newlyVerified.isEmpty {
            if let lastID = newlyVerified.last, let stop = session.stops.first(where: { $0.id == lastID }) {
                lastVerifiedSummary = "Verified Stop \(stop.stopLabel) · \(stop.address)"
            }
            lastPersistAt = Date()
            store.setActiveShiftSession(session, persist: true, syncMode: .backgroundGPS)
        } else {
            let now = Date()
            let shouldPersist = now.timeIntervalSince(lastPersistAt) >= 30
            if shouldPersist { lastPersistAt = now }
            store.setActiveShiftSession(session, persist: shouldPersist, syncMode: .none)
        }
    }

    private func persistSessionNow(syncMode: AppStore.ShiftPayLogSyncMode) {
        guard let store, let session = store.personal.activeShiftSession else { return }
        lastPersistAt = Date()
        store.setActiveShiftSession(session, persist: true, syncMode: syncMode)
    }

    private func applyOfflineApartmentCoordinates(to session: inout ShiftTrackingSession, using store: AppStore) {
        let groupsByStopID: [String: (ApartmentGroup, DeliveryStop)] = Dictionary(
            store.apartmentPlan.groups.flatMap { group in
                group.stops.map { ($0.id, (group, $0)) }
            },
            uniquingKeysWith: { first, _ in first }
        )

        for idx in session.stops.indices where session.stops[idx].isApartment && session.stops[idx].coordinate == nil {
            guard let firstPkgID = session.stops[idx].packages.first?.id,
                  let (group, deliveryStop) = groupsByStopID[firstPkgID] else { continue }
            let match = store.doorMatch(deliveryStop, groupID: group.id)
            if let exactPin = match.readyDoor ?? match.candidates.first(where: { $0.coordinate.isValid }) {
                _ = session.assignCoordinate(exactPin.coordinate, precision: .unitPin, forStopIDs: [session.stops[idx].id])
            } else if let bldgPin = match.buildingReferences.first(where: { $0.coordinate.isValid }) {
                _ = session.assignCoordinate(bldgPin.coordinate, precision: .unitPin, forStopIDs: [session.stops[idx].id])
            } else if let groupCoord = group.coordinate, groupCoord.isValid {
                _ = session.assignCoordinate(groupCoord, precision: .communityCentroid, forStopIDs: [session.stops[idx].id])
            }
        }
    }

    private func applyCachedHouseCoordinatesOnly(for manifestID: String) {
        guard let store, let session = store.personal.activeShiftSession, session.manifestID == manifestID else { return }
        let unmapped = session.stops.filter { $0.coordinate == nil }
        guard !unmapped.isEmpty else { return }
        let grouped = Dictionary(grouping: unmapped, by: \.addressKey)
        let keys = Array(grouped.keys)
        Task {
            let cached = await geocoder.cachedCoordinates(for: keys)
            guard !cached.isEmpty, let currentStore = self.store,
                  var currentSession = currentStore.personal.activeShiftSession,
                  currentSession.manifestID == manifestID else { return }
            var verifiedAny = false
            for (addrKey, coord) in cached {
                let ids = Set((grouped[addrKey] ?? []).map(\.id))
                let hits = currentSession.assignCoordinate(coord, precision: .houseAddress, forStopIDs: ids)
                if !hits.isEmpty { verifiedAny = true }
            }
            currentStore.setActiveShiftSession(currentSession, persist: true, syncMode: verifiedAny ? .backgroundGPS : .none)
        }
    }

    private func startGeocodingUnmappedStops(for manifestID: String) {
        guard let store, let session = store.personal.activeShiftSession, session.manifestID == manifestID else { return }
        geocodeTask?.cancel()

        // Group unmapped stops by addressKey in manifest order so upcoming stops geocode first!
        var orderedKeys: [String] = []
        var stopIDsByKey: [String: Set<String>] = [:]
        var sampleStopByKey: [String: TrackedShiftStop] = [:]
        for stop in session.stops where stop.coordinate == nil {
            if stopIDsByKey[stop.addressKey] == nil {
                orderedKeys.append(stop.addressKey)
                sampleStopByKey[stop.addressKey] = stop
            }
            stopIDsByKey[stop.addressKey, default: []].insert(stop.id)
        }

        let requests: [StopGeocodingService.Request] = orderedKeys.compactMap { key in
            guard let sample = sampleStopByKey[key], let ids = stopIDsByKey[key] else { return nil }
            let query = StopGeocodingService.geocodeQuery(address: sample.address, rawAddress: sample.packages.first?.rawAddress)
            return StopGeocodingService.Request(addressKey: key, query: query, stopIDs: ids)
        }

        guard !requests.isEmpty else {
            isGeocoding = false
            geocodeCompleted = 0
            geocodeTotal = 0
            return
        }

        isGeocoding = true
        geocodeCompleted = 0
        geocodeTotal = requests.count

        geocodeTask = Task {
            await geocoder.geocodeSequential(
                requests,
                onResolved: { [weak self] req, coord in
                    await MainActor.run {
                        guard let self, let store = self.store,
                              var current = store.personal.activeShiftSession,
                              current.manifestID == manifestID else { return }
                        let retroHits = current.assignCoordinate(coord, precision: .houseAddress, forStopIDs: req.stopIDs)
                        if let lastID = retroHits.last, let stop = current.stops.first(where: { $0.id == lastID }) {
                            self.lastVerifiedSummary = "Verified Stop \(stop.stopLabel) · \(stop.address)"
                        }
                        store.setActiveShiftSession(current, persist: !retroHits.isEmpty, syncMode: !retroHits.isEmpty ? .backgroundGPS : .none)
                    }
                },
                onProgress: { [weak self] done, total in
                    await MainActor.run {
                        guard let self else { return }
                        self.geocodeCompleted = done
                        self.geocodeTotal = total
                    }
                }
            )
            await MainActor.run {
                self.isGeocoding = false
                self.persistSessionNow(syncMode: .none)
            }
        }
    }
}
