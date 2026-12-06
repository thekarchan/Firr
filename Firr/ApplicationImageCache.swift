class ApplicationImageCache {
  static let shared = ApplicationImageCache()

  private let universalClipboardIdentifier: String =
  "com.apple.finder.Open-iCloudDrive"
  private let fallback = ApplicationImage(bundleIdentifier: nil)
  private final class Reference {
    weak var value: ApplicationImage?
    init(_ value: ApplicationImage) { self.value = value }
  }
  // History decorators own their icons. The cache shares live icons without
  // retaining decoded images and directory watches after their last owner exits.
  private var cache: [String: Reference] = [:]

  func getImage(item: HistoryItem) -> ApplicationImage {
    guard let bundleIdentifier = bundleIdentifier(for: item) else {
      return fallback
    }

    if let image = cache[bundleIdentifier]?.value {
      return image
    }

    let image = ApplicationImage(bundleIdentifier: bundleIdentifier)
    cache = cache.filter { $0.value.value != nil }
    cache[bundleIdentifier] = Reference(image)

    return image
  }

  private func bundleIdentifier(for item: HistoryItem) -> String? {
    if item.universalClipboard {
      return universalClipboardIdentifier
    }

    if let bundleIdentifier = item.application {
      return bundleIdentifier
    }

    return nil
  }
}
