import Foundation

/// Builds a stable application key for one exact card printing. Card names are
/// included as an additional identity check, not used as a substitute for the
/// set and collector number.
public enum CardImageIdentity {
    public static func printingID(
        cardName: String,
        setCode: String,
        collectorNumber: String,
        artworkID: String? = nil
    ) -> PrintingID {
        let name = cardName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let artwork = artworkID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let artworkSuffix = artwork.flatMap { $0.isEmpty ? nil : "|art|\($0)" } ?? ""
        return PrintingID(
            "xmage|\(setCode.lowercased())|\(collectorNumber.lowercased())|\(name)\(artworkSuffix)"
        )
    }
}

/// Application-facing composition of the Scryfall catalog, persistent file
/// store, resolver, downloader, and image processor.
public actor CardImageStorage {
    private let catalog: SQLiteImageMetadataStore
    private let scheduler: DownloadScheduler
    private let repository: DefaultCardImageRepository

    public init(
        rootURL: URL,
        downloader: any ImageDownloader = URLSessionImageDownloader(),
        processor: any ImageProcessor = IdentityImageProcessor(),
        maximumConcurrentPrefetches: Int = 4
    ) throws {
        try FileManager.default.createDirectory(
            at: rootURL,
            withIntermediateDirectories: true
        )

        let catalog = try SQLiteImageMetadataStore(
            databaseURL: rootURL.appendingPathComponent("metadata.sqlite")
        )
        let diskStore = try FileSystemImageStore(
            rootURL: rootURL.appendingPathComponent("Originals", isDirectory: true),
            metadata: catalog
        )

        self.catalog = catalog
        let scheduler = DownloadScheduler(maximumConcurrentDownloads: 3)
        self.scheduler = scheduler
        self.repository = DefaultCardImageRepository(
            resolver: ImageResolver(
                providers: [ScryfallImageProvider(catalog: catalog)]
            ),
            downloader: ScheduledImageDownloader(
                base: downloader,
                scheduler: scheduler
            ),
            diskStore: diskStore,
            processor: processor,
            maximumConcurrentPrefetches: maximumConcurrentPrefetches
        )
    }

    public func image(
        for printingID: PrintingID,
        imageURL: URL,
        faceIndex: Int = 0,
        targetWidth: Int,
        targetHeight: Int,
        priority: ImagePriority = .browserVisible
    ) async throws -> StoredImage {
        let record = ScryfallImageRecord(
            printingID: printingID,
            faceIndex: faceIndex,
            imageURIs: ScryfallImageURIs(normal: imageURL)
        )
        try await catalog.upsert([record])

        let request = ImageRequest(
            printingID: printingID,
            faceIndex: faceIndex,
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )
        return try await repository.image(for: request, priority: priority)
    }

    public func setPolicy(_ policy: ImageNetworkPolicy) async {
        await scheduler.setPolicy(policy)
        await repository.setPolicy(policy)
    }

    public func setNetworkActivityMode(_ mode: NetworkActivityMode) async {
        await scheduler.setMode(mode)
    }
}
