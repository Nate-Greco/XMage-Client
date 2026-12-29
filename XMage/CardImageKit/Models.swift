import Foundation

public struct PrintingID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

public struct ImageSourceID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

public struct ImageAssetID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let sha256: String
    public init(sha256: String) { self.sha256 = sha256.lowercased() }
    public var description: String { sha256 }
}

public enum ImagePurpose: String, Codable, Hashable, Sendable {
    case fullCard
    case artwork
    case borderCrop
}

public struct ImageRequest: Hashable, Sendable {
    public let printingID: PrintingID
    public let faceIndex: Int
    public let purpose: ImagePurpose
    public let targetWidth: Int
    public let targetHeight: Int

    public init(
        printingID: PrintingID,
        faceIndex: Int = 0,
        purpose: ImagePurpose = .fullCard,
        targetWidth: Int,
        targetHeight: Int
    ) {
        self.printingID = printingID
        self.faceIndex = max(0, faceIndex)
        self.purpose = purpose
        self.targetWidth = max(1, targetWidth)
        self.targetHeight = max(1, targetHeight)
    }

    public var maxPixelDimension: Int { max(targetWidth, targetHeight) }
}

public enum ImageFormat: String, Codable, Sendable {
    case jpeg
    case png
    case webp
    case gif
    case heic
    case avif
    case unknown
}

public struct ImageInspection: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let format: ImageFormat

    public init(width: Int, height: Int, format: ImageFormat) {
        self.width = width
        self.height = height
        self.format = format
    }
}

public struct ImageAsset: Codable, Sendable, Equatable {
    public let id: ImageAssetID
    public let width: Int
    public let height: Int
    public let format: ImageFormat
    public let byteCount: Int64
    public let relativePath: String
    public let createdAt: Date

    public init(
        id: ImageAssetID,
        width: Int,
        height: Int,
        format: ImageFormat,
        byteCount: Int64,
        relativePath: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.width = width
        self.height = height
        self.format = format
        self.byteCount = byteCount
        self.relativePath = relativePath
        self.createdAt = createdAt
    }
}

public struct StoredImage: Sendable, Equatable {
    public let asset: ImageAsset
    public let fileURL: URL

    public var id: ImageAssetID { asset.id }
    public var width: Int { asset.width }
    public var height: Int { asset.height }
    public var format: ImageFormat { asset.format }
    public var byteCount: Int64 { asset.byteCount }

    public init(asset: ImageAsset, fileURL: URL) {
        self.asset = asset
        self.fileURL = fileURL
    }
}

public struct RemoteImageCandidate: Sendable, Equatable, Identifiable {
    public let id: ImageSourceID
    public let url: URL
    public let purpose: ImagePurpose
    public let width: Int?
    public let height: Int?
    public let format: ImageFormat?
    public let providerName: String
    public let rendition: String

    public init(
        id: ImageSourceID,
        url: URL,
        purpose: ImagePurpose,
        width: Int? = nil,
        height: Int? = nil,
        format: ImageFormat? = nil,
        providerName: String,
        rendition: String
    ) {
        self.id = id
        self.url = url
        self.purpose = purpose
        self.width = width
        self.height = height
        self.format = format
        self.providerName = providerName
        self.rendition = rendition
    }

    public var pixelArea: Int64 {
        guard let width, let height else { return 0 }
        return Int64(width) * Int64(height)
    }

    public func meets(_ request: ImageRequest) -> Bool {
        guard let width, let height else { return false }
        return width >= request.targetWidth && height >= request.targetHeight
    }
}

public enum ImagePriority: Int, Codable, Comparable, Sendable {
    case gameplayVisible = 0
    case activeDeck = 1
    case browserVisible = 2
    case prefetch = 3
    case bulk = 4

    public static func < (lhs: ImagePriority, rhs: ImagePriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum NetworkActivityMode: Sendable {
    case normal
    case gameplay
    case lowBandwidth
    case offline
}

public enum ImageAvailability: Sendable, Equatable {
    case available(StoredImage)
    case notDownloaded
    case downloading
    case unavailable(String)
}

public enum ImageRetentionPolicy: String, Codable, Sendable {
    case evictable
    case keepOffline
}

public struct StoredAssetRecord: Sendable, Equatable {
    public let asset: ImageAsset
    public let lastAccessedAt: Date
    public let isPinned: Bool

    public init(asset: ImageAsset, lastAccessedAt: Date, isPinned: Bool) {
        self.asset = asset
        self.lastAccessedAt = lastAccessedAt
        self.isPinned = isPinned
    }
}

public enum CardImageError: Error, LocalizedError, Sendable {
    case invalidImage(String)
    case unsupportedImageFormat
    case imageTooLarge(Int64)
    case missingSource(String)
    case database(String)
    case httpStatus(Int)
    case emptyCandidates
    case networkUnavailable
    case fileSystem(String)
    case processing(String)

    public var errorDescription: String? {
        switch self {
        case .invalidImage(let message): return "Invalid image: \(message)"
        case .unsupportedImageFormat: return "Unsupported or unrecognized image format."
        case .imageTooLarge(let bytes): return "Image exceeds the configured size limit (\(bytes) bytes)."
        case .missingSource(let id): return "No image source is registered for \(id)."
        case .database(let message): return "Image metadata database error: \(message)"
        case .httpStatus(let status): return "Image server returned HTTP \(status)."
        case .emptyCandidates: return "The provider returned no suitable image candidates."
        case .networkUnavailable: return "Image downloads are disabled while the client is offline."
        case .fileSystem(let message): return "Image storage error: \(message)"
        case .processing(let message): return "Image processing error: \(message)"
        }
    }
}
