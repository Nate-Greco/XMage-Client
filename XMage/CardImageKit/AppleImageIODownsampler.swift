#if canImport(ImageIO) && canImport(CoreGraphics)
import Foundation
import CoreGraphics
import ImageIO

/// Apple-platform downsampler. Creates a derivative without decoding the full-sized
/// source image into a full-resolution bitmap first. Source originals are untouched.
public struct ImageIODownsampler: ImageProcessor {
    private let derivedRoot: URL
    private let processorVersion: Int

    public init(rootURL: URL, processorVersion: Int = 1) throws {
        self.derivedRoot = rootURL.appendingPathComponent("Derived/v\(processorVersion)", isDirectory: true)
        self.processorVersion = processorVersion
        try FileManager.default.createDirectory(
            at: derivedRoot,
            withIntermediateDirectories: true
        )
    }

    public func prepare(_ original: StoredImage, for request: ImageRequest) async throws -> StoredImage {
        if original.width <= request.targetWidth && original.height <= request.targetHeight {
            return original
        }

        let maxDimension = request.maxPixelDimension
        let sourceHash = original.id.sha256
        let ext = original.format == .png ? "png" : "jpg"
        let directory = derivedRoot.appendingPathComponent(String(sourceHash.prefix(2)), isDirectory: true)
        let destination = directory.appendingPathComponent("\(sourceHash)-\(maxDimension).\(ext)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: destination.path) {
            let data = try Data(contentsOf: destination, options: .mappedIfSafe)
            let inspection = try ImageInspector.inspect(data)
            let hash = SHA256Digest.hash(data)
            let asset = ImageAsset(
                id: ImageAssetID(sha256: hash),
                width: inspection.width,
                height: inspection.height,
                format: inspection.format,
                byteCount: Int64(data.count),
                relativePath: "Derived/v\(processorVersion)/\(sourceHash.prefix(2))/\(destination.lastPathComponent)"
            )
            return StoredImage(asset: asset, fileURL: destination)
        }

        guard let source = CGImageSourceCreateWithURL(original.fileURL as CFURL, nil) else {
            throw CardImageError.processing("ImageIO could not open the source image.")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CardImageError.processing("ImageIO could not create a downsampled image.")
        }

        let outputType = original.format == .png ? "public.png" as CFString : "public.jpeg" as CFString
        guard let destinationRef = CGImageDestinationCreateWithURL(destination as CFURL, outputType, 1, nil) else {
            throw CardImageError.processing("Could not create derivative image destination.")
        }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.90]
        CGImageDestinationAddImage(destinationRef, thumbnail, properties as CFDictionary)
        guard CGImageDestinationFinalize(destinationRef) else {
            try? FileManager.default.removeItem(at: destination)
            throw CardImageError.processing("Could not encode derivative image.")
        }

        let data = try Data(contentsOf: destination, options: .mappedIfSafe)
        let inspection = try ImageInspector.inspect(data)
        let hash = SHA256Digest.hash(data)
        let asset = ImageAsset(
            id: ImageAssetID(sha256: hash),
            width: inspection.width,
            height: inspection.height,
            format: inspection.format,
            byteCount: Int64(data.count),
            relativePath: "Derived/v\(processorVersion)/\(sourceHash.prefix(2))/\(destination.lastPathComponent)"
        )
        return StoredImage(asset: asset, fileURL: destination)
    }
}
#endif
