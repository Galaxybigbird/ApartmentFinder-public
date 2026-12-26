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
        // The first valid, unclaimed street becomes the display address.
        // Normalize each address just once, even for sites with hundreds of aliases.
        let hasClaims = !addresses.isEmpty
        let ownerClaims = Dictionary(grouping: addresses.flatMap { id, streets in
            streets.map { (LocalSearch.addressKey($0), id) }
        }, by: { $0.0 }).mapValues { Set($0.map { $0.1 }) }
        func claimedByAnotherOwner(_ key: String, id: String) -> Bool {
            guard hasClaims, let owners = ownerClaims[key], owners.count == 1 else { return false }
            return !owners.contains(id)
        }
        var result: [Community] = []
        result.reserveCapacity(directory.count + addresses.count)
        var resultIndexByID: [String: Int] = [:]
        var claimed: [String: Set<String>] = [:]
        if hasClaims {
            resultIndexByID.reserveCapacity(directory.count)
            claimed.reserveCapacity(ownerClaims.count)
        }
        for original in directory {
            var community = original
            var primaryKey = LocalSearch.addressKey(original.address)
            if claimedByAnotherOwner(primaryKey, id: original.id) { primaryKey = "" }
            if let aliases = original.deliveryAddresses {
                var retained: [String] = []
                retained.reserveCapacity(aliases.count)
                for alias in aliases {
                    let key = LocalSearch.addressKey(alias)
                    guard !claimedByAnotherOwner(key, id: original.id) else { continue }
                    if !key.isEmpty {
                        if primaryKey.isEmpty {
                            community.address = alias
                            primaryKey = key
                        }
                        if key == primaryKey { continue }
                        // Only streets requested by a saved pin or rule can
                        // influence the ownership check below.
                        if hasClaims && ownerClaims[key] != nil {
                            claimed[key, default: []].insert(original.id)
                        }
                    }
                    retained.append(alias)
                }
                community.deliveryAddresses = retained
            }
            guard !primaryKey.isEmpty else { continue }
            if hasClaims {
                if resultIndexByID[original.id] == nil { resultIndexByID[original.id] = result.count }
                if ownerClaims[primaryKey] != nil { claimed[primaryKey, default: []].insert(original.id) }
            }
            result.append(community)
        }
        guard hasClaims else { return result }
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
