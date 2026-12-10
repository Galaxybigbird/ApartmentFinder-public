import Foundation
import CoreLocation
import ApartmentCore

/// Local on-device address-to-coordinate cache + polite sequential Apple `CLGeocoder` resolver
/// used to map non-apartment house/business manifest stops for background GPS stop verification.
actor StopGeocodingService {
    struct Request: Sendable {
        let addressKey: String
        let query: String
        let stopIDs: Set<String>
    }

    private struct CacheEntry: Codable {
        let lat: Double
        let lon: Double
        let updatedAt: Date
    }

    private let cacheURL: URL
    private var cache: [String: CacheEntry] = [:]
    private var loaded = false
    private let vegasRegion = CLCircularRegion(
        center: CLLocationCoordinate2D(latitude: 36.1699, longitude: -115.1398),
        radius: 55_000,
        identifier: "LasVegasValley"
    )

    init(cacheURL: URL? = nil) {
        if let cacheURL {
            self.cacheURL = cacheURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheURL = support.appendingPathComponent("geocoded-addresses-v1.json")
        }
    }

    func cachedCoordinate(for addressKey: String) -> Coordinate? {
        loadIfNeeded()
        guard let entry = cache[addressKey] else { return nil }
        let coord = Coordinate(latitude: entry.lat, longitude: entry.lon)
        return coord.isValid ? coord : nil
    }

    func cachedCoordinates(for keys: [String]) -> [String: Coordinate] {
        loadIfNeeded()
        var found: [String: Coordinate] = [:]
        for key in keys {
            if let entry = cache[key] {
                let c = Coordinate(latitude: entry.lat, longitude: entry.lon)
                if c.isValid { found[key] = c }
            }
        }
        return found
    }

    /// Geocodes missing addresses politely in sequence (~1.35 s apart to respect Apple's 50/min throttle),
    /// invoking `onResolved` on each match and persisting the cache in batches.
    func geocodeSequential(
        _ requests: [Request],
        onResolved: @escaping @Sendable (Request, Coordinate) async -> Void,
        onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) async -> Void
    ) async {
        loadIfNeeded()
        let total = requests.count
        guard total > 0 else { return }

        var dirtyCount = 0
        var backoffSeconds: Double = 1.35
        let geocoder = CLGeocoder()

        for (index, req) in requests.enumerated() {
            if Task.isCancelled { break }
            if let existing = cachedCoordinate(for: req.addressKey) {
                await onResolved(req, existing)
                await onProgress(index + 1, total)
                continue
            }

            if index > 0 {
                try? await Task.sleep(nanoseconds: UInt64(backoffSeconds * 1_000_000_000))
                if Task.isCancelled { break }
            }

            do {
                let placemarks = try await geocoder.geocodeAddressString(req.query, in: vegasRegion)
                if let loc = placemarks.first?.location?.coordinate {
                    let coord = Coordinate(latitude: loc.latitude, longitude: loc.longitude)
                    if Self.isInLasVegasValley(coord) {
                        cache[req.addressKey] = CacheEntry(lat: coord.latitude, lon: coord.longitude, updatedAt: Date())
                        dirtyCount += 1
                        await onResolved(req, coord)
                    }
                }
                backoffSeconds = 1.35
            } catch let error as CLError where error.code == .network {
                // Back off politely on transient Apple geocoder throttling.
                backoffSeconds = min(8.0, backoffSeconds * 1.8)
            } catch {
                // Unresolvable address — skip and continue mapping remaining stops.
                backoffSeconds = 1.35
            }

            await onProgress(index + 1, total)
            if dirtyCount >= 8 {
                saveCache()
                dirtyCount = 0
            }
        }

        if dirtyCount > 0 { saveCache() }
    }

    /// Builds a clean Clark County / Las Vegas geocoding query from a stop's street and optional raw CSV text.
    static func geocodeQuery(address: String, rawAddress: String?) -> String {
        let lowerRaw = (rawAddress ?? "").lowercased()
        let lowerAddr = address.lowercased()
        let hasCityOrState = lowerAddr.contains("las vegas") || lowerAddr.contains("henderson") ||
            lowerAddr.contains("north las vegas") || lowerAddr.contains("boulder city") ||
            lowerAddr.contains(", nv") || lowerAddr.hasSuffix(" nv")
        if hasCityOrState { return address }

        // Preserve exact Clark County city/ZIP hints from the raw CSV cell if available.
        let city: String
        if lowerRaw.contains("henderson") { city = "Henderson, NV" }
        else if lowerRaw.contains("north las vegas") || lowerRaw.contains("n las vegas") || lowerRaw.contains("n. las vegas") { city = "North Las Vegas, NV" }
        else if lowerRaw.contains("boulder city") { city = "Boulder City, NV" }
        else { city = "Las Vegas, NV" }

        if let zipMatch = lowerRaw.range(of: #"\b89[01]\d{2}\b"#, options: .regularExpression) {
            return "\(address), \(city) \(lowerRaw[zipMatch])"
        }
        return "\(address), \(city)"
    }

    private static func isInLasVegasValley(_ coord: Coordinate) -> Bool {
        coord.isValid &&
        (35.55...36.75).contains(coord.latitude) &&
        (-115.95 ... -114.35).contains(coord.longitude)
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([String: CacheEntry].self, from: data) else {
            return
        }
        cache = decoded
    }

    private func saveCache() {
        if cache.count > 10_000 {
            let kept = cache.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(8_000)
            cache = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(cache)
            try data.write(to: cacheURL, options: [.atomic])
        } catch {
            // Non-fatal: cache rebuilds transparently on next run.
        }
    }
}
