import AppKit.NSWorkspace
import Foundation
import Observation
import os

@Observable
class HistoryItemDecorator: Identifiable, Equatable, HasVisibility {
  private static let previewMaxParagraphSize = 10_000
  private static let applicationNameCache = OSAllocatedUnfairLock(initialState: [String: String?]())

  static func == (lhs: HistoryItemDecorator, rhs: HistoryItemDecorator) -> Bool {
    return lhs.id == rhs.id
  }

  static var previewImageSize: NSSize { NSSize(width: 800, height: 600) }
  static var thumbnailImageSize: NSSize { NSSize(width: 340, height: Preferences[.imageMaxHeight]) }

  let id = UUID()

  var title: String = ""
  var attributedTitle: AttributedString?

  var isVisible: Bool = true
  var selectionIndex: Int = -1
  var isSelected: Bool {
    return selectionIndex != -1
  }
  var shortcuts: [KeyShortcut] = []

  var application: String? {
    if item.universalClipboard {
      return "iCloud"
    }

    guard let bundle = item.application else {
      return nil
    }

    if let cached = Self.applicationNameCache.withLock({ $0[bundle] }) {
      return cached
    }

    let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)?
      .deletingPathExtension()
      .lastPathComponent
    Self.applicationNameCache.withLock { cache in
      if cache.count >= 256 {
        cache.removeAll(keepingCapacity: true)
      }
      _ = cache.updateValue(resolved, forKey: bundle)
    }
    return resolved
  }

  var hasImage: Bool { item.hasImage }
  var hasFileURLs: Bool { !item.fileURLs.isEmpty }
  var hasPlainText: Bool { item.text != nil }
  var hasRichText: Bool { item.rtf != nil || item.html != nil }

  var previewImageGenerationTask: Task<(), Error>?
  var thumbnailImageGenerationTask: Task<(), Error>?
  // NSCache owns idle previews. A decorator must not defeat cache eviction by
  // retaining every image visited while the history window remains open.
  @ObservationIgnored weak var previewImage: NSImage?
  @ObservationIgnored private var cachedPreviewText: SizedString?
  private var previewTextVersion: Int = 0
  var previewText: SizedString {
    _ = previewTextVersion
    if let cachedPreviewText { return cachedPreviewText }
    let loaded = loadAndObservePreviewText()
    cachedPreviewText = loaded
    return loaded
  }
  var thumbnailImage: NSImage?
  // Reserve the image geometry before its asynchronous thumbnail is decoded.
  var thumbnailLayoutSize: NSSize? {
    guard let size = item.imagePixelSize, size.width > 0, size.height > 0 else { return nil }
    let limit = Self.thumbnailImageSize
    let scale = min(1, limit.width / size.width, limit.height / size.height)
    return NSSize(width: size.width * scale, height: size.height * scale)
  }
  var applicationImage: ApplicationImage

  // 10k characters seems to be more than enough on large displays
  var text: String { previewText.string.shortened(to: 10_000) }

  var isPinned: Bool { item.pin != nil }
  var isUnpinned: Bool { item.pin == nil }

  private(set) var item: HistoryItem

  var multiSelectionIndex: Int? {
    guard selectionIndex >= 0, AppState.shared.navigator.isMultiSelectInProgress else {
      return nil
    }
    return selectionIndex
  }

  // Describe the complete item independently of its potentially truncated visual content.
  var accessibilityLabel: String {
    var parts: [String] = []
    if hasImage, let size = item.imagePixelSize {
      parts.append(
        String(
          format: NSLocalizedString("history_item_image_accessibility_label_no_app", comment: ""),
          Int(size.width),
          Int(size.height)
        )
      )
    } else {
      parts.append(title)
    }
    if let application = application {
      parts.append(application)
    }
    if isPinned {
      parts.append(NSLocalizedString("history_item_pinned_accessibility_value", comment: ""))
    }
    if let index = multiSelectionIndex {
      parts.append(
        String(
          format: NSLocalizedString("history_item_selected_accessibility_value", comment: ""),
          index + 1,
          AppState.shared.navigator.selection.count
        )
      )
    }
    return parts.joined(separator: ", ")
  }

  init(_ item: HistoryItem, shortcuts: [KeyShortcut] = []) {
    self.item = item
    self.shortcuts = shortcuts
    self.title = item.title
    self.applicationImage = ApplicationImageCache.shared.getImage(item: item)

    synchronizeItemPin()
    synchronizeItemTitle()
  }

  @MainActor
  func ensureThumbnailImage() {
    guard item.hasImage else {
      return
    }
    guard thumbnailImage == nil else {
      return
    }
    guard thumbnailImageGenerationTask == nil else {
      return
    }
    thumbnailImageGenerationTask = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }
      self.generateThumbnailImage()
      self.thumbnailImageGenerationTask = nil
    }
  }

  @MainActor
  func ensurePreviewImage() {
    guard item.hasImage else {
      return
    }
    if previewImage == nil, let cached = PreviewImageCache.shared.image(for: id) {
      previewImage = cached
      return
    }
    guard previewImage == nil else {
      return
    }
    guard previewImageGenerationTask == nil else {
      return
    }
    previewImageGenerationTask = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }
      self.generatePreviewImage()
      self.previewImageGenerationTask = nil
    }
  }

  @MainActor
  func asyncGetPreviewImage() async -> NSImage? {
    if let image = previewImage ?? PreviewImageCache.shared.image(for: id) {
      previewImage = image
      return image
    }
    ensurePreviewImage()
    _ = await previewImageGenerationTask?.result
    return previewImage ?? PreviewImageCache.shared.image(for: id)
  }

  @MainActor
  func cleanupImages() {
    thumbnailImageGenerationTask?.cancel()
    previewImageGenerationTask?.cancel()
    thumbnailImageGenerationTask = nil
    previewImageGenerationTask = nil
    thumbnailImage?.recache()
    previewImage?.recache()
    thumbnailImage = nil
    previewImage = nil
    item.clearDecodedImageCache()
  }

  @MainActor
  private func generateThumbnailImage() {
    guard let image = item.image else {
      return
    }
    thumbnailImage = image.resized(to: HistoryItemDecorator.thumbnailImageSize)
  }

  @MainActor
  func generatePreviewImage() {
    if let cached = PreviewImageCache.shared.image(for: id) {
      previewImage = cached
      return
    }
    let limit = 1440
    guard let image = item.previewImage(maximumPixelSize: limit) else { return }
    let resized = image.resized(to: HistoryItemDecorator.previewImageSize)
    previewImage = resized
    let sourcePixels = image.pixelSize
    // Resizing uses a drawing representation that retains its decoded source.
    let cost = Int(sourcePixels.width * sourcePixels.height * 4 + resized.size.width * resized.size.height * 16)
    PreviewImageCache.shared.setImage(resized, for: id, cost: cost)
  }

  @MainActor
  func sizeImages() {
    generatePreviewImage()
    generateThumbnailImage()
  }

  func highlight(_ query: String, _ ranges: [Range<String.Index>], highlightMatch: HighlightMatch? = nil) {
    guard !query.isEmpty, !title.isEmpty else {
      if attributedTitle != nil { attributedTitle = nil }
      return
    }

    let style = highlightMatch ?? Preferences[.highlightMatch]
    var attributedString = AttributedString(title.shortened(to: 500))
    for range in ranges {
      if let lowerBound = AttributedString.Index(range.lowerBound, within: attributedString),
         let upperBound = AttributedString.Index(range.upperBound, within: attributedString) {
        switch style {
        case .bold:
          attributedString[lowerBound..<upperBound].font = .bold(.body)()
        case .italic:
          Self.applyItalicHighlight(to: &attributedString, in: lowerBound..<upperBound)
        case .underline:
          attributedString[lowerBound..<upperBound].underlineStyle = .single
        default:
          attributedString[lowerBound..<upperBound].backgroundColor = .findHighlightColor
          attributedString[lowerBound..<upperBound].foregroundColor = .black
        }
      }
    }

    attributedTitle = attributedString
  }

  private static func applyItalicHighlight(
    to attributedString: inout AttributedString,
    in range: Range<AttributedString.Index>
  ) {
    guard range.lowerBound < range.upperBound else { return }

    let characters = attributedString.characters
    if characters[range].allSatisfy(isASCIICharacter) {
      attributedString[range].font = .italic(.body)()
      return
    }

    let englishRuns = englishItalicRuns(in: characters, within: range)
    attributedString[range].font = .bold(.body)()
    for run in englishRuns {
      attributedString[run].font = .italic(.body)()
    }
  }

  private static func englishItalicRuns(
    in characters: AttributedString.CharacterView,
    within range: Range<AttributedString.Index>
  ) -> [Range<AttributedString.Index>] {
    var runs: [Range<AttributedString.Index>] = []
    var cursor = range.lowerBound

    while cursor < range.upperBound {
      guard isASCIICharacter(characters[cursor]) else {
        cursor = characters.index(after: cursor)
        continue
      }

      let runStart = cursor
      var hasEnglishLetter = false
      while cursor < range.upperBound, isASCIICharacter(characters[cursor]) {
        if isEnglishLetter(characters[cursor]) {
          hasEnglishLetter = true
        }
        cursor = characters.index(after: cursor)
      }

      if hasEnglishLetter, let trimmed = trimmedNonWhitespaceRange(in: characters, from: runStart, to: cursor) {
        runs.append(trimmed)
      }
    }

    return runs
  }

  private static func trimmedNonWhitespaceRange(
    in characters: AttributedString.CharacterView,
    from start: AttributedString.Index,
    to end: AttributedString.Index
  ) -> Range<AttributedString.Index>? {
    var trimmedStart = start
    while trimmedStart < end, characters[trimmedStart].isWhitespace {
      trimmedStart = characters.index(after: trimmedStart)
    }

    var trimmedEnd = end
    while trimmedEnd > trimmedStart {
      let previous = characters.index(before: trimmedEnd)
      guard characters[previous].isWhitespace else { break }
      trimmedEnd = previous
    }

    return trimmedStart < trimmedEnd ? trimmedStart..<trimmedEnd : nil
  }

  private static func isASCIICharacter(_ character: Character) -> Bool {
    character.unicodeScalars.allSatisfy(\.isASCII)
  }

  private static func isEnglishLetter(_ character: Character) -> Bool {
    guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
      return false
    }
    return (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z")
  }

  private func synchronizeItemPin() {
    _ = withObservationTracking {
      item.pin
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        if let pin = self.item.pin {
          self.shortcuts = KeyShortcut.create(character: pin)
        }
        // History assigns numeric shortcuts when unpinning. Preserve them when
        // this observation callback runs after the history has been updated.
        self.synchronizeItemPin()
      }
    }
  }

  private func synchronizeItemTitle() {
    _ = withObservationTracking {
      item.title
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        self.title = self.item.title
        self.synchronizeItemTitle()
      }
    }
  }

  private func loadAndObservePreviewText() -> SizedString {
    withObservationTracking {
      SizedString(item.previewableText, maxParagraphBytes: Self.previewMaxParagraphSize)
    } onChange: { [weak self] in
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.cachedPreviewText = nil
        self.previewTextVersion &+= 1
      }
    }
  }
}

@MainActor
final class PreviewImageCache {
  static let shared = PreviewImageCache()

  private let cache: NSCache<NSUUID, NSImage> = {
    let cache = NSCache<NSUUID, NSImage>()
    cache.countLimit = 50
    cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB
    return cache
  }()

  private init() {}

  func image(for id: UUID) -> NSImage? {
    cache.object(forKey: id as NSUUID)
  }

  func setImage(_ image: NSImage, for id: UUID, cost: Int = 0) {
    cache.setObject(image, forKey: id as NSUUID, cost: cost)
  }

  func clear() {
    cache.removeAllObjects()
  }
}

