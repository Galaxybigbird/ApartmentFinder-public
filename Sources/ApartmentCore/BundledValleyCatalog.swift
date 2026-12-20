import Foundation

/// A copy of an already published public revision shipped in the signed app.
/// It is eligible only on a clean first launch, before any saved selection.
/// Reuse the production streaming verifier, bounds, SQLite index and rollback
/// checks. The offline copy never supplies a private pack or a file URL to HTTP.
public struct BundledValleyCatalog: Sendable {
    private let manifest: PublicCatalogUpdateManifest
    private let bytes: Data
    private let client: PublicCatalogUpdateClient

    public init?(bundle: Bundle) {
        guard let file = bundle.url(forResource: "valley-manifest", withExtension: "json"),
              let data = try? Self.read(file, limit: PublicCatalogUpdateManifest.maximumBytes),
              let value = try? PublicCatalogUpdateManifest.read(data), value.schemaVersion == 2,
              (try? PublicCatalogUpdateIntegrity.digest(data)) == "3f0035a643e3a93de1270ff1e11478ee0ad2671cb68c52260d2165c8abbe2710" else { return nil }
        let root = PublicCatalogUpdateClient.latestURL.deletingLastPathComponent()
            .appendingPathComponent("revisions").appendingPathComponent(value.revision)
        var entries: [URL: URL] = [:]
        for name in PublicCatalogUpdateManifest.fileNames {
            guard let file = bundle.url(forResource: "valley-" + name, withExtension: "gz") else { return nil }
            entries[root.appendingPathComponent(name + ".gz")] = file
        }
        let resources = entries
        manifest = value
        bytes = data
        client = PublicCatalogUpdateClient { url, limit in
            guard let local = resources[url] else { throw CoreError("Unknown bundled pin file.") }
            return try Self.read(local, limit: limit)
        }
    }

    private static func read(_ url: URL, limit: Int) throws -> Data {
        try Task.checkCancellation()
        let properties = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard url.isFileURL, properties.isRegularFile == true, properties.isSymbolicLink != true,
              let size = properties.fileSize, size > 0, size <= limit else {
            throw CoreError("Invalid bundled pin file.")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == size else { throw CoreError("Incomplete bundled pin file.") }
        return data
    }

    /// Prefer the live catalog if it is newer. Never activate two generations
    /// for the first refresh. Network unavailability leaves a fully local path.
    public func firstInstall(in store: PublicCatalogUpdateStore, online: PublicCatalogUpdateClient) async throws -> IndexedPublicCatalogSelection? {
        do {
            let latest = try await online.latestManifest()
            let remote = try PublicCatalogUpdateManifest.read(latest)
            if remote.sequence > manifest.sequence {
                return try await store.installStreaming(manifestData: latest, client: online)
            }
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            // First run without a usable download. The bundled revision still
            // has to pass all the usual integrity and activation checks.
        }
        return try await store.installStreaming(manifestData: bytes, client: client)
    }
}
