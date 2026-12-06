import AppKit
import ApplicationServices

@MainActor enum HistoryBrowserSearch {
  struct Browser: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let url: URL
    let isDefault: Bool
  }

  struct SearchField {
    let write: @MainActor (String) -> Bool
    let submit: @MainActor () -> Bool
  }

  enum Failure: LocalizedError, Equatable {
    case accessibilityRequired, noText, addressFieldUnavailable
    var errorDescription: String? {
      switch self {
      case .accessibilityRequired:
        NSLocalizedString("Allow Firr in Accessibility to paste and search in a browser.", comment: "")
      case .noText: NSLocalizedString("No text to search.", comment: "")
      case .addressFieldUnavailable:
        NSLocalizedString("Could not focus the browser's address field. Try again.", comment: "")
      }
    }
  }

  private static var cachedBrowsers: [Browser] = []
  private static var cachedIcons: [URL: NSImage] = [:]
  private static var lastDiscovery: TimeInterval?

  static func availableBrowsers() -> [Browser] {
    let now = ProcessInfo.processInfo.systemUptime
    if let lastDiscovery, now - lastDiscovery < 5 { return cachedBrowsers }
    let https = URL(string: "https://example.com")!
    let http = URL(string: "http://example.com")!
    let workspace = NSWorkspace.shared
    cachedBrowsers = browsers(from: workspace.urlsForApplications(toOpen: https)
      + workspace.urlsForApplications(toOpen: http), defaultURL: workspace.urlForApplication(toOpen: https))
    let current = Set(cachedBrowsers.map(\.url))
    cachedIcons = cachedIcons.filter { current.contains($0.key) }
    lastDiscovery = now
    return cachedBrowsers
  }

  static func browsers(from urls: [URL], defaultURL: URL?) -> [Browser] {
    let preferred = defaultURL?.resolvingSymlinksInPath().standardizedFileURL
    var seen: Set<String> = []
    return ((preferred.map { [$0] } ?? []) + urls).compactMap { candidate -> Browser? in
      let url = candidate.resolvingSymlinksInPath().standardizedFileURL
      guard FileManager.default.fileExists(atPath: url.path), let bundle = Bundle(url: url),
            bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL" else { return nil }
      let id = bundle.bundleIdentifier ?? url.path
      guard seen.insert(id).inserted else { return nil }
      return Browser(id: id, name: NSWorkspace.shared.applicationName(url: url), url: url, isDefault: url == preferred)
    }.sorted {
      if $0.isDefault != $1.isDefault { return $0.isDefault }
      let order = $0.name.localizedStandardCompare($1.name)
      return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
    }
  }

  static func icon(for browser: Browser) -> NSImage {
    if let image = cachedIcons[browser.url] { return image }
    let image = NSWorkspace.shared.icon(forFile: browser.url.path)
    cachedIcons[browser.url] = image
    return image
  }

  static func canSearch(_ item: HistoryItem) -> Bool {
    !item.hasImage && !item.contents.contains { $0.type == NSPasteboard.PasteboardType.fileURL.rawValue }
      && item.contents.contains { $0.type == NSPasteboard.PasteboardType.string.rawValue }
  }

  static func query(for text: String) -> String? {
    let words = text.split(whereSeparator: { $0.isWhitespace })
    guard !words.isEmpty else { return nil }
    // Force search input rather than navigating or executing a copied URL scheme.
    return "? " + words.joined(separator: " ")
  }

  static func search(_ item: HistoryItem, in browser: Browser,
                     isTrusted: @MainActor () -> Bool = { Accessibility.isGranted },
                     copy: @MainActor (HistoryItem) -> Bool = { Clipboard.shared.copy($0, removeFormatting: true) },
                     closePopup: @MainActor () -> Void = { AppState.shared.popup.close() },
                     open: @MainActor (String, Browser) -> Void = { query, browser in start(query, in: browser) }) throws {
    guard canSearch(item), let text = item.text, let query = query(for: text) else { throw Failure.noText }
    guard isTrusted() else { throw Failure.accessibilityRequired }
    guard copy(item) else { throw Clipboard.Failure.cannotCopy }
    closePopup()
    open(query, browser)
  }

  private static func start(_ query: String, in browser: Browser) {
    let expectedChangeCount = Clipboard.shared.currentChangeCount
    Task { @MainActor in
      do {
        try await run(query: query, browser: browser, expectedChangeCount: expectedChangeCount)
      } catch is CancellationError { }
      catch { OCRResultPresenter.shared.showError(error.localizedDescription) }
    }
  }

  static func run(query: String, browser: Browser, expectedChangeCount: Int,
                  activate: @MainActor (Browser) async throws -> pid_t = activateBrowser,
                  field: @MainActor (pid_t, Int) async throws -> SearchField = prepareAddressField,
                  isCurrent: @MainActor (pid_t, Int) -> Bool = isCurrent) async throws {
    let pid = try await activate(browser)
    guard isCurrent(pid, expectedChangeCount) else { throw CancellationError() }
    let target = try await field(pid, expectedChangeCount)
    guard isCurrent(pid, expectedChangeCount) else { throw CancellationError() }
    guard target.write(query) else { throw Failure.addressFieldUnavailable }
    guard isCurrent(pid, expectedChangeCount) else { throw CancellationError() }
    guard target.submit() else { throw Failure.addressFieldUnavailable }
  }

  private static func isCurrent(_ pid: pid_t, _ changeCount: Int) -> Bool {
    !Task.isCancelled && Accessibility.isGranted
      && Clipboard.shared.currentChangeCount == changeCount
      && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  }

  private static func activateBrowser(_ browser: Browser) async throws -> pid_t {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    let app = try await NSWorkspace.shared.openApplication(at: browser.url, configuration: configuration)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !app.isActive || !app.isFinishedLaunching {
      try Task.checkCancellation()
      guard !app.isTerminated, ContinuousClock.now < deadline else { throw Failure.addressFieldUnavailable }
      try await Task.sleep(for: .milliseconds(25))
    }
    return app.processIdentifier
  }

  private static func prepareAddressField(_ pid: pid_t, _ changeCount: Int) async throws -> SearchField {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
      guard isCurrent(pid, changeCount) else { throw CancellationError() }
      guard ContinuousClock.now < deadline else { throw Failure.addressFieldUnavailable }
      try await Task.sleep(for: .milliseconds(25))
    }
    guard isCurrent(pid, changeCount) else { throw CancellationError() }
    guard postKey(17, flags: .maskCommand, to: pid) else { throw Failure.addressFieldUnavailable }
    try await Task.sleep(for: .milliseconds(150))
    guard isCurrent(pid, changeCount) else { throw CancellationError() }
    guard postKey(37, flags: .maskCommand, to: pid) else { throw Failure.addressFieldUnavailable }
    while ContinuousClock.now < deadline {
      guard isCurrent(pid, changeCount) else { throw CancellationError() }
      if let element = addressField(in: pid) {
        return SearchField(write: { query in
          guard let current = addressField(in: pid), CFEqual(current, element) else { return false }
          return AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, query as CFTypeRef) == .success
        }, submit: {
          guard let current = addressField(in: pid), CFEqual(current, element) else { return false }
          if AXUIElementPerformAction(element, kAXConfirmAction as CFString) == .success { return true }
          return postKey(36, flags: [], to: pid)
        })
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw Failure.addressFieldUnavailable
  }

  private static func addressField(in pid: pid_t) -> AXUIElement? {
    var value: CFTypeRef?
    let app = AXUIElementCreateApplication(pid)
    guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    let field = value as! AXUIElement
    func role(_ element: AXUIElement) -> String? {
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success else { return nil }
      return value as? String
    }
    guard let fieldRole = role(field), [kAXTextFieldRole, kAXComboBoxRole].contains(fieldRole) else { return nil }
    var current = field
    for _ in 0..<32 {
      if role(current) == "AXWebArea" { return nil }
      if role(current) == kAXWindowRole { return field }
      var parent: CFTypeRef?
      guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
            let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
      current = parent as! AXUIElement
    }
    return nil
  }

  private static func postKey(_ code: CGKeyCode, flags: CGEventFlags, to pid: pid_t) -> Bool {
    guard let source = CGEventSource(stateID: .combinedSessionState),
          let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return false }
    down.flags = flags; up.flags = flags
    down.postToPid(pid); up.postToPid(pid)
    return true
  }
}
