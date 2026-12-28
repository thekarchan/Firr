import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

nonisolated struct ImageAsset: Codable, Equatable, Sendable {
  let originalPath: String
  let thumbnailPath: String
  let fingerprint: String
  let pixelWidth: Int
  let pixelHeight: Int
  let type: String
}

/// File ownership and model changes are serialized by the main actor.
/// Only descriptors and bounded thumbnails survive an ingestion operation.
@MainActor final class ImageAssetStore {
  enum Failure: LocalizedError {
    case invalidImage, invalidPath, symbolicLink, cannotEncode
    var errorDescription: String? {
      switch self {
      case .invalidImage: return NSLocalizedString("Unable to read this image.", comment: "")
      case .invalidPath, .symbolicLink: return NSLocalizedString("The image storage location is unavailable.", comment: "")
      case .cannotEncode: return NSLocalizedString("Unable to save this image.", comment: "")
      }
    }
  }
  static let thumbnailPixelLimit = 340
  let root: URL
  private let files = FileManager.default

  init(root: URL) { self.root = root.standardizedFileURL.resolvingSymlinksInPath() }

  func save(data: Data, type: String) throws -> ImageAsset {
    try autoreleasepool {
      guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
        throw Failure.invalidImage
      }
      let dimensions = try dimensions(source)
      let fingerprint = Self.fingerprint(data: data, type: type)
      let asset = descriptor(fingerprint: fingerprint, type: type, width: dimensions.0, height: dimensions.1)
      try prepareDirectories()
      let original = try url(for: asset.originalPath)
      let thumbnail = try url(for: asset.thumbnailPath)
      let existed = files.fileExists(atPath: original.path)
      do {
        if !existed { try data.write(to: original, options: .atomic) }
        if !files.fileExists(atPath: thumbnail.path) { try writeThumbnail(source: source, to: thumbnail) }
        return asset
      } catch {
        if !existed { try? files.removeItem(at: original) }
        throw error
      }
    }
  }

  func save(image: CGImage) throws -> ImageAsset {
    try autoreleasepool {
      let data: Data
      do { data = try AnnotationRenderer.pngData(for: image) }
      catch { throw Failure.cannotEncode }
      return try save(pngData: data, image: image)
    }
  }

  func save(pngData: Data, image: CGImage) throws -> ImageAsset {
    try autoreleasepool {
      let type = UTType.png.identifier
      let fingerprint = Self.fingerprint(data: pngData, type: type)
      let asset = descriptor(fingerprint: fingerprint, type: type, width: image.width, height: image.height)
      try prepareDirectories()
      let original = try url(for: asset.originalPath), thumbnail = try url(for: asset.thumbnailPath)
      let existed = files.fileExists(atPath: original.path)
      do {
        if !existed { try pngData.write(to: original, options: .atomic) }
        if !files.fileExists(atPath: thumbnail.path) { try writeThumbnail(image: image, to: thumbnail) }
        return asset
      } catch {
        if !existed { try? files.removeItem(at: original) }
        throw error
      }
    }
  }

  static func isHexDigest(_ value: some StringProtocol) -> Bool {
    let utf8 = value.utf8
    guard utf8.count == 64 else { return false }
    for b in utf8 {
      guard (b >= 48 && b <= 57) || (b >= 97 && b <= 102) else { return false }
    }
    return true
  }

  private static func isValidAssetFilename(_ name: Substring) -> Bool {
    guard let dot = name.lastIndex(of: ".") else { return false }
    let ext = name[name.index(after: dot)...]
    guard ext == "png" || ext == "tiff" || ext == "jpg" || ext == "heic" || ext == "image" else { return false }
    return isHexDigest(name[..<dot])
  }

  func url(for path: String) throws -> URL {
    guard root.isFileURL else { throw Failure.invalidPath }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0] == "originals" || parts[0] == "thumbnails",
          Self.isValidAssetFilename(parts[1]) else {
      throw Failure.invalidPath
    }
    let directory = root.appending(path: String(parts[0]), directoryHint: .isDirectory)
    let url = directory.appending(path: String(parts[1]))
    for candidate in [root, directory, url] {
      if (try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw Failure.symbolicLink }
    }
    return url
  }

  func data(for path: String) throws -> Data { try Data(contentsOf: url(for: path), options: .mappedIfSafe) }

  func image(for path: String, maximumPixelSize: Int) -> CGImage? {
    guard maximumPixelSize > 0, let url = try? url(for: path),
          let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
      kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary)
  }

  /// Call only after the corresponding model transaction has committed.
  /// Unknown files are preserved; only content-addressed files owned by this store are removed.
  @discardableResult func removeUnreferenced(keeping paths: Set<String>) throws -> Int {
    var removed = 0
    for file in try storedFiles() where !paths.contains(file.path) {
      try files.removeItem(at: file.url)
      removed += 1
    }
    return removed
  }

  func storedFiles() throws -> [(path: String, url: URL)] {
    guard root.isFileURL else { return [] }
    if (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return [] }
    var result: [(String, URL)] = []
    for directory in ["originals", "thumbnails"] {
      let folder = root.appending(path: directory, directoryHint: .isDirectory)
      if (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw Failure.symbolicLink }
      guard files.fileExists(atPath: folder.path) else { continue }
      for candidate in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
        let name = candidate.lastPathComponent
        guard Self.isValidAssetFilename(name[...]),
              let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isSymbolicLink != true, values.isRegularFile == true else { continue }
        result.append((directory + "/" + name, candidate))
      }
    }
    return result
  }

  var byteCount: Int64 {
    guard root.isFileURL,
          (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return 0 }
    return ["originals", "thumbnails"].reduce(Int64(0)) { total, folder in
      let directory = root.appending(path: folder, directoryHint: .isDirectory)
      guard (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
            let urls = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey]) else { return total }
      return total + urls.reduce(Int64(0)) { bytes, candidate in
        let name = candidate.lastPathComponent
        guard Self.isValidAssetFilename(name[...]),
              let values = try? candidate.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
              values.isSymbolicLink != true else { return bytes }
        return bytes + Int64(values.fileSize ?? 0)
      }
    }
  }

  private func prepareDirectories() throws {
    guard root.isFileURL else { throw Failure.invalidPath }
    for directory in ["originals", "thumbnails", "staging"] {
      let url = root.appending(path: directory, directoryHint: .isDirectory)
      if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw Failure.symbolicLink }
      try files.createDirectory(at: url, withIntermediateDirectories: true)
    }
  }
  private func descriptor(fingerprint: String, type: String, width: Int, height: Int) -> ImageAsset {
    let suffix: String
    switch type {
    case UTType.png.identifier: suffix = "png"
    case UTType.tiff.identifier: suffix = "tiff"
    case UTType.jpeg.identifier: suffix = "jpg"
    case UTType.heic.identifier: suffix = "heic"
    default: suffix = "image"
    }
    return ImageAsset(originalPath: "originals/\(fingerprint).\(suffix)", thumbnailPath: "thumbnails/\(fingerprint).png",
                      fingerprint: fingerprint, pixelWidth: width, pixelHeight: height, type: type)
  }
  private func dimensions(_ source: CGImageSource) throws -> (Int, Int) {
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { throw Failure.invalidImage }
    return (width, height)
  }
  private func writeThumbnail(image: CGImage, to url: URL) throws {
    let maxSide = max(image.width, image.height)
    let thumbnail: CGImage
    if maxSide <= Self.thumbnailPixelLimit {
      thumbnail = image
    } else {
      let scale = Double(Self.thumbnailPixelLimit) / Double(maxSide)
      let width = max(1, Int((Double(image.width) * scale).rounded()))
      let height = max(1, Int((Double(image.height) * scale).rounded()))
      let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
      guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw Failure.cannotEncode
      }
      context.interpolationQuality = .high
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      guard let scaled = context.makeImage() else { throw Failure.cannotEncode }
      thumbnail = scaled
    }
    try writeThumbnailImage(thumbnail, to: url)
  }
  private func writeThumbnail(source: CGImageSource, to url: URL) throws {
    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: Self.thumbnailPixelLimit, kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary) else { throw Failure.invalidImage }
    try writeThumbnailImage(thumbnail, to: url)
  }
  private func writeThumbnailImage(_ thumbnail: CGImage, to url: URL) throws {
    let temporary = root.appending(path: "staging/\(UUID().uuidString).png")
    defer { try? files.removeItem(at: temporary) }
    guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.png.identifier as CFString, 1, nil) else {
      throw Failure.cannotEncode
    }
    CGImageDestinationAddImage(destination, thumbnail, nil)
    guard CGImageDestinationFinalize(destination) else { throw Failure.cannotEncode }
    try files.moveItem(at: temporary, to: url)
  }
  nonisolated static func fingerprint(data: Data, type: String) -> String {
    var hash = SHA256()
    hash.update(data: Data(type.utf8))
    hash.update(data: data)
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
