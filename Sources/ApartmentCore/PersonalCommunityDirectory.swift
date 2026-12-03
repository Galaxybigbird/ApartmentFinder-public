import Foundation

/// Local display/classification context only. This never enters a public pack or feed.
public enum PersonalCommunityDirectory {
    /// Preserve explicit saved ownership when a later directory uses another ID
    /// for the same street. Existing explicit classifications always win.
    public static func preservingRules(places: [Place], rules: [ApartmentAddressRule], communities: [Community]) -> [ApartmentAddressRule] {
        guard !places.isEmpty else { return rules }
        var result = rules
        var classified = Set(rules.flatMap { [$0.id, LocalSearch.addressKey($0.address)] })
        let communitiesByID = Dictionary(communities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var grouped: [String: [Place]] = [:]
        for place in places where !place.communityID.isEmpty {
            let key = LocalSearch.addressKey(place.address)
            if !key.isEmpty { grouped[key, default: []].append(place) }
        }
        for street in grouped.keys.sorted() {
            guard !classified.contains(street), let pins = grouped[street], let first = pins.first,
                  Set(pins.map(\.communityID)).count == 1 else { continue }
            if let community = communitiesByID[first.communityID],
               community.matchingAddresses.contains(where: { LocalSearch.addressKey($0) == street }) { continue }
            result.append(ApartmentAddressRule(address: first.address, kind: .apartment, communityID: first.communityID))
            classified.insert(street)
        }
        return result
    }
    public static func applying(places: [Place], rules: [ApartmentAddressRule], to directory: [Community]) -> [Community] {
        var addresses: [String: Set<String>] = [:]
        var names: [String: String] = [:]
        // Match route classification: both the original and corrected street use
        // the last explicit saved rule, ahead of ownership derived from a pin.
        let rulesByAddress = rules.isEmpty ? [:] : Dictionary(rules.flatMap { [($0.id, $0), (LocalSearch.addressKey($0.address), $0)] },
            uniquingKeysWith: { _, last in last })
        for place in places where !place.communityID.isEmpty {
            let key = LocalSearch.addressKey(place.address)
            guard !key.isEmpty else { continue }
            if let rule = rulesByAddress[key] {
                if rule.kind == .nonApartment { continue }
                if let selectedID = rule.communityID, !selectedID.isEmpty, selectedID != place.communityID { continue }
            }
            addresses[place.communityID, default: []].insert(place.address)
        }
        for rule in rules where rule.kind == .apartment {
            guard let id = rule.communityID, !id.isEmpty else { continue }
            let addrKey = LocalSearch.addressKey(rule.address)
            guard !addrKey.isEmpty else { continue }
            var effective = false
            if rulesByAddress[addrKey] == rule {
                addresses[id, default: []].insert(rule.address); effective = true
            }
            if let original = rule.matchingAddress, !LocalSearch.addressKey(original).isEmpty, rulesByAddress[rule.id] == rule {
                addresses[id, default: []].insert(original); effective = true
            }
            if effective, !rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { names[id] = rule.name }
        }
        // Fast path: when there are no personal street ownership claims, avoid building
        // ownerClaims and claimed dictionaries across all 2,400+ communities.
        if addresses.isEmpty {
            return directory.compactMap { original -> Community? in
                let available = original.matchingAddresses
                guard let address = available.first else { return nil }
                var community = original
                community.address = address
                if let aliases = community.deliveryAddresses {
                    let primaryKey = LocalSearch.addressKey(address)
                    community.deliveryAddresses = aliases.filter { LocalSearch.addressKey($0) != primaryKey }
                }
                return community
            }
        }
        let ownerClaims = Dictionary(grouping: addresses.flatMap { id, streets in
            streets.map { (LocalSearch.addressKey($0), id) }
        }, by: { $0.0 }).mapValues { Set($0.map { $0.1 }) }
        func claimedByAnotherOwner(_ streetKey: String, id: String) -> Bool {
            guard let owners = ownerClaims[streetKey], owners.count == 1 else { return false }
            return !owners.contains(id)
        }
        // Remove only conflicting streets. An existing unclaimed published alias
        // can retain the same directory identity and metadata in this local view.
        var result: [Community] = []
        result.reserveCapacity(directory.count + addresses.count)
        var resultIndexByID: [String: Int] = [:]
        resultIndexByID.reserveCapacity(directory.count + addresses.count)
        var claimed: [String: Set<String>] = [:]
        claimed.reserveCapacity(directory.count * 2)
        for original in directory {
            let available = original.matchingAddresses.filter { !claimedByAnotherOwner(LocalSearch.addressKey($0), id: original.id) }
            guard let address = available.first else { continue }
            var community = original
            community.address = address
            let primaryKey = LocalSearch.addressKey(address)
            if let aliases = community.deliveryAddresses {
                community.deliveryAddresses = aliases.filter {
                    let k = LocalSearch.addressKey($0)
                    return k != primaryKey && !claimedByAnotherOwner(k, id: community.id)
                }
            }
            let idx = result.count
            result.append(community)
            if resultIndexByID[community.id] == nil { resultIndexByID[community.id] = idx }
            claimed[primaryKey, default: []].insert(community.id)
            for alias in community.deliveryAddresses ?? [] {
                let k = LocalSearch.addressKey(alias)
                if !k.isEmpty { claimed[k, default: []].insert(community.id) }
            }
        }
        for id in addresses.keys.sorted() {
            let ownerAddresses = (addresses[id] ?? []).sorted().filter { address in
                // A newly published directory identity cannot silently acquire an
                // owner's old street under another community ID.
                (claimed[LocalSearch.addressKey(address)] ?? []).isSubset(of: [id])
            }
            guard let first = ownerAddresses.first else { continue }
            if let index = resultIndexByID[id] {
                var seen = Set(result[index].matchingAddresses.map { LocalSearch.addressKey($0) })
                let missing = ownerAddresses.filter { seen.insert(LocalSearch.addressKey($0)).inserted }
                if !missing.isEmpty { result[index].deliveryAddresses = (result[index].deliveryAddresses ?? []) + missing }
            } else {
                // No old public geometry or inferred postal scope is revived.
                resultIndexByID[id] = result.count
                result.append(Community(id: id, name: names[id] ?? first, address: first, zip: "",
                    deliveryAddresses: Array(ownerAddresses.dropFirst()), aliases: [], sourceIDs: [],
                    researchStatus: "Personal saved locations", gapNotes: ["Local personal-pin context; public property geography is unavailable."]))
            }
        }
        return result
    }
}
