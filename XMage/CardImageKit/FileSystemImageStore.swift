import Foundation

public protocol ImageDiskStore: Sendable {
    func existingAsset(for sourceID: ImageSourceID, sourceURI: String?) async throws -> StoredImage?
    func store(_ data: Data, sourceID: ImageSourceID, sourceURI: String?) async throws -> StoredImage
    func setPinned(_ pinned: Bool, sourceID: ImageSourceID) async throws
    func isPinned(sourceID: ImageSourceID) async throws -> Bool
    func evictUnpinned(toMaximumBytes maximumBytes: Int64) async throws -> Int64
}

public actor FileSystemImageStore: ImageDiskStore {
    private let rootURL: URL
    private let objectsURL: URL
    private let temporaryURL: URL
    private let metadata: any ImageMetadataStore
    private let maximumAssetBytes: Int64

    public init(
        rootURL: URL,
        metadata: any ImageMetadataStore,
        maximumAssetBytes: Int64 = 30 * 1_024 * 1_024
    ) throws {
        self.rootURL = rootURL
        self.objectsURL = rootURL.appendingPathComponent("Objects/SHA256", isDirectory: true)
        self.temporaryURL = rootURL.appendingPathComponent("Temporary", isDirectory: true)
        self.metadata = metadata
        self.maximumAssetBytes = maximumAssetBytes

        try FileManager.default.createDirectory(at: objectsURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporaryURL, withIntermediateDirectories: true)
    }

    public func existingAsset(for sourceID: ImageSourceID, sourceURI: String? = nil) async throws -> StoredImage? {
        guard let id = try await metadata.assetID(forSource: sourceID, matchingURI: sourceURI),
              let asset = try await metadata.asset(for: id) else { return nil }
        let fileURL = rootURL.appendingPathComponent(asset.relativePath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        try await metadata.touch(assetID: id, at: Date())
        return StoredImage(asset: asset, fileURL: fileURL)
    }

    public func store(_ data: Data, sourceID: ImageSourceID, sourceURI: String? = nil) async throws -> StoredImage {
        let byteCount = Int64(data.count)
        guard byteCount <= maximumAssetBytes else {
            throw CardImageError.imageTooLarge(byteCount)
        }
        let inspection = try ImageInspector.inspect(data)
        let hash = SHA256Digest.hash(data)
        let id = ImageAssetID(sha256: hash)
        let ext = Self.fileExtension(for: inspection.format)
        let relativePath = "Objects/SHA256/\(hash.prefix(2))/\(hash).\(ext)"
        let destination = objectsURL
            .appendingPathComponent(String(hash.prefix(2)), isDirectory: true)
            .appendingPathComponent("\(hash).\(ext)")

        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        if !FileManager.default.fileExists(atPath: destination.path) {
            let temporary = temporaryURL.appendingPathComponent(UUID().uuidString)
            do {
                try data.write(to: temporary, options: .withoutOverwriting)
                do {
                    try FileManager.default.moveItem(at: temporary, to: destination)
                } catch {
                    // Another process may have stored the same content hash.
                    if !FileManager.default.fileExists(atPath: destination.path) { throw error }
                    try? FileManager.default.removeItem(at: temporary)
                }
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                throw CardImageError.fileSystem(error.localizedDescription)
            }
        }

        let asset = ImageAsset(
            id: id,
            width: inspection.width,
            height: inspection.height,
            format: inspection.format,
            byteCount: byteCount,
            relativePath: relativePath
        )
        try await metadata.record(asset: asset, forSource: sourceID, sourceURI: sourceURI)
        return StoredImage(asset: asset, fileURL: destination)
    }

    public func setPinned(_ pinned: Bool, sourceID: ImageSourceID) async throws {
        try await metadata.setPinned(pinned, sourceID: sourceID)
    }

    public func isPinned(sourceID: ImageSourceID) async throws -> Bool {
        try await metadata.isPinned(sourceID: sourceID)
    }

    /// Evicts least-recently-used unpinned assets until total stored bytes are within budget.
    /// Returns the number of bytes removed.
    public func evictUnpinned(toMaximumBytes maximumBytes: Int64) async throws -> Int64 {
        let records = try await metadata.assetRecords()
        var total = records.reduce(Int64(0)) { $0 + $1.asset.byteCount }
        guard total > maximumBytes else { return 0 }

        var removed: Int64 = 0
        for record in records where !record.isPinned {
            guard total > maximumBytes else { break }
            let fileURL = rootURL.appendingPathComponent(record.asset.relativePath)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                do {
                    try FileManager.default.removeItem(at: fileURL)
                } catch {
                    // Keep the metadata row when the object could not be deleted.
                    continue
                }
            }
            try await metadata.removeAsset(record.asset.id)
            total -= record.asset.byteCount
            removed += record.asset.byteCount
        }
        return removed
    }

    private static func fileExtension(for format: ImageFormat) -> String {
        switch format {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .webp: return "webp"
        case .gif: return "gif"
        case .heic: return "heic"
        case .avif: return "avif"
        case .unknown: return "bin"
        }
    }
}
