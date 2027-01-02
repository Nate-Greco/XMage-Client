import XCTest
@testable import CardImageKit

final class CardImageKitTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CardImageKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func onePixelPNG() throws -> Data {
        // A valid 1×1 PNG.
        let base64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/4N8AAAAASUVORK5CYII="
        return try XCTUnwrap(Data(base64Encoded: base64))
    }

    func testSHA256KnownVector() {
        XCTAssertEqual(
            SHA256Digest.hash(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testImageInspectorReadsPNGDimensions() throws {
        let result = try ImageInspector.inspect(onePixelPNG())
        XCTAssertEqual(result.width, 1)
        XCTAssertEqual(result.height, 1)
        XCTAssertEqual(result.format, .png)
    }

    func testImageInspectorReadsExtendedWebPDimensions() throws {
        var bytes = [UInt8](repeating: 0, count: 30)
        bytes.replaceSubrange(0..<4, with: Array("RIFF".utf8))
        bytes.replaceSubrange(8..<12, with: Array("WEBP".utf8))
        bytes.replaceSubrange(12..<16, with: Array("VP8X".utf8))
        // VP8X stores width - 1 and height - 1 as 24-bit little-endian values.
        bytes[24] = 99
        bytes[27] = 199
        let result = try ImageInspector.inspect(Data(bytes))
        XCTAssertEqual(result.width, 100)
        XCTAssertEqual(result.height, 200)
        XCTAssertEqual(result.format, .webp)
    }

    func testImageInspectorRejectsInvalidData() {
        XCTAssertThrowsError(try ImageInspector.inspect(Data("not an image".utf8)))
    }

    func testResolverChoosesSmallestAdequateRendition() async throws {
        let printing = PrintingID("m21/123")
        let record = ScryfallImageRecord(
            printingID: printing,
            imageURIs: ScryfallImageURIs(
                small: URL(string: "https://img.example/small.jpg"),
                normal: URL(string: "https://img.example/normal.jpg"),
                large: URL(string: "https://img.example/large.jpg"),
                png: URL(string: "https://img.example/png.png")
            )
        )
        let catalog = InMemoryScryfallImageCatalog(records: [record])
        let provider = ScryfallImageProvider(catalog: catalog)
        let resolver = ImageResolver(providers: [provider])
        let request = ImageRequest(printingID: printing, targetWidth: 300, targetHeight: 420)

        let candidates = try await resolver.candidates(for: request)
        XCTAssertEqual(candidates.first?.rendition, "normal")
    }

    func testResolverFallsBackToLargestWhenNoCandidateIsLargeEnough() async throws {
        let printing = PrintingID("m21/123")
        let record = ScryfallImageRecord(
            printingID: printing,
            imageURIs: ScryfallImageURIs(
                small: URL(string: "https://img.example/small.jpg"),
                normal: URL(string: "https://img.example/normal.jpg")
            )
        )
        let provider = ScryfallImageProvider(catalog: InMemoryScryfallImageCatalog(records: [record]))
        let resolver = ImageResolver(providers: [provider])
        let request = ImageRequest(printingID: printing, targetWidth: 900, targetHeight: 1200)
        let candidates = try await resolver.candidates(for: request)
        XCTAssertEqual(candidates.first?.rendition, "normal")
    }

    func testFileStoreDeduplicatesByContentAndPersistsSourceMappings() async throws {
        let root = try temporaryDirectory()
        let metadata = try SQLiteImageMetadataStore(databaseURL: root.appendingPathComponent("db/images.sqlite"))
        let store = try FileSystemImageStore(rootURL: root.appendingPathComponent("library"), metadata: metadata)
        let data = try onePixelPNG()

        let first = try await store.store(data, sourceID: ImageSourceID("printing-a-front-normal"))
        let second = try await store.store(data, sourceID: ImageSourceID("printing-b-front-normal"))

        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(first.fileURL, second.fileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.fileURL.path))
        let existing = try await store.existingAsset(for: ImageSourceID("printing-a-front-normal"))
        XCTAssertEqual(existing?.id, first.id)
    }

    func testOfflinePinProtectsAssetFromEviction() async throws {
        let root = try temporaryDirectory()
        let metadata = try SQLiteImageMetadataStore(databaseURL: root.appendingPathComponent("db/images.sqlite"))
        let store = try FileSystemImageStore(rootURL: root.appendingPathComponent("library"), metadata: metadata)
        let data = try onePixelPNG()
        let source = ImageSourceID("pinned-source")
        let stored = try await store.store(data, sourceID: source)
        try await store.setPinned(true, sourceID: source)

        let removed = try await store.evictUnpinned(toMaximumBytes: 0)
        XCTAssertEqual(removed, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stored.fileURL.path))
        let isPinned = try await store.isPinned(sourceID: source)
        XCTAssertTrue(isPinned)
    }

    func testUnpinnedAssetCanBeEvicted() async throws {
        let root = try temporaryDirectory()
        let metadata = try SQLiteImageMetadataStore(databaseURL: root.appendingPathComponent("db/images.sqlite"))
        let store = try FileSystemImageStore(rootURL: root.appendingPathComponent("library"), metadata: metadata)
        let source = ImageSourceID("evict-me")
        let stored = try await store.store(onePixelPNG(), sourceID: source)

        let removed = try await store.evictUnpinned(toMaximumBytes: 0)
        XCTAssertGreaterThan(removed, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.fileURL.path))
        let existing = try await store.existingAsset(for: source)
        XCTAssertNil(existing)
    }

    func testRepositoryDownloadsOnceThenServesFromDisk() async throws {
        let root = try temporaryDirectory()
        let metadata = try SQLiteImageMetadataStore(databaseURL: root.appendingPathComponent("db/images.sqlite"))
        let store = try FileSystemImageStore(rootURL: root.appendingPathComponent("library"), metadata: metadata)
        let printing = PrintingID("test/1")
        let candidate = RemoteImageCandidate(
            id: ImageSourceID("test-source"),
            url: URL(string: "https://example.invalid/card.png")!,
            purpose: .fullCard,
            width: 745,
            height: 1040,
            format: .png,
            providerName: "Test",
            rendition: "png"
        )
        let provider = StaticProvider(candidate: candidate)
        let downloader = CountingDownloader(data: try onePixelPNG())
        let repository = DefaultCardImageRepository(
            resolver: ImageResolver(providers: [provider]),
            downloader: downloader,
            diskStore: store
        )
        let request = ImageRequest(printingID: printing, targetWidth: 300, targetHeight: 420)

        let first = try await repository.image(for: request, priority: .browserVisible)
        let second = try await repository.image(for: request, priority: .browserVisible)

        XCTAssertEqual(first.id, second.id)
        let downloadCount = await downloader.downloadCount
        XCTAssertEqual(downloadCount, 1)
    }

    func testChangedProviderURIInvalidatesOldCachedMapping() async throws {
        let root = try temporaryDirectory()
        let metadata = try SQLiteImageMetadataStore(databaseURL: root.appendingPathComponent("db/images.sqlite"))
        let store = try FileSystemImageStore(rootURL: root.appendingPathComponent("library"), metadata: metadata)
        let printing = PrintingID("test/url-refresh")
        let sourceID = ImageSourceID("stable-source-key")
        let originalCandidate = RemoteImageCandidate(
            id: sourceID,
            url: URL(string: "https://example.invalid/old.png")!,
            purpose: .fullCard,
            width: 745,
            height: 1040,
            format: .png,
            providerName: "Test",
            rendition: "png"
        )
        let firstDownloader = CountingDownloader(data: try onePixelPNG())
        let firstRepository = DefaultCardImageRepository(
            resolver: ImageResolver(providers: [StaticProvider(candidate: originalCandidate)]),
            downloader: firstDownloader,
            diskStore: store
        )
        let request = ImageRequest(printingID: printing, targetWidth: 300, targetHeight: 420)
        _ = try await firstRepository.image(for: request, priority: .browserVisible)

        let refreshedCandidate = RemoteImageCandidate(
            id: sourceID,
            url: URL(string: "https://example.invalid/refreshed.png")!,
            purpose: .fullCard,
            width: 745,
            height: 1040,
            format: .png,
            providerName: "Test",
            rendition: "png"
        )
        let secondDownloader = CountingDownloader(data: try onePixelPNG())
        let refreshedRepository = DefaultCardImageRepository(
            resolver: ImageResolver(providers: [StaticProvider(candidate: refreshedCandidate)]),
            downloader: secondDownloader,
            diskStore: store
        )
        _ = try await refreshedRepository.image(for: request, priority: .browserVisible)
        let refreshedDownloadCount = await secondDownloader.downloadCount
        XCTAssertEqual(refreshedDownloadCount, 1)
    }

    func testOfflineSchedulerRejectsMissingImageDownloads() async throws {
        let scheduler = DownloadScheduler(maximumConcurrentDownloads: 1)
        await scheduler.setMode(.offline)
        do {
            _ = try await scheduler.withPermit(priority: .gameplayVisible) { 42 }
            XCTFail("Expected offline image request to fail immediately")
        } catch CardImageError.networkUnavailable {
            // Expected: offline requests do not wait indefinitely.
        }
    }

    func testConcurrentRequestsCoalesceIntoOneDownload() async throws {
        let root = try temporaryDirectory()
        let metadata = try SQLiteImageMetadataStore(databaseURL: root.appendingPathComponent("db/images.sqlite"))
        let store = try FileSystemImageStore(rootURL: root.appendingPathComponent("library"), metadata: metadata)
        let candidate = RemoteImageCandidate(
            id: ImageSourceID("coalesced-source"),
            url: URL(string: "https://example.invalid/card.png")!,
            purpose: .fullCard,
            width: 745,
            height: 1040,
            format: .png,
            providerName: "Test",
            rendition: "png"
        )
        let provider = StaticProvider(candidate: candidate)
        let downloader = CountingDownloader(data: try onePixelPNG(), delayNanoseconds: 100_000_000)
        let repository = DefaultCardImageRepository(
            resolver: ImageResolver(providers: [provider]),
            downloader: downloader,
            diskStore: store
        )
        let request = ImageRequest(printingID: PrintingID("test/2"), targetWidth: 300, targetHeight: 420)

        async let first = repository.image(for: request, priority: .browserVisible)
        async let second = repository.image(for: request, priority: .prefetch)
        let (one, two) = try await (first, second)

        XCTAssertEqual(one.id, two.id)
        let downloadCount = await downloader.downloadCount
        XCTAssertEqual(downloadCount, 1)
    }

    func testSQLiteCatalogPersistsScryfallImageRecords() async throws {
        let root = try temporaryDirectory()
        let databaseURL = root.appendingPathComponent("db/images.sqlite")
        let catalog = try SQLiteImageMetadataStore(databaseURL: databaseURL)
        let printing = PrintingID("scryfall-printing-123")
        let record = ScryfallImageRecord(
            printingID: printing,
            faceIndex: 1,
            imageURIs: ScryfallImageURIs(
                normal: URL(string: "https://cards.scryfall.io/normal/front/test.jpg")
            ),
            artCropURI: URL(string: "https://cards.scryfall.io/art_crop/front/test.jpg")
        )
        try await catalog.upsert([record])

        let loaded = try await catalog.imageRecord(for: printing, faceIndex: 1)
        XCTAssertEqual(loaded?.imageURIs.normal, record.imageURIs.normal)
        XCTAssertEqual(loaded?.artCropURI, record.artCropURI)
    }

    func testStreamingScryfallJSONLImporterImportsCardFaces() async throws {
        let root = try temporaryDirectory()
        let bulkURL = root.appendingPathComponent("sample.jsonl")
        let json = """
        {"id":"single-id","image_uris":{"small":"https://img.example/s.jpg","normal":"https://img.example/n.jpg","large":"https://img.example/l.jpg","png":"https://img.example/p.png","art_crop":"https://img.example/a.jpg","border_crop":"https://img.example/b.jpg"}}
        {"id":"double-id","card_faces":[{"image_uris":{"normal":"https://img.example/front.jpg"}},{"image_uris":{"normal":"https://img.example/back.jpg"}}]}
        """
        try Data(json.utf8).write(to: bulkURL)
        let catalog = InMemoryScryfallImageCatalog()
        let report = try await ScryfallBulkImageImporter(batchSize: 2).importJSONL(from: bulkURL, into: catalog)

        XCTAssertEqual(report.cardRecordsRead, 2)
        XCTAssertEqual(report.faceRecordsWritten, 3)
        XCTAssertEqual(report.recordsWithoutImages, 0)
        let single = await catalog.imageRecord(for: PrintingID("single-id"), faceIndex: 0)
        let backFace = await catalog.imageRecord(for: PrintingID("double-id"), faceIndex: 1)
        XCTAssertNotNil(single)
        XCTAssertNotNil(backFace)
    }

    func testApplicationImageStorageDownloadsOnceAndCachesExactPrinting() async throws {
        let root = try temporaryDirectory()
        let downloader = CountingDownloader(data: try onePixelPNG())
        let storage = try CardImageStorage(rootURL: root, downloader: downloader)
        let printing = CardImageIdentity.printingID(
            cardName: "Test Creature",
            setCode: "TST",
            collectorNumber: "1"
        )
        let imageURL = URL(string: "https://img.example/test-creature.jpg")!

        let first = try await storage.image(
            for: printing,
            imageURL: imageURL,
            targetWidth: 400,
            targetHeight: 560
        )
        let second = try await storage.image(
            for: printing,
            imageURL: imageURL,
            targetWidth: 400,
            targetHeight: 560
        )

        XCTAssertEqual(first.id, second.id)
        let downloadCount = await downloader.downloadCount
        XCTAssertEqual(downloadCount, 1)
    }

    func testApplicationImageStorageAppliesNetworkPolicyToPreloadRequests() async throws {
        let root = try temporaryDirectory()
        let downloader = CountingDownloader(data: try onePixelPNG())
        let storage = try CardImageStorage(rootURL: root, downloader: downloader)
        let printing = CardImageIdentity.printingID(
            cardName: "Policy Test Creature",
            setCode: "TST",
            collectorNumber: "2"
        )
        let imageURL = URL(string: "https://img.example/policy-test.jpg")!

        await storage.setPolicy(.preset(for: .minimalBandwidth))

        do {
            _ = try await storage.image(
                for: printing,
                imageURL: imageURL,
                targetWidth: 300,
                targetHeight: 420,
                priority: .prefetch
            )
            XCTFail("Minimal-bandwidth mode must not download speculative images.")
        } catch CardImageError.networkUnavailable {
            // Expected: the repository and shared scheduler both observe policy.
        }

        _ = try await storage.image(
            for: printing,
            imageURL: imageURL,
            targetWidth: 300,
            targetHeight: 420,
            priority: .browserVisible
        )
        let downloadCount = await downloader.downloadCount
        XCTAssertEqual(downloadCount, 1)
    }

    func testChangedImageURLInvalidatesCachedSourceForSamePrinting() async throws {
        let root = try temporaryDirectory()
        let downloader = CountingDownloader(data: try onePixelPNG())
        let storage = try CardImageStorage(rootURL: root, downloader: downloader)
        let printing = CardImageIdentity.printingID(
            cardName: "Test Creature",
            setCode: "TST",
            collectorNumber: "1"
        )
        let oldURL = URL(string: "https://img.example/old-artwork.jpg")!
        let correctedURL = URL(string: "https://img.example/corrected-artwork.jpg")!

        _ = try await storage.image(
            for: printing,
            imageURL: oldURL,
            targetWidth: 400,
            targetHeight: 560
        )
        _ = try await storage.image(
            for: printing,
            imageURL: correctedURL,
            targetWidth: 400,
            targetHeight: 560
        )

        let downloadCount = await downloader.downloadCount
        XCTAssertEqual(downloadCount, 2)
    }

    func testCardImageIdentitySeparatesDifferentCollectorNumbers() {
        let firstPrinting = CardImageIdentity.printingID(
            cardName: "Test Creature",
            setCode: "TST",
            collectorNumber: "1"
        )
        let secondPrinting = CardImageIdentity.printingID(
            cardName: "Test Creature",
            setCode: "TST",
            collectorNumber: "2"
        )

        XCTAssertNotEqual(firstPrinting, secondPrinting)
    }

    func testCardImageIdentitySeparatesDistinctScryfallArtWithinOnePrintingReference() {
        let firstArtwork = CardImageIdentity.printingID(
            cardName: "Test Creature",
            setCode: "TST",
            collectorNumber: "12",
            artworkID: "scryfall-printing-001"
        )
        let alternateArtwork = CardImageIdentity.printingID(
            cardName: "Test Creature",
            setCode: "TST",
            collectorNumber: "12",
            artworkID: "scryfall-printing-002"
        )
        let legacyKey = CardImageIdentity.printingID(
            cardName: "Test Creature",
            setCode: "TST",
            collectorNumber: "12"
        )

        XCTAssertNotEqual(firstArtwork, alternateArtwork)
        XCTAssertNotEqual(firstArtwork, legacyKey)
    }

    func testGameplayModeQueuesBackgroundImageDownloads() async throws {
        let scheduler = DownloadScheduler(maximumConcurrentDownloads: 1)
        await scheduler.setMode(.gameplay)
        let probe = SchedulerProbe()

        let task = Task {
            try await scheduler.withPermit(priority: .prefetch) {
                await probe.markStarted()
            }
        }

        try await Task.sleep(nanoseconds: 80_000_000)
        let startedBeforeResume = await probe.started
        let queuedCount = await scheduler.queuedCount
        XCTAssertFalse(startedBeforeResume)
        XCTAssertEqual(queuedCount, 1)

        await scheduler.setMode(.normal)
        try await task.value
        let startedAfterResume = await probe.started
        XCTAssertTrue(startedAfterResume)
    }
}

private struct StaticProvider: ImageProvider {
    let candidate: RemoteImageCandidate
    func candidates(for request: ImageRequest) async throws -> [RemoteImageCandidate] { [candidate] }
}

private actor CountingDownloader: ImageDownloader {
    private let data: Data
    private let delayNanoseconds: UInt64
    private(set) var downloadCount = 0

    init(data: Data, delayNanoseconds: UInt64 = 0) {
        self.data = data
        self.delayNanoseconds = delayNanoseconds
    }

    func download(_ candidate: RemoteImageCandidate, priority: ImagePriority) async throws -> Data {
        downloadCount += 1
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return data
    }
}

private actor SchedulerProbe {
    private(set) var started = false
    func markStarted() { started = true }
}
