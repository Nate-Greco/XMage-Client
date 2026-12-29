import Foundation

public protocol ImageMetadataStore: Sendable {
    func assetID(forSource sourceID: ImageSourceID, matchingURI: String?) async throws -> ImageAssetID?
    func asset(for id: ImageAssetID) async throws -> ImageAsset?
    func record(asset: ImageAsset, forSource sourceID: ImageSourceID, sourceURI: String?) async throws
    func touch(assetID: ImageAssetID, at date: Date) async throws
    func setPinned(_ pinned: Bool, sourceID: ImageSourceID) async throws
    func isPinned(sourceID: ImageSourceID) async throws -> Bool
    func assetRecords() async throws -> [StoredAssetRecord]
    func removeAsset(_ id: ImageAssetID) async throws
}
