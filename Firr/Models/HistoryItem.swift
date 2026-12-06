import AppKit
import SwiftData

@Model
class HistoryItem {
  @MainActor
  static var supportedPins: Set<String> {
    // "a" reserved for select all
    // "q" reserved for quit
    // "v" reserved for paste
    // "w" reserved for close window
    // "z" reserved for undo/redo
    var keys = Set([
      "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l",
      "m", "n", "o", "p", "r", "s", "t", "u", "x", "y"
    ])

    if let deleteKey = KeyChord.deleteKey,
       let character = KeyboardMap.shared.character(for: Int(deleteKey.QWERTYKeyCode), modifiers: .cocoa([])) {
      keys.remove(character)
    }

    if let pinKey = KeyChord.pinKey,
       let character = KeyboardMap.shared.character(for: Int(pinKey.QWERTYKeyCode), modifiers: .cocoa([])) {
      keys.remove(character)
    }
    if let previewKey = KeyChord.previewKey,
       let character = KeyboardMap.shared.character(for: Int(previewKey.QWERTYKeyCode), modifiers: .cocoa([])) {
      keys.remove(character)
    }

    return keys
  }

  @MainActor
  static var availablePins: [String] {
    History.shared.availablePins
  }

  @MainActor
  static func availablePins(in items: [HistoryItem]) -> [String] {
    let assignedPins = Set(items.compactMap(\.pin))
    return Array(supportedPins.subtracting(assignedPins))
  }

  @MainActor
  static var randomAvailablePin: String { availablePins.randomElement() ?? "" }

  private static let transientTypes: [String] = [
    NSPasteboard.PasteboardType.modified.rawValue,
    NSPasteboard.PasteboardType.fromFirr.rawValue,
    NSPasteboard.PasteboardType.linkPresentationMetadata.rawValue,
    NSPasteboard.PasteboardType.customWebKitPasteboardData.rawValue,
    NSPasteboard.PasteboardType.source.rawValue,
    NSPasteboard.PasteboardType.customChromiumWebData.rawValue,
    NSPasteboard.PasteboardType.chromiumSourceUrl.rawValue,
    NSPasteboard.PasteboardType.chromiumSourceToken.rawValue,
    NSPasteboard.PasteboardType.notesRichText.rawValue
  ]
  private static let imageTypes: [NSPasteboard.PasteboardType] = StorageType.images.types

  var application: String?
  var firstCopiedAt: Date = Date.now
  var lastCopiedAt: Date = Date.now
  var numberOfCopies: Int = 1
  var pin: String?
  var title = ""
  var ocrText = ""
  var ocrSearchIndex = ""
  var ocrState = "notRequested"

  @Relationship(deleteRule: .cascade, inverse: \HistoryItemContent.item)
  var contents: [HistoryItemContent] = []

  @Transient private var cachedDecodedImage: NSImage?

  init(contents: [HistoryItemContent] = []) {
    self.firstCopiedAt = firstCopiedAt
    self.lastCopiedAt = lastCopiedAt
    self.contents = contents
  }

  func supersedes(_ item: HistoryItem) -> Bool {
    return item.contents
      .filter { content in
        !Self.transientTypes.contains(content.type)
      }
      .allSatisfy { content in
        contents.contains(where: { $0.payloadMatches(content) })
      }
  }

