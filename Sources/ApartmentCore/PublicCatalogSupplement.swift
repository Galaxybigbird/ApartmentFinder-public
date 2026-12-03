import Foundation

/// An additive, in-memory view of reviewed public bundle data. Neither private
/// generations nor personal backups are installed, migrated or rewritten here.
public enum PublicCatalogSupplement {
    // Only the immutable reviewed public bundle gets this measured budget.
    // User-selected imports and private generations keep DataPackPayload's limits.
    static func readCatalogFile(_ url: URL) throws -> Data {
        try DataPackPayload.boundedData(url, maximum: 3_000_000)
    }

    public static func read(from bundle: Bundle) throws -> LocalDataPack? {
        let catalog = bundle.url(forResource: "public-catalog", withExtension: "json")
        let points = bundle.url(forResource: "public-locations", withExtension: "geojson")
        let paths = bundle.url(forResource: "public-paths", withExtension: "geojson")
        guard catalog != nil || points != nil || paths != nil else { return nil }
        guard let catalog, let points, let paths else {
            throw CoreError("The bundled public catalog is incomplete.")
        }
        return try LocalDataPack.read(catalog: readCatalogFile(catalog),
                                      locations: DataPackPayload.readLocationsFile(points),
                                      paths: DataPackPayload.readPathsFile(paths))
    }

    /// Existing IDs, coordinates, community identities and paths always win.
    /// A missing community area may be filled by a same-street public reference.
    /// A conflicting provenance ID or physical-street identity is left out,
    /// rather than silently rebinding a public record to another source/property.
    /// Personal-only community IDs are reserved by the caller, without copying
    /// any personal records into this source catalog.
    public static func applying(_ supplement: LocalDataPack, to base: LocalDataPack?, reservingCommunityIDs: Set<String> = []) -> LocalDataPack {
        applyingCore(supplement, to: base, reservingCommunityIDs: reservingCommunityIDs, useLazyReferenceResolver: false).pack
    }

