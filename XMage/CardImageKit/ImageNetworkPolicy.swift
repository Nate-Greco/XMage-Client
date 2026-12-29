import Foundation

public enum ImageMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case automatic
    case offlineReady
    case minimalBandwidth

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .offlineReady: return "Offline-ready"
        case .minimalBandwidth: return "Minimal-bandwidth"
        }
    }

    public var explanation: String {
        switch self {
        case .automatic:
            return "Download missing images as needed, prioritize visible cards, and cautiously prefetch nearby artwork."
        case .offlineReady:
            return "Download explicitly selected decks, collections, and sets for reliable offline access."
        case .minimalBandwidth:
            return "Download only missing visible images, choose the smallest suitable rendition, and disable speculative downloads."
        }
    }
}

public enum ImageGameplayPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    case allowVisibleImages
    case disableAllDownloads

    public var id: String { rawValue }
}

public struct ImageNetworkPolicy: Sendable, Equatable {
    public let allowsVisibleDownloads: Bool
    public let allowsPrefetching: Bool
    public let allowsBulkDownloads: Bool
    public let maximumConcurrentDownloads: Int
    public let maximumRendition: ImageRendition
    public let protectsOfflineAssets: Bool

    public init(
        allowsVisibleDownloads: Bool,
        allowsPrefetching: Bool,
        allowsBulkDownloads: Bool,
        maximumConcurrentDownloads: Int,
        maximumRendition: ImageRendition,
        protectsOfflineAssets: Bool = true
    ) {
        self.allowsVisibleDownloads = allowsVisibleDownloads
        self.allowsPrefetching = allowsPrefetching
        self.allowsBulkDownloads = allowsBulkDownloads
        self.maximumConcurrentDownloads = max(1, maximumConcurrentDownloads)
        self.maximumRendition = maximumRendition
        self.protectsOfflineAssets = protectsOfflineAssets
    }

    public static func preset(for mode: ImageMode) -> ImageNetworkPolicy {
        switch mode {
        case .automatic:
            return .init(
                allowsVisibleDownloads: true,
                allowsPrefetching: true,
                allowsBulkDownloads: false,
                maximumConcurrentDownloads: 3,
                maximumRendition: .large
            )
        case .offlineReady:
            return .init(
                allowsVisibleDownloads: true,
                allowsPrefetching: false,
                allowsBulkDownloads: true,
                maximumConcurrentDownloads: 3,
                maximumRendition: .large
            )
        case .minimalBandwidth:
            return .init(
                allowsVisibleDownloads: true,
                allowsPrefetching: false,
                allowsBulkDownloads: false,
                maximumConcurrentDownloads: 1,
                maximumRendition: .normal
            )
        }
    }

    public func applyingGameplay(_ gameplay: ImageGameplayPolicy) -> ImageNetworkPolicy {
        guard gameplay == .disableAllDownloads else { return self }
        return .init(
            allowsVisibleDownloads: false,
            allowsPrefetching: false,
            allowsBulkDownloads: false,
            maximumConcurrentDownloads: maximumConcurrentDownloads,
            maximumRendition: maximumRendition,
            protectsOfflineAssets: protectsOfflineAssets
        )
    }

    public func permits(_ priority: ImagePriority) -> Bool {
        switch priority {
        case .gameplayVisible, .activeDeck, .browserVisible:
            return allowsVisibleDownloads
        case .prefetch:
            return allowsPrefetching
        case .bulk:
            return allowsBulkDownloads
        }
    }
}

public enum ImageRendition: Int, Codable, Comparable, Sendable {
    case small = 0
    case normal = 1
    case large = 2
    case png = 3

    public static func < (lhs: ImageRendition, rhs: ImageRendition) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Persistent named offline selections. Multiple selections can reference the same
/// printing; the underlying source asset remains pinned until every selection releases it.
public struct OfflineImageSelection: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var printingIDs: Set<PrintingID>
    public let createdAt: Date

    public init(id: UUID = UUID(), name: String, printingIDs: Set<PrintingID>, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.printingIDs = printingIDs
        self.createdAt = createdAt
    }
}

public struct OfflineDownloadProgress: Sendable, Equatable {
    public let total: Int
    public let available: Int
    public let failed: Int

    public var fractionCompleted: Double {
        guard total > 0 else { return 1 }
        return Double(available) / Double(total)
    }

    public var isComplete: Bool { available == total && failed == 0 }
}