  @MainActor
  func generateTitle() -> String {
    if hasImage { return title.isEmpty ? ocrText.shortened(to: 1_000).removingScalarsUnsafeForTitleLayout() : title }

    // 1k characters is trade-off for performance
    var title = previewableText
      .shortened(to: 1_000)
      .removingScalarsUnsafeForTitleLayout()

    if Preferences[.showSpecialSymbols] {
      if let range = title.range(of: "^ +", options: .regularExpression) {
        title = title.replacingOccurrences(of: " ", with: "·", range: range)
      }
      if let range = title.range(of: " +$", options: .regularExpression) {
        title = title.replacingOccurrences(of: " ", with: "·", range: range)
      }
      title = title
        .replacingOccurrences(of: "\n", with: "⏎")
        .replacingOccurrences(of: "\t", with: "⇥")
    } else {
      title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    return title
  }

  @MainActor var previewableText: String {
    if hasImage, !ocrText.isEmpty { return ocrText }
    return if !fileURLs.isEmpty {
      fileURLs
        .compactMap { $0.absoluteString.removingPercentEncoding }
        .joined(separator: "\n")
    } else if let text = text, !text.isEmpty {
      text
    } else if let rtf = rtf, !rtf.string.isEmpty {
      rtf.string
    } else if let html = html, !html.string.isEmpty {
      html.string
    } else {
      title
    }
  }

  @MainActor var fileURLs: [URL] {
    guard !universalClipboardText else {
      return []
    }

    return allContentData([.fileURL])
      .compactMap { URL(dataRepresentation: $0, relativeTo: nil, isAbsolute: true) }
  }

  @MainActor var htmlData: Data? { contentData([.html]) }
  @MainActor var html: NSAttributedString? {
    guard let data = htmlData else {
      return nil
    }

    return NSAttributedString(html: data, documentAttributes: nil)
  }

  @MainActor var imageData: Data? {
    var data: Data?
    data = contentData(Self.imageTypes)
    if data == nil, universalClipboardImage, let url = fileURLs.first {
      data = try? Data(contentsOf: url)
    }

    return data
  }

  @MainActor var hasImage: Bool { contents.contains(where: \.isImage) || universalClipboardImage }
  @MainActor var imageAsset: ImageAsset? { contents.first(where: { $0.isImage })?.asset }
  @MainActor var imagePixelSize: NSSize? {
    if let asset = imageAsset { return NSSize(width: asset.pixelWidth, height: asset.pixelHeight) }
    return image?.pixelSize
  }
  @MainActor var image: NSImage? {
    if let cachedDecodedImage { return cachedDecodedImage }
    if let asset = imageAsset {
      guard let image = Storage.shared.assets.image(for: asset.thumbnailPath, maximumPixelSize: ImageAssetStore.thumbnailPixelLimit) else { return nil }
      let thumbnail = NSImage(cgImage: image, size: .zero)
      cachedDecodedImage = thumbnail
      return thumbnail
    }
    guard let data = imageData else { return nil }
    let image = NSImage(data: data)
    cachedDecodedImage = image
    return image
  }
  @MainActor func previewImage(maximumPixelSize: Int) -> NSImage? {
    if let asset = imageAsset,
       let image = Storage.shared.assets.image(for: asset.originalPath, maximumPixelSize: maximumPixelSize) {
      return NSImage(cgImage: image, size: .zero)
    }
    return image
  }

  @MainActor var rtfData: Data? { contentData([.rtf]) }
  @MainActor var rtf: NSAttributedString? {
    guard let data = rtfData else {
      return nil
    }

    return NSAttributedString(rtf: data, documentAttributes: nil)
  }

  @MainActor func clearDecodedImageCache() {
    cachedDecodedImage?.recache()
    cachedDecodedImage = nil
  }

  @MainActor var text: String? {
    guard let data = contentData([.string]) else {
      return nil
    }

    if let string = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
      return string
    }
    return String(decoding: data, as: UTF8.self)
  }

  @MainActor var modified: Int? {
    guard let data = contentData([.modified]),
          let modified = String(data: data, encoding: .utf8) else {
      return nil
    }

    return Int(modified)
  }

  @MainActor var fromFirr: Bool { contentData([.fromFirr]) != nil }
  @MainActor var universalClipboard: Bool { contentData([.universalClipboard]) != nil }

  @MainActor private var universalClipboardImage: Bool { universalClipboard && fileURLs.first?.pathExtension == "jpeg" }
  @MainActor private var universalClipboardText: Bool {
    universalClipboard && contentData([.html, .tiff, .png, .jpeg, .rtf, .string, .heic]) != nil
  }

  @MainActor private func contentData(_ types: [NSPasteboard.PasteboardType]) -> Data? {
    let content = contents.first(where: { content in
      return types.contains(NSPasteboard.PasteboardType(content.type))
    })

    return content?.resolvedData(in: Storage.shared.assets)
  }

  @MainActor private func allContentData(_ types: [NSPasteboard.PasteboardType]) -> [Data] {
    return contents
      .filter { types.contains(NSPasteboard.PasteboardType($0.type)) }
      .compactMap { $0.resolvedData(in: Storage.shared.assets) }
  }

}