    private static func applyingCore(_ supplement: LocalDataPack, to base: LocalDataPack?,
                                     reservingCommunityIDs: Set<String> = [],
                                     useLazyReferenceResolver: Bool,
                                     resolveReferencePlace: (String) -> Place? = { _ in nil }) -> (pack: LocalDataPack, admittedAddressKeys: [String: Set<String>], usableSourceIDs: Set<String>) {
        var result = base ?? supplement
        if base == nil {
            result.catalog.communities = []; result.catalog.sources = []
            result.catalog.deliveryAreaExceptions = nil
            result.catalog.unitBuildingAssociations = nil
            result.catalog.unitFloorReferences = nil
            result.places = []; result.paths = []
        }
        var addressKeyCache: [String: String] = [:]
        addressKeyCache.reserveCapacity((result.catalog.communities.count + supplement.catalog.communities.count) * 2)
        func cachedAddressKey(_ raw: String) -> String {
            if let cached = addressKeyCache[raw] { return cached }
            let k = LocalSearch.addressKey(raw)
            addressKeyCache[raw] = k
            return k
        }
        func cachedMatchingAddressKeys(_ community: Community) -> [String] {
            let primary = cachedAddressKey(community.address)
            guard let aliases = community.deliveryAddresses, !aliases.isEmpty else {
                return primary.isEmpty ? [] : [primary]
            }
            var seen = Set<String>()
            var keys: [String] = []
            if !primary.isEmpty && seen.insert(primary).inserted { keys.append(primary) }
            for alias in aliases {
                let k = cachedAddressKey(alias)
                if !k.isEmpty && seen.insert(k).inserted { keys.append(k) }
            }
            return keys
        }
        var baseCommunityIndexByID: [String: Int] = [:]
        baseCommunityIndexByID.reserveCapacity(result.catalog.communities.count)
        for (idx, community) in result.catalog.communities.enumerated() {
            if baseCommunityIndexByID[community.id] == nil { baseCommunityIndexByID[community.id] = idx }
        }
        let baseSources = Dictionary(result.catalog.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let publicSources = Dictionary(supplement.catalog.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let publicSourceIDSet = Set(publicSources.keys)
        let conflictingSources: Set<String> = Set(supplement.catalog.sources.compactMap { source in
            guard let existing = baseSources[source.id], existing != source else { return nil }
            return source.id
        })
        let usableSourceIDs = publicSourceIDSet.subtracting(conflictingSources)
        func usableSources(_ ids: [String]) -> Bool {
            !ids.isEmpty && ids.allSatisfy(usableSourceIDs.contains)
        }
        var addressOwners: [String: Set<String>] = [:]
        addressOwners.reserveCapacity((result.catalog.communities.count + supplement.catalog.communities.count) * 2)
        for community in result.catalog.communities {
            for k in cachedMatchingAddressKeys(community) {
                addressOwners[k, default: []].insert(community.id)
            }
        }
        for community in supplement.catalog.communities {
            for k in cachedMatchingAddressKeys(community) {
                addressOwners[k, default: []].insert(community.id)
            }
        }
        let supplementScopeZIPSet = Set(supplement.catalog.scopeZIPs)
        var resultScopeZIPSet = Set(result.catalog.scopeZIPs)
        let exceptionsByCommunityID = Dictionary(
            (supplement.catalog.deliveryAreaExceptions ?? []).map { ($0.communityID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var admitted: [String: Community] = [:]
        admitted.reserveCapacity(supplement.catalog.communities.count)
        var admittedAddressKeys: [String: Set<String>] = [:]
        admittedAddressKeys.reserveCapacity(supplement.catalog.communities.count)
        var neededSources = Set<String>()
        for publishedCommunity in supplement.catalog.communities {
            var community = publishedCommunity
            let key = cachedAddressKey(community.address)
            guard !key.isEmpty, addressOwners[key]?.count == 1, usableSources(community.sourceIDs) else { continue }
            if let locker = community.digitalLocker,
               !locker.isValid(sourceIDs: publicSourceIDSet) || (!locker.allSourceIDs.isEmpty && !usableSources(locker.allSourceIDs)) {
                // Optional amenity provenance cannot suppress independent property mapping.
                community.digitalLocker = nil
            }
            if let existingIndex = baseCommunityIndexByID[community.id] {
                var existing = result.catalog.communities[existingIndex]
                guard cachedAddressKey(existing.address) == key else { continue }
                var changed = false
                // An imported/private value always wins. Only fill absent same-property evidence.
                if existing.digitalLocker == nil, let locker = community.digitalLocker,
                   locker.isValid(sourceIDs: publicSourceIDSet), usableSources(locker.allSourceIDs) || locker.allSourceIDs.isEmpty {
                    existing.digitalLocker = locker; changed = true
                    neededSources.formUnion(locker.allSourceIDs)
                }
                if existing.coordinate == nil, let area = community.coordinate, area.isValid {
                    // Project only an absent area and its provenance. The imported
                    // generation, owner coordinates, doors and identities stay intact.
                    existing.latitude = area.latitude; existing.longitude = area.longitude
                    changed = true
                }
                var streets = Set(cachedMatchingAddressKeys(existing))
                if let aliases = community.deliveryAddresses, !aliases.isEmpty {
                    for address in aliases {
                        let aliasKey = cachedAddressKey(address)
                        if addressOwners[aliasKey]?.count == 1, streets.insert(aliasKey).inserted {
                            existing.deliveryAddresses = (existing.deliveryAddresses ?? []) + [address]
                            changed = true
                        }
                    }
                }
                if changed {
                    for id in community.sourceIDs where !existing.sourceIDs.contains(id) { existing.sourceIDs.append(id) }
                    result.catalog.communities[existingIndex] = existing
                    neededSources.formUnion(community.sourceIDs)
                }
                admitted[community.id] = existing
                admittedAddressKeys[community.id] = streets
            } else {
                guard !reservingCommunityIDs.contains(community.id) else { continue }
                result.catalog.communities.append(community)
                admitted[community.id] = community
                admittedAddressKeys[community.id] = Set(cachedMatchingAddressKeys(community))
                neededSources.formUnion(community.sourceIDs)
                neededSources.formUnion(community.digitalLocker?.allSourceIDs ?? [])
                if supplementScopeZIPSet.contains(community.zip) && resultScopeZIPSet.insert(community.zip).inserted {
                    result.catalog.scopeZIPs.append(community.zip)
                }
                if let countyZIPs = community.countyZIPs {
                    for zip in countyZIPs where supplementScopeZIPSet.contains(zip) && resultScopeZIPSet.insert(zip).inserted {
                        result.catalog.scopeZIPs.append(zip)
                    }
                }
                if let exception = exceptionsByCommunityID[community.id] {
                    result.catalog.deliveryAreaExceptions = (result.catalog.deliveryAreaExceptions ?? []) + [exception]
                }
            }
        }
        if !supplement.places.isEmpty {
            var pointIDs = Set(result.places.map(\.id))
            let checkIdentities = !result.places.isEmpty
            let existingIdentities = checkIdentities ? Set(result.places.map(PinIdentity.init)) : []
            for point in supplement.places {
                guard let community = admitted[point.communityID], usableSources(point.sourceIDs),
                      !pointIDs.contains(point.id),
                      admittedAddressKeys[community.id]?.contains(cachedAddressKey(point.address)) == true,
                      (point.referenceAddresses ?? []).allSatisfy({ admittedAddressKeys[community.id]?.contains(cachedAddressKey($0)) == true }),
                      (!checkIdentities || !existingIdentities.contains(PinIdentity(point))) else { continue }
                result.places.append(point)
                pointIDs.insert(point.id)
                neededSources.formUnion(point.sourceIDs)
            }
        }
        // Only index places referenced by unitBuildingAssociations instead of copying all 355k+ places into two huge Dictionaries.
        let publicAssociations = supplement.catalog.unitBuildingAssociations ?? []
        if !publicAssociations.isEmpty {
            let neededReferenceIDs = Set(publicAssociations.compactMap(\.referencePlaceID))
            var placesByID: [String: Place] = [:]
            var publicPlacesByID: [String: Place] = [:]
            if !neededReferenceIDs.isEmpty {
                placesByID.reserveCapacity(neededReferenceIDs.count)
                publicPlacesByID.reserveCapacity(neededReferenceIDs.count)
                for place in result.places where neededReferenceIDs.contains(place.id) && placesByID[place.id] == nil {
                    placesByID[place.id] = place
                }
                if useLazyReferenceResolver {
                    for refID in neededReferenceIDs {
                        if let resolved = resolveReferencePlace(refID) {
                            publicPlacesByID[refID] = resolved
                        }
                    }
                } else {
                    for place in supplement.places where neededReferenceIDs.contains(place.id) && publicPlacesByID[place.id] == nil {
                        publicPlacesByID[place.id] = place
                    }
                }
            }
            func fastAssociationKey(_ a: UnitBuildingAssociation) -> String {
                a.communityID + "|" + cachedAddressKey(a.address) + "|" + LocalSearch.normalized(a.unit) + "|" + a.identifierKind.rawValue
            }
            var associations = result.catalog.unitBuildingAssociations ?? []
            var baseAssociationKeysByID: [String: String] = [:]
            baseAssociationKeysByID.reserveCapacity(associations.count)
            var associationIDs = Set<String>()
            associationIDs.reserveCapacity(associations.count + publicAssociations.count)
            var associationKeys = Set<String>()
            associationKeys.reserveCapacity(associations.count + publicAssociations.count)
            var indexesByKey: [String: [Int]] = [:]
            indexesByKey.reserveCapacity(associations.count)
            for (idx, existing) in associations.enumerated() {
                let k = fastAssociationKey(existing)
                if baseAssociationKeysByID[existing.id] == nil { baseAssociationKeysByID[existing.id] = k }
                associationIDs.insert(existing.id)
                associationKeys.insert(k)
                indexesByKey[k, default: []].append(idx)
            }
            var publicKeys: [String] = []
            publicKeys.reserveCapacity(publicAssociations.count)
            var publicKeyCounts: [String: Int] = [:]
            publicKeyCounts.reserveCapacity(publicAssociations.count)
            for a in publicAssociations {
                let k = fastAssociationKey(a)
                publicKeys.append(k)
                publicKeyCounts[k, default: 0] += 1
            }
            for i in publicAssociations.indices {
                let a = publicAssociations[i]
                let key = publicKeys[i]
                guard let community = admitted[a.communityID], usableSources(a.sourceIDs),
                      publicKeyCounts[key] == 1,
                      admittedAddressKeys[community.id]?.contains(cachedAddressKey(a.address)) == true else { continue }
                if let existingKey = baseAssociationKeysByID[a.id], existingKey != key { continue }
                if let referenceID = a.referencePlaceID {
                    guard let published = publicPlacesByID[referenceID],
                          usableSources(published.sourceIDs),
                          published.matchesBuildingAssociation(a) else { continue }
                    if let reference = placesByID[referenceID] {
                        guard reference.matchesBuildingAssociation(a),
                              reference.coordinate == published.coordinate, reference.referenceKind == published.referenceKind,
                              reference.estimatedHorizontalUncertaintyM == published.estimatedHorizontalUncertaintyM,
                              reference.mapLabelOccurrenceID == published.mapLabelOccurrenceID,
                              reference.referenceAddresses == published.referenceAddresses,
                              Set(reference.sourceIDs) == Set(published.sourceIDs) else { continue }
                    } else if !useLazyReferenceResolver {
                        continue
                    }
                }
                if let indexes = indexesByKey[key] {
                    guard indexes.count == 1, let index = indexes.first else { continue }
                    var existing = associations[index]
                    guard existing.building == a.building,
                          existing.referencePlaceID == nil || existing.referencePlaceID == a.referencePlaceID,
                          existing.mapFloor == nil || existing.mapFloor == a.mapFloor,
                          existing.sourceUnitID == nil || existing.sourceUnitID == a.sourceUnitID,
                          existing.historicalLegalAlias == nil || existing.historicalLegalAlias == a.historicalLegalAlias,
                          existing.historicalFloor == nil || existing.historicalFloor == a.historicalFloor else { continue }
                    // Missing reviewed metadata is projected in memory only. An
                    // existing value, identity, source or stored generation wins.
                    let before = existing
                    if existing.referencePlaceID == nil { existing.referencePlaceID = a.referencePlaceID }
                    if existing.mapFloor == nil { existing.mapFloor = a.mapFloor }
                    if existing.sourceUnitID == nil { existing.sourceUnitID = a.sourceUnitID }
                    if existing.historicalLegalAlias == nil { existing.historicalLegalAlias = a.historicalLegalAlias }
                    if existing.historicalFloor == nil { existing.historicalFloor = a.historicalFloor }
                    if existing != before {
                        for id in a.sourceIDs where !existing.sourceIDs.contains(id) { existing.sourceIDs.append(id) }
                        associations[index] = existing; neededSources.formUnion(a.sourceIDs)
                    }
                    continue
                }
                guard !associationIDs.contains(a.id), !associationKeys.contains(key) else { continue }
                associations.append(a); associationIDs.insert(a.id); associationKeys.insert(key)
                neededSources.formUnion(a.sourceIDs)
            }
            if !associations.isEmpty { result.catalog.unitBuildingAssociations = associations }
        }
        let publicFloorReferences = supplement.catalog.unitFloorReferences ?? []
        if !publicFloorReferences.isEmpty {
            var floorReferences = result.catalog.unitFloorReferences ?? []
            var floorIDs = Set(floorReferences.map(\.id))
            func floorKey(_ r: UnitFloorReference) -> String {
                r.communityID + "|" + cachedAddressKey(r.address) + "|" + LocalSearch.normalized(r.unit)
            }
            var floorKeys = Set(floorReferences.map(floorKey))
            for reference in publicFloorReferences {
                let key = floorKey(reference)
                guard let community = admitted[reference.communityID], usableSources(reference.sourceIDs),
                      !floorIDs.contains(reference.id), !floorKeys.contains(key),
                      admittedAddressKeys[community.id]?.contains(cachedAddressKey(reference.address)) == true else { continue }
                floorReferences.append(reference); floorIDs.insert(reference.id); floorKeys.insert(key)
                neededSources.formUnion(reference.sourceIDs)
            }
            if !floorReferences.isEmpty { result.catalog.unitFloorReferences = floorReferences }
        }
        if !supplement.paths.isEmpty {
            var pathIDs = Set(result.paths.map(\.id))
            for path in supplement.paths {
                guard admitted[path.communityID] != nil, !path.confirmed, !pathIDs.contains(path.id), usableSources(path.sourceIDs) else { continue }
                result.paths.append(path); pathIDs.insert(path.id)
                neededSources.formUnion(path.sourceIDs)
            }
        }
        for source in supplement.catalog.sources where neededSources.contains(source.id) && baseSources[source.id] == nil {
            result.catalog.sources.append(source)
        }
        return (result, admittedAddressKeys, usableSourceIDs)
    }

    /// Lightweight metadata-only supplement for SQLite-indexed public catalogs.
    /// Merges communities, associations, floor references, paths, and sources without
    /// duplicating 355k+ places into Swift memory; returns the admission policy for lazy per-community reads.
    public struct IndexedPolicy: Sendable {
        public let admittedAddressKeys: [String: Set<String>]
        public let usableSourceIDs: Set<String>
    }

    public static func applyingIndexed(catalog: Catalog, paths: [PathSegment], to base: LocalDataPack?,
                                       reservingCommunityIDs: Set<String> = [],
                                       resolveReferencePlace: (String) -> Place? = { _ in nil }) -> (pack: LocalDataPack, policy: IndexedPolicy) {
        let emptyPlacesPack = LocalDataPack(catalog: catalog, places: [], paths: paths)
        var (result, admittedAddressKeys, usableSourceIDs) = applyingCore(
            emptyPlacesPack,
            to: base,
            reservingCommunityIDs: reservingCommunityIDs,
            useLazyReferenceResolver: true,
            resolveReferencePlace: resolveReferencePlace
        )
        // Preserve any sources needed by lazy public places (since emptyPlacesPack had 0 places).
        let existingSourceIDs = Set(result.catalog.sources.map(\.id))
        for source in catalog.sources where usableSourceIDs.contains(source.id) && !existingSourceIDs.contains(source.id) {
            result.catalog.sources.append(source)
        }
        return (result, IndexedPolicy(admittedAddressKeys: admittedAddressKeys, usableSourceIDs: usableSourceIDs))
    }

    public static func filterIndexedPlaces(_ places: [Place], policy: IndexedPolicy, basePlaces: [Place]) -> [Place] {
        guard !places.isEmpty else { return [] }
        var seenIDs = Set<String>()
        seenIDs.reserveCapacity(basePlaces.count + places.count)
        for p in basePlaces { seenIDs.insert(p.id) }
        let checkIdentities = !basePlaces.isEmpty
        let baseIdentities = checkIdentities ? Set(basePlaces.map(PinIdentity.init)) : []
        var addressKeyCache: [String: String] = [:]
        func cachedAddressKey(_ raw: String) -> String {
            if let cached = addressKeyCache[raw] { return cached }
            let key = LocalSearch.addressKey(raw)
            addressKeyCache[raw] = key
            return key
        }
        var out: [Place] = []
        out.reserveCapacity(places.count)
        for point in places {
            guard let allowed = policy.admittedAddressKeys[point.communityID],
                  !point.sourceIDs.isEmpty, point.sourceIDs.allSatisfy(policy.usableSourceIDs.contains),
                  !seenIDs.contains(point.id),
                  allowed.contains(cachedAddressKey(point.address)),
                  (point.referenceAddresses ?? []).allSatisfy({ allowed.contains(cachedAddressKey($0)) }),
                  (!checkIdentities || !baseIdentities.contains(PinIdentity(point))) else { continue }
            seenIDs.insert(point.id)
            out.append(point)
        }
        return out
    }

    private struct PinIdentity: Hashable {
        let communityID: String
        let address: String
        let building: String
        let unit: String
        let floor: String
        let kind: LocationKind
        let operatorAreaOccurrence: String?
        init(_ point: Place) {
            communityID = point.communityID; address = LocalSearch.addressKey(point.address)
            building = LocalSearch.normalized(point.building); unit = LocalSearch.normalized(point.unit)
            floor = LocalSearch.normalized(point.floor); kind = point.kind
            operatorAreaOccurrence = point.referenceKind == .operatorMapBuildingArea ? (point.mapLabelOccurrenceID ?? point.id) : nil
        }
    }
}
