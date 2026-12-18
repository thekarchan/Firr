import AppKit.NSPasteboard
import Foundation
import SwiftData
import os

@MainActor
class Storage {
  static let shared = Storage()

  let assets: ImageAssetStore
  let documents: CanvasDocumentStore
  var container: ModelContainer
  var context: ModelContext { container.mainContext }
  var size: String {
    let databaseURLs = [url, URL(fileURLWithPath: url.path + "-wal"), URL(fileURLWithPath: url.path + "-shm")]
    let databaseBytes = databaseURLs.reduce(Int64(0)) { total, file in
      total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    let bytes = databaseBytes + assets.byteCount + documents.byteCount
    return bytes > 0 ? ByteCountFormatter().string(fromByteCount: bytes) : ""
  }

  private let url: URL
  private let quarantine: HistoryQuarantine?
  private let usesTemporaryHistory: Bool

  convenience init() {
    let support = URL.applicationSupportDirectory
    let firrURL = support.appending(path: "Firr/Storage.sqlite")
    let legacyURL = support.appending(path: "Maccy/Storage.sqlite")
    let url = HistoryQuarantine(database: firrURL).hasHistory || !HistoryQuarantine(database: legacyURL).hasHistory
      ? firrURL : legacyURL
    let inMemory = AppEnvironment.current.isTesting
    do {
      if inMemory {
        try self.init(storeURL: url, isStoredInMemoryOnly: true)
      } else {
        try self.init(recoveringStoreAt: url)
      }
    } catch {
      LocalDiagnostics.shared.error(error, component: .storage)
      Logger(subsystem: "com.thekarchan.Firr", category: "Storage")
        .fault("Cannot open or recover the database: \(error.localizedDescription). Falling back to in-memory history.")
      do {
        try self.init(storeURL: url, isStoredInMemoryOnly: true, usesTemporaryHistory: !inMemory)
      } catch {
        fatalError("Cannot load database or fallback in-memory store: \(error.localizedDescription).")
      }
    }
  }

  convenience init(recoveringStoreAt url: URL) throws {
    let quarantine = HistoryQuarantine(database: url)
    var needsCollection = try quarantine.finishPendingSnapshot()
    do {
      try self.init(storeURL: url)
    } catch {
      LocalDiagnostics.shared.error(error, component: .storage)
      let databases = try quarantine.databaseFiles() + quarantine.legacyDatabaseFiles()
      try quarantine.archive(databases)
      try self.init(storeURL: url)
      needsCollection = true
    }
    do {
      if try !quarantine.legacyDatabaseFiles().isEmpty { needsCollection = true }
      if needsCollection {
        try migrateImagesToDisk()
        try collectUnusedImages()
      }
    } catch {
      Self.logCleanupError(error)
    }
  }

  init(storeURL: URL, isStoredInMemoryOnly: Bool = false, usesTemporaryHistory: Bool = false) throws {
    url = storeURL
    quarantine = isStoredInMemoryOnly ? nil : HistoryQuarantine(database: storeURL)
    self.usesTemporaryHistory = usesTemporaryHistory
    if !isStoredInMemoryOnly {
      try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    let config = isStoredInMemoryOnly ? ModelConfiguration(isStoredInMemoryOnly: true) : ModelConfiguration(url: storeURL)
    container = try ModelContainer(for: HistoryItem.self, configurations: config)
    let assetRoot = isStoredInMemoryOnly
      ? FileManager.default.temporaryDirectory.appending(path: "Firr.Tests.\(UUID().uuidString)/ImageAssets")
      : storeURL.deletingLastPathComponent().appending(path: "ImageAssets", directoryHint: .isDirectory)
    assets = ImageAssetStore(root: assetRoot)
    documents = CanvasDocumentStore(root: assetRoot.deletingLastPathComponent().appending(path: "CanvasDocuments", directoryHint: .isDirectory))
  }

  /// Each image commits independently: an interrupted migration can resume without rereading completed blobs.
  @discardableResult func migrateImagesToDisk() throws -> Int {
    let imageTypes = StorageType.images.types.map(\.rawValue)
    let descriptor = FetchDescriptor<HistoryItemContent>(
      predicate: #Predicate { $0.assetPath == nil && imageTypes.contains($0.type) }
    )
    let contents = try context.fetch(descriptor)
    var count = 0
    for content in contents where content.isImage && content.assetPath == nil {
      guard let data = content.value else { continue }
      let asset: ImageAsset
      do { asset = try assets.save(data: data, type: content.type) }
      catch ImageAssetStore.Failure.invalidImage { continue }
      content.apply(asset)
      do { try context.save(); count += 1 }
      catch { content.restoreInlineData(data); throw error }
    }
    return count
  }

  func externalizeImages(in item: HistoryItem) throws {
    for content in item.contents where content.isImage && content.assetPath == nil {
      guard let data = content.value else { continue }
      do { content.apply(try assets.save(data: data, type: content.type)) }
      catch ImageAssetStore.Failure.invalidImage { continue }
    }
  }

  /// The caller has finished its model mutation. A failed save never deletes image files.
  func saveAndCollectImages() throws {
    try context.save()
    collectUnusedImagesIfPossible()
  }

  func collectUnusedImagesIfPossible() {
    do { try collectUnusedImages() }
    catch { Self.logCleanupError(error) }
  }

  static func logCleanupError(_ error: any Error) {
    LocalDiagnostics.shared.error(error, component: .storage)
    Logger(subsystem: "com.thekarchan.Firr", category: "ImageStorage").error("History file cleanup failed: \(error.localizedDescription)")
  }

  func collectUnusedImages() throws {
    try quarantine?.archiveLegacyDatabaseFiles()
    try quarantine?.validateAssetDirectory()
    let descriptor = FetchDescriptor<HistoryItemContent>(
      predicate: #Predicate { $0.assetPath != nil || $0.thumbnailPath != nil || $0.imageFingerprint != nil }
    )
    let contents = try context.fetch(descriptor)
    let paths = Set(contents.flatMap { [$0.assetPath, $0.thumbnailPath].compactMap { $0 } })
    try assets.removeUnreferenced(keeping: paths)
    try documents.collect(keeping: Set(contents.compactMap { $0.imageFingerprint }))
  }

  func deleteHistory(includingPinned: Bool) throws {
    try context.transaction {
      // Bulk deletion cannot remove children with live inverse relationships.
      try context.delete(model: HistoryItemContent.self, where: #Predicate { $0.item == nil })
      if includingPinned {
        try context.delete(model: HistoryItem.self)
        try context.delete(model: HistoryItemContent.self)
      } else {
        try context.delete(model: HistoryItem.self, where: #Predicate { $0.pin == nil })
        try context.delete(model: HistoryItemContent.self, where: #Predicate { $0.item?.pin == nil })
      }
    }
    context.processPendingChanges()
  }

  /// Explicit cleanup can discard legacy archives directly, even when there is no room to stage them.
  func finishManualHistoryCleanup() throws {
    guard !usesTemporaryHistory else { throw CocoaError(.fileWriteUnknown) }
    try quarantine?.purge()
    try collectUnusedImages()
  }

  func cleanupOrphanedContents() throws -> Int {
    let descriptor = FetchDescriptor<HistoryItemContent>(
      predicate: #Predicate { $0.item == nil }
    )
    let count = try context.fetchCount(descriptor)
    guard count > 0 else {
      return 0
    }

    try context.delete(
      model: HistoryItemContent.self,
      where: #Predicate { $0.item == nil }
    )
    context.processPendingChanges()
    try saveAndCollectImages()

    return count
  }

  func removeUnpersistableContents() throws -> Int {
    let contents = try context.fetch(FetchDescriptor<HistoryItemContent>())
    let unwanted = contents.filter {
      !Clipboard.shared.isPersistable(NSPasteboard.PasteboardType($0.type)) ||
      (!$0.isImage && ($0.value == nil || $0.value?.isEmpty == true))
    }

    guard !unwanted.isEmpty else {
      return 0
    }

    unwanted.forEach(context.delete)
    context.processPendingChanges()
    try saveAndCollectImages()

    return unwanted.count
  }

  // Titles stored before the sanitization in `HistoryItem.generateTitle()` may
  // contain scalars that hang CoreText on macOS 26. Such an item makes Firr
  // spin at 100% CPU on every launch without ever drawing its window, so the
  // store has to be healed before the history is first rendered.
  // See https://github.com/p0deje/Maccy/issues/1520.
  func sanitizeTitles() throws -> Int {
    let items = try context.fetch(FetchDescriptor<HistoryItem>())
    var count = 0

    for item in items where item.title.containsScalarsUnsafeForTitleLayout {
      item.title = item.title.removingScalarsUnsafeForTitleLayout()
      count += 1
    }

    guard count > 0 else {
      return 0
    }

    context.processPendingChanges()
    try saveAndCollectImages()

    return count
  }
}

@MainActor private struct HistoryQuarantine {
  let database: URL
  private let files = FileManager.default
  private var store: URL { database.deletingLastPathComponent() }
  private var root: URL { store.appending(path: "QuarantinedHistory", directoryHint: .isDirectory) }
  private var pending: URL { root.appending(path: "Pending", directoryHint: .isDirectory) }
  private var staging: URL { root.appending(path: "Staging", directoryHint: .isDirectory) }
  private var imageRoot: URL { store.appending(path: "ImageAssets", directoryHint: .isDirectory) }
  private var documentRoot: URL { store.appending(path: "CanvasDocuments", directoryHint: .isDirectory) }
  private var databaseNames: [String] {
    ["", "-wal", "-shm"].map { database.lastPathComponent + $0 }
  }

  var hasHistory: Bool {
    files.fileExists(atPath: database.path) || (try? children(of: root).isEmpty) == false
      || (try? legacyDatabaseFiles().isEmpty) == false
  }

  func validateAssetDirectory() throws {
    try checkDirectory(imageRoot)
  }

  func databaseFiles() throws -> [URL] {
    try children(of: store).filter { databaseNames.contains($0.lastPathComponent) }
  }

  func legacyDatabaseFiles() throws -> [URL] {
    try children(of: store).filter { isLegacyDatabase($0.lastPathComponent) }
  }

  func archiveLegacyDatabaseFiles() throws {
    // A failed legacy snapshot can be retried while the active store is open.
    _ = try finishPendingSnapshot(allowActiveDatabase: false)
    try archive(legacyDatabaseFiles())
  }

  func archive(_ databases: [URL]) throws {
    guard !databases.isEmpty else { return }
    try validateAssetDirectory()
    try checkDirectory(root)
    try checkDirectory(staging)
    try checkDirectory(pending)
    try removeIfPresent(staging)
    try files.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? removeIfPresent(staging) }

    // These assets are immutable or replaced atomically. Hard links retain their
    // bytes without allocating a second copy or touching an open canvas draft.
    for file in try ImageAssetStore(root: imageRoot).storedFiles() {
      try link(file.url, to: staging.appending(path: "ImageAssets/\(file.path)"))
    }
    for project in try CanvasDocumentStore(root: documentRoot).projectFiles() {
      try link(project, to: staging.appending(path: "CanvasDocuments/Projects/\(project.lastPathComponent)"))
    }
    for file in databases {
      try link(file, to: staging.appending(path: file.lastPathComponent))
    }

    // Publish the complete snapshot before unlinking any source. If interrupted,
    // the next launch finishes the pending snapshot before SwiftData can reopen.
    try files.moveItem(at: staging, to: pending)
    _ = try finishPendingSnapshot()
  }

  func finishPendingSnapshot(allowActiveDatabase: Bool = true) throws -> Bool {
    try checkDirectory(root)
    try checkDirectory(staging)
    try checkDirectory(pending)
    try removeIfPresent(staging)
    guard files.fileExists(atPath: pending.path) else { return false }
    let members = try children(of: pending).filter {
      databaseNames.contains($0.lastPathComponent) || isLegacyDatabase($0.lastPathComponent)
    }
    if !allowActiveDatabase, members.contains(where: { databaseNames.contains($0.lastPathComponent) }) {
      throw CocoaError(.fileWriteUnknown)
    }
    for archived in members {
      let source = store.appending(path: archived.lastPathComponent)
      guard files.fileExists(atPath: source.path) else { continue }
      let archivedIdentity = try identity(of: archived)
      guard archivedIdentity == (try identity(of: source)) else { continue }
      try files.removeItem(at: source)
    }
    try files.moveItem(at: pending, to: root.appending(path: UUID().uuidString, directoryHint: .isDirectory))
    return true
  }

  func purge() throws {
    for file in try legacyDatabaseFiles() {
      _ = try identity(of: file)
      try files.removeItem(at: file)
    }
    try checkDirectory(root)
    try removeIfPresent(root)
  }

  private func isLegacyDatabase(_ name: String) -> Bool {
    let basename = database.deletingPathExtension().lastPathComponent
    guard name.hasPrefix(basename + ".corrupt-") else { return false }
    let stem = NSRegularExpression.escapedPattern(for: basename)
    let ext = NSRegularExpression.escapedPattern(for: database.pathExtension)
    let timestamp = #"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}Z"#
    return name.range(of: "^\(stem)\\.corrupt-\(timestamp)\\.\(ext)(?:-wal|-shm)?$", options: .regularExpression) != nil
  }

  private func link(_ source: URL, to target: URL) throws {
    _ = try identity(of: source)
    try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.linkItem(at: source, to: target)
  }

  private func identity(of file: URL) throws -> UInt64 {
    let attributes = try files.attributesOfItem(atPath: file.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular,
          let inode = attributes[.systemFileNumber] as? NSNumber else {
      throw ImageAssetStore.Failure.invalidPath
    }
    return inode.uint64Value
  }

  private func checkDirectory(_ url: URL) throws {
    do {
      let attributes = try files.attributesOfItem(atPath: url.path)
      guard attributes[.type] as? FileAttributeType == .typeDirectory else {
        throw ImageAssetStore.Failure.invalidPath
      }
    } catch CocoaError.fileReadNoSuchFile {
      return
    } catch CocoaError.fileNoSuchFile {
      return
    }
  }

  private func children(of url: URL) throws -> [URL] {
    try checkDirectory(url)
    guard files.fileExists(atPath: url.path) else { return [] }
    return try files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
  }

  private func removeIfPresent(_ url: URL) throws {
    do { try files.removeItem(at: url) }
    catch CocoaError.fileNoSuchFile {}
  }
}
