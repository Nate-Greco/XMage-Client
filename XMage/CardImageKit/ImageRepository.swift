import Foundation

public protocol ImageProcessor: Sendable {
    func prepare(_ original: StoredImage, for request: ImageRequest) async throws -> StoredImage
}

/// Portable fallback. Applications should inject ImageIODownsampler on Apple platforms.
public struct IdentityImageProcessor: ImageProcessor {
    public init() {}
    public func prepare(_ original: StoredImage, for request: ImageRequest) async throws -> StoredImage {
        original
    }
}

public protocol CardImageRepository: Sendable {
    func image(for request: ImageRequest, priority: ImagePriority) async throws -> StoredImage
    func prefetch(_ requests: [ImageRequest], priority: ImagePriority) async
    func setOffline(_ request: ImageRequest, enabled: Bool) async throws
    func availability(for request: ImageRequest) async -> ImageAvailability
    func setPolicy(_ policy: ImageNetworkPolicy) async
}

public actor DefaultCardImageRepository: CardImageRepository {
    private struct InFlight {
        let token: UUID
        let task: Task<StoredImage, Error>
    }

    private let resolver: ImageResolver
    private let downloader: any ImageDownloader
    private let diskStore: any ImageDiskStore
    private let processor: any ImageProcessor
    private let maximumConcurrentPrefetches: Int
    private var inFlight: [String: InFlight] = [:]
    private var policy: ImageNetworkPolicy = .preset(for: .automatic)

    public init(
        resolver: ImageResolver,
        downloader: any ImageDownloader,
        diskStore: any ImageDiskStore,
        processor: any ImageProcessor = IdentityImageProcessor(),
        maximumConcurrentPrefetches: Int = 12
    ) {
        self.resolver = resolver
        self.downloader = downloader
        self.diskStore = diskStore
        self.processor = processor
        self.maximumConcurrentPrefetches = max(1, maximumConcurrentPrefetches)
    }

    public func image(
        for request: ImageRequest,
        priority: ImagePriority = .browserVisible
    ) async throws -> StoredImage {
        let candidates = try await resolver.candidates(for: request, policy: policy)

        // Prefer a locally cached candidate, even if a different remote rendition
        // would normally rank higher. This prevents an avoidable network fetch.
        for candidate in candidates {
            if let cached = try await diskStore.existingAsset(
                for: candidate.id,
                sourceURI: candidate.url.absoluteString
            ) {
                return try await processor.prepare(cached, for: request)
            }
        }

        guard policy.permits(priority) else { throw CardImageError.networkUnavailable }
        guard let candidate = candidates.first else { throw CardImageError.emptyCandidates }
        let sourceID = candidate.id
        let flightKey = sourceID.rawValue + "|" + candidate.url.absoluteString
        let task: Task<StoredImage, Error>
        let token: UUID

        if let current = inFlight[flightKey] {
            task = current.task
            token = current.token
        } else {
            token = UUID()
            let downloader = self.downloader
            let diskStore = self.diskStore
            let newTask = Task<StoredImage, Error> {
                let data = try await downloader.download(candidate, priority: priority)
                try Task.checkCancellation()
                return try await diskStore.store(
                    data,
                    sourceID: sourceID,
                    sourceURI: candidate.url.absoluteString
                )
            }
            task = newTask
            inFlight[flightKey] = InFlight(token: token, task: newTask)
        }

        do {
            let original = try await task.value
            if inFlight[flightKey]?.token == token {
                inFlight[flightKey] = nil
            }
            return try await processor.prepare(original, for: request)
        } catch {
            if inFlight[flightKey]?.token == token {
                inFlight[flightKey] = nil
            }
            throw error
        }
    }

    public func prefetch(
        _ requests: [ImageRequest],
        priority: ImagePriority = .prefetch
    ) async {
        guard !requests.isEmpty, policy.permits(priority) else { return }
        // Bound task creation as well as network concurrency. A huge prefetch list
        // should not create tens of thousands of waiting tasks at once.
        for start in stride(from: 0, to: requests.count, by: maximumConcurrentPrefetches) {
            let end = min(start + maximumConcurrentPrefetches, requests.count)
            let batch = Array(requests[start..<end])
            await withTaskGroup(of: Void.self) { group in
                for request in batch {
                    group.addTask {
                        _ = try? await self.image(for: request, priority: priority)
                    }
                }
            }
        }
    }

    public func setOffline(_ request: ImageRequest, enabled: Bool) async throws {
        let candidates = try await resolver.candidates(for: request)
        guard let candidate = candidates.first else { throw CardImageError.emptyCandidates }
        try await diskStore.setPinned(enabled, sourceID: candidate.id)
    }

    public func setPolicy(_ policy: ImageNetworkPolicy) async {
        self.policy = policy
    }

    public func availability(for request: ImageRequest) async -> ImageAvailability {
        do {
            let candidates = try await resolver.candidates(for: request, policy: policy)
            for candidate in candidates {
                if let image = try await diskStore.existingAsset(
                    for: candidate.id,
                    sourceURI: candidate.url.absoluteString
                ) {
                    return .available(image)
                }
                if inFlight[candidate.id.rawValue + "|" + candidate.url.absoluteString] != nil { return .downloading }
            }
            return .notDownloaded
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }
}
