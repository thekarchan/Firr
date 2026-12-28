import AppKit

nonisolated enum CaptureMode: String, CaseIterable, Identifiable, Sendable {
  case region, screen, window, scrolling, repeatLast
  var id: String { rawValue }
  var title: String {
    switch self {
    case .region: "Capture region"
    case .scrolling: "Scrolling capture"
    case .screen: "Capture current screen"
    case .window: "Capture window"
    case .repeatLast: "Repeat last capture"
    }
  }
}

nonisolated enum CaptureDelay: Int, CaseIterable, Identifiable, Sendable {
  case none = 0
  case three = 3
  case five = 5
  case ten = 10
  var id: Int { rawValue }
  var title: String {
    switch self {
    case .none: "None"
    case .three: "3 seconds"
    case .five: "5 seconds"
    case .ten: "10 seconds"
    }
  }
}

nonisolated enum CaptureOutput: String, CaseIterable, Identifiable, Sendable {
  case editor, clipboard, file
  static var allCases: [Self] { [.editor, .file] }
  var id: String { rawValue }
  var title: String {
    switch self {
    case .editor: "Open editor"
    case .clipboard: "Copy only"
    case .file: "Save to folder and copy"
    }
  }
  @MainActor static var configured: Self {
    get {
      if Preferences[.saveAfterCapture] { return .file }
      return .editor
    }
    set {
      Preferences[.saveAfterCapture] = newValue == .file
      Preferences[.editAfterCapture] = newValue == .editor
    }
  }
}

nonisolated struct CapturePixelSize: Equatable, Sendable {
  let width: Int
  let height: Int
  init?(size: CGSize, scale: CGFloat) {
    let width = ceil(size.width * scale), height = ceil(size.height * scale)
    guard scale.isFinite, scale > 0, width.isFinite, height.isFinite, width >= 1, height >= 1,
          width < CGFloat(Int.max / 4), height < CGFloat(Int.max / 4), width * height < CGFloat(Int.max / 4) else { return nil }
    self.width = Int(width); self.height = Int(height)
  }
}

@MainActor enum CaptureFolder {
  private static var cachedBookmark: String?
  private static var cachedURL: URL?
  static var configuredURL: URL? {
    let raw = Preferences[.captureFolderBookmark]
    if raw == cachedBookmark { return cachedURL }
    cachedBookmark = raw
    guard let data = Data(base64Encoded: raw), !data.isEmpty else {
      cachedURL = nil
      return nil
    }
    var stale = false
    let resolved = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
    cachedURL = resolved
    return resolved
  }
  static var lastSaveDirectoryURL: URL? {
    let raw = Preferences[.annotationLastSaveDirectory].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else { return nil }
    return URL(fileURLWithPath: raw, isDirectory: true)
  }
  static var preferredSaveDirectoryURL: URL? {
    lastSaveDirectoryURL ?? configuredURL
  }
  static func rememberSaveDirectory(for fileURL: URL) {
    guard fileURL.isFileURL else { return }
    let path = fileURL.deletingLastPathComponent().standardizedFileURL.path
    guard !path.isEmpty else { return }
    Preferences[.annotationLastSaveDirectory] = path
  }
  static func choose() async throws -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true; panel.directoryURL = configuredURL
    NSApp.activate(ignoringOtherApps: true)
    let response = await withCheckedContinuation { continuation in panel.begin { continuation.resume(returning: $0) } }
    guard response == .OK, let url = panel.url else { return nil }
    Preferences[.captureFolderBookmark] = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil).base64EncodedString()
    return url
  }
  static func filename(date: Date = .now, random: String = UUID().uuidString) -> String {
    let format = DateFormatter(); format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyyMMdd-HHmmss"
    return "Firr-" + format.string(from: date) + "-" + random + ".png"
  }
  @discardableResult static func save(_ image: CGImage, pngData: Data? = nil, to folder: URL) throws -> URL {
    let access = folder.startAccessingSecurityScopedResource(); defer { if access { folder.stopAccessingSecurityScopedResource() } }
    let url = folder.appending(path: filename())
    try (pngData ?? AnnotationRenderer.pngData(for: image)).write(to: url, options: .withoutOverwriting)
    return url
  }
}
