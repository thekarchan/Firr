import AppKit
import Darwin

/// Editable documents are private app data. Exported PNGs contain only rendered pixels.
@MainActor final class CanvasDocumentStore {
  enum Failure: LocalizedError {
    case quotaExceeded, unsupportedVersion(Int), invalidArchive
    var errorDescription: String? {
      switch self {
      case .quotaExceeded: NSLocalizedString("Canvas storage is full. Remove unneeded image history before trying again.", comment: "")
      case .unsupportedVersion: NSLocalizedString("This canvas was saved by a newer version of Firr. Update Firr to edit it.", comment: "")
      case .invalidArchive: NSLocalizedString("The editable canvas could not be read. The original image is still available.", comment: "")
      }
    }
  }
  static let defaultByteLimit: Int64 = 1_073_741_824
  static var shared: CanvasDocumentStore { Storage.shared.documents }
  let root: URL
  let byteLimit: Int64
  init(root: URL, byteLimit: Int64 = CanvasDocumentStore.defaultByteLimit) {
    self.root = root; self.byteLimit = max(0, byteLimit)
  }
  func write(_ archive: CanvasArchive, key: String, draft: Bool = false) throws {
    let url = try location(key, draft: draft)
    try Self.writeValidatedArchive(archive.validated(), to: url, root: root, byteLimit: byteLimit)
  }
  nonisolated static func writeValidatedArchive(_ archive: CanvasArchive, to url: URL, root: URL, byteLimit: Int64) throws {
    if let existing = try? Data(contentsOf: url, options: .mappedIfSafe),
      let header = try? PropertyListDecoder().decode(Header.self, from: existing), header.version > CanvasArchive.currentVersion {
      throw Failure.unsupportedVersion(header.version)
    }
    let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
    let data = try encoder.encode(archive)
    let previousBytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    let existingBytes = directoryByteCount(at: root) - previousBytes
    // Existing over-budget stores stay readable. A smaller replacement is allowed.
    guard Int64(data.count) <= max(byteLimit - existingBytes, previousBytes) else { throw Failure.quotaExceeded }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
  }
  func draftLocation(for key: String) throws -> URL {
    try location(key, draft: true)
  }
  /// Persist edit data before publishing history. Restore the old document if publication fails.
  func withStoredArchive<T>(_ archive: CanvasArchive, key: String, publish: () throws -> T) throws -> T {
    let url = try location(key, draft: false)
    let previous: URL?
    if FileManager.default.fileExists(atPath: url.path) {
      let backup = FileManager.default.temporaryDirectory.appending(path: "Firr.CanvasPrevious-\(UUID()).canvas")
      // A hard link keeps the old inode without another large buffer or file copy.
      try FileManager.default.linkItem(at: url, to: backup)
      previous = backup
    } else { previous = nil }
    var removeBackup = true
    defer { if removeBackup, let previous { try? FileManager.default.removeItem(at: previous) } }
    do {
      try write(archive, key: key)
      return try publish()
    }
    catch {
      if let previous {
        // rename restores the old file atomically even when no free space remains.
        if Darwin.rename(previous.path, url.path) != 0 {
          removeBackup = false
          throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
      } else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
      throw error
    }
  }
  func read(key: String, draft: Bool = false) throws -> CanvasArchive? {
    let url = try location(key, draft: draft)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    let decoder = PropertyListDecoder()
    let version = try decoder.decode(Header.self, from: data).version
    guard version == CanvasArchive.currentVersion else {
      if version > CanvasArchive.currentVersion { throw Failure.unsupportedVersion(version) }
      throw Failure.invalidArchive
    }
    return try decoder.decode(CanvasArchive.self, from: data).validated()
  }
  func removeDraft(_ id: UUID) { try? FileManager.default.removeItem(at: location(id.uuidString, draft: true)) }
  func draftIDs() -> [UUID] {
    let folder = root.appending(path: "Drafts")
    return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
      .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
  }
  func collect(keeping fingerprints: Set<String>) throws {
    for file in try projectFiles() where !fingerprints.contains(file.deletingPathExtension().lastPathComponent) {
      try FileManager.default.removeItem(at: file)
    }
  }
  func projectFiles() throws -> [URL] {
    let folder = root.appending(path: "Projects")
    for directory in [root, folder] {
      if (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
        throw ImageAssetStore.Failure.symbolicLink
      }
    }
    guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
    let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
    return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys).filter { url in
      let key = url.deletingPathExtension().lastPathComponent
      guard url.pathExtension == "canvas", ImageAssetStore.isHexDigest(key) else { return false }
      let values = try url.resourceValues(forKeys: Set(keys))
      return values.isRegularFile == true && values.isSymbolicLink != true
    }
  }
  var byteCount: Int64 { Self.directoryByteCount(at: root) }
  nonisolated private static func directoryByteCount(at root: URL) -> Int64 {
    guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
    return entries.compactMap { $0 as? URL }.reduce(0) { sum, url in
      guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { return sum }
      return sum + Int64(values.fileSize ?? 0)
    }
  }
  nonisolated private struct Header: Decodable { let version: Int }
  private func location(_ key: String, draft: Bool) throws -> URL {
    guard (draft && UUID(uuidString: key) != nil) || (!draft && ImageAssetStore.isHexDigest(key)) else {
      throw ImageAssetStore.Failure.invalidPath
    }
    let folder = root.appending(path: draft ? "Drafts" : "Projects")
    let url = folder.appending(path: key + ".canvas")
    for candidate in [root, folder, url] {
      if (try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw ImageAssetStore.Failure.symbolicLink }
    }
    return url
  }
}
