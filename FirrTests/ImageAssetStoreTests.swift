import Testing
import AppKit
import ImageIO
import UniformTypeIdentifiers
@testable import Firr

@MainActor struct ImageAssetStoreTests {
  private func directory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.ImageAssets.\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }
  private func image() throws -> CGImage {
    let space = CGColorSpaceCreateDeviceRGB()
    let context = try #require(CGContext(data: nil, width: 1600, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1600, height: 800))
    return try #require(context.makeImage())
  }

  @Test func storesOriginalAndBoundedThumbnailAndReopens() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ImageAssetStore(root: root)
    let asset = try store.save(image: image())
    #expect(asset.pixelWidth == 1600 && asset.pixelHeight == 800)
    let original = try store.data(for: asset.originalPath)
    #expect(!original.isEmpty)
    let reopened = ImageAssetStore(root: root)
    let thumb = try #require(reopened.image(for: asset.thumbnailPath, maximumPixelSize: 340))
    #expect(thumb.width <= 340 && thumb.height <= 340)
    #expect(thumb.width == 2 * thumb.height)
    #expect(try reopened.data(for: asset.originalPath) == original)
    let preview = try #require(reopened.image(for: asset.originalPath, maximumPixelSize: 600))
    #expect(preview.width <= 600 && preview.height <= 600)
  }

  @Test func sameContentDeduplicatesAndReferencedAssetsSurviveCleanup() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ImageAssetStore(root: root)
    let first = try store.save(image: image())
    let bytes = try store.data(for: first.originalPath)
    let second = try store.save(data: bytes, type: UTType.png.identifier)
    #expect(first == second)
    #expect(try store.removeUnreferenced(keeping: [first.originalPath, first.thumbnailPath]) == 0)
    #expect(try store.removeUnreferenced(keeping: []) == 2)
    #expect(!FileManager.default.fileExists(atPath: try store.url(for: first.originalPath).path))
  }

  @Test func rejectsTraversalRemoteRootsAndSymlinkEscapes() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ImageAssetStore(root: root)
    #expect(throws: ImageAssetStore.Failure.self) { try store.url(for: "../secret.png") }
    #expect(throws: ImageAssetStore.Failure.self) { try store.url(for: "/tmp/image.png") }
    let remote = ImageAssetStore(root: URL(string: "https://example.invalid/assets")!)
    #expect(throws: ImageAssetStore.Failure.self) { try remote.url(for: "originals/" + String(repeating: "a", count: 64) + ".png") }
    let asset = try store.save(image: image())
    let original = try store.url(for: asset.originalPath)
    let outside = root.appending(path: "preserve.txt")
    try Data("preserve".utf8).write(to: outside)
    try FileManager.default.removeItem(at: original)
    try FileManager.default.createSymbolicLink(at: original, withDestinationURL: outside)
    #expect(throws: ImageAssetStore.Failure.self) { try store.data(for: asset.originalPath) }
    _ = try store.removeUnreferenced(keeping: [])
    #expect(try String(contentsOf: outside, encoding: .utf8) == "preserve")
  }

  @Test func invalidImagesDoNotCreateFilesAndUnknownFilesArePreserved() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ImageAssetStore(root: root)
    #expect(throws: ImageAssetStore.Failure.self) { try store.save(data: Data("not an image".utf8), type: UTType.png.identifier) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    let asset = try store.save(image: image())
    let folder = try store.url(for: asset.originalPath).deletingLastPathComponent()
    let unknown = folder.appending(path: "keep-me.txt")
    try Data("keep".utf8).write(to: unknown)
    _ = try store.removeUnreferenced(keeping: [])
    #expect(FileManager.default.fileExists(atPath: unknown.path))
  }
}
