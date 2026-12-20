import Foundation
import SwiftData
import Combine
import ApartmentCore

@Model
final class StoredDocument {
    @Attribute(.unique) var key: String
    var payload: Data
    var updatedAt: Date
    init(key: String, payload: Data) { self.key = key; self.payload = payload; updatedAt = .now }
}

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var pack: LocalDataPack?
    @Published private(set) var packStatus = "Private map pack not installed"
    @Published private(set) var packRevision: UInt64 = 0
    @Published private(set) var privatePackImportPending = false
    @Published private(set) var catalogRefreshPending = false
    @Published private(set) var catalogIndexingPending = false
    @Published private(set) var publicCatalogRevisionLabel = "Bundled pin data"
    @Published private(set) var publicCatalogUpdateStatus = "Pin data is available offline."
    @Published private(set) var canRollbackPublicCatalog = false
    @Published private(set) var publicCatalogDataRevision: UInt64 = 0
    @Published private(set) var personal = PersonalBackup() {
        didSet { syncPersonalFastLookups() }
    }
    @Published private(set) var apartmentPlan = ApartmentRoutePlan.make(stops: [], communities: []) {
        didSet { syncApartmentGroupLookup() }
    }
    @Published var errorMessage: String?
    @Published var selectedCommunityID: String?
    @Published private(set) var deliveryCompletionPending = false
    private let completionTransaction = DeliveryCompletionTransaction()
    private var mergedPlaces: [Place] = []
    private var apartmentPlacesByCommunity: [String: [Place]] = [:]
    private var indexedPublicCatalog: IndexedPublicCatalogSelection?
    private var indexedOverlayPlaces: [Place] = []
    private var indexedOverlayByCommunity: [String: [Place]] = [:]
    private var indexedPolicy: PublicCatalogSupplement.IndexedPolicy?
    private var indexedPlaceCache: [String: [Place]] = [:]
    private var indexedPlaceCacheOrder: [String] = []
    private var scopedApartmentPlaces: [String: [Place]] = [:]
    private var buildingAssociationsByCommunity: [String: [UnitBuildingAssociation]] = [:]
    private var floorReferencesByCommunity: [String: [UnitFloorReference]] = [:]
    private var scopedBuildingAssociations: [String: [UnitBuildingAssociation]] = [:]
    private struct DoorMatchKey: Hashable { let groupID: String; let stop: DeliveryStop }
    private var cachedDoorMatches: [DoorMatchKey: ApartmentDoorMatch] = [:]
    private var cachedCommunities: [Community] = []
    private var cachedCommunitiesByID: [String: Community] = [:]
    private var cachedCommunitySearchIndex = FinderSearch.CommunityIndex(communities: [])
    private var cachedDirectoryIndex = ApartmentRoutePlan.DirectoryIndex(communities: [])
    private var cachedKnownApartmentAddresses: [String] = []
    private var cachedAddressResolver = DeliveryAddress.Resolver(knownAddresses: [])
    private var cachedPaths: [PathSegment] = []
    private var cachedPathsByCommunity: [String: [PathSegment]] = [:]
    private var cachedBasePlacesByCommunity: [String: [Place]] = [:]
    private var cachedPersonalPlacesByCommunity: [String: [Place]] = [:]
    private var cachedBasePlacesByID: [String: Place] = [:]
    private var cachedPersonalPlacesByID: [String: Place] = [:]
    private var cachedOverlayPlacesByID: [String: Place] = [:]
    private var cachedBaseUnitPositionCount = 0
    private var cachedOverlayUnitPositionCount = 0
    private var cachedPackUnitPositionCount = 0
    private var cachedVerifiedDoorCount = 0
    private var apartmentGroupsByID: [String: ApartmentGroup] = [:]
    private(set) var stopIDs: [String] = []
    private var doorSelectionsByStopID: [String: String] = [:]
    private var cachedCatalogOwnershipKey: String?
    private var cachedCatalogOwnershipAddresses: [String] = []
    private var cachedCatalogOwnershipAddressSet: Set<String> = []
    private var cachedCatalogOwnershipResolver: DeliveryAddress.Resolver?
    private var context: ModelContext?
    private var container: ModelContainer?
    private var personalStorageWritable = false
    private var privatePackStore: PrivateDataPackStore?
    private var publicCatalogSupplement: LocalDataPack?
    private var publicOwnershipView: LocalDataPack?
    private var reviewedBaselineManifest: PublicCatalogUpdateManifest?
    private var reviewedBaseline: (manifest: PublicCatalogUpdateManifest, pack: LocalDataPack)?
    private var reviewedOverlay: LocalDataPack?
    private var reviewedOverlayAllowed = false
    private var resourceBundleRef: Bundle = .main
    private var backgroundIndexTask: Task<Void, Never>?
    private var loadedBasePack: LocalDataPack?
    private var publicCatalogStore: PublicCatalogUpdateStore?
    private let publicCatalogClient: PublicCatalogUpdateClient
    private var firstLaunchCatalog: BundledValleyCatalog?
    private let publicCatalogUpdatesEnabled: Bool
    private var lastPublicCatalogCheck: Date?
    var requiresPrivatePack: Bool { pack == nil && !catalogIndexingPending }

    var communities: [Community] { cachedCommunities }
    var finderIndex: FinderSearch.CommunityIndex { cachedCommunitySearchIndex }
    var orderedCommunities: [Community] { cachedCommunitySearchIndex.orderedCommunities }
    var directoryIndex: ApartmentRoutePlan.DirectoryIndex { cachedDirectoryIndex }
    var knownApartmentAddresses: [String] { cachedKnownApartmentAddresses }
    func community(id: String?) -> Community? { id.flatMap { cachedCommunitiesByID[$0] } }
    func matchingCommunities(for query: String) -> [Community] { cachedCommunitySearchIndex.matching(query) }
    func resolveAddress(_ address: String, unit: String = "") -> DeliveryAddress {
        cachedAddressResolver.resolve(address, unit: unit)
    }
    func finderCommunity(for place: Place?, communityID: String?) -> Community? {
        if let place { return cachedCommunitySearchIndex.community(for: place) }
        return community(id: communityID)
    }
    func finderPlaces(for community: Community?, communityID: String?) -> [Place] {
        guard let community, let communityID else { return [] }
        let streets = Set(community.matchingAddresses.map { LocalSearch.addressKey($0) })
        var keyCache: [String: String] = [:]
        return places(in: communityID).filter { place in
            guard place.referenceKind == nil else { return false }
            let key: String
            if let cached = keyCache[place.address] { key = cached }
            else { key = LocalSearch.addressKey(place.address); keyCache[place.address] = key }
            return streets.contains(key)
        }
    }
    func paths(in communityID: String?) -> [PathSegment] {
        guard let communityID else { return [] }
        return cachedPathsByCommunity[communityID] ?? []
    }
    func personalPlaces(in communityID: String) -> [Place] {
        cachedPersonalPlacesByCommunity[communityID] ?? []
    }
    var places: [Place] {
        guard let indexed = indexedPublicCatalog, let policy = indexedPolicy else { return mergedPlaces }
        let basePlaces = loadedBasePack?.places ?? []
        let filteredPublic = PublicCatalogSupplement.filterIndexedPlaces(
            indexed.placeStore.allPlaces() + indexedOverlayPlaces,
            policy: policy,
            basePlaces: basePlaces
        )
        return LocalSearch.merged(seed: basePlaces + filteredPublic, overrides: personal.places)
    }
    var unitPositionCount: Int {
        if let indexed = indexedPublicCatalog {
            return indexed.placeStore.unitPositionCount + cachedOverlayUnitPositionCount + cachedBaseUnitPositionCount
        }
        return cachedPackUnitPositionCount
    }
    var verifiedDoorCount: Int { cachedVerifiedDoorCount }
    func placeCount(in communityID: String) -> Int {
        if let indexed = indexedPublicCatalog {
            let publicCount = (indexed.placeStore.communityCounts[communityID] ?? 0) +
                (indexedOverlayByCommunity[communityID]?.count ?? 0)
            let baseCount = cachedBasePlacesByCommunity[communityID]?.count ?? 0
            let personalCount = cachedPersonalPlacesByCommunity[communityID]?.count ?? 0
            return publicCount + baseCount + personalCount
        }
        return apartmentPlacesByCommunity[communityID]?.count ?? 0
    }
    func place(id: String) -> Place? {
        if let personalMatch = cachedPersonalPlacesByID[id] { return personalMatch }
        guard let indexed = indexedPublicCatalog, let policy = indexedPolicy else {
            return mergedPlaces.first { $0.id == id }
        }
        if let baseMatch = cachedBasePlacesByID[id] { return baseMatch }
        if let candidate = cachedOverlayPlacesByID[id] ?? indexed.placeStore.place(id: id) {
            let baseInCommunity = cachedBasePlacesByCommunity[candidate.communityID] ?? []
            return PublicCatalogSupplement.filterIndexedPlaces([candidate], policy: policy, basePlaces: baseInCommunity).first
        }
        return nil
    }
    /// Reuse the index rebuilt with catalog/personal changes (or bounded SQLite LRU cache)
    /// instead of scanning or holding the entire valley in RAM on every redraw of Finder.
    func places(in communityID: String?) -> [Place] {
        guard let communityID else { return [] }
        guard let indexed = indexedPublicCatalog, let policy = indexedPolicy else {
            return apartmentPlacesByCommunity[communityID] ?? []
        }
        if let cached = indexedPlaceCache[communityID] {
            if indexedPlaceCacheOrder.last != communityID,
               let idx = indexedPlaceCacheOrder.firstIndex(of: communityID) {
                indexedPlaceCacheOrder.remove(at: idx)
                indexedPlaceCacheOrder.append(communityID)
            }
            return cached
        }
        let basePlaces = cachedBasePlacesByCommunity[communityID] ?? []
        let overlayPlaces = indexedOverlayByCommunity[communityID] ?? []
        let rawPublic = overlayPlaces.isEmpty
            ? indexed.placeStore.places(in: communityID)
            : indexed.placeStore.places(in: communityID) + overlayPlaces
        let filteredPublic = PublicCatalogSupplement.filterIndexedPlaces(rawPublic, policy: policy, basePlaces: basePlaces)
        let personalInCommunity = cachedPersonalPlacesByCommunity[communityID] ?? []
        let merged: [Place]
        if basePlaces.isEmpty && personalInCommunity.isEmpty && overlayPlaces.isEmpty && Self.isSortedByID(filteredPublic) {
            merged = filteredPublic
        } else {
            merged = LocalSearch.merged(seed: basePlaces + filteredPublic, overrides: personalInCommunity)
        }
        indexedPlaceCache[communityID] = merged
        indexedPlaceCacheOrder.append(communityID)
        if indexedPlaceCacheOrder.count > 64 {
            let evicted = indexedPlaceCacheOrder.removeFirst()
            indexedPlaceCache.removeValue(forKey: evicted)
        }
        return merged
    }
    private static func isSortedByID(_ places: [Place]) -> Bool {
        guard places.count > 1 else { return true }
        for i in 1..<places.count where places[i - 1].id > places[i].id { return false }
        return true
    }
    var paths: [PathSegment] { cachedPaths }
    var selectedCommunity: Community? { community(id: selectedCommunityID) }
    var communityPlaces: [Place] { places(in: selectedCommunityID).filter { $0.referenceKind == nil } }
    var communityPaths: [PathSegment] { paths(in: selectedCommunityID) }

    init(storeURL: URL? = nil, resourceBundle: Bundle = .main, packDirectory: URL? = nil, loadPublicCatalog: Bool = true,
         publicCatalogStore: PublicCatalogUpdateStore? = nil, publicCatalogClient: PublicCatalogUpdateClient = PublicCatalogUpdateClient()) {
        self.publicCatalogClient = publicCatalogClient
        publicCatalogUpdatesEnabled = loadPublicCatalog
        if let publicCatalogStore { self.publicCatalogStore = publicCatalogStore }
        else if let storeURL {
            self.publicCatalogStore = PublicCatalogUpdateStore(directory: storeURL.appendingPathExtension("public-catalog"))
        } else { self.publicCatalogStore = try? SharedManifestContainer.publicCatalogUpdates() }
        if let directory = packDirectory ?? storeURL?.appendingPathExtension("private-packs") {
            privatePackStore = PrivateDataPackStore(directory: directory)
        } else { privatePackStore = try? SharedManifestContainer.privatePacks() }
        do {
            let configuration = storeURL.map { ModelConfiguration(url: $0,cloudKitDatabase: .none) } ?? ModelConfiguration(groupContainer: .none, cloudKitDatabase: .none)
            let container = try ModelContainer(for: StoredDocument.self, configurations: configuration)
            self.container = container
            let context = ModelContext(container); context.autosaveEnabled = false; self.context = context
            if let saved = try document("personal-v1") { personal = try PersonalBackup.read(saved.payload) }
            personalStorageWritable = true
            try loadPack(resourceBundle: resourceBundle, loadPublicCatalog: loadPublicCatalog)
        } catch {
            errorMessage = "Local storage could not be loaded: \(error.localizedDescription). Existing files were not replaced."
        }
        // Personal pins remain available even when neither seed-pack source can load.
        syncPersonalFastLookups()
        rebuildCommunityCaches()
        rebuildPathCaches()
        rebuildPlaceIndex()
        rebuildApartmentPlan()
    }
    private func syncPersonalFastLookups() {
        let nextStopIDs = personal.stops.map(\.id)
        if nextStopIDs != stopIDs { stopIDs = nextStopIDs }
        var selections: [String: String] = [:]
        selections.reserveCapacity(personal.doorSelections.count)
        for item in personal.doorSelections {
            if selections[item.stopID] == nil { selections[item.stopID] = item.placeID }
        }
        doorSelectionsByStopID = selections
    }
    private func syncApartmentGroupLookup() {
        var byID: [String: ApartmentGroup] = [:]
        byID.reserveCapacity(apartmentPlan.groups.count)
        for group in apartmentPlan.groups {
            if byID[group.id] == nil { byID[group.id] = group }
        }
        apartmentGroupsByID = byID
    }
    private func document(_ key: String) throws -> StoredDocument? {
        guard let context else { throw CoreError("Local storage is unavailable.") }
        var query = FetchDescriptor<StoredDocument>(predicate: #Predicate { $0.key == key })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
    private func write(_ key: String, _ data: Data) throws {
        guard let context else { throw CoreError("Local storage is unavailable.") }
        if let record = try document(key) { record.payload = data; record.updatedAt = .now }
        else { context.insert(StoredDocument(key: key, payload: data)) }
    }
    private func loadPack(resourceBundle: Bundle, loadPublicCatalog: Bool) throws {
        resourceBundleRef = resourceBundle
        if loadPublicCatalog {
            loadPublicSupplement(resourceBundle: resourceBundle)
        }
        defer {
            loadedBasePack = pack
            if let indexed = indexedPublicCatalog {
                let publicFallback = pack == nil
                pack = supplementedIndexedPack(pack, with: indexed)
                if publicFallback { packStatus = "Public map catalog loaded" }
            } else if let publicCatalogSupplement {
                let publicFallback = pack == nil
                pack = supplementedPack(pack, with: publicCatalogSupplement)
                if publicFallback { packStatus = "Public map catalog loaded" }
            }
        }
        var unreadableSavedPack = false
        if let privatePackStore {
            do {
                if let selected = try privatePackStore.load() {
                    pack = selected.pack; packStatus = "Private map pack installed"
                    if selected.recoveredPrevious { errorMessage = "Using the previous verified map pack. The unreadable generation was preserved." }
                    return
                }
            } catch { unreadableSavedPack = true }
        }
        // Legacy records are read-only migration sources; never replace them with a bundle.
        do {
            if let catalog = try document("seed-catalog"), let points = try document("seed-points"), let lines = try document("seed-paths") {
                let payload = try DataPackPayload(catalog: catalog.payload, locations: points.payload, paths: lines.payload)
                pack = try payload.validated(); packStatus = "Saved private map pack loaded"
                do {
                    guard let privatePackStore else { throw CoreError("Shared map-pack storage is unavailable.") }
                    _ = try privatePackStore.install(payload)
                    packStatus = "Private map pack installed"
                } catch { errorMessage = "Your saved map pack is loaded, but shared persistence could not be updated. Existing data was preserved." }
                return
            }
        } catch { unreadableSavedPack = true }
        // Compatibility for existing full-data builds; these keep their original persistence behavior.
        if let catalog = resourceBundle.url(forResource: "catalog", withExtension: "json"),
           let points = resourceBundle.url(forResource: "locations", withExtension: "geojson"),
           let lines = resourceBundle.url(forResource: "paths", withExtension: "geojson") {
            let payload = try DataPackPayload(catalog: DataPackPayload.readCatalogFile(catalog),
                                              locations: DataPackPayload.readLocationsFile(points), paths: DataPackPayload.readPathsFile(lines))
            pack = try payload.validated(); packStatus = "Bundled map pack loaded"
            if let privatePackStore {
                do { _ = try privatePackStore.install(payload); packStatus = "Private map pack installed" }
                catch { errorMessage = "The bundled map pack is loaded, but shared persistence could not be updated." }
            }
            return
        }
        if unreadableSavedPack { throw CoreError("The saved map pack could not be verified. Its original files are preserved. Import a complete private map pack to recover.") }
    }
    private func loadPublicSupplement(resourceBundle: Bundle) {
        // Failure to read history or the reviewed files must never resurrect a rolled-back selection.
        do {
            // Read only the 451-byte baseline manifest first so launches with Wave 10..36+ skip 36 MB GeoJSON.
            reviewedBaselineManifest = try ReviewedBundleResources.baselineManifest(from: resourceBundle)
            let overlay = try ReviewedBundleResources.overlay(from: resourceBundle)
            let snapshot = try publicCatalogStore?.reviewedBundleIndexedSelection(buildLargeIndexInline: false)
            if snapshot?.needsBackgroundIndex == true, let store = publicCatalogStore {
                // Upgrade from a pre-SQLite >10 MB cached generation off the main thread so launch is instant.
                reviewedOverlay = overlay
                catalogIndexingPending = true
                publicCatalogUpdateStatus = "Preparing offline pin index…"
                backgroundIndexTask = Task { [weak self] in
                    let result = await Task.detached(priority: .userInitiated) {
                        try? store.reviewedBundleIndexedSelection(buildLargeIndexInline: true)
                    }.value
                    guard let self else { return }
                    self.catalogIndexingPending = false
                    if let selected = result?.selection {
                        self.applyIndexedPublicCatalog(selected, bundleAllowed: result?.bundleAllowed ?? false)
                        self.publicCatalogUpdateStatus = selected.recoveredPrevious
                            ? "Using the previous verified pin data. The latest copy could not be verified."
                            : "Saved pin data is available offline."
                    } else {
                        if let fallback = (try? self.loadReviewedBaselineIfNeeded(from: self.resourceBundleRef))?.pack ??
                            (try? PublicCatalogSupplement.read(from: self.resourceBundleRef)) {
                            self.publicCatalogSupplement = fallback
                            self.pack = self.supplementedPack(self.loadedBasePack, with: fallback)
                            if self.loadedBasePack == nil { self.packStatus = "Public map catalog loaded" }
                            self.rebuildCommunityCaches()
                            self.rebuildPathCaches()
                            self.rebuildPlaceIndex()
                            self.rebuildApartmentPlan()
                        }
                        self.publicCatalogUpdateStatus = "Saved pin data could not be verified."
                    }
                    self.backgroundIndexTask = nil
                }
                return
            }
            if let selected = snapshot?.selection {
                indexedPublicCatalog = selected
                publicCatalogRevisionLabel = selected.manifest.revision
                canRollbackPublicCatalog = selected.canRollback
                publicCatalogUpdateStatus = selected.recoveredPrevious
                    ? "Using the previous verified pin data. The latest copy could not be verified."
                    : "Saved pin data is available offline."
            }
            if snapshot?.bundleAllowed == true, let baselineManifest = reviewedBaselineManifest, let overlay {
                let saved = snapshot?.selection
                // Reaching this block requires a clean cache or an eligible
                // selection. Never replace an existing selection or a rollback.
                if saved == nil { firstLaunchCatalog = BundledValleyCatalog(bundle: resourceBundle) }
                let identical = saved?.manifest == baselineManifest
                if saved == nil || (saved!.manifest.sequence < baselineManifest.sequence) {
                    if let baseline = try loadReviewedBaselineIfNeeded(from: resourceBundle) {
                        indexedPublicCatalog = nil
                        publicCatalogSupplement = baseline.pack
                        publicCatalogRevisionLabel = "Bundled · \(baseline.manifest.revision)"
                        reviewedOverlay = overlay; reviewedOverlayAllowed = true
                    }
                } else if saved!.manifest.sequence > baselineManifest.sequence || identical {
                    reviewedOverlay = overlay; reviewedOverlayAllowed = true
                }
            }
            if indexedPublicCatalog != nil || publicCatalogSupplement != nil { return }
        } catch {
            publicCatalogUpdateStatus = "Saved pin data or reviewed bundle could not be verified."
            if let selected = try? publicCatalogStore?.loadIndexed() {
                indexedPublicCatalog = selected
                publicCatalogRevisionLabel = selected.manifest.revision
                canRollbackPublicCatalog = selected.canRollback
                return
            }
        }
        do {
            publicCatalogSupplement = try PublicCatalogSupplement.read(from: resourceBundle)
            if let publicCatalogSupplement { publicCatalogRevisionLabel = "Bundled · \(publicCatalogSupplement.catalog.packVersion)" }
        } catch { errorMessage = "The bundled public catalog could not be verified. Existing saved data was preserved." }
    }
    private func loadReviewedBaselineIfNeeded(from bundle: Bundle) throws -> (manifest: PublicCatalogUpdateManifest, pack: LocalDataPack)? {
        if let reviewedBaseline { return reviewedBaseline }
        reviewedBaseline = try ReviewedBundleResources.baseline(from: bundle).map { ($0.manifest, $0.pack) }
        return reviewedBaseline
    }
    func refreshPublicCatalogIfDue() async { await refreshPublicCatalog(manual: false) }
    func refreshPublicCatalog(manual: Bool = true) async {
        guard publicCatalogUpdatesEnabled, !catalogRefreshPending else { return }
        if !manual, let lastPublicCatalogCheck, Date.now.timeIntervalSince(lastPublicCatalogCheck) < 300 { return }
        guard let publicCatalogStore else {
            publicCatalogUpdateStatus = "Shared pin-data storage is unavailable. The installed map remains usable."
            return
        }
        if let pendingIndex = backgroundIndexTask {
            await pendingIndex.value
        }
        catalogRefreshPending = true
        lastPublicCatalogCheck = .now
        publicCatalogUpdateStatus = "Checking public pin data…"
        defer { catalogRefreshPending = false }
        let client = publicCatalogClient
        let starter = manual ? nil : firstLaunchCatalog
        let worker = Task.detached(priority: manual ? .userInitiated : .utility) { () async throws -> (IndexedPublicCatalogSelection, Bool)? in
            try Task.checkCancellation()
            let installation: IndexedPublicCatalogSelection?
            if let starter {
                installation = try await starter.firstInstall(in: publicCatalogStore, online: client)
            } else {
                let manifestData = try await client.latestManifest()
                try Task.checkCancellation()
                installation = try await publicCatalogStore.installStreaming(manifestData: manifestData, client: client)
            }
            guard let selected = installation else { return nil }
            return (selected, Self.reviewedBundleAllowed(in: publicCatalogStore, for: selected.manifest))
        }
        do {
            let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            // A returned selection has committed. Publish it even after late cancellation.
            if let (selected, bundleAllowed) = result {
                applyIndexedPublicCatalog(selected, bundleAllowed: bundleAllowed)
                publicCatalogUpdateStatus = "Pin data updated. Your personal pins and deliveries were preserved."
            } else { publicCatalogUpdateStatus = "Pin data is up to date. The saved copy remains available offline." }
        } catch is CancellationError {
            publicCatalogUpdateStatus = "Refresh cancelled. The installed pin data remains available offline."
        } catch let error as URLError where error.code == .cancelled {
            publicCatalogUpdateStatus = "Refresh cancelled. The installed pin data remains available offline."
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
                .cannotConnectToHost, .timedOut].contains(error.code) {
            publicCatalogUpdateStatus = "Offline or unable to connect. The installed pin data remains available."
        } catch {
            publicCatalogUpdateStatus = "The update could not be verified or is older than your saved selection. The installed pin data remains available offline."
        }
    }
    func rollbackPublicCatalog() async {
        guard publicCatalogUpdatesEnabled, !catalogRefreshPending, let publicCatalogStore else { return }
        if let pendingIndex = backgroundIndexTask {
            await pendingIndex.value
        }
        catalogRefreshPending = true
        publicCatalogUpdateStatus = "Restoring the previous verified pin data…"
        defer { catalogRefreshPending = false }
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let selected = try publicCatalogStore.rollbackIndexed()
            return (selected, Self.reviewedBundleAllowed(in: publicCatalogStore, for: selected.manifest))
        }
        do {
            let (selected, bundleAllowed) = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            applyIndexedPublicCatalog(selected, bundleAllowed: bundleAllowed)
            publicCatalogUpdateStatus = "Previous pin data restored. Personal pins and deliveries were preserved."
        } catch {
            publicCatalogUpdateStatus = "The previous pin data could not be restored. The installed map remains available offline."
        }
    }
    // The store verifies its generation digests here without re-decoding 200+ MB GeoJSON.
    private nonisolated static func reviewedBundleAllowed(in store: PublicCatalogUpdateStore,
                                                          for manifest: PublicCatalogUpdateManifest) -> Bool {
        store.isReviewedBundleAllowed(for: manifest)
    }
    private func applyIndexedPublicCatalog(_ selected: IndexedPublicCatalogSelection, bundleAllowed eligible: Bool) {
        firstLaunchCatalog = nil
        mergedPlaces.removeAll(keepingCapacity: false)
        apartmentPlacesByCommunity.removeAll(keepingCapacity: false)
        indexedPlaceCache.removeAll(keepingCapacity: false)
        indexedPlaceCacheOrder.removeAll(keepingCapacity: false)
        indexedOverlayPlaces.removeAll(keepingCapacity: false)
        indexedOverlayByCommunity.removeAll(keepingCapacity: false)
        indexedPolicy = nil
        scopedApartmentPlaces.removeAll(keepingCapacity: false)
        cachedDoorMatches.removeAll(keepingCapacity: false)
        cachedCatalogOwnershipKey = nil
        cachedCatalogOwnershipAddresses.removeAll(keepingCapacity: false)
        cachedCatalogOwnershipAddressSet.removeAll(keepingCapacity: false)
        cachedCatalogOwnershipResolver = nil
        pack = nil
        publicOwnershipView = nil
        publicCatalogSupplement = nil
        indexedPublicCatalog = nil
        let baselineManifest = reviewedBaselineManifest
        reviewedOverlayAllowed = eligible && reviewedOverlay != nil && baselineManifest != nil &&
            (selected.manifest.sequence > baselineManifest!.sequence || selected.manifest.sequence < baselineManifest!.sequence || selected.manifest == baselineManifest!)
        if eligible, let baselineManifest, selected.manifest.sequence < baselineManifest.sequence,
           let baseline = try? loadReviewedBaselineIfNeeded(from: resourceBundleRef) {
            publicCatalogSupplement = baseline.pack
            publicCatalogRevisionLabel = "Bundled · \(baseline.manifest.revision)"
            canRollbackPublicCatalog = selected.canRollback
            pack = supplementedPack(loadedBasePack, with: baseline.pack)
        } else {
            reviewedBaseline = nil
            indexedPublicCatalog = selected
            publicCatalogRevisionLabel = selected.manifest.revision
            canRollbackPublicCatalog = selected.canRollback
            pack = supplementedIndexedPack(loadedBasePack, with: selected)
        }
        if loadedBasePack == nil { packStatus = "Public map catalog loaded" }
        rebuildCommunityCaches()
        rebuildPathCaches()
        rebuildPlaceIndex()
        rebuildApartmentPlan()
        if let selectedCommunityID, community(id: selectedCommunityID) == nil { self.selectedCommunityID = nil }
        publicCatalogDataRevision &+= 1
    }
    func importPrivatePack(_ payload: DataPackPayload) throws {
        guard !deliveryCompletionPending, !privatePackImportPending else { throw CoreError("Wait for the current save or map import to finish.") }
        guard let privatePackStore else { throw CoreError("Shared map-pack storage is unavailable in this installation.") }
        let selected = try privatePackStore.install(payload)
        applyPrivatePack(selected)
    }
    func importPrivatePack(from url: URL, read: @escaping @Sendable (URL) throws -> DataPackPayload = readSelectedDataPack) async throws {
        guard !deliveryCompletionPending, !privatePackImportPending else { throw CoreError("Wait for the current save or map import to finish.") }
        guard let privatePackStore else { throw CoreError("Shared map-pack storage is unavailable in this installation.") }
        privatePackImportPending = true
        defer { privatePackImportPending = false }
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let payload = try read(url)
            try Task.checkCancellation()
            return try privatePackStore.install(payload)
        }
        let selected = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        // Activation has committed. Publish its exact selection even after a late cancellation.
        applyPrivatePack(selected)
    }
    private func ownershipResolver(for effectiveCatalog: Catalog, backup: PersonalBackup) -> DeliveryAddress.Resolver {
        let key = "\(effectiveCatalog.packVersion)|\(effectiveCatalog.generatedAt)|\(effectiveCatalog.communities.count)"
        if cachedCatalogOwnershipKey != key || cachedCatalogOwnershipResolver == nil {
            let addresses = effectiveCatalog.communities.flatMap(\.matchingAddresses)
            cachedCatalogOwnershipKey = key
            cachedCatalogOwnershipAddresses = addresses
            cachedCatalogOwnershipAddressSet = Set(addresses)
            cachedCatalogOwnershipResolver = DeliveryAddress.Resolver(knownAddresses: addresses)
        }
        var extra: [String] = []
        for rule in backup.apartmentRules where !cachedCatalogOwnershipAddressSet.contains(rule.address) {
            extra.append(rule.address)
        }
        for place in backup.places where !cachedCatalogOwnershipAddressSet.contains(place.address) {
            extra.append(place.address)
        }
        if extra.isEmpty, let cached = cachedCatalogOwnershipResolver {
            return cached
        }
        return DeliveryAddress.Resolver(knownAddresses: cachedCatalogOwnershipAddresses + extra)
    }
    private func reservedPublicCommunityIDs(in backup: PersonalBackup, catalog: Catalog? = nil) -> Set<String> {
        guard let effectiveCatalog = catalog ?? publicOwnershipView?.catalog ?? publicCatalogSupplement?.catalog ?? indexedPublicCatalog?.catalog else { return [] }
        let owned = Set(backup.places.map(\.communityID))
            .union(backup.paths.map(\.communityID))
            .union(backup.apartmentRules.compactMap(\.communityID))
            .union(backup.miniRouteCompletions.map(\.groupID))
        guard !owned.isEmpty else { return [] }
        var addresses: [String: Set<String>] = [:]
        for place in backup.places {
            addresses[place.communityID, default: []].insert(LocalSearch.addressKey(place.address))
        }
        for rule in backup.apartmentRules {
            if let id = rule.communityID { addresses[id, default: []].insert(LocalSearch.addressKey(rule.address)) }
        }
        if !backup.miniRouteCompletions.isEmpty {
            let stopsByID = Dictionary(backup.stops.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let resolver = ownershipResolver(for: effectiveCatalog, backup: backup)
            for receipt in backup.miniRouteCompletions {
                for id in receipt.scope.stopIDs {
                    guard let stop = stopsByID[id] else {
                        addresses[receipt.groupID, default: []].insert("")
                        continue
                    }
                    let resolved = resolver.resolve(stop.address, unit: stop.unit)
                    addresses[receipt.groupID, default: []].insert(resolved.hasConflictingUnit ? "" : LocalSearch.addressKey(resolved.address))
                }
            }
        }
        return Set(effectiveCatalog.communities.compactMap { community in
            guard owned.contains(community.id) else { return nil }
            let supported = Set(community.matchingAddresses.map { LocalSearch.addressKey($0) })
            guard let evidence = addresses[community.id], !evidence.isEmpty,
                  evidence.isSubset(of: supported) else { return community.id }
            return nil
        })
    }
    private func supplementedPack(_ base: LocalDataPack?, with supplement: LocalDataPack) -> LocalDataPack {
        let publicView: LocalDataPack
        if reviewedOverlayAllowed, let reviewedOverlay {
            publicView = ReviewedBundleComposition.applying(reviewedOverlay, to: supplement,
                privatePlaces: base?.places ?? [], personalPlaces: personal.places)
        } else { publicView = supplement }
        publicOwnershipView = publicView
        return PublicCatalogSupplement.applying(publicView, to: base,
            reservingCommunityIDs: reservedPublicCommunityIDs(in: personal, catalog: publicView.catalog))
    }
    private func supplementedIndexedPack(_ base: LocalDataPack?, with indexed: IndexedPublicCatalogSelection) -> LocalDataPack {
        let catalog: Catalog
        let addedOverlay: [Place]
        if reviewedOverlayAllowed, let reviewedOverlay {
            let delta = ReviewedBundleComposition.overlayDelta(
                reviewedOverlay,
                against: indexed.catalog,
                placeStore: indexed.placeStore,
                privatePlaces: base?.places ?? [],
                personalPlaces: personal.places
            )
            catalog = delta.catalog
            addedOverlay = delta.addedPlaces
        } else {
            catalog = indexed.catalog
            addedOverlay = []
        }
        indexedOverlayPlaces = addedOverlay
        indexedOverlayByCommunity = Dictionary(grouping: addedOverlay, by: \.communityID)
        indexedPlaceCache.removeAll(keepingCapacity: false)
        indexedPlaceCacheOrder.removeAll(keepingCapacity: false)
        let reserved = reservedPublicCommunityIDs(in: personal, catalog: catalog)
        let (mergedPack, policy) = PublicCatalogSupplement.applyingIndexed(
            catalog: catalog,
            paths: indexed.paths,
            to: base,
            reservingCommunityIDs: reserved,
            resolveReferencePlace: { id in indexed.placeStore.place(id: id) }
        )
        indexedPolicy = policy
        return mergedPack
    }
    private func applyPrivatePack(_ selected: PrivateDataPackSelection) {
        loadedBasePack = selected.pack
        if let indexed = indexedPublicCatalog {
            pack = supplementedIndexedPack(selected.pack, with: indexed)
        } else {
            pack = publicCatalogSupplement.map { supplementedPack(selected.pack, with: $0) } ?? selected.pack
        }
        packStatus = "Private map pack installed"
        rebuildCommunityCaches()
        rebuildPathCaches()
        rebuildPlaceIndex()
        rebuildApartmentPlan()
        if let selectedCommunityID, community(id: selectedCommunityID) == nil { self.selectedCommunityID = nil }
        packRevision &+= 1
    }
    @discardableResult
    func updatePersonal(_ change: (inout PersonalBackup) -> Void) -> Bool {
        do {
            guard !deliveryCompletionPending, !privatePackImportPending else { throw CoreError("A delivery is being saved. Try this change again in a moment.") }
            guard personalStorageWritable else {
                throw CoreError("Personal storage could not be decoded and is read-only. The original saved data is preserved. Recover that data before making changes or importing a backup.")
            }
            let previous = personal
            var candidate = previous; change(&candidate)
            let data = try candidate.data()
            _ = try PersonalBackup.read(data)
            try write("personal-v1", data)
            try context?.save()
            personal = candidate
            refreshPersonal(from: previous)
            return true
        } catch { context?.rollback(); errorMessage = error.localizedDescription; return false }
    }
    @discardableResult
    func save(_ place: Place) -> Bool { updatePersonal { records in
        records.places.removeAll { $0.id == place.id }; records.places.append(place)
    } }
    @discardableResult
    func save(_ path: PathSegment) -> Bool {
        let publicCommunities = (publicOwnershipView ?? publicCatalogSupplement)?.catalog.communities ?? indexedPublicCatalog?.catalog.communities ?? []
        let publicOnlyCommunity: Community?
        if let current = community(id: path.communityID),
           publicCommunities.contains(where: { $0.id == current.id }),
           loadedBasePack?.catalog.communities.contains(where: { $0.id == current.id }) != true {
            publicOnlyCommunity = current
        } else {
            publicOnlyCommunity = nil
        }
        return updatePersonal { records in
            records.paths.removeAll { $0.id == path.id }; records.paths.append(path)
            if let community = publicOnlyCommunity {
                let communityAddrKey = LocalSearch.addressKey(community.address)
                if !records.apartmentRules.contains(where: { $0.communityID == community.id ||
                    $0.id == communityAddrKey || LocalSearch.addressKey($0.address) == communityAddrKey }) {
                    // The explicit path save and its exact currently selected public
                    // street identity commit together. Startup never creates rules.
                    records.apartmentRules.append(ApartmentAddressRule(address: community.address, kind: .apartment,
                        name: community.name, communityID: community.id))
                }
            }
        }
    }
    func search(address: String, unit: String, building: String = "") -> [Place] {
        let candidates = cachedCommunitySearchIndex.matching(address)
        let searchablePlaces: [Place]
        if let indexed = indexedPublicCatalog, let policy = indexedPolicy {
            var communityIDs = Set(candidates.map(\.id))
            let parsed = cachedAddressResolver.resolve(address, unit: unit)
            let addrKey = LocalSearch.addressKey(parsed.address)
            var matchedByKey: [Place] = []
            if !addrKey.isEmpty {
                let rawByKey = indexed.placeStore.places(matchingAddressKeys: [addrKey])
                let filtered = PublicCatalogSupplement.filterIndexedPlaces(rawByKey, policy: policy, basePlaces: loadedBasePack?.places ?? [])
                matchedByKey = filtered
                for p in filtered { communityIDs.insert(p.communityID) }
            }
            var gathered: [Place] = []
            var seenIDs = Set<String>()
            // Query matched communities (capped at 40 so broad 1-letter queries never blow RAM).
            for cid in communityIDs.prefix(40) {
                for p in places(in: cid) where seenIDs.insert(p.id).inserted { gathered.append(p) }
            }
            for p in matchedByKey where seenIDs.insert(p.id).inserted { gathered.append(p) }
            for p in personal.places where seenIDs.insert(p.id).inserted { gathered.append(p) }
            for p in loadedBasePack?.places ?? [] where seenIDs.insert(p.id).inserted { gathered.append(p) }
            searchablePlaces = gathered
        } else {
            searchablePlaces = places
        }
        let found = FinderSearch.locations(address: address, unit: unit, building: building,
                                           places: searchablePlaces, communityIndex: cachedCommunitySearchIndex)
        selectedCommunityID = candidates.count == 1 ? candidates.first?.id : nil
        let resultCommunities = Set(found.map(\.communityID))
        if resultCommunities.count == 1 { selectedCommunityID = resultCommunities.first }
        return found
    }
    static let sampleManifestName = "Sample Las Vegas Route"
    var isShowingSampleRoute: Bool { personal.activeManifest?.name == Self.sampleManifestName }
    func loadSampleRoute() {
        let csv = """
        sequence,address,unit,notes
        1,7960 Rafael Rivera Way,1011,Building 1 · Ground floor
        2,7960 Rafael Rivera Way,1155,Building 14 · Near courtyard
        3,7960 Rafael Rivera Way,1255,Building 24 · North side
        4,8030 W Maule Ave,1127,Building A · Call box at gate
        5,8030 W Maule Ave,1106,Building B · Courtyard entrance
        6,8030 W Maule Ave,1072,Building D · South wing
        7,6111 S Buffalo Dr,1127,Building A1 · East entry
        8,6111 S Buffalo Dr,3127,Building A3 · Main walkway
        """
        do {
            let parsed = try RouteCSV.parse(csv, knownAddresses: knownApartmentAddresses)
            try importManifest(ManifestDocument(name: Self.sampleManifestName, result: parsed), autoLogToPayTracker: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    @discardableResult
    func clearSampleRoute() -> Bool {
        guard isShowingSampleRoute else { return false }
        return updatePersonal { backup in
            backup.stops = []
            backup.doorSelections = []
            backup.stopCorrections = []
            backup.miniRouteCompletions = []
            backup.activeManifest = nil
        }
    }
    func hasImportedManifest(_ id: String) throws -> Bool { try document("manifest-" + id) != nil }
    private func makeAutoPayRecord(for document: ManifestDocument, report: ManifestImportReport?, in candidate: PersonalBackup) -> DeliveryDayRecord? {
        guard document.name != Self.sampleManifestName, !candidate.stops.isEmpty else { return nil }
        let personalCommunityIDs = Set(candidate.places.map(\.communityID))
            .union(candidate.paths.map(\.communityID))
            .union(candidate.miniRouteCompletions.map(\.groupID))
            .union(apartmentPlan.groups.filter { $0.id.hasPrefix("personal-apartment-") }.map(\.id))
        let rules = PersonalCommunityDirectory.preservingRules(
            places: candidate.places,
            rules: candidate.apartmentRules,
            communities: cachedDirectoryIndex.communities
        )
        let plan = ApartmentRoutePlan.make(
            stops: candidate.stops,
            directory: cachedDirectoryIndex,
            rules: rules,
            corrections: candidate.stopCorrections,
            personalCommunityIDs: personalCommunityIDs
        )
        let record = DeliveryPayLog.makeRecord(
            fromStops: candidate.stops,
            manifestName: document.name,
            importReport: report,
            apartmentPlan: plan
        )
        return record.effectiveDeliveredStops > 0 ? record : nil
    }
    func importManifest(_ document: ManifestDocument, preserveDeliveredCompletion: Bool = false, report: ManifestImportReport? = nil, payRecord: DeliveryDayRecord? = nil, autoLogToPayTracker: Bool = true) throws {
        var candidate = try personal.replacingManifest(document, preserveDeliveredCompletion: preserveDeliveredCompletion, report: report)
        let resolvedPayRecord = payRecord ?? (autoLogToPayTracker ? makeAutoPayRecord(for: document, report: report, in: candidate) : nil)
        if let resolvedPayRecord, resolvedPayRecord.effectiveDeliveredStops > 0 {
            candidate.deliveryLog = DeliveryPayLog.upserting([resolvedPayRecord], into: candidate.deliveryLog)
        }
        try persistManifest(candidate)
    }
    @discardableResult
    func importSharedManifest(_ incoming: SharedManifest, filteredDocument: ManifestDocument? = nil, preserveDeliveredCompletion: Bool = false, report: ManifestImportReport? = nil, payRecord: DeliveryDayRecord? = nil, autoLogToPayTracker: Bool = true) throws -> Bool {
        try incoming.validate()
        if try hasImportedManifest(incoming.id) { return false }
        let targetDocument = filteredDocument ?? incoming.document
        var candidate = try personal.replacingManifest(targetDocument, discardingSharedThrough: incoming.createdAt, preserveDeliveredCompletion: preserveDeliveredCompletion, report: report)
        let resolvedPayRecord = payRecord ?? (autoLogToPayTracker ? makeAutoPayRecord(for: targetDocument, report: report, in: candidate) : nil)
        if let resolvedPayRecord, resolvedPayRecord.effectiveDeliveredStops > 0 {
            candidate.deliveryLog = DeliveryPayLog.upserting([resolvedPayRecord], into: candidate.deliveryLog)
        }
        try persistManifest(candidate, sharedID: incoming.id)
        return true
    }
    @discardableResult
    func logDeliveryDays(_ records: [DeliveryDayRecord], preserveManualFields: Bool = true) -> Bool {
        guard !records.isEmpty else { return false }
        return updatePersonal { backup in
            backup.deliveryLog = DeliveryPayLog.upserting(records, into: backup.deliveryLog, preserveManualFields: preserveManualFields)
        }
    }
    @discardableResult
    func saveDeliveryDay(_ record: DeliveryDayRecord, replacingDayKey oldKey: String? = nil) -> Bool {
        updatePersonal { backup in
            if let oldKey, oldKey != record.dayKey {
                backup.deliveryLog.removeAll { $0.dayKey == oldKey }
            }
            backup.deliveryLog = DeliveryPayLog.upserting([record], into: backup.deliveryLog, preserveManualFields: false)
            if var session = backup.activeShiftSession,
               session.dayKey == record.dayKey,
               let reviews = record.multiPackageReviews {
                for item in reviews {
                    _ = session.resolveMultiPackageReview(
                        id: item.id,
                        resolution: item.resolution,
                        paidStopCount: item.paidStopCount,
                        notes: item.notes
                    )
                }
                backup.activeShiftSession = session
            }
        }
    }
    @discardableResult
    func deleteDeliveryDay(dayKey: String) -> Bool {
        updatePersonal { backup in
            backup.deliveryLog.removeAll { $0.dayKey == dayKey }
        }
    }
    @discardableResult
    func updatePaySettings(_ settings: DeliveryPaySettings) -> Bool {
        updatePersonal { backup in
            backup.paySettings = settings
        }
    }
    enum ShiftPayLogSyncMode {
        case none
        case backgroundGPS
        case forceGPSRecord
    }
    func setActiveShiftSession(_ session: ShiftTrackingSession, persist: Bool, syncMode: ShiftPayLogSyncMode) {
        if persist && !deliveryCompletionPending && !privatePackImportPending {
            _ = updatePersonal { backup in
                backup.activeShiftSession = session
                switch syncMode {
                case .none:
                    break
                case .forceGPSRecord:
                    let stats = session.accounting
                    if stats.verifiedPaidStops > 0 || !session.nonApartmentMultiPackageReviews.isEmpty {
                        let record = session.toDeliveryDayRecord()
                        backup.deliveryLog = DeliveryPayLog.upserting([record], into: backup.deliveryLog, preserveManualFields: true)
                    }
                case .backgroundGPS:
                    let stats = session.accounting
                    if let idx = backup.deliveryLog.firstIndex(where: { $0.dayKey == session.dayKey }) {
                        let existing = backup.deliveryLog[idx]
                        if existing.countSource == .gpsVerified ||
                            (existing.countSource == .loaded && stats.gpsVerifiedStops > 0 && stats.verifiedPaidStops >= existing.deliveredStops) {
                            let record = session.toDeliveryDayRecord()
                            backup.deliveryLog = DeliveryPayLog.upserting([record], into: backup.deliveryLog, preserveManualFields: true)
                        } else if var reviews = backup.deliveryLog[idx].multiPackageReviews {
                            let sessionByID = Dictionary(session.nonApartmentMultiPackageReviews.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                            var changed = false
                            var paidDelta = 0
                            for rIdx in reviews.indices {
                                guard let src = sessionByID[reviews[rIdx].id] else { continue }
                                if src.gpsVerified && !reviews[rIdx].gpsVerified {
                                    reviews[rIdx].gpsVerified = true
                                    changed = true
                                }
                                if reviews[rIdx].gpsVerifiedAt == nil, let at = src.gpsVerifiedAt {
                                    reviews[rIdx].gpsVerifiedAt = at
                                    changed = true
                                }
                                if let dist = src.gpsDistanceM, (reviews[rIdx].gpsDistanceM == nil || dist < reviews[rIdx].gpsDistanceM!) {
                                    reviews[rIdx].gpsDistanceM = dist
                                    changed = true
                                }
                                if let dwell = src.gpsDwellSeconds, (reviews[rIdx].gpsDwellSeconds == nil || dwell > reviews[rIdx].gpsDwellSeconds!) {
                                    reviews[rIdx].gpsDwellSeconds = dwell
                                    changed = true
                                }
                                if let visits = src.gpsVisitCount, (reviews[rIdx].gpsVisitCount == nil || visits > reviews[rIdx].gpsVisitCount!) {
                                    reviews[rIdx].gpsVisitCount = visits
                                    changed = true
                                }
                                // Propagate background GPS separate-visit auto-detection or long-dwell hint cleanly.
                                if reviews[rIdx].resolution == .pendingReview && reviews[rIdx].detectionMethod != .driverConfirmed {
                                    if src.detectionMethod == .separateGPSVisits && src.resolution == .multiPaidStops {
                                        let oldPaid = reviews[rIdx].paidStopCount
                                        let newPaid = min(max(2, src.paidStopCount), reviews[rIdx].packageCount)
                                        reviews[rIdx].resolution = .multiPaidStops
                                        reviews[rIdx].paidStopCount = newPaid
                                        reviews[rIdx].detectionMethod = .separateGPSVisits
                                        reviews[rIdx].detectionReason = src.detectionReason
                                        paidDelta += (newPaid - oldPaid)
                                        changed = true
                                    } else if src.detectionMethod == .longDwellHint && reviews[rIdx].detectionMethod == nil {
                                        reviews[rIdx].detectionMethod = .longDwellHint
                                        reviews[rIdx].detectionReason = src.detectionReason
                                        changed = true
                                    }
                                }
                            }
                            if changed {
                                backup.deliveryLog[idx].multiPackageReviews = reviews
                                if paidDelta != 0 {
                                    backup.deliveryLog[idx].deliveredStops = max(0, backup.deliveryLog[idx].deliveredStops + paidDelta)
                                    backup.deliveryLog[idx].updatedAt = Date()
                                }
                            }
                        }
                    } else if stats.verifiedPaidStops > 0 {
                        let record = session.toDeliveryDayRecord()
                        backup.deliveryLog = DeliveryPayLog.upserting([record], into: backup.deliveryLog, preserveManualFields: true)
                    }
                }
            }
        } else {
            personal.activeShiftSession = session
        }
    }
    func applyShiftMultiPackageReview(
        session: ShiftTrackingSession,
        addressKey: String,
        resolution: MultiPackageResolution,
        paidStopCount: Int?,
        notes: String?
    ) {
        guard !deliveryCompletionPending && !privatePackImportPending else {
            personal.activeShiftSession = session
            return
        }
        _ = updatePersonal { backup in
            backup.activeShiftSession = session
            if let idx = backup.deliveryLog.firstIndex(where: { $0.dayKey == session.dayKey }) {
                if backup.deliveryLog[idx].countSource == .gpsVerified {
                    let record = session.toDeliveryDayRecord()
                    backup.deliveryLog = DeliveryPayLog.upserting([record], into: backup.deliveryLog, preserveManualFields: true)
                } else {
                    if backup.deliveryLog[idx].multiPackageReviews?.contains(where: { $0.id == addressKey }) == true {
                        backup.deliveryLog[idx].resolveMultiPackageReview(id: addressKey, resolution: resolution, paidStopCount: paidStopCount)
                        if let rIdx = backup.deliveryLog[idx].multiPackageReviews?.firstIndex(where: { $0.id == addressKey }) {
                            if let notes { backup.deliveryLog[idx].multiPackageReviews?[rIdx].notes = notes }
                            if let src = session.nonApartmentMultiPackageReviews.first(where: { $0.id == addressKey }) {
                                if src.gpsVerified { backup.deliveryLog[idx].multiPackageReviews?[rIdx].gpsVerified = true }
                                if backup.deliveryLog[idx].multiPackageReviews?[rIdx].gpsVerifiedAt == nil {
                                    backup.deliveryLog[idx].multiPackageReviews?[rIdx].gpsVerifiedAt = src.gpsVerifiedAt
                                }
                                if let dist = src.gpsDistanceM {
                                    backup.deliveryLog[idx].multiPackageReviews?[rIdx].gpsDistanceM = dist
                                }
                            }
                        }
                        backup.deliveryLog[idx].updatedAt = Date()
                    } else if let src = session.nonApartmentMultiPackageReviews.first(where: { $0.id == addressKey }) {
                        var list = backup.deliveryLog[idx].multiPackageReviews ?? []
                        list.append(src)
                        backup.deliveryLog[idx].multiPackageReviews = list
                        backup.deliveryLog[idx].updatedAt = Date()
                    }
                }
            } else {
                let record = session.toDeliveryDayRecord()
                backup.deliveryLog = DeliveryPayLog.upserting([record], into: backup.deliveryLog, preserveManualFields: true)
            }
        }
    }
    func applyShiftStopStatus(session: ShiftTrackingSession, oldStop: TrackedShiftStop, newStop: TrackedShiftStop) {
        guard !deliveryCompletionPending && !privatePackImportPending else {
            personal.activeShiftSession = session
            return
        }
        _ = updatePersonal { backup in
            backup.activeShiftSession = session
            if let idx = backup.deliveryLog.firstIndex(where: { $0.dayKey == session.dayKey }) {
                if backup.deliveryLog[idx].countSource == .gpsVerified {
                    let record = session.toDeliveryDayRecord()
                    backup.deliveryLog = DeliveryPayLog.upserting([record], into: backup.deliveryLog, preserveManualFields: true)
                } else {
                    let governedByReview = !newStop.isApartment &&
                        (backup.deliveryLog[idx].multiPackageReviews?.contains(where: { $0.id == newStop.addressKey }) ?? false)
                    if !governedByReview {
                        let wasCounted: Int
                        let nowCounted: Int
                        if backup.deliveryLog[idx].countSource == .delivered {
                            wasCounted = oldStop.isPaid ? oldStop.paidStopCount : 0
                            nowCounted = newStop.isPaid ? newStop.paidStopCount : 0
                        } else {
                            wasCounted = (oldStop.verification == .unpaidExcluded) ? 0 : max(1, oldStop.paidStopCount)
                            nowCounted = (newStop.verification == .unpaidExcluded) ? 0 : max(1, newStop.paidStopCount)
                        }
                        let delta = nowCounted - wasCounted
                        if delta != 0 {
                            backup.deliveryLog[idx].deliveredStops = max(0, backup.deliveryLog[idx].deliveredStops + delta)
                            backup.deliveryLog[idx].updatedAt = Date()
                        }
                    }
                }
            } else if session.accounting.verifiedPaidStops > 0 {
                let record = session.toDeliveryDayRecord()
                backup.deliveryLog = DeliveryPayLog.upserting([record], into: backup.deliveryLog, preserveManualFields: true)
            }
        }
    }
    @discardableResult
    func logSharedManifestToPayTracker(_ incoming: SharedManifest, records: [DeliveryDayRecord]) throws -> Bool {
        try incoming.validate()
        if try hasImportedManifest(incoming.id) { return false }
        guard !records.isEmpty else { throw CoreError("No delivered stops were found to log.") }
        var candidate = personal
        candidate.deliveryLog = DeliveryPayLog.upserting(records, into: candidate.deliveryLog)
        if let current = candidate.activeManifest {
            candidate.activeManifest = ActiveManifest(
                id: current.id,
                name: current.name,
                sharedThrough: max(current.sharedThrough, incoming.createdAt),
                orderWarning: current.orderWarning,
                orderingVersion: current.orderingVersion,
                importReport: current.importReport
            )
        }
        try persistManifest(candidate, sharedID: incoming.id)
        return true
    }
    private func persistManifest(_ candidate: PersonalBackup, sharedID: String? = nil) throws {
        guard !deliveryCompletionPending, !privatePackImportPending else { throw CoreError("A delivery is being saved. Import this manifest again in a moment.") }
        guard personalStorageWritable else { throw CoreError("Existing local data must be recovered before importing stops.") }
        let data = try candidate.data(); _ = try PersonalBackup.read(data)
        do {
            let previous = personal
            try write("personal-v1", data)
            if let sharedID { try write("manifest-" + sharedID, Data([1])) }
            try context?.save()
            personal = candidate
            selectedCommunityID = nil
            refreshPersonal(from: previous)
        } catch { context?.rollback(); throw error }
    }
    func importBackup(_ data: Data) throws {
        let incoming = try PersonalBackup.read(data)
        // Merge by ID: importing an older backup never removes unrelated newer records.
        let saved = updatePersonal { current in
            current.places = LocalSearch.merged(seed: current.places, overrides: incoming.places)
            var paths = Dictionary(current.paths.map { ($0.id,$0) }, uniquingKeysWith: { _,last in last })
            incoming.paths.forEach { paths[$0.id] = $0 }; current.paths = paths.values.sorted { $0.id < $1.id }
            var rules = Dictionary(current.apartmentRules.map { ($0.id,$0) }, uniquingKeysWith: { _,last in last })
            incoming.apartmentRules.forEach { rules[$0.id] = $0 }
            current.apartmentRules = rules.values.sorted { $0.id < $1.id }
            current.stops = incoming.stops
            current.doorSelections = incoming.doorSelections
            current.stopCorrections = incoming.stopCorrections
            current.miniRouteCompletions = []
            current.deliveryLog = DeliveryPayLog.merged(current: current.deliveryLog, incoming: incoming.deliveryLog)
            current.paySettings = incoming.paySettings
            // A backup restore also replaces the route; older queued shares must not revive it.
            current.activeManifest = ActiveManifest(name: "Restored backup",
                sharedThrough: max(current.activeManifest?.sharedThrough ?? .distantPast, .now),
                orderWarning: incoming.activeManifest?.orderWarning,
                orderingVersion: incoming.activeManifest?.orderingVersion,
                importReport: incoming.activeManifest?.importReport)
        }
        if !saved { throw CoreError(errorMessage ?? "Backup could not be saved.") }
    }
    private func rebuildCommunityCaches() {
        DeliveryPerformance.measure("Rebuild community index") {
            let resolvedCommunities = PersonalCommunityDirectory.applying(
                places: personal.places,
                rules: personal.apartmentRules,
                to: pack?.catalog.communities ?? []
            )
            cachedCommunities = resolvedCommunities
            let searchIndex = FinderSearch.CommunityIndex(communities: resolvedCommunities)
            cachedCommunitySearchIndex = searchIndex
            cachedCommunitiesByID = searchIndex.communitiesByID
            let dirIndex = ApartmentRoutePlan.DirectoryIndex(
                communities: resolvedCommunities,
                from: searchIndex
            )
            cachedDirectoryIndex = dirIndex
            let ruleAddresses = personal.apartmentRules.map(\.address) + personal.apartmentRules.compactMap(\.matchingAddress)
            let known = dirIndex.knownAddresses + ruleAddresses
            cachedKnownApartmentAddresses = known
            if ruleAddresses.isEmpty {
                cachedAddressResolver = dirIndex.baseResolver
            } else {
                cachedAddressResolver = DeliveryAddress.Resolver(knownAddresses: known)
            }
        }
    }
    private func rebuildPathCaches() {
        var records = Dictionary((pack?.paths ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for path in personal.paths { records[path.id] = path }
        let sorted = records.values.sorted { $0.id < $1.id }
        cachedPaths = sorted
        cachedPathsByCommunity = Dictionary(grouping: sorted, by: \.communityID)
    }
    private func rebuildPlaceIndex() {
        DeliveryPerformance.measure("Rebuild pin index") {
            let basePlaces = loadedBasePack?.places ?? []
            cachedBasePlacesByCommunity = Dictionary(grouping: basePlaces, by: \.communityID)
            cachedPersonalPlacesByCommunity = Dictionary(grouping: personal.places, by: \.communityID)
            cachedBasePlacesByID = Dictionary(basePlaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            cachedPersonalPlacesByID = Dictionary(personal.places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            cachedOverlayPlacesByID = Dictionary(indexedOverlayPlaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            cachedBaseUnitPositionCount = basePlaces.reduce(0) { $0 + ($1.kind == .unitPosition ? 1 : 0) }
            cachedOverlayUnitPositionCount = indexedOverlayPlaces.reduce(0) { $0 + ($1.kind == .unitPosition ? 1 : 0) }
            if indexedPublicCatalog != nil {
                mergedPlaces.removeAll(keepingCapacity: false)
                apartmentPlacesByCommunity.removeAll(keepingCapacity: false)
                indexedPlaceCache.removeAll(keepingCapacity: false)
                indexedPlaceCacheOrder.removeAll(keepingCapacity: false)
                let baseDoors = basePlaces.filter { $0.kind == .door && $0.verification == .fieldVerified }
                let personalDoors = personal.places.filter { $0.kind == .door && $0.verification == .fieldVerified }
                cachedVerifiedDoorCount = baseDoors.isEmpty
                    ? Set(personalDoors.map(\.id)).count
                    : LocalSearch.merged(seed: baseDoors, overrides: personalDoors).count
                cachedPackUnitPositionCount = 0
            } else {
                mergedPlaces = LocalSearch.merged(seed: pack?.places ?? [], overrides: personal.places)
                apartmentPlacesByCommunity = Dictionary(grouping: mergedPlaces, by: \.communityID)
                cachedPackUnitPositionCount = (pack?.places ?? []).reduce(0) { $0 + ($1.kind == .unitPosition ? 1 : 0) }
                cachedVerifiedDoorCount = mergedPlaces.reduce(0) { $0 + ($1.kind == .door && $1.verification == .fieldVerified ? 1 : 0) }
            }
            buildingAssociationsByCommunity = Dictionary(grouping: pack?.catalog.unitBuildingAssociations ?? [], by: \.communityID)
            floorReferencesByCommunity = Dictionary(grouping: pack?.catalog.unitFloorReferences ?? [], by: \.communityID)
            scopedApartmentPlaces.removeAll(); scopedBuildingAssociations.removeAll()
            cachedDoorMatches.removeAll()
        }
    }
    private func rebuildApartmentPlan() {
        let personalCommunityIDs = Set(personal.places.map(\.communityID))
            .union(personal.paths.map(\.communityID))
            .union(personal.miniRouteCompletions.map(\.groupID))
            .union(apartmentPlan.groups.filter { $0.id.hasPrefix("personal-apartment-") }.map(\.id))
        apartmentPlan = DeliveryPerformance.measure("Classify apartment stops") {
            let directory = cachedDirectoryIndex
            let rules = PersonalCommunityDirectory.preservingRules(places: personal.places,
                rules: personal.apartmentRules, communities: directory.communities)
            var plan = ApartmentRoutePlan.make(stops: personal.stops, directory: directory, rules: rules,
                                    corrections: personal.stopCorrections, personalCommunityIDs: personalCommunityIDs)
            // Fill missing community coordinates from mapped pin centroids (fixes 827 communities
            // whose catalog record omits lat/lon despite having 100-600+ mapped unit pins).
            // A sourced locker is its own map annotation. Keep it out of the
            // community centroid used for routing and automatic stop tracking.
            for i in plan.groups.indices where plan.groups[i].coordinate?.isValid != true {
                let g = plan.groups[i]
                let ids = [g.id, g.directoryCommunityID, g.legacyCommunityID].compactMap { $0 }
                if let indexed = indexedPublicCatalog {
                    if let centroid = ids.compactMap({ indexed.placeStore.communityCentroids[$0] }).first {
                        plan.groups[i].coordinate = centroid
                        continue
                    }
                } else {
                    let pts = ids.flatMap { apartmentPlacesByCommunity[$0] ?? [] }.filter { $0.coordinate.isValid }
                    if !pts.isEmpty {
                        let lat = pts.reduce(0.0) { $0 + $1.coordinate.latitude } / Double(pts.count)
                        let lon = pts.reduce(0.0) { $0 + $1.coordinate.longitude } / Double(pts.count)
                        plan.groups[i].coordinate = Coordinate(latitude: lat, longitude: lon)
                    }
                }
            }
            return plan
        }
        scopedApartmentPlaces.removeAll(); scopedBuildingAssociations.removeAll()
        cachedDoorMatches.removeAll()
    }
    private func refreshPersonal(from previous: PersonalBackup) {
        let sameDeliveries = previous.stops.count == personal.stops.count && zip(previous.stops, personal.stops).allSatisfy { old, new in
            var comparable = new; comparable.completed = old.completed
            return comparable == old
        }
        let placesChanged = previous.places != personal.places
        let pathsChanged = previous.paths != personal.paths
        let rulesChanged = previous.apartmentRules != personal.apartmentRules
        let completionsChanged = previous.miniRouteCompletions != personal.miniRouteCompletions
        let ownershipInputsUnchanged = !placesChanged && !pathsChanged && !rulesChanged && !completionsChanged &&
            (personal.miniRouteCompletions.isEmpty || sameDeliveries)
        let communityOwnershipChanged = ownershipInputsUnchanged
            ? false
            : (reservedPublicCommunityIDs(in: previous) != reservedPublicCommunityIDs(in: personal))
        if communityOwnershipChanged || placesChanged {
            if let indexed = indexedPublicCatalog {
                pack = supplementedIndexedPack(loadedBasePack, with: indexed)
                if communityOwnershipChanged { packRevision &+= 1 }
            } else if let publicCatalogSupplement {
                pack = supplementedPack(loadedBasePack, with: publicCatalogSupplement)
                if communityOwnershipChanged { packRevision &+= 1 }
            }
        }
        if communityOwnershipChanged || placesChanged || rulesChanged { rebuildCommunityCaches() }
        if communityOwnershipChanged || placesChanged || pathsChanged { rebuildPathCaches() }
        if placesChanged || communityOwnershipChanged { rebuildPlaceIndex() }
        let restoredLegacyScope = personal.miniRouteCompletions.contains { receipt in
            receipt.groupID.hasPrefix("personal-apartment-") && apartmentGroup(receipt.groupID) == nil
        }
        if !sameDeliveries || placesChanged || communityOwnershipChanged || pathsChanged || restoredLegacyScope ||
            rulesChanged || previous.stopCorrections != personal.stopCorrections {
            rebuildApartmentPlan()
        } else if previous.stops != personal.stops {
            apartmentPlan = apartmentPlan.updatingCompletion(from: personal.stops)
        }
        if previous.doorSelections != personal.doorSelections { cachedDoorMatches.removeAll() }
    }
    func apartmentGroup(_ id: String) -> ApartmentGroup? { apartmentGroupsByID[id] }
    func digitalLocker(groupID: String) -> DigitalLockerEvidence? {
        guard let group = apartmentGroup(groupID) else { return nil }
        let ids = Set([group.id, group.directoryCommunityID, group.legacyCommunityID].compactMap { $0 })
        let groupKey = LocalSearch.addressKey(group.address)
        var matched: Community?
        for id in ids {
            guard let community = cachedCommunitiesByID[id] else { continue }
            if community.matchingAddresses.contains(where: {
                let k1 = LocalSearch.addressKey($0)
                return k1 == groupKey || LocalSearch.sameStreetIgnoringDirectional(k1, groupKey)
            }) {
                if matched != nil { return nil }
                matched = community
            }
        }
        return matched?.digitalLocker
    }
    func buildingAreaReferences(groupID: String) -> [Place] {
        scopedPlaces(for: groupID).filter(\.isValidBuildingAreaReference)
    }
    private func scopedPlaces(for groupID: String) -> [Place] {
        if let existing = scopedApartmentPlaces[groupID] { return existing }
        let resolved: [Place]
        if indexedPublicCatalog != nil {
            if let group = apartmentGroup(groupID) {
                var slice: [String: [Place]] = [:]
                for cid in Set([group.id, group.legacyCommunityID, group.directoryCommunityID].compactMap { $0 }) {
                    slice[cid] = places(in: cid)
                }
                resolved = group.scopedPlaces(in: slice)
            } else {
                resolved = places(in: groupID)
            }
        } else {
            resolved = apartmentGroup(groupID)?.scopedPlaces(in: apartmentPlacesByCommunity) ?? apartmentPlacesByCommunity[groupID] ?? []
        }
        scopedApartmentPlaces[groupID] = resolved
        return resolved
    }
    func doorMatch(_ stop: DeliveryStop, groupID: String) -> ApartmentDoorMatch {
        var identity = stop; identity.completed = false
        let key = DoorMatchKey(groupID: groupID, stop: identity)
        if let found = cachedDoorMatches[key] { return found }
        let scoped = scopedPlaces(for: groupID)
        let associations: [UnitBuildingAssociation]
        if let found = scopedBuildingAssociations[groupID] { associations = found }
        else {
            associations = apartmentGroup(groupID)?.scopedBuildingAssociations(in: buildingAssociationsByCommunity) ?? buildingAssociationsByCommunity[groupID] ?? []
            scopedBuildingAssociations[groupID] = associations
        }
        let group = apartmentGroup(groupID)
        let projectionIDs = Set([group?.directoryCommunityID, group?.legacyCommunityID].compactMap { $0 })
        let streetKey = LocalSearch.addressKey(group?.address ?? stop.address)
        var floors = floorReferencesByCommunity[groupID] ?? []
        for sourceID in projectionIDs where sourceID != groupID {
            for reference in floorReferencesByCommunity[sourceID] ?? [] where LocalSearch.addressKey(reference.address) == streetKey {
                var projected = reference
                projected.communityID = groupID
                floors.append(projected)
            }
        }
        let matchingCommunityIDs = Set([groupID, group?.directoryCommunityID, group?.legacyCommunityID].compactMap { $0 })
        let communityAddresses = matchingCommunityIDs
            .compactMap { cachedCommunitiesByID[$0] }
            .flatMap(\.matchingAddresses)
        let match = ApartmentDoorMatch.resolve(stop: stop, communityID: groupID, places: scoped,
            selectedPlaceID: doorSelectionsByStopID[stop.id],
            buildingAssociations: associations, floorReferences: floors,
            communityAddresses: communityAddresses)
        cachedDoorMatches[key] = match
        return match
    }
    @discardableResult
    func classify(_ rule: ApartmentAddressRule) -> Bool {
        updatePersonal { backup in
            var saved = rule
            if saved.communityID == nil,
               let previous = backup.apartmentRules.last(where: { $0.id == rule.id }),
               previous.kind == .apartment || previous.communityID != nil {
                if let previousID = previous.communityID {
                    // Personal display context is not a published catalog owner.
                    // Keep its saved identity through repeated address corrections.
                    if pack?.catalog.communities.contains(where: { $0.id == previousID }) != true {
                        saved.communityID = previousID
                    }
                } else {
                    let prevKey = LocalSearch.addressKey(previous.address)
                    let personalID = "personal-apartment-" + prevKey
                    let previousMatches = cachedDirectoryIndex.catalogByAddressKey[prevKey] ?? []
                    if previousMatches.count != 1 || apartmentGroup(personalID) != nil {
                        // Preserve the ID used by existing pins before rules stored it.
                        saved.communityID = personalID
                    }
                }
            }
            backup.apartmentRules.removeAll { $0.id == rule.id }
            backup.apartmentRules.append(saved)
        }
    }
    @discardableResult
    func saveDoor(_ place: Place, forStop stopID: String, groupID: String) -> Bool {
        guard let group = apartmentGroup(groupID), let stop = group.stops.first(where: { $0.id == stopID }),
              place.communityID == groupID, place.kind == .door, place.verification == .fieldVerified,
              place.coordinate.isValid, !place.unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              LocalSearch.normalized(place.unit) == LocalSearch.normalized(stop.unit) else {
            errorMessage = "This delivery changed. Open it again before saving its door."; return false
        }
        return updatePersonal { backup in
            backup.places.removeAll { $0.id == place.id }; backup.places.append(place)
            backup.doorSelections.removeAll { $0.stopID == stopID }
            backup.doorSelections.append(StopDoorSelection(stopID: stopID, placeID: place.id))
        }
    }
    @discardableResult
    func setApartmentUnit(_ unit: String, stopID: String, groupID: String) -> Bool {
        guard let group = apartmentGroup(groupID), group.stops.contains(where: { $0.id == stopID }) else { return false }
        let cleaned = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { errorMessage = "Enter the apartment unit."; return false }
        return updatePersonal { backup in
            backup.stopCorrections.removeAll { $0.stopID == stopID }
            backup.stopCorrections.append(ApartmentStopCorrection(stopID: stopID, unit: cleaned))
            backup.doorSelections.removeAll { $0.stopID == stopID }
        }
    }
    @discardableResult
    func completeApartmentStop(_ stopID: String, groupID: String) -> Bool {
        guard apartmentGroup(groupID)?.stops.contains(where: { $0.id == stopID && !$0.completed }) == true,
              let index = personal.stops.firstIndex(where: { $0.id == stopID && !$0.completed }) else {
            errorMessage = "This delivery changed. Select it again in the current mini-route."; return false
        }
        return updatePersonal { backup in
            backup.stops[index].completed = true
            backup.removeMiniRouteUndo(forStop: stopID)
            _ = backup.activeShiftSession?.markPackageDelivered(stopID: stopID, delivered: true)
        }
    }
    func completeApartmentStop(_ stopID: String, groupID: String, manifestID: String?) async -> Bool {
        guard !deliveryCompletionPending, !privatePackImportPending else { return false }
        guard manifestID == personal.activeManifest?.id,
              apartmentGroup(groupID)?.stops.contains(where: { $0.id == stopID && !$0.completed }) == true,
              let index = personal.stops.firstIndex(where: { $0.id == stopID && !$0.completed }) else {
            errorMessage = "This delivery changed. Select it again in the current mini-route."; return false
        }
        var candidate = personal
        candidate.stops[index].completed = true
        candidate.removeMiniRouteUndo(forStop: stopID)
        _ = candidate.activeShiftSession?.markPackageDelivered(stopID: stopID, delivered: true)
        return await commitCompletion(candidate)
    }
    @discardableResult
    func addApartmentStop(_ addition: MiniRouteStopAddition) -> Bool {
        do {
            let candidate = try personal.addingApartmentStop(addition, plan: apartmentPlan)
            return updatePersonal { $0 = candidate }
        } catch { errorMessage = error.localizedDescription; return false }
    }
    func completeMiniRoute(_ scope: MiniRouteCompletionScope) async -> Bool {
        guard !deliveryCompletionPending, !privatePackImportPending else { return false }
        do {
            var candidate = try personal.completingMiniRoute(scope, plan: apartmentPlan)
            for stopID in scope.stopIDs {
                _ = candidate.activeShiftSession?.markPackageDelivered(stopID: stopID, delivered: true)
            }
            return await commitCompletion(candidate)
        }
        catch { errorMessage = error.localizedDescription; return false }
    }
    func undoMiniRoute(_ receiptID: String, groupID: String) async -> Bool {
        guard !deliveryCompletionPending, !privatePackImportPending else { return false }
        do { return await commitCompletion(try personal.undoingMiniRoute(receiptID, groupID: groupID, plan: apartmentPlan)) }
        catch { errorMessage = error.localizedDescription; return false }
    }
    func undoApartmentStop(_ stopID: String, groupID: String, manifestID: String?) async -> Bool {
        guard !deliveryCompletionPending, !privatePackImportPending else { return false }
        guard manifestID == personal.activeManifest?.id,
              apartmentGroup(groupID)?.stops.contains(where: { $0.id == stopID && $0.completed }) == true,
              let index = personal.stops.firstIndex(where: { $0.id == stopID }) else {
            errorMessage = "This delivery changed. Open the current mini-route again."; return false
        }
        var candidate = personal
        candidate.stops[index].completed = false
        candidate.removeMiniRouteUndo(forStop: stopID)
        _ = candidate.activeShiftSession?.markPackageDelivered(stopID: stopID, delivered: false)
        return await commitCompletion(candidate)
    }
    private func commitCompletion(_ candidate: PersonalBackup) async -> Bool {
        guard personalStorageWritable else {
            errorMessage = "Local storage must be recovered before completing deliveries. No progress was changed."; return false
        }
        guard !deliveryCompletionPending, !privatePackImportPending else { return false }
        deliveryCompletionPending = true
        defer { deliveryCompletionPending = false }
        let previous = personal
        do {
            try await completionTransaction.commit(previous: previous, candidate: candidate, publish: { value in
                let before = self.personal
                self.personal = value
                self.refreshPersonal(from: before)
                DeliveryPerformance.event("Delivery progress published")
            }, persist: { value in
                // Encode only the immutable Sendable snapshot away from the UI executor.
                // Stage no SwiftData changes until this work succeeds; the pending gate
                // protects the personal snapshot across this suspension.
                let data = try await Task.detached(priority: .userInitiated) {
                    let data = try DeliveryPerformance.measure("Encode delivery progress") { try value.data() }
                    _ = try DeliveryPerformance.measure("Validate delivery progress") { try PersonalBackup.read(data) }
                    return data
                }.value
                try DeliveryPerformance.measure("Save delivery progress") {
                    try self.write("personal-v1", data)
                    do { try self.context?.save() }
                    catch { self.context?.rollback(); throw error }
                }
                DeliveryPerformance.event("Delivery progress saved")
            })
            return true
        } catch {
            context?.rollback()
            errorMessage = "Delivery progress could not be saved. Previous progress was restored. \(error.localizedDescription)"
            DeliveryPerformance.event("Delivery progress restored after save failure")
            return false
        }
    }
    func consumeOnline(_ service: String, daily: Int, monthly: Int) throws {
        let key = "usage-\(service)"
        var ledger = try document(key).map { try JSONDecoder().decode(UsageLedger.self,from: $0.payload) } ?? UsageLedger()
        let formatter = DateFormatter(); formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/Los_Angeles"); formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: .now)
        try ledger.consume(day: day,month: String(day.prefix(7)),dailyLimit: daily,monthlyLimit: monthly)
        do { try write(key,JSONEncoder().encode(ledger)); try context?.save() }
        catch { context?.rollback(); throw error }
    }
    func sources(for place: Place) -> [EvidenceSource] {
        let needed = Set(place.sourceIDs)
        guard !needed.isEmpty else { return [] }
        return pack?.catalog.sources.filter { needed.contains($0.id) } ?? []
    }
}
