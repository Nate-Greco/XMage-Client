import Foundation

public struct ScryfallImportReport: Sendable, Equatable {
    public let cardRecordsRead: Int
    public let faceRecordsWritten: Int
    public let recordsWithoutImages: Int
    public let malformedLines: Int

    public init(
        cardRecordsRead: Int,
        faceRecordsWritten: Int,
        recordsWithoutImages: Int,
        malformedLines: Int
    ) {
        self.cardRecordsRead = cardRecordsRead
        self.faceRecordsWritten = faceRecordsWritten
        self.recordsWithoutImages = recordsWithoutImages
        self.malformedLines = malformedLines
    }
}

/// Streams a Scryfall JSONL bulk file in bounded chunks and writes face/image URI
/// records to a local catalog. It never downloads image bytes during metadata import.
public struct ScryfallBulkImageImporter: Sendable {
    public let batchSize: Int
    public let skipsMalformedLines: Bool

    public init(batchSize: Int = 250, skipsMalformedLines: Bool = true) {
        self.batchSize = max(1, batchSize)
        self.skipsMalformedLines = skipsMalformedLines
    }

    public func importJSONL(
        from fileURL: URL,
        into catalog: any ScryfallImageCatalogWriter
    ) async throws -> ScryfallImportReport {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var buffer = Data()
        var cardsRead = 0
        var facesWritten = 0
        var withoutImages = 0
        var malformed = 0
        var batch: [ScryfallImageRecord] = []

        func consumeLine(_ lineData: Data) async throws {
            guard !lineData.isEmpty else { return }
            do {
                let card = try JSONDecoder().decode(BulkCardRecord.self, from: lineData)
                cardsRead += 1
                let records = card.normalizedImageRecords()
                if records.isEmpty {
                    withoutImages += 1
                } else {
                    batch.append(contentsOf: records)
                    if batch.count >= batchSize {
                        try await catalog.upsert(batch)
                        facesWritten += batch.count
                        batch.removeAll(keepingCapacity: true)
                    }
                }
            } catch {
                malformed += 1
                if !skipsMalformedLines { throw error }
            }
        }

        while true {
            let chunk = try handle.read(upToCount: 64 * 1_024) ?? Data()
            if !chunk.isEmpty { buffer.append(chunk) }

            while let newlineIndex = buffer.firstIndex(of: 0x0a) {
                let line = Data(buffer[..<newlineIndex])
                buffer.removeSubrange(...newlineIndex)
                try await consumeLine(line)
            }

            if chunk.isEmpty { break }
        }

        if !buffer.isEmpty {
            try await consumeLine(buffer)
        }
        if !batch.isEmpty {
            try await catalog.upsert(batch)
            facesWritten += batch.count
        }

        return ScryfallImportReport(
            cardRecordsRead: cardsRead,
            faceRecordsWritten: facesWritten,
            recordsWithoutImages: withoutImages,
            malformedLines: malformed
        )
    }
}

private struct BulkCardRecord: Decodable {
    let id: String
    let name: String?
    let setCode: String?
    let collectorNumber: String?
    let imageURIs: BulkImageURIs?
    let cardFaces: [BulkCardFace]?

    enum CodingKeys: String, CodingKey {
        case id, name
        case setCode = "set"
        case collectorNumber = "collector_number"
        case imageURIs = "image_uris"
        case cardFaces = "card_faces"
    }

    func normalizedImageRecords() -> [ScryfallImageRecord] {
        let printingID = PrintingID(id)
        if let faces = cardFaces, !faces.isEmpty {
            return faces.enumerated().compactMap { index, face in
                guard let uris = face.imageURIs else { return nil }
                return ScryfallImageRecord(
                    printingID: printingID,
                    faceIndex: index,
                    imageURIs: uris.renditions,
                    artCropURI: uris.artCrop,
                    borderCropURI: uris.borderCrop,
                    cardName: name,
                    setCode: setCode,
                    collectorNumber: collectorNumber
                )
            }
        }
        guard let uris = imageURIs else { return [] }
        return [ScryfallImageRecord(
            printingID: printingID,
            faceIndex: 0,
            imageURIs: uris.renditions,
            artCropURI: uris.artCrop,
            borderCropURI: uris.borderCrop,
            cardName: name,
            setCode: setCode,
            collectorNumber: collectorNumber
        )]
    }
}

private struct BulkCardFace: Decodable {
    let imageURIs: BulkImageURIs?
    enum CodingKeys: String, CodingKey { case imageURIs = "image_uris" }
}

private struct BulkImageURIs: Decodable {
    let small: URL?
    let normal: URL?
    let large: URL?
    let png: URL?
    let artCrop: URL?
    let borderCrop: URL?

    enum CodingKeys: String, CodingKey {
        case small, normal, large, png
        case artCrop = "art_crop"
        case borderCrop = "border_crop"
    }

    var renditions: ScryfallImageURIs {
        ScryfallImageURIs(small: small, normal: normal, large: large, png: png)
    }
}
