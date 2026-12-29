import Foundation

public protocol ImageProvider: Sendable {
    func candidates(for request: ImageRequest) async throws -> [RemoteImageCandidate]
}

public protocol ScryfallImageCatalog: Sendable {
    func imageRecord(for printingID: PrintingID, faceIndex: Int) async throws -> ScryfallImageRecord?
    func printingID(setCode: String, collectorNumber: String, cardName: String) async throws -> PrintingID?
}

public protocol ScryfallImageCatalogWriter: ScryfallImageCatalog {
    func upsert(_ records: [ScryfallImageRecord]) async throws
}

public struct ScryfallImageURIs: Sendable, Equatable {
    public let small: URL?
    public let normal: URL?
    public let large: URL?
    public let png: URL?

    public init(small: URL? = nil, normal: URL? = nil, large: URL? = nil, png: URL? = nil) {
        self.small = small
        self.normal = normal
        self.large = large
        self.png = png
    }
}

/// A normalized subset of a Scryfall printing/face record.
/// Populate this from Scryfall bulk-data records; the image pipeline itself does not
/// perform a Scryfall API lookup for every card request.
public struct ScryfallImageRecord: Sendable, Equatable {
    public let printingID: PrintingID
    public let faceIndex: Int
    public let imageURIs: ScryfallImageURIs
    public let artCropURI: URL?
    public let borderCropURI: URL?
    public let cardName: String?
    public let setCode: String?
    public let collectorNumber: String?

    public init(
        printingID: PrintingID,
        faceIndex: Int = 0,
        imageURIs: ScryfallImageURIs = .init(),
        artCropURI: URL? = nil,
        borderCropURI: URL? = nil,
        cardName: String? = nil,
        setCode: String? = nil,
        collectorNumber: String? = nil
    ) {
        self.printingID = printingID
        self.faceIndex = faceIndex
        self.imageURIs = imageURIs
        self.artCropURI = artCropURI
        self.borderCropURI = borderCropURI
        self.cardName = cardName
        self.setCode = setCode
        self.collectorNumber = collectorNumber
    }
}

public actor InMemoryScryfallImageCatalog: ScryfallImageCatalogWriter {
    private var records: [String: ScryfallImageRecord] = [:]

    public init(records: [ScryfallImageRecord] = []) {
        for record in records {
            self.records[Self.key(record.printingID, record.faceIndex)] = record
        }
    }

    public func upsert(_ record: ScryfallImageRecord) {
        records[Self.key(record.printingID, record.faceIndex)] = record
    }

    public func upsert(_ newRecords: [ScryfallImageRecord]) {
        for record in newRecords {
            records[Self.key(record.printingID, record.faceIndex)] = record
        }
    }

    public func imageRecord(for printingID: PrintingID, faceIndex: Int) -> ScryfallImageRecord? {
        records[Self.key(printingID, faceIndex)]
    }

    public func printingID(setCode: String, collectorNumber: String, cardName: String) -> PrintingID? {
        let matches = records.values.filter {
            $0.faceIndex == 0
                && $0.setCode?.caseInsensitiveCompare(setCode) == .orderedSame
                && $0.collectorNumber?.caseInsensitiveCompare(collectorNumber) == .orderedSame
                && $0.cardName?.caseInsensitiveCompare(cardName) == .orderedSame
        }
        return matches.count == 1 ? matches[0].printingID : nil
    }

    private static func key(_ printingID: PrintingID, _ faceIndex: Int) -> String {
        "\(printingID.rawValue)#\(faceIndex)"
    }
}

public struct ScryfallImageProvider: ImageProvider {
    private let catalog: any ScryfallImageCatalog

    public init(catalog: any ScryfallImageCatalog) {
        self.catalog = catalog
    }

    public func candidates(for request: ImageRequest) async throws -> [RemoteImageCandidate] {
        guard let record = try await catalog.imageRecord(
            for: request.printingID,
            faceIndex: request.faceIndex
        ) else { return [] }

        let prefix = "scryfall|\(request.printingID.rawValue)|\(request.faceIndex)|\(request.purpose.rawValue)"
        switch request.purpose {
        case .artwork:
            guard let url = record.artCropURI else { return [] }
            return [candidate(url, id: "\(prefix)|art_crop", purpose: .artwork, name: "art_crop")]
        case .borderCrop:
            guard let url = record.borderCropURI else { return [] }
            return [candidate(url, id: "\(prefix)|border_crop", purpose: .borderCrop, name: "border_crop")]
        case .fullCard:
            let uris = record.imageURIs
            var result: [RemoteImageCandidate] = []
            if let url = uris.small {
                result.append(candidate(url, id: "\(prefix)|small", purpose: .fullCard, width: 146, height: 204, name: "small"))
            }
            if let url = uris.normal {
                result.append(candidate(url, id: "\(prefix)|normal", purpose: .fullCard, width: 488, height: 680, name: "normal"))
            }
            if let url = uris.large {
                result.append(candidate(url, id: "\(prefix)|large", purpose: .fullCard, width: 672, height: 936, name: "large"))
            }
            if let url = uris.png {
                result.append(candidate(url, id: "\(prefix)|png", purpose: .fullCard, width: 745, height: 1040, format: .png, name: "png"))
            }
            return result
        }
    }

    private func candidate(
        _ url: URL,
        id: String,
        purpose: ImagePurpose,
        width: Int? = nil,
        height: Int? = nil,
        format: ImageFormat? = nil,
        name: String
    ) -> RemoteImageCandidate {
        RemoteImageCandidate(
            id: ImageSourceID(id),
            url: url,
            purpose: purpose,
            width: width,
            height: height,
            format: format,
            providerName: "Scryfall",
            rendition: name
        )
    }
}
