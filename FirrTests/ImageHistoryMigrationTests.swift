import Testing
import SwiftData
import AppKit
import UniformTypeIdentifiers
@testable import Firr

/// Persisted fields and inverse relationships of the pre-feature, unversioned store.
private enum LegacyImageSchema {
  @Model final class HistoryItem {
    var application: String?
    var firstCopiedAt: Date = Date.now
    var lastCopiedAt: Date = Date.now
    var numberOfCopies: Int = 1
    var pin: String?
    var title = ""
    @Relationship(deleteRule: .cascade, inverse: \HistoryItemContent.item)
    var contents: [HistoryItemContent] = []
    init(title: String, contents: [HistoryItemContent]) { self.title = title; self.contents = contents }
  }
  @Model final class HistoryItemContent {
    var type: String = ""
    var value: Data?
    @Relationship var item: HistoryItem?
    init(type: String, value: Data) { self.type = type; self.value = value }
  }
}

@MainActor struct ImageHistoryMigrationTests {
  private func directory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.ImageMigration.\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }
  private func png(width: Int = 640) throws -> Data {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 320, bitsPerSample: 8,
                                          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(rep.representation(using: .png, properties: [:]))
  }

  @Test func migratesLegacyStoreAndPreservesPinsTextAndOriginalBytes() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "history.sqlite"), data = try png()
    try autoreleasepool {
      let container = try ModelContainer(for: LegacyImageSchema.HistoryItem.self, configurations: ModelConfiguration(url: url))
      let image = LegacyImageSchema.HistoryItem(title: "existing OCR title", contents: [
        LegacyImageSchema.HistoryItemContent(type: UTType.png.identifier, value: data)
      ])
      image.pin = "b"
      image.numberOfCopies = 7
      container.mainContext.insert(image)
      let text = LegacyImageSchema.HistoryItem(title: "keep text", contents: [
        LegacyImageSchema.HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("keep text".utf8))
      ])
      container.mainContext.insert(text)
      try container.mainContext.save()
    }
    try autoreleasepool {
      let storage = try Storage(storeURL: url)
      #expect(try storage.migrateImagesToDisk() == 1)
      #expect(try storage.migrateImagesToDisk() == 0)
      let items = try storage.context.fetch(FetchDescriptor<HistoryItem>())
      #expect(items.count == 2)
      let image = try #require(items.first(where: { $0.pin == "b" }))
      #expect(image.title == "existing OCR title" && image.numberOfCopies == 7)
      let content = try #require(image.contents.first)
      #expect(content.value == nil)
      #expect(content.asset != nil)
      #expect(content.resolvedData(in: storage.assets) == data)
      let text = try #require(items.first(where: { $0.title == "keep text" }))
      #expect(text.contents.first?.value == Data("keep text".utf8))
    }
    let reopened = try Storage(storeURL: url)
    let contents = try reopened.context.fetch(FetchDescriptor<HistoryItemContent>())
    let foundImage = contents.first { $0.isImage }
    let image = try #require(foundImage)
    #expect(image.value == nil && image.resolvedData(in: reopened.assets) == data)
  }

  @Test func cleanupKeepsSharedImageUntilLastReferencingRecordIsDeleted() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = try Storage(storeURL: root.appending(path: "history.sqlite"))
    let asset = try storage.assets.save(data: png(), type: UTType.png.identifier)
    let first = HistoryItem(contents: [HistoryItemContent(asset: asset)])
    let second = HistoryItem(contents: [HistoryItemContent(asset: asset)])
    second.pin = "b"
    storage.context.insert(first); storage.context.insert(second)
    try storage.saveAndCollectImages()
    storage.context.delete(first)
    try storage.saveAndCollectImages()
    #expect(FileManager.default.fileExists(atPath: try storage.assets.url(for: asset.originalPath).path))
    storage.context.delete(second)
    try storage.saveAndCollectImages()
    #expect(!FileManager.default.fileExists(atPath: try storage.assets.url(for: asset.originalPath).path))
    #expect(!FileManager.default.fileExists(atPath: try storage.assets.url(for: asset.thumbnailPath).path))
  }

  @Test func failedFileMigrationKeepsInlineDataAndCanResume() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = try Storage(storeURL: root.appending(path: "history.sqlite")), data = try png()
    let content = HistoryItemContent(type: UTType.png.identifier, value: data)
    let item = HistoryItem(contents: [content])
    storage.context.insert(item)
    try storage.context.save()
    let outside = root.appending(path: "preserve")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: storage.assets.root, withIntermediateDirectories: true)
    let link = storage.assets.root.appending(path: "originals")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    #expect(throws: ImageAssetStore.Failure.self) { try storage.migrateImagesToDisk() }
    #expect(content.value == data && content.asset == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    try FileManager.default.removeItem(at: link)
    #expect(try storage.migrateImagesToDisk() == 1)
    #expect(content.value == nil && content.resolvedData(in: storage.assets) == data)
  }

  @Test(arguments: ["public.png", "public.tiff", "public.jpeg", "public.heic"])
  func migratesSupportedTypesFromDiskWithoutChangingOtherContents(type: String) throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "history.sqlite"), data = try png()
    try autoreleasepool {
      let storage = try Storage(storeURL: url)
      let asset = try storage.assets.save(data: data, type: type)
      let diskImage = HistoryItemContent(asset: asset)
      // An existing disk reference must not be replaced even if inline bytes remain.
      diskImage.value = Data("preserve existing representation".utf8)
      storage.context.insert(HistoryItem(contents: [
        HistoryItemContent(type: type, value: data),
        diskImage,
        HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: data),
        HistoryItemContent(type: type, value: Data("invalid image".utf8)),
        HistoryItemContent(type: type)
      ]))
      try storage.context.save()
    }
    // Reopen so the predicate must execute against persisted rows, not just pending models.
    let storage = try Storage(storeURL: url)
    #expect(try storage.migrateImagesToDisk() == 1)
    #expect(try storage.migrateImagesToDisk() == 0)
    let contents = try storage.context.fetch(FetchDescriptor<HistoryItemContent>())
    #expect(contents.count == 5)
    #expect(contents.filter { $0.assetPath != nil }.count == 2)
    #expect(contents.contains { $0.type == type && $0.value == nil && $0.resolvedData(in: storage.assets) == data })
    #expect(contents.contains { $0.assetPath != nil && $0.value == Data("preserve existing representation".utf8) })
    #expect(contents.contains { $0.type == NSPasteboard.PasteboardType.string.rawValue && $0.value == data })
    #expect(contents.contains { $0.type == type && $0.assetPath == nil && $0.value == Data("invalid image".utf8) })
    #expect(contents.contains { $0.type == type && $0.assetPath == nil && $0.value == nil })
  }

  @Test func recoveryQuarantinesImagesAndProjectsBeforeCollectingUnreferencedFiles() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appending(path: "Storage.sqlite")
    let data = try png()
    let (asset, draft) = try autoreleasepool {
      let storage = try Storage(storeURL: database)
      let asset = try storage.assets.save(data: data, type: UTType.png.identifier)
      let archive = try AnnotationSession(image: AnnotationEditorCoordinator.decode(data)).archive()
      let draft = UUID()
      try storage.documents.write(archive, key: asset.fingerprint)
      try storage.documents.write(archive, key: draft.uuidString, draft: true)
      storage.context.insert(HistoryItem(contents: [HistoryItemContent(asset: asset)]))
      try storage.context.save()
      return (asset, draft)
    }
    let corruption = Data("corrupted database".utf8)
    try corruption.write(to: database, options: .atomic)
    for suffix in ["-wal", "-shm"] {
      let sidecar = root.appending(path: database.lastPathComponent + suffix)
      if FileManager.default.fileExists(atPath: sidecar.path) { try FileManager.default.removeItem(at: sidecar) }
    }
    let recovered = try Storage(recoveringStoreAt: database)
    #expect(try recovered.context.fetchCount(FetchDescriptor<HistoryItem>()) == 0)
    #expect(try recovered.assets.storedFiles().isEmpty)
    #expect(try recovered.documents.projectFiles().isEmpty)
    #expect(recovered.documents.draftIDs() == [draft])

    let quarantine = root.appending(path: "QuarantinedHistory")
    let snapshots = try FileManager.default.contentsOfDirectory(at: quarantine, includingPropertiesForKeys: nil)
    #expect(snapshots.count == 1)
    let snapshot = try #require(snapshots.first)
    #expect(try Data(contentsOf: snapshot.appending(path: "Storage.sqlite")) == corruption)
    let archivedAssets = ImageAssetStore(root: snapshot.appending(path: "ImageAssets"))
    #expect(try archivedAssets.data(for: asset.originalPath) == data)
    #expect(try archivedAssets.storedFiles().count == 2)
    let archivedDocuments = CanvasDocumentStore(root: snapshot.appending(path: "CanvasDocuments"))
    #expect(try archivedDocuments.read(key: asset.fingerprint) != nil)
    try recovered.collectUnusedImages()
    #expect(try archivedAssets.data(for: asset.originalPath) == data)
    try recovered.deleteHistory(includingPinned: false)
    try recovered.finishManualHistoryCleanup()
    #expect(!FileManager.default.fileExists(atPath: quarantine.path))
    #expect(recovered.documents.draftIDs() == [draft])
  }

  @Test func startupFinishesInterruptedQuarantineBeforeOpeningDatabase() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appending(path: "Storage.sqlite")
    let quarantine = root.appending(path: "QuarantinedHistory")
    let pending = quarantine.appending(path: "Pending")
    let staging = quarantine.appending(path: "Staging")
    try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    let names = ["Storage.sqlite", "Storage.sqlite-wal", "Storage.sqlite-shm"]
    for name in names {
      let file = root.appending(path: name)
      try Data(name.utf8).write(to: file)
      try FileManager.default.linkItem(at: file, to: pending.appending(path: name))
    }
    // Simulate interruption after one source link was already removed.
    try FileManager.default.removeItem(at: database)
    let recovered = try Storage(recoveringStoreAt: database)
    #expect(try recovered.context.fetchCount(FetchDescriptor<HistoryItem>()) == 0)
    let snapshots = try FileManager.default.contentsOfDirectory(at: quarantine, includingPropertiesForKeys: nil)
    #expect(snapshots.count == 1)
    let snapshot = try #require(snapshots.first)
    for name in names {
      #expect(try Data(contentsOf: snapshot.appending(path: name)) == Data(name.utf8))
    }
  }

  @Test func failedSnapshotLeavesSourceFilesForRecoveryRetry() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appending(path: "Storage.sqlite")
    let corruption = Data("corrupted database".utf8)
    try corruption.write(to: database)
    let images = root.appending(path: "ImageAssets")
    let assets = ImageAssetStore(root: images)
    let data = try png()
    let asset = try assets.save(data: data, type: UTType.png.identifier)
    let quarantine = root.appending(path: "QuarantinedHistory")
    let staging = quarantine.appending(path: "Staging")
    let target = root.appending(path: "Keep")
    try FileManager.default.createDirectory(at: quarantine, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: staging, withDestinationURL: target)

    #expect(throws: ImageAssetStore.Failure.self) { try Storage(recoveringStoreAt: database) }
    #expect(try Data(contentsOf: database) == corruption)
    #expect(try assets.data(for: asset.originalPath) == data)
    try FileManager.default.removeItem(at: staging)
    let recovered = try Storage(recoveringStoreAt: database)
    #expect(try recovered.context.fetchCount(FetchDescriptor<HistoryItem>()) == 0)
    let snapshots = try FileManager.default.contentsOfDirectory(at: quarantine, includingPropertiesForKeys: nil)
    let snapshot = try #require(snapshots.first)
    #expect(try ImageAssetStore(root: snapshot.appending(path: "ImageAssets")).data(for: asset.originalPath) == data)
  }

  @Test(arguments: [false, true])
  func manualCleanupDeletesLegacyQuarantineAndPreservesLiveReferences(includingPinned: Bool) throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appending(path: "Storage.sqlite")
    let storage = try Storage(storeURL: database)
    let asset = try storage.assets.save(data: png(), type: UTType.png.identifier)
    let archive = try AnnotationSession(image: AnnotationEditorCoordinator.decode(png())).archive()
    let pinned = HistoryItem(contents: [HistoryItemContent(asset: asset)])
    pinned.pin = "b"
    storage.context.insert(pinned)
    storage.context.insert(HistoryItem(contents: [HistoryItemContent(asset: asset)]))
    try storage.context.save()
    try storage.documents.write(archive, key: asset.fingerprint)
    let draft = UUID()
    try storage.documents.write(archive, key: draft.uuidString, draft: true)
    let exported = root.appending(path: "Export.png")
    let unrelated = root.appending(path: "Storage.corrupt-not-a-database.sqlite")
    let legacyName = "Storage.corrupt-2026-11-11T04-30-02Z.sqlite"
    let legacy = ["", "-wal", "-shm"].map { root.appending(path: legacyName + $0) }
    for file in legacy + [exported, unrelated] { try Data("fixture".utf8).write(to: file) }
    let backupOnly = try storage.assets.save(data: png(width: 320), type: UTType.png.identifier)
    try storage.documents.write(archive, key: backupOnly.fingerprint)
    try storage.collectUnusedImages()
    let quarantine = root.appending(path: "QuarantinedHistory")
    let snapshots = try FileManager.default.contentsOfDirectory(at: quarantine, includingPropertiesForKeys: nil)
    let snapshot = try #require(snapshots.first)
    #expect(try Data(contentsOf: snapshot.appending(path: legacyName + "-wal")) == Data("fixture".utf8))
    #expect(try CanvasDocumentStore(root: snapshot.appending(path: "CanvasDocuments")).read(key: backupOnly.fingerprint) != nil)
    #expect(try storage.assets.storedFiles().count == 2)

    // An upgrade can also receive an unmigrated flat quarantine before the first collection.
    for file in legacy { try Data("another fixture".utf8).write(to: file) }
    try storage.deleteHistory(includingPinned: includingPinned)
    try storage.finishManualHistoryCleanup()
    let items = try storage.context.fetch(FetchDescriptor<HistoryItem>())
    #expect(items.compactMap(\.pin) == (includingPinned ? [] : ["b"]))
    #expect(items.count == (includingPinned ? 0 : 1))
    #expect(try storage.assets.storedFiles().count == (includingPinned ? 0 : 2))
    #expect((try storage.documents.read(key: asset.fingerprint) != nil) == !includingPinned)
    #expect(storage.documents.draftIDs() == [draft])
    #expect(FileManager.default.fileExists(atPath: exported.path))
    #expect(FileManager.default.fileExists(atPath: unrelated.path))
    #expect((legacy + [quarantine]).allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
  }

  @Test func manualCleanupRetriesFileFailureAfterHistoryDeletionCommits() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = try Storage(storeURL: root.appending(path: "Storage.sqlite"))
    let asset = try storage.assets.save(data: png(), type: UTType.png.identifier)
    storage.context.insert(HistoryItem(contents: [HistoryItemContent(asset: asset)]))
    try storage.context.save()
    let target = root.appending(path: "Keep")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let link = root.appending(path: "QuarantinedHistory")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    try storage.deleteHistory(includingPinned: false)
    #expect(throws: ImageAssetStore.Failure.self) { try storage.finishManualHistoryCleanup() }
    #expect(try storage.context.fetchCount(FetchDescriptor<HistoryItem>()) == 0)
    #expect(FileManager.default.fileExists(atPath: target.path))
    try FileManager.default.removeItem(at: link)
    try storage.deleteHistory(includingPinned: false)
    try storage.finishManualHistoryCleanup()
    #expect(try storage.assets.storedFiles().isEmpty)
  }

  @Test func repeatedAutomaticCollectionKeepsOnlyReferencedHistoryFiles() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = try Storage(storeURL: root.appending(path: "Storage.sqlite"))
    let archive = try AnnotationSession(image: AnnotationEditorCoordinator.decode(png())).archive()
    var prior: HistoryItem?
    for width in 320...325 {
      let asset = try storage.assets.save(data: png(width: width), type: UTType.png.identifier)
      let item = HistoryItem(contents: [HistoryItemContent(asset: asset)])
      storage.context.insert(item)
      try storage.documents.write(archive, key: asset.fingerprint)
      if let prior { storage.context.delete(prior) }
      try storage.saveAndCollectImages()
      #expect(try storage.assets.storedFiles().count == 2)
      #expect(try storage.documents.projectFiles().count == 1)
      prior = item
    }
  }
}
