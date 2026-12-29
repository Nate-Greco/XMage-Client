#if canImport(CoreGraphics) && canImport(ImageIO)
import Foundation
import CoreGraphics
import ImageIO

/// Thread-safe decoded bitmap cache for Apple frontends. The memory budget is
/// measured as estimated decoded RGBA bytes rather than compressed file size.
public final class AppleDecodedImageCache: @unchecked Sendable {
    private final class Box: NSObject {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let cache = NSCache<NSString, Box>()

    public init(totalCostLimit: Int = 192 * 1_024 * 1_024) {
        cache.totalCostLimit = max(1, totalCostLimit)
    }

    public func image(for storedImage: StoredImage) throws -> CGImage {
        let key = storedImage.id.sha256 as NSString
        if let cached = cache.object(forKey: key) {
            return cached.image
        }
        guard let source = CGImageSourceCreateWithURL(storedImage.fileURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CardImageError.processing("Could not decode cached image at \(storedImage.fileURL.lastPathComponent).")
        }
        let bytesPerPixel = max(1, (image.bitsPerPixel + 7) / 8)
        let cost = image.bytesPerRow * image.height
        cache.setObject(Box(image), forKey: key, cost: max(cost, image.width * image.height * bytesPerPixel))
        return image
    }

    public func removeAll() {
        cache.removeAllObjects()
    }
}
#endif
