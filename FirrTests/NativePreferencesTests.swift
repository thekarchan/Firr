import Testing
import AppKit
import SwiftUI
@testable import Firr

// These suites mutate the same AppState singleton, windows, and preview preferences.
// Serializing each child alone does not prevent cross-suite interference.
@Suite(.serialized) struct NativeApplicationTests {}

extension NativeApplicationTests {

// These cases share application windows, focus, and the process-wide preferences.
@Suite(.serialized) @MainActor struct NativePreferencesTests {
  @Test(arguments: ["light", "dark"])
  func aboutPanelKeepsCenteredLinksAndBundledNotices(_ appearance: String) throws {
    let about = About(), credits = about.credits
    let range = NSRange(location: 0, length: credits.length)
    var links: [String: URL] = [:]
    credits.enumerateAttribute(.link, in: range) { value, range, _ in
      if let url = value as? URL { links[credits.attributedSubstring(from: range).string] = url }
    }
    let license = try #require(links["GPL-3.0"])
    let noticeURL = try #require(links["Third-party notices"])
    #expect(license.isFileURL && license.lastPathComponent == "LICENSE" && links.count == 2)
    #expect(noticeURL.isFileURL && noticeURL.lastPathComponent == "THIRD-PARTY-NOTICES")
    #expect(try String(contentsOf: license, encoding: .utf8).contains("GNU GENERAL PUBLIC LICENSE"))
    #expect(!credits.string.contains("Support") && !links.values.contains { $0.scheme == "mailto" })
    #expect(credits.string.contains("Based on Maccy by Alex Rodionov"))
    #expect(credits.string.contains("fuse-swift code by Kirollos Risk"))
    credits.enumerateAttribute(.paragraphStyle, in: range) { value, _, _ in
      #expect((value as? NSParagraphStyle)?.alignment == .center)
    }
    let notices = try String(contentsOf: noticeURL, encoding: .utf8)
    #expect(notices.contains("Copyright (c) 2025 Alex Rodionov"))
    #expect(notices.contains("Copyright (c) 2017 Kirollos Risk <kirollos@gmail.com>"))
    #expect(notices.components(separatedBy: "Permission is hereby granted").count == 3)
    #expect(notices.components(separatedBy: "THE SOFTWARE IS PROVIDED").count == 3)
    let visible = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
    about.openAbout(nil)
    let window = try #require(NSApp.windows.first { $0.isVisible && !visible.contains($0.windowNumber) })
    defer { window.close() }
    func iconCards(in view: NSView) -> [NSView] {
      (view.identifier?.rawValue == "about.iconCard" ? [view] : []) + view.subviews.flatMap(iconCards)
    }
    let content = try #require(window.contentView)
    let card = try #require(iconCards(in: content).first)
    #expect(card.frame.width > 0 && card.frame.height > 0)
    about.openAbout(nil)
    #expect(iconCards(in: content).count == 1)
    window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
    try recordPromptPreview(window: window, name: "about-attribution-" + appearance)
  }

  @Test func closingSettingsCapturesItsUserFrameBeforeTearingDownViews() throws {
    let controller = NativeSettingsWindowController(panes: SettingsUI.standardPanes())
    defer { controller.window?.close() }
    controller.show()
    let window = try #require(controller.window)
    window.contentView?.layoutSubtreeIfNeeded()
    window.setFrame(CGRect(x: 80, y: 80, width: 1000, height: 760), display: false)
    let expected = window.frame
    var captured: CGRect?
    controller.onClose = { [weak controller] in captured = controller?.closingFrame }
    window.close()
    #expect(captured == expected)
    #expect(window.contentViewController == nil)
  }

  @Test func restoringAReachableFrameDoesNotShrinkItToDockMargins() throws {
    let screen = try #require(NSScreen.main)
    let controller = NativeSettingsWindowController(panes: SettingsUI.standardPanes())
    defer { controller.window?.close() }
    controller.show()
    let window = try #require(controller.window)
    window.contentView?.layoutSubtreeIfNeeded()
    let height = min(700, screen.visibleFrame.height)
    let frame = CGRect(x: screen.frame.minX, y: screen.visibleFrame.maxY - height, width: screen.frame.width, height: height)
    controller.restoreFrame(frame)
    #expect(window.frame.width == screen.frame.width)
  }

