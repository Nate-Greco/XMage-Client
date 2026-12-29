#if canImport(MetalKit) && canImport(CoreGraphics)
import Foundation
import CoreGraphics
import Metal
import MetalKit

/// Optional GPU-side cache. Its lifetime/budget is independent of the disk store
/// and decoded CGImage cache.
public final class AppleMetalTextureCache: @unchecked Sendable {
    private final class Box: NSObject {
        let texture: MTLTexture
        init(_ texture: MTLTexture) { self.texture = texture }
    }

    private let cache = NSCache<NSString, Box>()
    private let loader: MTKTextureLoader

    public init(device: MTLDevice, totalCostLimit: Int = 256 * 1_024 * 1_024) {
        loader = MTKTextureLoader(device: device)
        cache.totalCostLimit = max(1, totalCostLimit)
    }

    public func texture(for image: CGImage, assetID: ImageAssetID) throws -> MTLTexture {
        let key = assetID.sha256 as NSString
        if let texture = cache.object(forKey: key) {
            return texture.texture
        }
        let options: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue)
        ]
        let texture = try loader.newTexture(cgImage: image, options: options)
        let cost = texture.width * texture.height * 4
        cache.setObject(Box(texture), forKey: key, cost: cost)
        return texture
    }

    public func removeAll() {
        cache.removeAllObjects()
    }
}
#endif
