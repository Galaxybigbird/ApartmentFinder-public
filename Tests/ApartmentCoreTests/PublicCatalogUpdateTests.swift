import XCTest
@testable import ApartmentCore
#if canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class PublicCatalogUpdateTests: XCTestCase {
    private var temporary: URL!
    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: temporary) }

    private func files(version: String = "fictional-1", address: String = "100 Fictional Rd") throws -> [String: Data] {
        let source = EvidenceSource(id: "fictional-source", title: "Invented public source", url: "https://example.invalid/map", retrievedAt: "2026-10-22")
        let community = Community(id: "fictional", name: "Fictional", address: address, zip: "89123", deliveryAddresses: ["200 Fictional Rd"], aliases: [], sourceIDs: [source.id], researchStatus: "source reference", gapNotes: [])
        let catalog = Catalog(schemaVersion: 1, packVersion: version, generatedAt: "2026-10-22", scopeZIPs: ["89123"], sources: [source], communities: [community], coverage: .init(inventoryComplete: false, notes: []))
        let properties: [String: Any] = ["communityID": "fictional", "address": address, "building": "A", "unit": "001", "floor": "", "kind": "unitPosition", "verification": "sourceMapped", "sourceIDs": [source.id], "notes": "Invented public map position; not a door"]
        let point: [String: Any] = ["type": "Feature", "id": "fictional-point", "geometry": ["type": "Point", "coordinates": [0, 0]], "properties": properties]
        func collection(_ features: [[String: Any]]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "schemaVersion": 1, "packVersion": version, "features": features], options: [.sortedKeys])
        }
        return ["public-catalog.json": try JSONEncoder().encode(catalog), "public-locations.geojson": try collection([point]), "public-paths.geojson": try collection([])]
    }
    private func manifest(_ files: [String: Data], revision: String = "revision-1", sequence: Int64 = 1, version: String = "fictional-1") throws -> Data {
        #if !canImport(CryptoKit)
        throw XCTSkip("Public cache integrity requires the supported Apple CryptoKit runtime")
        #else
        let descriptors = try files.mapValues { ["bytes": $0.count, "sha256": try PublicCatalogUpdateIntegrity.digest($0)] as [String: Any] }
        return try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "revision": revision, "sequence": sequence, "packVersion": version, "files": descriptors], options: [.sortedKeys])
        #endif
    }
    private func payload(revision: String = "revision-1", sequence: Int64 = 1, version: String = "fictional-1") throws -> PublicCatalogUpdatePayload {
        let raw = try files(version: version)
        return try PublicCatalogUpdatePayload(manifestData: manifest(raw, revision: revision, sequence: sequence, version: version), files: raw)
    }
    private func mutate(_ data: Data, _ body: (inout [String: Any]) -> Void) throws -> Data {
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]); body(&value)
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
    private var store: PublicCatalogUpdateStore { PublicCatalogUpdateStore(directory: temporary.appendingPathComponent("public", isDirectory: true)) }
    private func selectionJSON() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.directory.appendingPathComponent("selection.json"))) as? [String: Any])
    }
    private func activeDirectory() throws -> URL {
        let active = try XCTUnwrap(selectionJSON()["active"] as? [String: Any])
        return store.directory.appendingPathComponent("generations").appendingPathComponent(try XCTUnwrap(active["generation"] as? String))
    }

    func testManifestRejectsUnknownFieldsUnsafeRevisionAndUnsupportedSchema() throws {
        let data = try manifest(files())
        for revision in ["../escape", "a/b", "a%2Fb", "https://example.invalid", "", String(repeating: "a", count: 81)] {
            XCTAssertThrowsError(try PublicCatalogUpdateManifest.read(mutate(data) { $0["revision"] = revision }))
        }
        XCTAssertThrowsError(try PublicCatalogUpdateManifest.read(mutate(data) { $0["schemaVersion"] = 2 }))
        XCTAssertThrowsError(try PublicCatalogUpdateManifest.read(mutate(data) { $0["url"] = "https://example.invalid" }))
        XCTAssertThrowsError(try PublicCatalogUpdateManifest.read(mutate(data) { $0["sequence"] = true }))
        XCTAssertThrowsError(try PublicCatalogUpdateManifest.read(mutate(data) { $0["sequence"] = 0 }))
        XCTAssertThrowsError(try PublicCatalogUpdateManifest.read(Data(repeating: 32, count: 16_385)))
    }

    func testPayloadRejectsHashesLengthsExtraFilesAndInvalidJoinedGeometry() throws {
        let good = try files(), header = try manifest(good)
        var changed = good; changed["public-locations.geojson"]!.append(32)
        XCTAssertThrowsError(try PublicCatalogUpdatePayload(manifestData: header, files: changed))
        changed = good; changed["owner-backup.json"] = Data("{}".utf8)
        XCTAssertThrowsError(try PublicCatalogUpdatePayload(manifestData: header, files: changed))
        for modification in ["duplicate", "unknown-community", "wrong-street", "invalid-coordinate"] {
            changed = good
            changed["public-locations.geojson"] = try mutate(good["public-locations.geojson"]!) { root in
                var features = root["features"] as! [[String: Any]]
                if modification == "duplicate" { features.append(features[0]) }
                else if modification == "unknown-community" {
                    var properties = features[0]["properties"] as! [String: Any]; properties["communityID"] = "missing"; features[0]["properties"] = properties
                } else if modification == "wrong-street" {
                    var properties = features[0]["properties"] as! [String: Any]; properties["address"] = "999 Other Fictional Rd"; features[0]["properties"] = properties
                } else { features[0]["geometry"] = ["type": "Point", "coordinates": [0, 190]] }
                root["features"] = features
            }
            XCTAssertThrowsError(try PublicCatalogUpdatePayload(manifestData: manifest(changed), files: changed), modification)
        }
    }

    func testCorrectlyHashedPrivateFieldsAndRemoteCheckedDoorClaimsAreRejected() throws {
        let good = try files()
        for field in ["approachID", "graphNodeID", "recipient", "gateCode", "ownerNotes", "unknownField"] {
            var changed = good
            changed["public-locations.geojson"] = try mutate(good["public-locations.geojson"]!) { root in
                var features = root["features"] as! [[String: Any]], properties = features[0]["properties"] as! [String: Any]
                properties[field] = "synthetic private value"; features[0]["properties"] = properties; root["features"] = features
            }
            XCTAssertThrowsError(try PublicCatalogUpdatePayload(manifestData: manifest(changed), files: changed), field)
        }
        let checked = good
        var checkedMut = checked
        checkedMut["public-locations.geojson"] = try mutate(good["public-locations.geojson"]!) { root in
            var features = root["features"] as! [[String: Any]], properties = features[0]["properties"] as! [String: Any]
            properties["verification"] = "fieldVerified"; properties["kind"] = "door"; features[0]["properties"] = properties; root["features"] = features
        }
        XCTAssertThrowsError(try PublicCatalogUpdatePayload(manifestData: manifest(checkedMut), files: checkedMut))
        // Streaming admission must also reject null-valued private fields and non-boolean entranceSideEstimate flags.
        var nullPrivate = good
        nullPrivate["public-locations.geojson"] = try mutate(good["public-locations.geojson"]!) { root in
            var features = root["features"] as! [[String: Any]], properties = features[0]["properties"] as! [String: Any]
            properties["gateCode"] = NSNull(); features[0]["properties"] = properties; root["features"] = features
        }
        XCTAssertThrowsError(try PublicCatalogUpdatePayload(manifestData: manifest(nullPrivate), files: nullPrivate))
        var badEstimate = good
        badEstimate["public-locations.geojson"] = try mutate(good["public-locations.geojson"]!) { root in
            var features = root["features"] as! [[String: Any]], properties = features[0]["properties"] as! [String: Any]
            properties["verification"] = "estimated"
            properties["identityUncertain"] = true
            properties["entranceSideEstimate"] = [
                "frontage": [["latitude": 0.0, "longitude": 0.0], ["latitude": 0.0, "longitude": 0.0001]],
                "workingAllowanceMeters": 6,
                "uncertaintyCalibrated": 0,
                "doorCoordinatesVerified": false,
                "entranceCoordinatesVerified": false,
                "physicalSignageVerified": false,
                "dwellingFloorEvidence": "unknown",
                "entryLevelDescription": "Wall",
                "sharedUnits": [],
                "evidenceNotes": "Synthetic"
            ] as [String: Any]
            features[0]["properties"] = properties; root["features"] = features
        }
        XCTAssertThrowsError(try PublicCatalogUpdatePayload(manifestData: manifest(badEstimate), files: badEstimate))
    }

    func testPublicThreeMegabyteCatalogBudgetDoesNotExpandPrivateImportBudget() throws {
        var raw = try files()
        raw["public-catalog.json"] = try mutate(raw["public-catalog.json"]!) { $0["coverage"] = ["inventoryComplete": false, "notes": [String(repeating: "x", count: 2_010_000)]] }
        XCTAssertGreaterThan(raw["public-catalog.json"]!.count, 2_000_000)
        _ = try PublicCatalogUpdatePayload(manifestData: manifest(raw), files: raw)
        XCTAssertThrowsError(try DataPackPayload(catalog: raw["public-catalog.json"]!, locations: raw["public-locations.geojson"]!, paths: raw["public-paths.geojson"]!))
    }

    func testInitialInstallReopenKnownIndexAndExactDuplicateAreConsistent() throws {
        XCTAssertNil(try store.load())
        let first = try payload(), installed = try store.install(first)
        XCTAssertEqual(installed.manifest.revision, "revision-1"); XCTAssertFalse(installed.recoveredPrevious)
        XCTAssertFalse(installed.canRollback)
        XCTAssertEqual(try store.knownAddresses(), ["100 Fictional Rd", "200 Fictional Rd"])
        let before = try Data(contentsOf: store.directory.appendingPathComponent("selection.json"))
        XCTAssertFalse(try store.shouldInstall(first.manifest))
        _ = try store.install(first)
        XCTAssertEqual(try Data(contentsOf: store.directory.appendingPathComponent("selection.json")), before)
        XCTAssertEqual(try store.load()?.pack.places, installed.pack.places)
    }

    func testRevisionAndSequenceReuseOrReplayCannotReplaceActiveData() throws {
        let first = try payload(sequence: 10); _ = try store.install(first)
        for candidate in [try payload(revision: "older", sequence: 9), try payload(revision: "same-sequence", sequence: 10), try payload(revision: "revision-1", sequence: 11)] {
            XCTAssertThrowsError(try store.shouldInstall(candidate.manifest))
            XCTAssertThrowsError(try store.install(candidate))
        }
        XCTAssertEqual(try store.load()?.manifest.sequence, 10)
    }

    func testFailedActivationLeavesPointerAndPriorGenerationUntouchedAndCleansStaging() throws {
        _ = try store.install(payload())
        let before = try Data(contentsOf: store.directory.appendingPathComponent("selection.json"))
        XCTAssertThrowsError(try store.install(payload(revision: "revision-2", sequence: 2), beforeActivation: { throw CoreError("Injected pre-activation failure") }))
        XCTAssertEqual(try Data(contentsOf: store.directory.appendingPathComponent("selection.json")), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.appendingPathComponent("generations").path).count, 1)
    }

    func testCancellationAfterStagingDoesNotActivateOrDeleteCurrentData() async throws {
        _ = try store.install(payload())
        let ready = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0)
        let cache = store, candidate = try payload(revision: "revision-2", sequence: 2)
        let worker = Task.detached {
            try cache.install(candidate, beforeActivation: {
                ready.signal()
                guard proceed.wait(timeout: .now() + 5) == .success else { throw CoreError("Cancellation fixture timed out") }
            })
        }
        guard ready.wait(timeout: .now() + 5) == .success else { proceed.signal(); worker.cancel(); return XCTFail("The real generation never reached staging") }
        worker.cancel(); proceed.signal()
        do { _ = try await worker.value; XCTFail("Cancellation activated the staged catalog") } catch is CancellationError { }
        XCTAssertEqual(try store.load()?.manifest.sequence, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.appendingPathComponent("generations").path).count, 1)
    }

    func testPruningRetainsOnlySelectedOwnedGenerationsAndLeavesForeignFoldersAlone() throws {
        _ = try store.install(payload(revision: "one", sequence: 1))
        let foreignID = UUID().uuidString
        let foreign = store.directory.appendingPathComponent("generations").appendingPathComponent(foreignID)
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        try Data("leave me".utf8).write(to: foreign.appendingPathComponent("foreign.txt"))
        _ = try store.install(payload(revision: "two", sequence: 2))
        _ = try store.install(payload(revision: "three", sequence: 3))
        XCTAssertEqual(try Data(contentsOf: foreign.appendingPathComponent("foreign.txt")), Data("leave me".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.appendingPathComponent("generations").path).count, 3)
        XCTAssertEqual(try store.load()?.manifest.sequence, 3)
        XCTAssertEqual(try store.rollback().manifest.sequence, 2)
    }

    func testCorruptCurrentFallsBackToPreviousWithoutLoweringReplayHighWater() throws {
        _ = try store.install(payload(revision: "ten", sequence: 10)); _ = try store.install(payload(revision: "twenty", sequence: 20))
        try Data("corrupt".utf8).write(to: activeDirectory().appendingPathComponent("public-locations.geojson"))
        let recovered = try XCTUnwrap(store.load())
        XCTAssertEqual(recovered.manifest.sequence, 10); XCTAssertTrue(recovered.recoveredPrevious)
        XCTAssertThrowsError(try store.shouldInstall(payload(revision: "fifteen", sequence: 15).manifest))
        XCTAssertEqual(try store.knownAddresses(), ["100 Fictional Rd", "200 Fictional Rd"])
    }

    func testExactAcceptedManifestRepairsCorruptActiveWithoutAdmittingChangedContentOrReplay() throws {
        let one = try payload(revision: "one", sequence: 1), two = try payload(revision: "two", sequence: 2)
        _ = try store.install(one); _ = try store.install(two)
        let corruptID = try activeDirectory().lastPathComponent
        try Data("corrupt".utf8).write(to: activeDirectory().appendingPathComponent("public-locations.geojson"))
        XCTAssertEqual(try store.load()?.manifest.revision, "one")
        XCTAssertTrue(try store.shouldInstall(two.manifest))
        var changed = try files(address: "300 Fictional Rd")
        let changedHeader = try manifest(changed, revision: "two", sequence: 2)
        XCTAssertThrowsError(try store.shouldInstall(PublicCatalogUpdateManifest.read(changedHeader)))
        XCTAssertThrowsError(try store.install(PublicCatalogUpdatePayload(manifestData: changedHeader, files: changed)))
        let repaired = try store.install(two)
        XCTAssertEqual(repaired.manifest.revision, "two"); XCTAssertFalse(repaired.recoveredPrevious); XCTAssertTrue(repaired.canRollback)
        XCTAssertNotEqual(try activeDirectory().lastPathComponent, corruptID)
        XCTAssertFalse(try store.shouldInstall(two.manifest))
        XCTAssertThrowsError(try store.shouldInstall(one.manifest))
        XCTAssertEqual((try selectionJSON()["highestSequence"] as? NSNumber)?.int64Value, 2)
        XCTAssertEqual(try store.rollback().manifest.revision, "one")
        // Repairing an exact selected older copy must still retain a higher rollback high-water.
        try Data("corrupt".utf8).write(to: activeDirectory().appendingPathComponent("public-locations.geojson"))
        XCTAssertTrue(try store.shouldInstall(one.manifest))
        _ = try store.install(one)
        XCTAssertEqual((try selectionJSON()["highestSequence"] as? NSNumber)?.int64Value, 2)
        XCTAssertThrowsError(try store.shouldInstall(two.manifest))
    }

    func testRollbackRejectsBadRevisionAndIntermediateReplayThenAllowsGenuinelyNewerData() throws {
        _ = try store.install(payload(revision: "ten", sequence: 10)); let bad = try payload(revision: "twenty", sequence: 20)
        _ = try store.install(bad)
        XCTAssertTrue(try XCTUnwrap(store.load()).canRollback)
        let rolled = try store.rollback(); XCTAssertEqual(rolled.manifest.sequence, 10); XCTAssertFalse(rolled.canRollback)
        XCTAssertThrowsError(try store.shouldInstall(bad.manifest))
        XCTAssertThrowsError(try store.install(payload(revision: "fifteen", sequence: 15)))
        _ = try store.install(payload(revision: "twenty-one", sequence: 21))
        XCTAssertEqual(try store.load()?.manifest.sequence, 21)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.appendingPathComponent("generations").path).count, 2)
    }

    func testCorruptAddressIndexCannotBeUsedAsCurrentPublicIndex() throws {
        _ = try store.install(payload(revision: "one", sequence: 1)); _ = try store.install(payload(revision: "two", sequence: 2))
        try Data("{}".utf8).write(to: activeDirectory().appendingPathComponent("known-addresses.json"))
        XCTAssertTrue(try XCTUnwrap(store.load()).recoveredPrevious)
        XCTAssertEqual(try store.knownAddresses(), ["100 Fictional Rd", "200 Fictional Rd"])
    }

    func testBoundedClientConstructsOnlyFixedURLsAndRejectsOversizedInjectedResponses() async throws {
        let raw = try files(), header = try manifest(raw)
        let client = PublicCatalogUpdateClient { url, maximum in
            XCTAssertEqual(url.scheme, "https"); XCTAssertEqual(url.host, "raw.githubusercontent.com")
            XCTAssertNil(url.user); XCTAssertNil(url.password); XCTAssertNil(url.query)
            if url.lastPathComponent == "latest-v3.json" { XCTAssertEqual(maximum, 16_384); return header }
            XCTAssertTrue(url.path.contains("/catalog-data/revisions/revision-1/"))
            let bytes = try XCTUnwrap(raw[url.lastPathComponent]); XCTAssertLessThanOrEqual(bytes.count, maximum); return bytes
        }
        let downloadedHeader = try await client.latestManifest()
        let downloaded = try await client.payload(manifestData: downloadedHeader)
        XCTAssertEqual(downloaded.manifest.revision, "revision-1")
        let oversized = PublicCatalogUpdateClient { _, maximum in Data(repeating: 32, count: maximum + 1) }
        do { _ = try await oversized.latestManifest(); XCTFail("Oversized manifest accepted") } catch { }
    }

    func testProductionTransportRejectsArbitraryHostsCredentialsAndTraversalWithoutNetworking() async throws {
        var fictionalCredentials = URLComponents(url: PublicCatalogUpdateClient.latestURL, resolvingAgainstBaseURL: false)!
        fictionalCredentials.user = "fictional-user"
        fictionalCredentials.password = UUID().uuidString
        for string in ["https://example.invalid/latest.json", "http://raw.githubusercontent.com/Galaxybigbird/ApartmentFinder-public/catalog-data/latest.json", fictionalCredentials.string!, "https://raw.githubusercontent.com/Galaxybigbird/ApartmentFinder-public/main/latest.json"] {
            do { _ = try await PublicCatalogUpdateTransport.fetch(XCTUnwrap(URL(string: string)), maximum: 100); XCTFail("Unsafe endpoint accepted") } catch { }
        }
        XCTAssertThrowsError(try PublicCatalogUpdateTransport.validateResponse(statusCode: 302, finalURL: PublicCatalogUpdateClient.latestURL, expectedURL: PublicCatalogUpdateClient.latestURL, declaredLength: 0, maximum: 100))
        XCTAssertThrowsError(try PublicCatalogUpdateTransport.validateResponse(statusCode: 200, finalURL: URL(string: "https://example.invalid")!, expectedURL: PublicCatalogUpdateClient.latestURL, declaredLength: 0, maximum: 100))
        XCTAssertThrowsError(try PublicCatalogUpdateTransport.validateResponse(statusCode: 200, finalURL: PublicCatalogUpdateClient.latestURL, expectedURL: PublicCatalogUpdateClient.latestURL, declaredLength: 101, maximum: 100))
    }

    func testProductionTransportCountsActualChunksWithoutContentLengthAndRejectsRedirectResponses() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PublicFeedProtocol.self]
        let allowed = try XCTUnwrap(URL(string: "https://raw.githubusercontent.com/Galaxybigbird/ApartmentFinder-public/catalog-data/revisions/chunked/public-catalog.json"))
        do {
            _ = try await PublicCatalogUpdateTransport.fetch(allowed, maximum: 8, configuration: configuration)
            XCTFail("Chunked body exceeded the actual byte budget")
        } catch { XCTAssertTrue(String(describing: error).contains("actual byte budget"), "Unexpected transport error: \(error)") }
        let redirect = try XCTUnwrap(URL(string: "https://raw.githubusercontent.com/Galaxybigbird/ApartmentFinder-public/catalog-data/revisions/redirect/public-catalog.json"))
        do {
            _ = try await PublicCatalogUpdateTransport.fetch(redirect, maximum: 100, configuration: configuration)
            XCTFail("Redirect response accepted")
        } catch { }
        let good = try XCTUnwrap(URL(string: "https://raw.githubusercontent.com/Galaxybigbird/ApartmentFinder-public/catalog-data/revisions/good/public-catalog.json"))
        let result = try await PublicCatalogUpdateTransport.fetch(good, maximum: 8, configuration: configuration)
        XCTAssertEqual(result, Data("ok".utf8))
    }

    func testReviewedCompletePublicSnapshotPassesIndependentDeviceAdmission() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let raw = try Dictionary(uniqueKeysWithValues: PublicCatalogUpdateManifest.fileNames.map { ($0, try Data(contentsOf: root.appendingPathComponent("data").appendingPathComponent($0))) })
        let version = try JSONDecoder().decode(Catalog.self, from: raw["public-catalog.json"]!).packVersion
        let accepted = try PublicCatalogUpdatePayload(manifestData: manifest(raw, version: version), files: raw)
        XCTAssertEqual(accepted.pack.catalog.packVersion, version)
        XCTAssertFalse(accepted.pack.places.contains { $0.verification == .fieldVerified })
    }

    func testV3GzipManifestDownloadsVerifiesDecompressesAndRejectsBombsOrTampering() async throws {
        #if !canImport(CryptoKit) || !(canImport(Compression) || canImport(zlib))
        throw XCTSkip("Compressed public catalog verification requires CryptoKit and Compression or zlib")
        #else
        let raw = try files(version: "fictional-v3")
        let compressed = try Dictionary(uniqueKeysWithValues: raw.map { ($0.key, try PublicCatalogGzip.compress($0.value)) })
        let descriptors: [String: Any] = try Dictionary(uniqueKeysWithValues: raw.map { name, data in
            let gz = compressed[name]!
            return (name, [
                "bytes": data.count,
                "sha256": try PublicCatalogUpdateIntegrity.digest(data),
                "compressedBytes": gz.count,
                "compressedSHA256": try PublicCatalogUpdateIntegrity.digest(gz),
                "encoding": "gzip"
            ] as [String: Any])
        })
        let v3Header = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 2, "revision": "revision-v3", "sequence": 3, "packVersion": "fictional-v3", "files": descriptors
        ], options: [.sortedKeys])

        let client = PublicCatalogUpdateClient { url, maximum in
            XCTAssertNoThrow(try PublicCatalogUpdateTransport.validateURL(url))
            if url.lastPathComponent == "latest-v3.json" { return v3Header }
            XCTAssertTrue(url.lastPathComponent.hasSuffix(".gz"))
            let base = String(url.lastPathComponent.dropLast(3))
            let gz = try XCTUnwrap(compressed[base])
            XCTAssertEqual(maximum, gz.count)
            return gz
        }
        let downloadedHeader = try await client.latestManifest()
        let downloaded = try await client.payload(manifestData: downloadedHeader)
        XCTAssertEqual(downloaded.manifest.schemaVersion, 2)
        XCTAssertEqual(downloaded.manifest.revision, "revision-v3")
        XCTAssertEqual(downloaded.pack.catalog.packVersion, "fictional-v3")
        let installed = try store.install(downloaded)
        XCTAssertEqual(installed.manifest.revision, "revision-v3")
        XCTAssertEqual(try store.load()?.manifest.sequence, 3)

        // Reject unsupported schemaVersion 3 and gzip-bomb oversized decompressed outputs.
        XCTAssertThrowsError(try PublicCatalogUpdateManifest.read(mutate(v3Header) { $0["schemaVersion"] = 3 }))
        let bombInput = Data(repeating: 0x41, count: 100_000)
        let bombGz = try PublicCatalogGzip.compress(bombInput)
        XCTAssertThrowsError(try PublicCatalogGzip.decompress(bombGz, expectedBytes: 1_000, maximumBytes: 2_000))
        var tampered = compressed["public-locations.geojson"]!
        tampered[tampered.count - 1] ^= 0xff
        let tamperedClient = PublicCatalogUpdateClient { url, _ in
            if url.lastPathComponent == "latest-v3.json" { return v3Header }
            let base = String(url.lastPathComponent.dropLast(3))
            return base == "public-locations.geojson" ? tampered : compressed[base]!
        }
        do {
            _ = try await tamperedClient.payload(manifestData: v3Header)
            XCTFail("Tampered compressed payload accepted")
        } catch { }

        // Also verify zero-OOM streaming install + SQLite indexed reads + rollback.
        let streamStore = PublicCatalogUpdateStore(directory: temporary.appendingPathComponent("public-stream", isDirectory: true))
        let streamedOpt = try await streamStore.installStreaming(manifestData: v3Header, client: client)
        let streamed = try XCTUnwrap(streamedOpt)
        XCTAssertEqual(streamed.manifest.revision, "revision-v3")
        XCTAssertEqual(streamed.placeStore.totalCount, 1)
        XCTAssertEqual(streamed.placeStore.unitPositionCount, 1)
        XCTAssertEqual(streamed.placeStore.communityCounts["fictional"], 1)
        XCTAssertEqual(streamed.placeStore.places(in: "fictional").first?.id, "fictional-point")
        XCTAssertEqual(streamed.placeStore.place(id: "fictional-point")?.unit, "001")
        XCTAssertEqual(streamed.placeStore.places(matchingAddressKeys: ["100 fictional rd"]).count, 1)
        let duplicateStream = try await streamStore.installStreaming(manifestData: v3Header, client: client)
        XCTAssertNil(duplicateStream)
        let reopened = try XCTUnwrap(streamStore.loadIndexed())
        XCTAssertEqual(reopened.manifest.sequence, 3)
        XCTAssertEqual(reopened.placeStore.places(in: "fictional").count, 1)
        #endif
    }

    func testLiveWave36StreamingInstallAndPeakRSS() async throws {
        guard ProcessInfo.processInfo.environment["RUN_LIVE_WAVE36_BENCH"] == "1" else {
            throw XCTSkip("Live Wave 36 streaming benchmark only runs when RUN_LIVE_WAVE36_BENCH=1")
        }
        func jetsamFootprintMB() -> (current: Double, peak: Double) {
            #if canImport(Darwin)
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
                }
            }
            if kr == KERN_SUCCESS {
                return (Double(info.phys_footprint) / 1_048_576.0, Double(info.ledger_phys_footprint_peak) / 1_048_576.0)
            }
            #endif
            return (0, 0)
        }
        let streamStore = PublicCatalogUpdateStore(directory: temporary.appendingPathComponent("live-wave36", isDirectory: true))
        let client: PublicCatalogUpdateClient
        let mode: String
        if let path = ProcessInfo.processInfo.environment["QUICK_FINDER_SNAPSHOT_ROOT"] {
            mode = "CHECKOUT"
            let root = URL(fileURLWithPath: path, isDirectory: true)
            client = PublicCatalogUpdateClient { url, maximum in
                try PublicCatalogUpdateTransport.validateURL(url)
                // Test only. The client still validates file size, checksums, admission and indexing.
                let relative = url.pathComponents.dropFirst(4)
                guard !relative.isEmpty, !relative.contains("..") else { throw CocoaError(.fileReadInvalidFileName) }
                let file = relative.reduce(root) { $0.appendingPathComponent($1) }
                let bytes = try Data(contentsOf: file)
                guard bytes.count <= maximum else { throw CocoaError(.fileReadCorruptFile) }
                return bytes
            }
        } else {
            mode = "LIVE"
            client = PublicCatalogUpdateClient()
        }
        let t0 = Date()
        let manifestData: Data
        do {
            manifestData = try await client.latestManifest()
        } catch {
            print("Manifest fetch failed in \(mode). Performing a separate status-only check.")
            if mode == "LIVE" {
                // Keep the original failure. Check whether a manual refresh would recover.
                do {
                    let second = try await PublicCatalogUpdateClient().latestManifest()
                    print("REPEATED APP CHECK read \(second.count) bytes")
                } catch {
                    print("REPEATED APP CHECK failed \(error)")
                }
                let url = PublicCatalogUpdateClient.latestURL
                let config = URLSessionConfiguration.ephemeral
                config.urlCredentialStorage = nil
                config.httpCookieStorage = nil
                let session = URLSession(configuration: config)
                defer { session.invalidateAndCancel() }
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                request.setValue("application/json, application/geo+json", forHTTPHeaderField: "Accept")
                if let (body, response) = try? await session.data(for: request),
                   let http = response as? HTTPURLResponse {
                    print("FOUNDATION PROBE status=\(http.statusCode) sameURL=\(http.url == url) bytes=\(body.count) server=\(http.value(forHTTPHeaderField: "Server") ?? "-") retry=\(http.value(forHTTPHeaderField: "Retry-After") ?? "-")")
                }
            }
            throw error
        }
        let manifest = try PublicCatalogUpdateManifest.read(manifestData)
        print("\(mode) MANIFEST rev=\(manifest.revision) seq=\(manifest.sequence) locBytes=\(manifest.files["public-locations.geojson"]?.bytes ?? 0)")

        let t1 = Date()
        let installedOpt = try await streamStore.installStreaming(manifestData: manifestData, client: client)
        let installed = try XCTUnwrap(installedOpt)
        let fpInstall = jetsamFootprintMB()
        print(String(format: "installStreaming OK in %.2fs | communities=%d totalPlaces=%d unitPositions=%d | phys_footprint=%.1f MB peak=%.1f MB",
                     Date().timeIntervalSince(t1), installed.catalog.communities.count,
                     installed.placeStore.totalCount, installed.placeStore.unitPositionCount,
                     fpInstall.current, fpInstall.peak))
        XCTAssertGreaterThanOrEqual(installed.catalog.communities.count, 2_400)
        XCTAssertGreaterThanOrEqual(installed.placeStore.totalCount, 350_000)

        let t2 = Date()
        let reopened = try streamStore.reviewedBundleIndexedSelection(buildLargeIndexInline: false)
        let fpReopen = jetsamFootprintMB()
        print(String(format: "Cold reopen OK in %.2fs | bundleAllowed=%@ | phys_footprint=%.1f MB peak=%.1f MB",
                     Date().timeIntervalSince(t2), String(reopened.bundleAllowed), fpReopen.current, fpReopen.peak))
        XCTAssertFalse(reopened.needsBackgroundIndex)
        let sel = try XCTUnwrap(reopened.selection)

        for cid in ["rome-park-villas", "latigo", "lyric"] {
            let pins = sel.placeStore.places(in: cid)
            print("  query \(cid): \(pins.count) pins (sample unit=\(pins.first?.unit ?? "-"))")
            XCTAssertFalse(pins.isEmpty, "Missing pins for \(cid)")
        }
        for namePart in ["Myles", "Sportsman"] {
            let comm = try XCTUnwrap(sel.catalog.communities.first(where: { $0.name.localizedCaseInsensitiveContains(namePart) }), "Missing community matching \(namePart)")
            let pins = sel.placeStore.places(in: comm.id)
            print("  query \(comm.id) (\(comm.name)): \(pins.count) pins")
            XCTAssertGreaterThan(pins.count, 100)
        }

        let resolver = DeliveryAddress.Resolver(knownAddresses: sel.catalog.communities.flatMap(\.matchingAddresses))
        let resolved = resolver.resolve("4425 W ROME BLVD 111 NORTH LAS VEGAS, NV 89084", unit: "")
        XCTAssertEqual(LocalSearch.addressKey(resolved.address), "4425 w rome blvd")
        XCTAssertEqual(resolved.unit, "111")
        XCTAssertFalse(resolved.hasConflictingUnit)

        // Regression test for SYNC Apartment Homes (Stop 108, Units 3062 & 3086) when OnTrac omits "N" directional
        // AND community catalog record has nil lat/lon (must resolve centroid from SQLite + match ESE wall pins!).
        let syncComm = try XCTUnwrap(sel.catalog.communities.first(where: { $0.id == "sync-apartment-homes" }))
        let syncCentroid = try XCTUnwrap(sel.placeStore.communityCentroids["sync-apartment-homes"])
        XCTAssertTrue(syncCentroid.isValid)
        let syncPins = sel.placeStore.places(in: "sync-apartment-homes")
        XCTAssertGreaterThan(syncPins.count, 200)
        for u in ["3062", "3086"] {
            let stop = DeliveryStop(sequence: 108, address: "7089 ALIANTE PKWY", unit: u)
            let match = ApartmentDoorMatch.resolve(stop: stop, communityID: "sync-apartment-homes",
                                                   places: syncPins, communityAddresses: syncComm.matchingAddresses)
            XCTAssertEqual(match.candidates.count, 1, "SYNC unit \(u) must match wall-frontage pin even without N directional")
            XCTAssertNotNil(match.candidates.first?.entranceSideEstimate)
        }
        // Also verify directional-omitted street in DeliveryAddress.Resolver for Rome Park Villas ("4425 ROME BLVD 111")
        let romeNoDir = resolver.resolve("4425 ROME BLVD 111 NORTH LAS VEGAS, NV 89084", unit: "")
        XCTAssertEqual(LocalSearch.addressKey(romeNoDir.address), "4425 w rome blvd")
        XCTAssertEqual(romeNoDir.unit, "111")

        // Real Wave 39+ navigation latency benchmarks across all 2,461+ communities & 355k+ pins:
        let tApply = Date()
        let (mergedPack, policy) = PublicCatalogSupplement.applyingIndexed(
            catalog: sel.catalog, paths: sel.paths, to: nil,
            resolveReferencePlace: { sel.placeStore.place(id: $0) }
        )
        let applyMs = Date().timeIntervalSince(tApply) * 1000.0

        let tDir = Date()
        let directoryCommunities = PersonalCommunityDirectory.applying(
            places: [], rules: [], to: mergedPack.catalog.communities
        )
        let dirMs = Date().timeIntervalSince(tDir) * 1000.0

        let tIdx = Date()
        let searchIndex = FinderSearch.CommunityIndex(communities: directoryCommunities)
        let dirIndex = ApartmentRoutePlan.DirectoryIndex(communities: directoryCommunities, from: searchIndex)
        let idxMs = Date().timeIntervalSince(tIdx) * 1000.0

        let pickerQueries = [
            "", "b", "bl", "blo", "bloo", "bloom", "7075", "7075 gowan", "3300 tenaya",
            "89129", "sync", "7089 aliante", "tuscano", "4425 rome", "4425 rome blvd 111",
            "spanish ridge 89113", "xander", "loreto", "marlowe", "mera"
        ]
        let tPicker = Date()
        var totalHits = 0
        for q in pickerQueries { totalHits += searchIndex.matching(q).count }
        let pickerTotalMs = Date().timeIntervalSince(tPicker) * 1000.0
        let pickerAvgMs = pickerTotalMs / Double(pickerQueries.count)

        let manifestStops = (0..<150).map { i -> DeliveryStop in
            let comm = directoryCommunities[(i * 13) % directoryCommunities.count]
            return DeliveryStop(id: "bench-\(i)", sequence: i + 1, address: comm.address, unit: "\(100 + (i % 50))")
        }
        let tPlan = Date()
        let benchPlan = ApartmentRoutePlan.make(stops: manifestStops, directory: dirIndex)
        let planMs = Date().timeIntervalSince(tPlan) * 1000.0
        XCTAssertFalse(benchPlan.groups.isEmpty)

        // Bloom Apartment Homes (largest ~1,120-pin community): filter + 10 stop door matches
        let bloomComm = try XCTUnwrap(directoryCommunities.first(where: { $0.name.localizedCaseInsensitiveContains("Bloom") }))
        let bloomRaw = sel.placeStore.places(in: bloomComm.id)
        let tBloom = Date()
        let bloomFiltered = PublicCatalogSupplement.filterIndexedPlaces(bloomRaw, policy: policy, basePlaces: [])
        for idx in 0..<10 {
            let sample = bloomFiltered[idx % max(1, bloomFiltered.count)]
            let stop = DeliveryStop(id: "bloom-s-\(idx)", sequence: idx + 1, address: sample.address, unit: sample.unit)
            _ = ApartmentDoorMatch.resolve(stop: stop, communityID: bloomComm.id, places: bloomFiltered,
                                           communityAddresses: bloomComm.matchingAddresses)
        }
        let bloomMs = Date().timeIntervalSince(tBloom) * 1000.0

        print(String(format: "LATENCY BENCH (Release, %d communities, %d Bloom pins): applyingIndexed=%.1fms | directory=%.1fms | buildIndexes=%.1fms | picker20=%.2fms (avg %.2fms, hits=%d) | plan150=%.2fms | bloomFilter+10Doors=%.2fms",
                     directoryCommunities.count, bloomFiltered.count,
                     applyMs, dirMs, idxMs, pickerTotalMs, pickerAvgMs, totalHits, planMs, bloomMs))
        XCTAssertLessThan(applyMs, 500.0, "Startup applyingIndexed too slow")
        XCTAssertLessThan(dirMs, 200.0, "PersonalCommunityDirectory.applying too slow")
        XCTAssertLessThan(pickerAvgMs, 5.0, "CommunityPicker avg keystroke latency too slow")
        XCTAssertLessThan(planMs, 100.0, "150-stop ApartmentRoutePlan.make too slow")
        XCTAssertLessThan(bloomMs, 100.0, "Bloom filter + 10 door matches too slow")

        try QuickFinderTests.checkLiveDirectory(searchIndex) { id in
            PublicCatalogSupplement.filterIndexedPlaces(sel.placeStore.places(in: id), policy: policy, basePlaces: [])
        }
        let fpEnd = jetsamFootprintMB()
        print(String(format: "\(mode) WAVE 36 CHECKS finished in %.2fs | final phys_footprint=%.1f MB peak=%.1f MB",
                     Date().timeIntervalSince(t0), fpEnd.current, fpEnd.peak))
        XCTAssertLessThan(fpEnd.peak, 150.0, "Peak Jetsam physical footprint must stay under 150 MB")
    }
}

private final class PublicFeedProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "raw.githubusercontent.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        let redirect = url.path.contains("/redirect/")
        let response = HTTPURLResponse(url: url, statusCode: redirect ? 302 : 200, httpVersion: "HTTP/1.1", headerFields: redirect ? ["Location": "https://example.invalid/"] : [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.path.contains("/chunked/") {
            client?.urlProtocol(self, didLoad: Data("12345".utf8))
            client?.urlProtocol(self, didLoad: Data("67890".utf8))
        } else { client?.urlProtocol(self, didLoad: Data("ok".utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