  @Test func hoveringTheInitiallySelectedHistoryItemStartsPreviewAfterEveryOpen() async throws {
    let appState = AppState.shared
    let savedDelegate = appState.appDelegate, savedHistory = appState.history
    let savedNavigator = appState.navigator, savedPreview = appState.preview
    let savedPopup = appState.popup
    let savedFocus = appState.isSearchFocused
    let savedAutomatic = Preferences[.openPreviewAutomatically], savedDelay = Preferences[.previewDelay]
    let savedSize = Preferences[.windowSize], savedPosition = Preferences[.popupPosition]
    let history = History()
    history.clearAll()
    appState.history = history
    appState.navigator = NavigationManager(history: history, footer: appState.footer)
    appState.preview = SlideoutController(onContentResize: { _ in }, onSlideoutResize: { _ in })
    appState.preview.contentWidth = 500
    appState.popup = Popup()
    let delegate = AppDelegate()
    appState.appDelegate = delegate
    let panel = FloatingPanel(contentRect: CGRect(x: 100, y: 100, width: 500, height: 350),
      identifier: Bundle.main.bundleIdentifier ?? "", onClose: {}) { ContentView() }
    delegate.panel = panel
    defer {
      panel.close(); appState.preview.disableAutoOpen(); history.clearAll()
      appState.isSearchFocused = savedFocus
      appState.history = savedHistory; appState.navigator = savedNavigator
      appState.preview = savedPreview; appState.appDelegate = savedDelegate
      appState.popup = savedPopup
      Preferences[.openPreviewAutomatically] = savedAutomatic; Preferences[.previewDelay] = savedDelay
      Preferences[.windowSize] = savedSize; Preferences[.popupPosition] = savedPosition
    }
    let first = try history.addText("First hover preview fixture")
    Preferences[.openPreviewAutomatically] = true; Preferences[.previewDelay] = 200
    Preferences[.popupPosition] = .center
    func openReadyPanel() async throws {
      // The SwiftUI scene callback resets search focus and navigation. Wait for
      // that callback as well as the native key-window transition before hover.
      appState.navigator.isKeyboardNavigating = false
      panel.open(height: 350, at: .center)
      for _ in 0..<100 {
        if panel.isKeyWindow && appState.navigator.isKeyboardNavigating { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(panel.isKeyWindow && appState.navigator.isKeyboardNavigating,
                   "History panel activation did not finish before the synthetic hover")
    }
    for deferredFocusCallback in [false, true] {
      try await openReadyPanel()
      appState.isSearchFocused = true
      appState.navigator.select(item: first)
      appState.navigator.isKeyboardNavigating = false
      #expect(!appState.preview.state.isOpen)
      appState.hoverSelection(id: first.id)
      if deferredFocusCallback {
        // Model SwiftUI delivering its queued focus changes after the hover.
        appState.isSearchFocused = true
        appState.isSearchFocused = false
      }
      for _ in 0..<100 {
        if appState.preview.state.isOpen { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(appState.navigator.leadSelection == first.id && appState.preview.state.isOpen,
        Comment(rawValue: "selection=\(String(describing: appState.navigator.leadSelection)), expected=\(first.id), " +
        "footer=\(appState.footer.items.contains { $0.id == appState.navigator.leadSelection }), " +
        "searchFocused=\(appState.isSearchFocused), keyboard=\(appState.navigator.isKeyboardNavigating), " +
        "preview=\(appState.preview.state)"))
      panel.close()
      try await Task.sleep(for: .milliseconds(250))
    }
    Preferences[.openPreviewAutomatically] = false
    try await openReadyPanel()
    appState.isSearchFocused = true
    appState.navigator.select(item: first)
    appState.navigator.isKeyboardNavigating = false
    appState.hoverSelection(id: first.id)
    try await Task.sleep(for: .milliseconds(300))
    #expect(!appState.preview.state.isOpen)
  }

#if DEBUG
  // `testSuiteName` is compiled only into Debug builds.
  @Test func explicitTestNamespacesDoNotSharePreferencesWithAnotherRun() {
    let first = Preferences.Keys.testSuiteName(bundleIdentifier: "com.example.Firr", namespace: "local.Firr.first")
    let second = Preferences.Keys.testSuiteName(bundleIdentifier: "com.example.Firr", namespace: "local.Firr.second")
    #expect(first != second)
    #expect(first == "com.example.Firr.uitests.local.Firr.first")
    #expect(Preferences.Keys.testSuiteName(bundleIdentifier: "com.example.Firr", namespace: nil) == "com.example.Firr.uitests")
    #expect(Preferences.Keys.testSuiteName(bundleIdentifier: "com.example.Firr", namespace: "../outside") == "com.example.Firr.uitests")
  }
#endif
  private final class WeakObject<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value?) { self.value = value }
  }

  @Test func modifierFlagMonitorDoesNotRetainClosedViewState() {
    let probe = autoreleasepool {
      let state = ModifierFlags()
      let probe = WeakObject(state)
      #expect(probe.value === state)
      return probe
    }
    #expect(probe.value == nil)
  }

  @Test func historyPanelReleasesClosedViewAndRecreatesItAtItsSavedSize() async throws {
    let savedSize = Preferences[.windowSize]
    defer { Preferences[.windowSize] = savedSize }
    let panel = FloatingPanel(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400), onClose: {}) {
      Text("Fixture")
    }
    panel.open(height: 400)
    let size = panel.frame.size
    let hostType = String(describing: type(of: try #require(panel.contentView)))
    let oldView = WeakObject(panel.contentView)
    panel.close()
    for _ in 0..<20 {
      if oldView.value == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(oldView.value == nil)
    #expect(!panel.isPresented)
    panel.open(height: 400)
    #expect(panel.contentView != nil)
    #expect(String(describing: type(of: try #require(panel.contentView))) == hostType)
    #expect(panel.isPresented)
    #expect(panel.frame.size == size)
    panel.close()
  }

  @Test func historyPanelDefersBuildingItsViewUntilFirstPresentation() {
    let savedSize = Preferences[.windowSize]
    defer { Preferences[.windowSize] = savedSize }
    var constructions = 0
    let panel = FloatingPanel(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400), onClose: {}) {
      constructions += 1
      return Text("Lazy history")
    }
    #expect(constructions == 0)
    panel.open(height: 400)
    #expect(constructions == 1)
    panel.close()
    panel.open(height: 400)
    #expect(constructions == 2)
    panel.close()
  }

  @Test func historyViewRemountPreservesFilteredDecorators() async throws {
    let history = History()
    let query = "remount-\(UUID().uuidString)"
    _ = try history.addText(query)
    try await history.load()
    history.searchQuery = query
    try await Task.sleep(for: .milliseconds(250))
    let first = try #require(history.unpinnedItems.first)
    #expect(history.unpinnedItems.count == 1)
    try history.loadIfNeeded()
    #expect(history.searchQuery == query)
    #expect(history.unpinnedItems.count == 1)
    #expect(history.unpinnedItems.first === first)
  }

  // Keep pointer movement between displays from changing this fixture's budget.
  private final class FixedScreenPopup: Popup {
    override var maxAvailableHeight: CGFloat { 700 }
  }

  private final class PresentationRecordingPanel: FloatingPanel<ContentView> {
    var heightsAtPresentation: [CGFloat] = []

    override func orderFrontRegardless() {
      heightsAtPresentation.append(frame.height)
      super.orderFrontRegardless()
    }
  }

  @Test(arguments: [0, 2, 100], [false, true])
  func historyPanelMeasuresBeforePresentationAndAfterRemount(itemCount: Int, includeImage: Bool) async throws {
    let appState = AppState.shared
    let savedDelegate = appState.appDelegate
    let savedHistory = appState.history
    let savedPopup = appState.popup
    let savedNavigator = appState.navigator
    let savedSize = Preferences[.windowSize]
    let savedShowSearch = Preferences[.showSearch]
    let savedSearchVisibility = Preferences[.searchVisibility]
    let savedShowFooter = Preferences[.showFooter]
    let savedLimit = Preferences[.size]
    appState.appDelegate = nil
    let history = History()
    history.clearAll()
    appState.history = history
    appState.popup = FixedScreenPopup()
    appState.navigator = NavigationManager(history: history, footer: appState.footer)
    Preferences[.size] = 200
    Preferences[.showSearch] = true
    Preferences[.searchVisibility] = .always
    Preferences[.showFooter] = true
    let delegate = AppDelegate()
    appState.appDelegate = delegate
    let panel = PresentationRecordingPanel(
      contentRect: CGRect(x: 0, y: 0, width: 450, height: 800),
      identifier: Bundle.main.bundleIdentifier ?? "",
      onClose: {},
      measureContentHeight: { view in
        #expect(view.window?.isVisible == false)
        try? history.loadIfNeeded()
        view.layoutSubtreeIfNeeded()
        return appState.popup.height
      }
    ) { ContentView() }
    delegate.panel = panel
    defer {
      panel.close()
      history.clearAll()
      appState.appDelegate = savedDelegate
      appState.history = savedHistory
      appState.popup = savedPopup
      appState.navigator = savedNavigator
      Preferences[.windowSize] = savedSize
      Preferences[.showSearch] = savedShowSearch
      Preferences[.searchVisibility] = savedSearchVisibility
      Preferences[.showFooter] = savedShowFooter
      Preferences[.size] = savedLimit
    }
    for index in 0..<itemCount {
      _ = try history.addText("Presentation fixture \(index)")
    }
    if includeImage {
      let image = NSImage(size: NSSize(width: 240, height: 180), flipped: false) { bounds in
        NSColor.systemGray.setFill()
        bounds.fill()
        return true
      }
      let data = try #require(image.tiffRepresentation)
      let item = HistoryItem(contents: [HistoryItemContent(type: NSPasteboard.PasteboardType.tiff.rawValue, value: data)])
      try history.insertIntoStorage(item)
      item.title = "Image fixture"
      _ = try history.add(item)
    }

    #expect(appState.popup.height == 0)
    panel.open(height: 0, at: .statusItem)
    #expect(appState.popup.headerHeight > 0)
    #expect(appState.popup.footerHeight > 0)
    let initialHeight = panel.frame.height
    #expect(initialHeight == appState.popup.preferredHeight(for: appState.popup.height))
    if itemCount < 3 { #expect(initialHeight < appState.popup.maxAvailableHeight) }
    try await Task.sleep(for: .milliseconds(350))
    #expect(abs(panel.frame.height - initialHeight) < 1)

    panel.close()
    // Simulate the list changing while its hosting view has been released.
    _ = try history.addText("Added while closed")
    panel.open(height: appState.popup.height, at: .statusItem)
    let reopenedHeight = panel.frame.height
    #expect(reopenedHeight == appState.popup.preferredHeight(for: appState.popup.height))
    #expect(panel.heightsAtPresentation == [initialHeight, reopenedHeight])
    try await Task.sleep(for: .milliseconds(350))
    #expect(abs(panel.frame.height - reopenedHeight) < 1)
  }

  @Test func closedSettingsReleaseTheirViewGraphEvenWhenWindowIsRetained() async throws {
    let probes = try autoreleasepool {
      let controller = NativeSettingsWindowController(panes: [
        SettingsUI.Pane(identifier: .init("fixture"), title: "Fixture", toolbarIcon: NSImage()) { Text("Fixture") }
      ])
      let window = try #require(controller.window)
      let host = WeakObject(window.contentViewController)
      let view = WeakObject(window.contentView)
      let toolbar = WeakObject<NSToolbar>(window.toolbar)
      try #require(toolbar.value != nil)
      window.close()
      return (window, host, view, toolbar)
    }
    for _ in 0..<20 {
      if probes.1.value == nil && probes.2.value == nil && probes.3.value == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(probes.1.value == nil)
    #expect(probes.2.value == nil)
    #expect(probes.3.value == nil)
    withExtendedLifetime(probes.0) {}
  }

  @Test func settingsReuseTheWindowButRecreateClosedContent() async throws {
    let panes = [SettingsUI.Pane(identifier: .init("reuse"), title: "Fixture", toolbarIcon: NSImage()) {
      Text("Reused window fixture")
    }]
    let probes = try autoreleasepool {
      let first = NativeSettingsWindowController(panes: panes)
      let window = try #require(first.window)
      let content = WeakObject(window.contentViewController)
      let view = WeakObject(window.contentView)
      window.close()
      return (window, content, view)
    }
    for _ in 0..<20 {
      if probes.1.value == nil && probes.2.value == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(probes.1.value == nil && probes.2.value == nil)
    let second = NativeSettingsWindowController(panes: panes, reusing: probes.0)
    #expect(second.window === probes.0)
    #expect(probes.0.contentViewController is NSTabViewController)
    let newContent = WeakObject(probes.0.contentViewController)
    let newView = WeakObject(probes.0.contentView)
    // A previously closed NSWindow must be reopened before a second close notification.
    second.showWindow(nil)
    probes.0.close()
    for _ in 0..<20 {
      if newContent.value == nil && newView.value == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(newContent.value == nil && newView.value == nil)
    #expect(probes.0.toolbar == nil && probes.0.delegate == nil)
    withExtendedLifetime(second) {}
  }

  @Test func applicationIconWatchDoesNotRetainItsOwner() async throws {
    let probes = try autoreleasepool {
      let image = ApplicationImage(bundleIdentifier: "com.apple.finder")
      _ = image.nsImage
      let source = try #require(image.eventSource, "Fixture must open a real application directory watch")
      return (WeakObject(image), source)
    }
    for _ in 0..<20 {
      if probes.0.value == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(probes.0.value == nil)
    #expect(probes.1.isCancelled)
  }

  @Test func closingAllRealSettingsPanesReleasesEveryHostingControllerAndView() async throws {
    let probes = try autoreleasepool {
      let controller = NativeSettingsWindowController(panes: [
        SettingsUI.Pane(identifier: .init("modules"), title: "Modules", toolbarIcon: NSImage()) { ModulesSettingsPane() },
        SettingsUI.Pane(identifier: .init("general"), title: "General", toolbarIcon: NSImage()) { GeneralSettingsPane() },
        SettingsUI.Pane(identifier: .init("storage"), title: "Storage", toolbarIcon: NSImage()) { StorageSettingsPane() },
        SettingsUI.Pane(identifier: .init("appearance"), title: "Appearance", toolbarIcon: NSImage()) { AppearanceSettingsPane() },
        SettingsUI.Pane(identifier: .init("ignore"), title: "Ignore", toolbarIcon: NSImage()) { IgnoreSettingsPane() },
        SettingsUI.Pane(identifier: .init("advanced"), title: "Advanced", toolbarIcon: NSImage()) { AdvancedSettingsPane() }
      ])
      let window = try #require(controller.window)
      let tabs = try #require(window.contentViewController as? NSTabViewController)
      var hosts: [WeakObject<NSViewController>] = []
      var views: [WeakObject<NSView>] = []
      for index in tabs.tabViewItems.indices {
        tabs.selectedTabViewItemIndex = index
        let pane = try #require(tabs.tabViewItems[index].viewController)
        _ = pane.view
        pane.view.layoutSubtreeIfNeeded()
        #expect(pane.view.bounds.width > 0 && pane.view.bounds.height > 0)
        let host = try #require(pane.children.first)
        hosts.append(WeakObject(host))
        views.append(WeakObject(host.view))
      }
      #expect(hosts.count == 6 && hosts.allSatisfy { $0.value != nil })
      window.close()
      return (window, hosts, views, WeakObject<NSViewController>(tabs), WeakObject<NSToolbar>(window.toolbar))
    }
    for _ in 0..<20 {
      if probes.1.allSatisfy({ $0.value == nil }) && probes.2.allSatisfy({ $0.value == nil }) { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    for index in probes.1.indices {
      let hostReleased = probes.1[index].value == nil
      let viewReleased = probes.2[index].value == nil
      #expect(hostReleased, "Retained settings host at index \(index)")
      #expect(viewReleased, "Retained settings view at index \(index)")
    }
    #expect(probes.3.value == nil, "Retained tab controller")
    #expect(probes.4.value == nil, "Retained toolbar")
    withExtendedLifetime(probes.0) {}
  }

  @Test func applicationIconCacheSharesLiveIconsAndReleasesUnusedOnes() throws {
    let cache = ApplicationImageCache()
    let item = HistoryItem(contents: [])
    item.application = "local.Firr.IconCacheFixture"
    let probe = autoreleasepool {
      let first = cache.getImage(item: item)
      let second = cache.getImage(item: item)
      #expect(first === second)
      return WeakObject(first)
    }
    #expect(probe.value == nil)
    let replacement = cache.getImage(item: item)
    #expect(replacement === cache.getImage(item: item))
    withExtendedLifetime(cache) {}
  }

  @Test func settingsLoadOnlyVisitedPanesAndKeepTheirStateWhenSwitching() throws {
    let controller = NativeSettingsWindowController(panes: ["First", "Second", "Third"].map { title in
      SettingsUI.Pane(identifier: .init(title), title: title, toolbarIcon: NSImage()) { Text(title) }
    })
    let window = try #require(controller.window)
    defer { window.close() }
    let tabs = try #require(window.contentViewController as? NSTabViewController)
    let first = try #require(tabs.tabViewItems[0].viewController)
    let second = try #require(tabs.tabViewItems[1].viewController)
    let third = try #require(tabs.tabViewItems[2].viewController)
    let firstView = first.view
    #expect(!second.isViewLoaded && !third.isViewLoaded)
    tabs.selectedTabViewItemIndex = 1
    _ = second.view
    #expect(!third.isViewLoaded)
    tabs.selectedTabViewItemIndex = 0
    #expect(first.view === firstView)
  }

  @Test func closedGuideReleasesItsViewGraphEvenWhenWindowIsRetained() async throws {
    let seen = Preferences[.setupGuideSeen]
    defer { Preferences[.setupGuideSeen] = seen }
    let probes = try autoreleasepool {
      SetupGuide.show()
      let window = try #require(NSApp.windows.first { $0.title == NSLocalizedString("Set up Firr", comment: "") })
      let host = WeakObject(window.contentViewController)
      let view = WeakObject(window.contentView)
      window.close()
      return (window, host, view)
    }
    for _ in 0..<20 {
      if probes.1.value == nil && probes.2.value == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(probes.1.value == nil)
    #expect(probes.2.value == nil)
    withExtendedLifetime(probes.0) {}
  }

  @Test func setupGuidePresentsConfiguredViewAndReleasesOnFinish() async throws {
    let seen = Preferences[.setupGuideSeen]
    defer { Preferences[.setupGuideSeen] = seen }
    SetupGuide.show()
    let window = try #require(NSApp.windows.first { $0.title == NSLocalizedString("Set up Firr", comment: "") })
    #expect(window.isVisible)
    window.close()
    #expect(Preferences[.setupGuideSeen] == true)
  }

  private func isolatedSuite() -> (UserDefaults, String) {
    let name = "local.Firr.PreferencesTests.\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
  }

  @Test func readsLegacyPropertyListsWithoutRewritingThem() {
    let (suite, name) = isolatedSuite()
    defer { suite.removePersistentDomain(forName: name) }
    suite.set(["public.png", "public.tiff"], forKey: "types")
    let key = Preferences.Key<Set<NSPasteboard.PasteboardType>>("types", default: [], suite: suite)
    #expect(Preferences[key] == [.png, .tiff])
    #expect(suite.array(forKey: "types") as? [String] == ["public.png", "public.tiff"])
    suite.set("true", forKey: "ignored")
    #expect(Preferences[Preferences.Key("ignored", default: false, suite: suite)])
  }

  @Test func readsAndWritesLegacyCodablePreferences() {
    let (suite, name) = isolatedSuite()
    defer { suite.removePersistentDomain(forName: name) }
    suite.set("{\"pins\":[\"b\",\"c\"]}", forKey: "order")
    let order = Preferences.Key("order", default: PinOrder(), suite: suite)
    #expect(Preferences[order].pins == ["b", "c"])
    Preferences[order] = PinOrder(pins: ["d"])
    #expect(suite.string(forKey: "order") == "{\"pins\":[\"d\"]}")
    suite.set("[0.5,0.8]", forKey: "position")
    let point = Preferences.Key("position", default: CGPoint.zero, suite: suite)
    #expect(Preferences[point] == CGPoint(x: 0.5, y: 0.8))
  }

  @Test func preservesPersistedMenuIconAndUnknownSettings() {
    let (suite, name) = isolatedSuite()
    defer { suite.removePersistentDomain(forName: name) }
    suite.set("maccy", forKey: "icon")
    suite.set("keep", forKey: "future-key")
    let key = Preferences.Key("icon", default: MenuIcon.clipboard, suite: suite)
    #expect(Preferences[key] == .firr)
    Preferences[key] = .scissors
    #expect(suite.string(forKey: "icon") == "scissors")
    Preferences.reset(key)
    #expect(Preferences[key] == .clipboard)
    #expect(suite.string(forKey: "future-key") == "keep")
  }

  @Test func streamsNativeWritesAndExternalDefaultsNotifications() async {
    let (suite, name) = isolatedSuite()
    defer { suite.removePersistentDomain(forName: name) }
    let key = Preferences.Key("enabled", default: false, suite: suite)
    let task = Task { @MainActor in
      var iterator = Preferences.updates(key).makeAsyncIterator()
      #expect(await iterator.next() == false)
      Preferences[key] = true
      #expect(await iterator.next() == true)
      suite.set(false, forKey: "enabled")
      NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: suite)
      #expect(await iterator.next() == false)
    }
    await task.value
    task.cancel()
  }

  @Test func appLanguagePreferenceDefaultsToEmptyAndUpdatesAppleLanguages() {
    let original = Preferences[.appLanguage]
    defer {
      LanguageManager.updateLanguage(original)
    }

    LanguageManager.updateLanguage("zh-Hans")
    #expect(Preferences[.appLanguage] == "zh-Hans")
    #expect(UserDefaults.standard.stringArray(forKey: "AppleLanguages")?.first == "zh-Hans")

    LanguageManager.updateLanguage("")
    #expect(Preferences[.appLanguage] == "")
    let bundleID = Bundle.main.bundleIdentifier ?? "com.thekarchan.Firr"
    #expect(UserDefaults.standard.persistentDomain(forName: bundleID)?["AppleLanguages"] == nil)
  }

  @Test func soundAndNotificationPreferencesDefaultToFalseAndCanBeToggled() {
    let savedSounds = Preferences[.playSounds]
    let savedNotifications = Preferences[.showNotificationOnCopy]
    defer {
      Preferences[.playSounds] = savedSounds
      Preferences[.showNotificationOnCopy] = savedNotifications
    }
    Preferences.reset(.playSounds)
    Preferences.reset(.showNotificationOnCopy)
    #expect(!Preferences[.playSounds])
    #expect(!Preferences[.showNotificationOnCopy])

    Preferences[.playSounds] = true
    Preferences[.showNotificationOnCopy] = true
    #expect(Preferences[.playSounds])
    #expect(Preferences[.showNotificationOnCopy])
  }

  @Test func zoomScrollDirectionPreferenceDefaultsToFalseAndCanBeToggled() {
    let saved = Preferences[.invertZoomScrollDirection]
    defer { Preferences[.invertZoomScrollDirection] = saved }
    Preferences.reset(.invertZoomScrollDirection)
    #expect(!Preferences[.invertZoomScrollDirection])
    Preferences[.invertZoomScrollDirection] = true
    #expect(Preferences[.invertZoomScrollDirection])
  }

  @Test func keyScopedPreferenceNotificationsOnlyDeliverMatchingChanges() async throws {
    let (suite, name) = isolatedSuite()
    defer { suite.removePersistentDomain(forName: name) }
    let firstKey = Preferences.Key("first", default: 0, suite: suite)
    let secondKey = Preferences.Key("second", default: "initial", suite: suite)

    var firstChanges: [Int] = []
    var secondChanges: [String] = []
    let firstObs = Preferences.observe(firstKey) { firstChanges.append($0.newValue) }
    let secondObs = Preferences.observe(secondKey) { secondChanges.append($0.newValue) }
    defer {
      firstObs.invalidate()
      secondObs.invalidate()
    }

    var observedChangedKeys: [String] = []
    let rawToken = NotificationCenter.default.addObserver(forName: .preferenceValueChanged, object: nil, queue: nil) { note in
      if let keyName = note.userInfo?[Preferences.changedKeyUserInfoKey] as? String {
        MainActor.assumeIsolated { observedChangedKeys.append(keyName) }
      }
    }
    defer { NotificationCenter.default.removeObserver(rawToken) }

    Preferences[firstKey] = 42
    try await Task.sleep(for: .milliseconds(30))
    #expect(firstChanges == [42])
    #expect(secondChanges.isEmpty)
    #expect(observedChangedKeys.contains("first"))

    Preferences.reset(firstKey)
    try await Task.sleep(for: .milliseconds(30))
    #expect(firstChanges == [42, 0])
    #expect(secondChanges.isEmpty)
  }

  @Test func availableLanguagesDiscoversLocalizations() {
    let languages = LanguageManager.availableLanguages
    #expect(!languages.isEmpty)
    #expect(languages.contains { $0.code == "zh-Hans" })
    #expect(languages.contains { $0.code == "en" })
  }

  @Test func appAppearanceDefaultsToSystemAndAppliesNSAppearance() {
    let savedPreference = Preferences[.appAppearance]
    let savedNSAppearance = NSApp?.appearance
    defer {
      Preferences[.appAppearance] = savedPreference
      NSApp?.appearance = savedNSAppearance
    }

    Preferences.reset(.appAppearance)
    #expect(Preferences[.appAppearance] == .system)
    #expect(AppAppearance.system.nsAppearance == nil)
    #expect(AppAppearance.light.nsAppearance?.name == .aqua)
    #expect(AppAppearance.dark.nsAppearance?.name == .darkAqua)

    AppAppearance.dark.apply()
    #expect(NSApp?.appearance?.name == .darkAqua)
    AppAppearance.light.apply()
    #expect(NSApp?.appearance?.name == .aqua)
    AppAppearance.system.apply()
    #expect(NSApp?.appearance == nil)
  }

  @Test func settingsCatalogRoundTripsAppAppearance() throws {
    let sourceStore = PreferenceStore(memory: [:])
    let targetStore = PreferenceStore(memory: [:])
    let sourceEntries = SettingsPreferenceCatalog.entries(store: sourceStore)
    let targetEntries = SettingsPreferenceCatalog.entries(store: targetStore)

    for mode in AppAppearance.allCases {
      sourceStore.write(mode, name: Preferences.Keys.appAppearance.name)
      let encoded = try #require(SettingsPreferenceCatalog.snapshot(sourceEntries)[Preferences.Keys.appAppearance.name])
      #expect(SettingsPreferenceCatalog.apply(name: Preferences.Keys.appAppearance.name, data: encoded, entries: targetEntries))
      #expect(targetStore.read(Preferences.Keys.appAppearance.name, fallback: AppAppearance.system) == mode)
    }
  }
}

}
