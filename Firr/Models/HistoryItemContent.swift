import Foundation
import SwiftData

@Model
class HistoryItemContent {
  var type: String = ""
  // Kept for backward-compatible, additive migration and all non-image formats.
  var value: Data?
  var assetPath: String?
  var thumbnailPath: String?
  var imageFingerprint: String?
  var pixelWidth: Int?
  var pixelHeight: Int?

  @Relationship
  var item: HistoryItem?

  init(type: String, value: Data? = nil) {
    self.type = type
    self.value = value
  }

  init(asset: ImageAsset) {
    type = asset.type
    apply(asset)
  }

  var isImage: Bool { StorageType.images.types.contains { $0.rawValue == type } }
  var asset: ImageAsset? {
    guard let assetPath, let thumbnailPath, let imageFingerprint, let pixelWidth, let pixelHeight else { return nil }
    return ImageAsset(originalPath: assetPath, thumbnailPath: thumbnailPath, fingerprint: imageFingerprint,
                      pixelWidth: pixelWidth, pixelHeight: pixelHeight, type: type)
  }
  func apply(_ asset: ImageAsset) {
    assetPath = asset.originalPath
    thumbnailPath = asset.thumbnailPath
    imageFingerprint = asset.fingerprint
    pixelWidth = asset.pixelWidth
    pixelHeight = asset.pixelHeight
    value = nil
  }
  func restoreInlineData(_ data: Data) {
    value = data
    assetPath = nil; thumbnailPath = nil; imageFingerprint = nil; pixelWidth = nil; pixelHeight = nil
  }
  @MainActor func resolvedData(in store: ImageAssetStore) -> Data? {
    if let value { return value }
    guard let assetPath else { return nil }
    return try? store.data(for: assetPath)
  }
  func payloadMatches(_ other: HistoryItemContent) -> Bool {
    guard type == other.type else { return false }
    if imageFingerprint != nil || other.imageFingerprint != nil {
      let left = imageFingerprint ?? value.map { ImageAssetStore.fingerprint(data: $0, type: type) }
      let right = other.imageFingerprint ?? other.value.map { ImageAssetStore.fingerprint(data: $0, type: type) }
      return left != nil && left == right
    }
    return value == other.value
  }
}
