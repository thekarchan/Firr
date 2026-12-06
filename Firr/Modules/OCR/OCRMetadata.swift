import Foundation
import SwiftData

@MainActor enum OCRMetadata {
  static func item(id: PersistentIdentifier, in storage: Storage) throws -> HistoryItem? {
    try storage.context.fetch(FetchDescriptor<HistoryItem>()).first { $0.persistentModelID == id && !$0.isDeleted }
  }

  /// Apply only to the record and asset that initiated this job, after its file still exists.
  @discardableResult static func apply(text: String, id: PersistentIdentifier, fingerprint: String, in storage: Storage) throws -> Bool {
    guard let item = try item(id: id, in: storage), item.imageAsset?.fingerprint == fingerprint else { return false }
    item.ocrText = text
    item.ocrSearchIndex = OCRIndex.normalize(text)
    item.ocrState = text.isEmpty ? "empty" : "complete"
    if item.title.isEmpty { item.title = text.shortened(to: 1_000).removingScalarsUnsafeForTitleLayout() }
    do { try storage.context.save() }
    catch { storage.context.rollback(); throw error }
    return true
  }
}
