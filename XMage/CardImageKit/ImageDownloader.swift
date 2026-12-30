import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol ImageDownloader: Sendable {
    func download(
        _ candidate: RemoteImageCandidate,
        priority: ImagePriority
    ) async throws -> Data
}

public struct URLSessionImageDownloader: ImageDownloader {
    private let session: URLSession
    private let maximumBytes: Int64
    private let userAgent: String

    public init(
        session: URLSession = .shared,
        maximumBytes: Int64 = 30 * 1_024 * 1_024,
        userAgent: String = "CardImageKit/0.1 (card image cache)"
    ) {
        self.session = session
        self.maximumBytes = maximumBytes
        self.userAgent = userAgent
    }

    public func download(
        _ candidate: RemoteImageCandidate,
        priority: ImagePriority
    ) async throws -> Data {
        var request = URLRequest(url: candidate.url)
        request.timeoutInterval = 45
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/jpeg,image/png,image/webp,*/*;q=0.8", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw CardImageError.fileSystem("Image server returned an invalid HTTP response.")
        }
        guard (200..<300).contains(response.statusCode) else {
            throw CardImageError.httpStatus(response.statusCode)
        }
        guard Int64(data.count) <= maximumBytes else {
            throw CardImageError.imageTooLarge(Int64(data.count))
        }
        return data
    }
}

/// Limits image download concurrency and applies an image-only network policy.
/// Game protocol traffic should use a separate networking stack.
public actor DownloadScheduler {
    private struct Waiter {
        let id: UUID
        let priority: ImagePriority
        let sequence: UInt64
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var maximumConcurrentDownloads: Int
    private var policy = ImageNetworkPolicy.preset(for: .automatic)
    private var activeDownloads = 0
    private var nextSequence: UInt64 = 0
    private var waiters: [Waiter] = []
    private var mode: NetworkActivityMode = .normal

    public init(maximumConcurrentDownloads: Int = 3) {
        self.maximumConcurrentDownloads = max(1, maximumConcurrentDownloads)
    }

    public func setPolicy(_ newPolicy: ImageNetworkPolicy) {
        policy = newPolicy
        maximumConcurrentDownloads = newPolicy.maximumConcurrentDownloads
        drain()
    }

    public func setMode(_ newMode: NetworkActivityMode) {
        mode = newMode
        switch newMode {
        case .normal:
            policy = .preset(for: .automatic)
        case .gameplay:
            policy = .preset(for: .automatic)
        case .lowBandwidth:
            policy = .preset(for: .minimalBandwidth)
        case .offline:
            policy = .init(
                allowsVisibleDownloads: false,
                allowsPrefetching: false,
                allowsBulkDownloads: false,
                maximumConcurrentDownloads: maximumConcurrentDownloads,
                maximumRendition: .small
            )
        }
        if case .offline = newMode {
            let blocked = waiters
            waiters.removeAll()
            blocked.forEach { $0.continuation.resume(returning: false) }
        }
        drain()
    }

    public func withPermit<T: Sendable>(
        priority: ImagePriority,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        guard await acquire(priority: priority) else {
            throw CardImageError.networkUnavailable
        }
        do {
            let result = try await operation()
            release()
            return result
        } catch {
            release()
            throw error
        }
    }

    public var activeCount: Int { activeDownloads }
    public var queuedCount: Int { waiters.count }

    private func acquire(priority: ImagePriority) async -> Bool {
        // Offline mode rejects immediately. Gameplay and bandwidth policies may
        // temporarily pause background priorities, so keep those requests queued
        // and let setMode/setPolicy resume them through drain().
        if case .offline = mode { return false }
        if activeDownloads < maximumConcurrentDownloads && isAllowed(priority) {
            activeDownloads += 1
            return true
        }

        let id = UUID()
        let sequence = nextSequence
        nextSequence &+= 1
        return await withCheckedContinuation { continuation in
            waiters.append(Waiter(
                id: id,
                priority: priority,
                sequence: sequence,
                continuation: continuation
            ))
            drain()
        }
    }

    private func release() {
        activeDownloads = max(0, activeDownloads - 1)
        drain()
    }

    private func isAllowed(_ priority: ImagePriority) -> Bool {
        if !policy.permits(priority) { return false }
        switch mode {
        case .normal:
            return true
        case .gameplay:
            return priority == .gameplayVisible && policy.allowsVisibleDownloads
        case .lowBandwidth:
            return priority <= .activeDeck && policy.allowsVisibleDownloads
        case .offline:
            return false
        }
    }

    private func drain() {
        while activeDownloads < maximumConcurrentDownloads {
            let eligible = waiters.indices
                .filter { isAllowed(waiters[$0].priority) }
                .min {
                    let lhs = waiters[$0]
                    let rhs = waiters[$1]
                    if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                    return lhs.sequence < rhs.sequence
                }
            guard let index = eligible else { return }
            let waiter = waiters.remove(at: index)
            activeDownloads += 1
            waiter.continuation.resume(returning: true)
        }
    }
}

public struct ScheduledImageDownloader: ImageDownloader {
    private let base: any ImageDownloader
    private let scheduler: DownloadScheduler

    public init(base: any ImageDownloader, scheduler: DownloadScheduler) {
        self.base = base
        self.scheduler = scheduler
    }

    public func download(
        _ candidate: RemoteImageCandidate,
        priority: ImagePriority
    ) async throws -> Data {
        try await scheduler.withPermit(priority: priority) {
            try await base.download(candidate, priority: priority)
        }
    }
}
