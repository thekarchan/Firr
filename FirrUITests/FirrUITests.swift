import ApplicationServices
import AppKit
import Carbon
import XCTest

// swiftlint:disable file_length
// swiftlint:disable type_body_length
@MainActor
private struct HistoryItemQuery {
  let query: XCUIElementQuery

  var allElementsBoundByIndex: [XCUIElement] {
    query.allElementsBoundByIndex
  }

  subscript(title: String) -> XCUIElement {
    query.matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, "\(title), ")
    ).firstMatch
  }
}

@MainActor
class FirrUITests: XCTestCase {
  private static let targetBundleIdentifier = ProcessInfo.processInfo.environment["FIRR_UI_TEST_APP_ID"]
    ?? "com.thekarchan.Firr"
  let app = XCUIApplication(bundleIdentifier: FirrUITests.targetBundleIdentifier)
  let pasteboard = NSPasteboard(name: .init("local.Firr.uitests.\(UUID().uuidString)"))
  private var previousInputSource: TISInputSource?
  private var outsideSurface: NSRunningApplication?
  private var outsideGeometry: [[String: Double]] = []

  private var clipboardState: [String: Any] {
    let state = NSPasteboard(name: .init(pasteboard.name.rawValue + ".state"))
    guard let text = state.string(forType: .string), let data = text.data(using: .utf8),
          let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return value
  }

  private var inputState: [String: Any] {
    clipboardState
  }

  let copy1 = UUID().uuidString
  let copy2 = UUID().uuidString
  let copy3 = UUID().uuidString

  // https://hetima.github.io/fucking_nsimage_syntax
  let image1 = NSImage(named: "NSAddTemplate")!
  let image2 = NSImage(named: "NSBluetoothTemplate")!

  private let fixtureDirectory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("FirrUITests-\(UUID().uuidString)", isDirectory: true)
  var file1: URL { fixtureDirectory.appendingPathComponent("file1.txt") }
  var file2: URL { fixtureDirectory.appendingPathComponent("file2.txt") }
  private var searchField: XCUIElement { app.textFields["history-search-field"].firstMatch }
  private var historyWindow: XCUIElement {
    app.descendants(matching: .any).matching(identifier: Self.targetBundleIdentifier).firstMatch
  }

  let rtf1 = NSAttributedString(string: "foo").rtf(
    from: NSRange(0...2),
    documentAttributes: [:]
  )
  let rtf2 = NSAttributedString(string: "bar").rtf(
    from: NSRange(0...2),
    documentAttributes: [:]
  )

  let html1 = "<a href='#'>foo</a>".data(using: .utf8)
  let html2 = "<a href='#'>bar</a>".data(using: .utf8)

  private var items: HistoryItemQuery {
    HistoryItemQuery(
      query: app.descendants(matching: .any).matching(identifier: "copy-history-item")
    )
  }

  var itemTitles: [String] {
    items.allElementsBoundByIndex
      .sorted(by: { $0.frame.origin.y < $1.frame.origin.y })
      .compactMap { $0.label.components(separatedBy: ", ").first }
  }

  override func setUp() async throws {
    try await super.setUp()
    continueAfterFailure = false

    try XCTSkipUnless(AXIsProcessTrusted(),
      "Enable Accessibility for the Firr UI test runner before running native input tests.")

    previousInputSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    let keyboard = TISCopyCurrentASCIICapableKeyboardInputSource().takeRetainedValue()
    XCTAssertEqual(TISSelectInputSource(keyboard), noErr, "Cannot select the test keyboard layout")

    try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: false)
    try "Hello world".write(to: file1, atomically: true, encoding: .utf8)
    try "Hello world".write(to: file2, atomically: true, encoding: .utf8)

    let surfaceState = fixtureDirectory.appendingPathComponent("surface-state.json")
    outsideSurface = try await OutsideSurfaceSupport.launch(stateURL: surfaceState)
    let surfaceReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      FileManager.default.fileExists(atPath: surfaceState.path)
    }, object: nil)
    await fulfillment(of: [surfaceReady], timeout: 10)
    let surfaceData = try JSONSerialization.jsonObject(with: Data(contentsOf: surfaceState)) as? [String: Any]
    XCTAssertEqual(surfaceData?["pid"] as? Int, outsideSurface.map { Int($0.processIdentifier) })
    outsideGeometry = surfaceData?["windows"] as? [[String: Double]] ?? []
    XCTAssertFalse(outsideGeometry.isEmpty, "The isolated surface has no native display")

    app.launchArguments.append("enable-testing")
    app.launchEnvironment["FIRR_UI_TEST_PASTEBOARD"] = pasteboard.name.rawValue
    app.launchEnvironment["FIRR_TEST_NAMESPACE"] = pasteboard.name.rawValue
    setKeyboardShortcut("popup", keyCode: kVK_ANSI_C, modifiers: cmdKey | shiftKey)
    setKeyboardShortcut("pin", keyCode: kVK_ANSI_P, modifiers: optionKey)
    setKeyboardShortcut("delete", keyCode: kVK_Delete, modifiers: optionKey)
    setKeyboardShortcut("togglePreview", keyCode: kVK_Space, modifiers: controlKey)
    app.launch()
    let monitorReady = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
      clipboardState["ready"] as? Bool == true &&
        (clipboardState["nativeStatus"] as? [String: Any])?["launchPrepared"] as? Bool == true
    }, object: nil)
    await fulfillment(of: [monitorReady], timeout: 5)

    copyToClipboard(copy2)
    copyToClipboard(copy1)
    if !name.contains("testFirstPresentationAndReopenKeepLatestSearchSelection"), inputState["historyOpen"] as? Bool == true {
      app.typeKey(.escape, modifierFlags: [])
      assertPopupDismissed()
    }
  }

  override func tearDown() async throws {
    if (testRun?.failureCount ?? 0) > 0, let value = inputState["pid"] as? Int,
       let pid = pid_t(exactly: value),
       NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == Self.targetBundleIdentifier {
      captureInputStall(pid: pid)
    }
    if let previousInputSource { TISSelectInputSource(previousInputSource) }
    app.terminate()
    if let surface = outsideSurface, !surface.isTerminated {
      // This process contains only disposable fixture windows and no documents.
      surface.forceTerminate()
      for _ in 0..<100 {
        if surface.isTerminated { break }
        try? await Task.sleep(for: .milliseconds(50))
      }
      XCTAssertTrue(surface.isTerminated, "The disposable outside-click fixture did not exit")
    }
    pasteboard.clearContents()
    NSPasteboard(name: .init(pasteboard.name.rawValue + ".state")).clearContents()
    NSPasteboard(name: .init(pasteboard.name.rawValue + ".input")).clearContents()
    try? FileManager.default.removeItem(at: fixtureDirectory)
    try await super.tearDown()
  }

  func testFirstPresentationAndReopenKeepLatestSearchSelection() {
    if inputState["historyOpen"] as? Bool != true { clickStatusItem() }
    waitUntilPoppedUp()
    search(copy2)
    app.typeKey(.escape, modifierFlags: [])
    assertPopupDismissed()
    popUpWithHotkey()
    assertSearchFieldValue("")
    assertExists(items[copy1])
    assertExists(items[copy2])
    search(copy2)
    app.typeKey("1", modifierFlags: [.command])
    assertPasteboardStringEquals(copy2)
  }

  func testPopupWithHotkey() throws {
    popUpWithHotkey()
    assertExists(items[copy1])
    assertExists(items[copy2])
  }

  func testCloseWithHotkey() throws {
    popUpWithMouse()
    assertExists(items[copy1])
    simulatePopupHotkey()
    assertPopupDismissed()
  }

  func testPopupWithMenubar() {
    popUpWithMouse()
    assertExists(items[copy1])
    assertExists(items[copy2])
  }

  func testNewCopyIsAdded() {
    popUpWithMouse()
    let copy3 = UUID().uuidString
    copyToClipboard(copy3)
    assertExists(items[copy3])
    app.typeKey(.escape, modifierFlags: [])
    assertPopupDismissed()
    popUpWithMouse()
    assertExists(items[copy2])
  }

  func testSearch() {
    popUpWithMouse()
    search(copy2)
    assertSearchFieldValue(copy2)
    assertExists(items[copy2])
    assertNotExists(items[copy1])
  }

  func testSearchFiles() {
    copyToClipboard(file2)
    copyToClipboard(file1)
    popUpWithMouse()
    search(file2.lastPathComponent)
    assertExists(items[file2.absoluteString.removingPercentEncoding!])
    assertNotExists(items[file1.absoluteString.removingPercentEncoding!])
  }

  func testCopyWithClick() {
    popUpWithMouse()
    scrollIntoViewIfNeeded(items[copy2].firstMatch)
    hoverAndClick(items[copy2].firstMatch)
    assertPasteboardStringEquals(copy2)
  }

  func testCopyWithEnter() {
    popUpWithMouse()
    scrollIntoViewIfNeeded(items[copy2].firstMatch)
    hover(items[copy2].firstMatch)
    pressReturn()
    assertPasteboardStringEquals(copy2)
  }

  func testCopyWithCommandShortcut() {
    popUpWithMouse()
    app.typeKey("2", modifierFlags: [.command])
    assertPasteboardStringEquals(copy2)
  }

  func testSearchAndCopyWithCommandShortcut() {
    popUpWithMouse()
    search(copy2)
    app.typeKey("1", modifierFlags: [.command])
    assertPasteboardStringEquals(copy2)
  }

  func testCopyImage() {
    copyToClipboard(image2)
    copyToClipboard(image1)
    popUpWithMouse()
    let allItems = items.allElementsBoundByIndex
    guard allItems.count > 1 else {
      XCTFail("Expected at least 2 history items, found \(allItems.count)")
      return
    }
    scrollIntoViewIfNeeded(allItems[1])
    hoverAndClick(allItems[1])
    assertPasteboardDataCountEquals(image2.tiffRepresentation!.count, forType: .tiff)
  }

  func testCopyFile() {
    copyToClipboard(file2)
    copyToClipboard(file1)
    popUpWithMouse()

    XCTAssertEqual(Array(itemTitles.prefix(2)), [
      file1.absoluteString.removingPercentEncoding!,
      file2.absoluteString.removingPercentEncoding!
    ])
    scrollIntoViewIfNeeded(items[file2.absoluteString.removingPercentEncoding!].firstMatch)
    hoverAndClick(items[file2.absoluteString.removingPercentEncoding!].firstMatch)
    assertPasteboardStringEquals(file2.absoluteString, forType: .fileURL)
  }

  func testCopyRTF() {
    copyToClipboard(rtf2, .rtf)
    popUpWithHotkey()
    closePopupByClickingOutside()
    copyToClipboard(rtf1, .rtf)
    popUpWithHotkey()
    XCTAssertEqual(Array(itemTitles.prefix(2)), ["foo", "bar"])
    scrollIntoViewIfNeeded(items["bar"].firstMatch)
    hoverAndClick(items["bar"].firstMatch)
    XCTAssertEqual(pasteboard.data(forType: .rtf), rtf2)
  }

  func testCopyHTML() {
    copyToClipboard(html2, .html)
    copyToClipboard(html1, .html)
    popUpWithMouse()
    XCTAssertEqual(Array(itemTitles.prefix(2)), ["foo", "bar"])
    scrollIntoViewIfNeeded(items["bar"].firstMatch)
    hoverAndClick(items["bar"].firstMatch)
    assertPasteboardDataEquals(html2, forType: .html)
  }

  func testDownArrow() {
    popUpWithMouse()
    app.typeKey(.downArrow, modifierFlags: [])
    pressReturn()
    assertPasteboardStringEquals(copy2)
  }

  func testUpArrow() {
    popUpWithMouse()
    app.typeKey(.downArrow, modifierFlags: [])
    app.typeKey(.upArrow, modifierFlags: [])
    pressReturn()
    assertPasteboardStringEquals(copy1)
  }

  func testControlJ() {
    popUpWithHotkey()
    XCTAssertTrue(items[copy1].firstMatch.isSelected, "Newest item must be selected before navigation")
    pressHistoryKey(code: kVK_ANSI_J, text: "j", flags: .maskControl, command: "moveToNext")
    XCTAssertTrue(items[copy2].firstMatch.isSelected, "Control-J must move to the second item")
    pressReturn()
    assertPasteboardStringEquals(copy2)
  }

  func testControlK() {
    popUpWithHotkey()
    pressHistoryKey(code: kVK_ANSI_J, text: "j", flags: .maskControl, command: "moveToNext")
    pressHistoryKey(code: kVK_ANSI_K, text: "k", flags: .maskControl, command: "moveToPrevious")
    pressReturn()
    assertPasteboardStringEquals(copy1)
  }

  func testDeleteEntry() {
    popUpWithMouse()
    app.typeKey(.delete, modifierFlags: [.option])
    assertNotExists(items[copy1])

    app.typeKey(.escape, modifierFlags: [])
    assertPopupDismissed()
    popUpWithMouse()
    assertNotExists(items[copy1])
  }

  func testDeleteEntryDuringSearch() {
    popUpWithMouse()
    search(copy2)
    app.typeKey(.delete, modifierFlags: [.option])
    assertNotExists(items[copy2])

    app.typeKey(.escape, modifierFlags: [])
    assertPopupDismissed()
    popUpWithMouse()
    assertNotExists(items[copy2])
  }

  func testClear() {
    popUpWithMouse()
    scrollIntoViewIfNeeded(items[copy2].firstMatch)
    pin(copy2)
    hoverAndClick(app.buttons["Clear"].firstMatch)
    confirmClear()
    popUpWithMouse()
    assertNotExists(items[copy1])
    assertExists(items[copy2])
  }

  func testClearDuringSearch() {
    popUpWithMouse()
    search(copy2)
    hoverAndClick(app.buttons["Clear"].firstMatch)
    confirmClear()
    popUpWithMouse()
    assertNotExists(items[copy1])
    assertNotExists(items[copy2])
  }

  func testClearAll() {
    popUpWithMouse()
    scrollIntoViewIfNeeded(items[copy2].firstMatch)
    pin(copy2)
    XCUIElement.perform(withKeyModifiers: [.shift]) {
      hoverAndClick(app.buttons["Clear all"].firstMatch)
    }
    confirmClear()
    popUpWithMouse()
    assertNotExists(items[copy1])
    assertNotExists(items[copy2])
  }

  func testPin() {
    popUpWithMouse()
    scrollIntoViewIfNeeded(items[copy2].firstMatch)
    pin(copy2)
    XCTAssertEqual(Array(itemTitles.prefix(2)), [copy2, copy1])

    app.typeKey(.escape, modifierFlags: [])
    assertPopupDismissed()
    popUpWithMouse()
    XCTAssertEqual(Array(itemTitles.prefix(2)), [copy2, copy1])
  }

  func testPinDuringSearch() {
    popUpWithMouse()
    search(copy2)
    scrollIntoViewIfNeeded(items[copy2].firstMatch)
    pin(copy2)
    assertSearchFieldValue("")
    XCTAssertEqual(Array(itemTitles.prefix(2)), [copy2, copy1])
  }

  func testUnpin() {
    popUpWithMouse()
    scrollIntoViewIfNeeded(items[copy2].firstMatch)
    pin(copy2)
    pin(copy2)
    XCTAssertEqual(Array(itemTitles.prefix(2)), [copy1, copy2])
  }

  func testRemoveLastWordFromSearchWithControlW() {
    popUpWithMouse()
    search("foo bar")
    pressHistoryKey(code: kVK_ANSI_W, text: "w", flags: .maskControl, command: "deleteLastWordFromSearch")
    assertSearchFieldValue("foo ")
  }

  func testPasteToSearch() throws {
    // A named history pasteboard cannot supply the system text editor's paste.
    // Run this integration case only in an explicitly disposable desktop session.
    try XCTSkipUnless(ProcessInfo.processInfo.environment["FIRR_UI_TEST_SYSTEM_PASTEBOARD"] == "1",
      "System paste requires a separate disposable desktop session; isolated history fixtures do not exercise it.")
    let systemBoard = NSPasteboard.general
    systemBoard.clearContents()
    systemBoard.setString(copy1, forType: .string)
    defer { if systemBoard.string(forType: .string) == copy1 { systemBoard.clearContents() } }
    popUpWithMouse()
    app.typeKey("v", modifierFlags: [.command])
    waitForSearch()
    assertSearchFieldValue(copy1)
    assertExists(items[copy1])
    assertNotExists(items[copy2])
  }

  func testDisablesOnOptionClickingMenubarIcon() {
    clickStatusItem(flags: .maskAlternate)

    let copy3 = UUID().uuidString
    let copy4 = UUID().uuidString
    copyToClipboard(copy3)
    copyToClipboard(copy4)

    popUpWithMouse()
    assertNotExists(items[copy3])
    assertNotExists(items[copy4])

    app.typeKey(.escape, modifierFlags: [])
    assertPopupDismissed()
    clickStatusItem(flags: .maskAlternate)
  }

  func testDisablesOnlyForNextCopyOnOptionShiftClickingMenubarIcon() {
    clickStatusItem(flags: [.maskAlternate, .maskShift])

    let copy3 = UUID().uuidString
    let copy4 = UUID().uuidString
    copyToClipboard(copy3)
    copyToClipboard(copy4)

    popUpWithMouse()
    assertNotExists(items[copy3])
    assertExists(items[copy4])
  }

  func testCreatesNewCopyOnEnterWhenSearchResultsAreEmpty() {
    popUpWithMouse()
    search("foo bar")
    pressReturn()
    assertPasteboardStringEquals("foo bar")
    assertExists(items["foo bar"])
  }

  func testOpenAndClose() throws {
    // Simulate the popup hotkey press (Cmd + Shift + C).
    let cDown = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true)!
    cDown.flags = [.maskCommand, .maskShift]
    cDown.post(tap: .cghidEventTap)

    waitUntilPoppedUp()

    // Release the 'C' key but keep the popup open.
    let cUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)!
    cUp.flags = [.maskCommand, .maskShift]
    cUp.post(tap: .cghidEventTap)

    waitUntilPoppedUp()

    // Release the 'Shift' key and assert that the popup remains open - "normal" mode.
    let shiftUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Shift), keyDown: false)!
    shiftUp.flags = [.maskCommand] // Command remains active, Shift released
    shiftUp.post(tap: .cghidEventTap)

    waitUntilPoppedUp()

    // Release the 'CMD' key and assert that the popup remains open - "normal" mode.
    let commandUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Command), keyDown: false)!
    commandUp.flags = []
    commandUp.post(tap: .cghidEventTap)

    waitUntilPoppedUp()

    // Press shortcut again and assert the window closes
    cDown.flags = [.maskCommand, .maskShift]
    cDown.post(tap: .cghidEventTap)

    assertPopupDismissed()
  }

  func testOpenAndSelectSecondItem() throws {
    // Simulate the popup hotkey press (Cmd + Shift + C).
    let cDown = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true)!
    cDown.flags = [.maskCommand, .maskShift]
    cDown.post(tap: .cghidEventTap)

    waitUntilPoppedUp()

    let cUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)!
    cUp.flags = [.maskCommand, .maskShift]
    cUp.post(tap: .cghidEventTap)

    // Press C 1 more time while keeping the modifier keys pressed
    cDown.post(tap: .cghidEventTap)

    // Release all modifiers keys and assert that the popup closes.
    let modifiersUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Shift), keyDown: false)!
    modifiersUp.flags = []
    modifiersUp.post(tap: .cghidEventTap)

    assertPopupDismissed()
    assertPasteboardStringEquals(copy2)
  }

  func testOpenAndSelectThirdItem() throws {
    copyToClipboard(copy3)

    // Simulate the popup hotkey press (Cmd + Shift + C).
    let cDown = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true)!
    cDown.flags = [.maskCommand, .maskShift]
    cDown.post(tap: .cghidEventTap)

    waitUntilPoppedUp()

    let cUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)!
    cUp.flags = [.maskCommand, .maskShift]
    cUp.post(tap: .cghidEventTap)

    // Press C 2 more times while keeping the modifier keys pressed
    cDown.post(tap: .cghidEventTap)
    cUp.post(tap: .cghidEventTap)
    cDown.post(tap: .cghidEventTap)

    // Release all modifiers keys and assert that the popup closes.
    let modifiersUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Shift), keyDown: false)!
    modifiersUp.flags = []
    modifiersUp.post(tap: .cghidEventTap)

    assertPopupDismissed()
    assertPasteboardStringEquals(copy2)
  }

  func testOpenAndSelectThirdItemRepeatedPress() throws {
    copyToClipboard(copy3)

    // Simulate the popup hotkey press (Cmd + Shift + C).
    let cDown = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true)!
    cDown.flags = [.maskCommand, .maskShift]
    cDown.post(tap: .cghidEventTap)

    waitUntilPoppedUp()

    // Press C 2 more times while keeping the modifier keys pressed
    cDown.post(tap: .cghidEventTap)
    cDown.post(tap: .cghidEventTap)

    // Release all modifiers keys and assert that the popup closes.
    let modifiersUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Shift), keyDown: false)!
    modifiersUp.flags = []
    modifiersUp.post(tap: .cghidEventTap)

    assertPopupDismissed()
    assertPasteboardStringEquals(copy2)
  }

  func testTogglePopupAndCloseOnClickOutside() {
    popUpWithHotkey()

    closePopupByClickingOutside()
    assertNotExists(items[copy1])

    // Assert that the hotkeys still work
    popUpWithHotkey()

    simulatePopupHotkey()
    assertPopupDismissed()
  }

  private func popUpWithHotkey() {
    simulatePopupHotkey()
    waitUntilPoppedUp()
  }

  // KeyboardShortcuts persists JSON strings in UserDefaults.standard. Passing them
  // as launch arguments places them in the isolated, higher-priority NSArgumentDomain.
  private func setKeyboardShortcut(_ name: String, keyCode: Int, modifiers: Int) {
    app.launchArguments.append(contentsOf: [
      "-KeyboardShortcuts_\(name)",
      #""{\"carbonKeyCode\":\#(keyCode),\"carbonModifiers\":\#(modifiers)}""#
    ])
  }

  // Click outside the popup to close it
  private func closePopupByClickingOutside() {
    let popup = historyWindow
    guard popup.exists else {
      return
    }

    let popupFrame = popup.frame
    let center = CGPoint(x: popupFrame.midX, y: popupFrame.midY)
    let geometry = outsideGeometry
    guard let background = geometry.first(where: { item in
      CGRect(x: item["x"] ?? 0, y: item["y"] ?? 0, width: item["width"] ?? 0,
        height: item["height"] ?? 0).contains(center)
    }) else {
      XCTFail("No isolated surface covers history: \(popupFrame), \(geometry)"); return
    }
    let surface = CGRect(x: background["x"]!, y: background["y"]!,
      width: background["width"]!, height: background["height"]!).insetBy(dx: 16, dy: 16)
    let corners = [CGPoint(x: surface.minX, y: surface.minY), CGPoint(x: surface.maxX, y: surface.minY),
                   CGPoint(x: surface.minX, y: surface.maxY), CGPoint(x: surface.maxX, y: surface.maxY)]
    func distance(_ point: CGPoint) -> CGFloat {
      let dx = point.x - center.x, dy = point.y - center.y
      return dx * dx + dy * dy
    }
    let ownedIDs = Set(geometry.compactMap { $0["number"].map(Int.init) })
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] ?? []
    func isAutomationShield(_ window: [String: Any]) -> Bool {
      guard window[kCGWindowLayer as String] as? Int == 1000,
        let owner = window[kCGWindowOwnerPID as String] as? Int,
        let process = NSRunningApplication(processIdentifier: pid_t(owner)) else { return false }
      return process.bundleURL?.path == "/System/Library/PrivateFrameworks/AutomationMode.framework/AutomationModeUI.app"
    }
    func ownedSurface(at point: CGPoint) -> Bool {
      for window in windows {
        // macOS displays its automation shield above test windows. Exclude only
        // that exact system process; the first other window must be our fixture.
        if isAutomationShield(window) { continue }
        guard let bounds = window[kCGWindowBounds as String] as? [String: Double],
          let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"],
          (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
          CGRect(x: x, y: y, width: width, height: height).contains(point) else { continue }
        return (window[kCGWindowNumber as String] as? Int).map(ownedIDs.contains) ?? false
      }
      return false
    }
    guard let target = corners.sorted(by: { distance($0) > distance($1) })
      .first(where: { !popup.frame.contains($0) && ownedSurface(at: $0) }) else {
      let blockers = corners.map { point -> String in
        for window in windows {
          guard let bounds = window[kCGWindowBounds as String] as? [String: Double],
            let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"],
            (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
            CGRect(x: x, y: y, width: width, height: height).contains(point) else { continue }
          return "point=\(point) window=\(window[kCGWindowNumber as String] ?? -1) pid=\(window[kCGWindowOwnerPID as String] ?? -1) layer=\(window[kCGWindowLayer as String] ?? -1) bounds=\(bounds)"
        }
        return "point=\(point) no window"
      }
      XCTFail("The isolated surface is occluded; owned=\(ownedIDs); history=\(popupFrame); \(blockers)"); return
    }
    postMouseClick(at: target, flags: [])
    assertPopupDismissed()
  }

  private func popUpWithMouse() {
    clickStatusItem()
    // A status-item press toggles the panel. Never send a second press just
    // because native presentation has not completed yet.
    waitUntilPoppedUp()
  }

  private var isRunningOnCI: Bool {
    ProcessInfo.processInfo.environment["CI"] == "true"
  }

  private func clickStatusItem(flags: CGEventFlags = []) {
    if let status = inputState["nativeStatus"] as? [String: Any],
       status["statusVisible"] as? Bool == true,
       let frame = status["statusFrame"] as? [String: Double],
       let x = frame["x"], let y = frame["y"], let width = frame["width"], let height = frame["height"],
       [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 {
      postMouseClick(at: CGPoint(x: x + width / 2, y: y + height / 2), flags: flags)
      return
    }
    let statusItem = app.statusItems.firstMatch
    if statusItem.waitForExistence(timeout: 3), statusItem.isHittable {
      let frame = statusItem.frame
      postMouseClick(at: CGPoint(x: frame.midX, y: frame.midY), flags: flags)
    } else {
      pressStatusItemViaAccessibility()
    }
  }

  private func postMouseClick(at point: CGPoint, flags: CGEventFlags) {
    guard point.x.isFinite, point.y.isFinite, let source = CGEventSource(stateID: .privateState) else {
      XCTFail("Cannot create an isolated mouse source"); return
    }
    source.localEventsSuppressionInterval = 0
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
      guard let event = CGEvent(mouseEventSource: source, mouseType: type,
        mouseCursorPosition: point, mouseButton: .left) else {
        XCTFail("Cannot create the isolated mouse event"); return
      }
      event.flags = flags
      if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: 1) }
      event.post(tap: .cghidEventTap)
      // Hosted menu-bar controls must observe movement and a real press before
      // release; posting all three in one burst can lose the initial click.
      if type == .mouseMoved { usleep(30_000) }
      if type == .leftMouseDown { usleep(80_000) }
    }
  }

  private func pressStatusItemViaAccessibility() {
    let pid = NSRunningApplication.runningApplications(withBundleIdentifier: Self.targetBundleIdentifier)
      .max { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }?
      .processIdentifier
    guard let pid else {
      XCTFail("Firr is not running")
      return
    }

    let appElement = AXUIElementCreateApplication(pid)
    let deadline = Date.now.addingTimeInterval(3)
    var statusItem = axStatusItem(of: appElement)
    while statusItem == nil && Date.now < deadline {
      Thread.sleep(forTimeInterval: 0.1)
      statusItem = axStatusItem(of: appElement)
    }
    guard let statusItem else {
      XCTFail("Firr has no status item exposed via accessibility: \(inputState)")
      return
    }

    let result = AXUIElementPerformAction(statusItem, kAXPressAction as CFString)
    XCTAssertEqual(result, .success, "Failed to press status item via accessibility")
  }

  private func axStatusItem(of appElement: AXUIElement) -> AXUIElement? {
    guard let extrasMenuBar = axElement(appElement, attribute: kAXExtrasMenuBarAttribute) else {
      return nil
    }

    var children: CFTypeRef?
    guard AXUIElementCopyAttributeValue(extrasMenuBar, kAXChildrenAttribute as CFString, &children) == .success else {
      return nil
    }
    return (children as? [AXUIElement])?.first
  }

  private func axElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
      return nil
    }
    return (value as! AXUIElement) // swiftlint:disable:this force_cast
  }

  private func simulatePopupHotkey() {
    let commandDown = CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Command), keyDown: true)!
    let commandUp = CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Command), keyDown: false)!
    let shiftDown = CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Shift), keyDown: true)!
    let shiftUp = CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Shift), keyDown: false)!
    commandDown.flags = [.maskCommand]
    commandUp.flags = []
    shiftDown.flags = [.maskCommand, .maskShift]
    shiftUp.flags = [.maskCommand]
    let cDown = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true)!
    let cUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)!
    cDown.flags = [.maskCommand, .maskShift]
    cUp.flags = [.maskCommand, .maskShift]
    commandDown.post(tap: .cghidEventTap)
    shiftDown.post(tap: .cghidEventTap)
    cDown.post(tap: .cghidEventTap)
    cUp.post(tap: .cghidEventTap)
    shiftUp.post(tap: .cghidEventTap)
    commandUp.post(tap: .cghidEventTap)
  }

  private func pressReturn() {
    pressHistoryKey(code: kVK_Return, text: "\r", flags: [], command: "selectCurrentItem")
  }

  private func pressHistoryKey(code: Int, text: String, flags: CGEventFlags, command: String) {
    // Keep the nonactivating panel inactive: XCUIApplication.typeKey activates
    // the application before injecting input. A private source also avoids
    // sharing synthetic modifier state with earlier tests.
    let state = inputState
    guard state["historyOpen"] as? Bool == true, state["historyKey"] as? Bool == true,
          state["bundleID"] as? String == Self.targetBundleIdentifier,
          let rawPID = state["pid"] as? Int, let pid = pid_t(exactly: rawPID), pid > 1,
          NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == Self.targetBundleIdentifier,
          let source = CGEventSource(stateID: .privateState) else {
      XCTFail("The isolated history window does not own input: \(state)"); return
    }
    source.localEventsSuppressionInterval = 0
    let before = state["sequence"] as? UInt64 ?? 0
    let characters = Array(text.utf16)
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else {
        XCTFail("Cannot create the isolated key event"); return
      }
      event.flags = flags
      characters.withUnsafeBufferPointer {
        event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
      }
      event.postToPid(pid)
    }
    let delivered = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
      (inputState["sequence"] as? UInt64 ?? 0) > before
    }, object: nil)
    _ = XCTWaiter.wait(for: [delivered], timeout: 3)
    let observed = inputState
    if observed["sequence"] as? UInt64 != before + 1 { captureInputStall(pid: pid) }
    XCTAssertEqual(observed["sequence"] as? UInt64, before + 1, "Key delivery count: \(observed)")
    XCTAssertEqual(observed["command"] as? String, command, "\(observed)")
    XCTAssertEqual(observed["modifiers"] as? UInt64, flags.rawValue, "\(observed)")
  }

  private func captureInputStall(pid: pid_t) {
    guard let folder = ProcessInfo.processInfo.environment["FIRR_UI_STALL_EVIDENCE_DIR"] else { return }
    let root = URL(fileURLWithPath: folder, isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("input-stall-\(pid)-\(UUID().uuidString).txt")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    process.arguments = [String(pid), "1", "1", "-file", file.path]
    process.environment = ProcessInfo.processInfo.environment.filter { ["PATH", "HOME", "TMPDIR"].contains($0.key) }
    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      let deadline = Date.now.addingTimeInterval(5)
      while process.isRunning && Date.now < deadline { usleep(20_000) }
      if process.isRunning { process.terminate() }
    } catch { return }
  }

  private func waitUntilPoppedUp() {
    let presented = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
      inputState["historyOpen"] as? Bool == true && inputState["historyVisible"] as? Bool == true
        && inputState["historyKey"] as? Bool == true
    }, object: nil)
    _ = XCTWaiter.wait(for: [presented], timeout: 3)
    XCTAssertEqual(inputState["historyOpen"] as? Bool, true, "\(inputState)")
    XCTAssertEqual(inputState["historyVisible"] as? Bool, true, "\(inputState)")
    XCTAssertEqual(inputState["historyKey"] as? Bool, true, "\(inputState)")
    let ready = NSPredicate { [self] _, _ in
      guard historyWindow.exists else { return false }
      let frame = historyWindow.frame
      return frame.origin.x.isFinite && frame.origin.y.isFinite && frame.width > 0 && frame.height > 0
        && searchField.exists && searchField.isHittable
    }
    expectation(for: ready, evaluatedWith: app)
    waitForExpectations(timeout: 3)
  }

  private func assertPopupDismissed() {
    // Querying an accessory application's AX hierarchy can reactivate it.
    // Observe native visibility without reopening the window under test.
    let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
      inputState["historyOpen"] as? Bool == false && inputState["historyVisible"] as? Bool == false
    }, object: nil)
    _ = XCTWaiter.wait(for: [dismissed], timeout: 3)
    XCTAssertEqual(inputState["historyOpen"] as? Bool, false, "\(inputState)")
    XCTAssertEqual(inputState["historyVisible"] as? Bool, false, "\(inputState)")
  }

  private func copyToClipboard(_ content: String) {
    pasteboard.clearContents()
    pasteboard.setString(content, forType: .string)
    waitTillClipboardCheck()
  }

  private func copyToClipboard(_ content: NSImage) {
    pasteboard.clearContents()
    pasteboard.setData(content.tiffRepresentation, forType: .tiff)
    waitTillClipboardCheck()
  }

  private func copyToClipboard(_ content: URL) {
    pasteboard.clearContents()
    pasteboard.setData(content.dataRepresentation, forType: .fileURL)
    // WTF: The subsequent writes to pasteboard are not
    // visible unless we explicitly read the last one?!
    pasteboard.string(forType: .fileURL)
    waitTillClipboardCheck()
  }

  private func copyToClipboard(_ content: Data?, _ type: NSPasteboard.PasteboardType) {
    pasteboard.clearContents()
    pasteboard.setData(content, forType: type)
    waitTillClipboardCheck()
  }

  private func waitTillClipboardCheck() {
    let expected = pasteboard.changeCount
    expectation(for: NSPredicate { [self] _, _ in
      clipboardState["ready"] as? Bool == true && (clipboardState["changeCount"] as? Int ?? -1) >= expected
    }, evaluatedWith: pasteboard)
    waitForExpectations(timeout: 5)
  }

  private func pin(_ title: String) {
    let item = items[title].firstMatch
    let previousLabel = item.label
    hover(item)
    pressHistoryKey(code: kVK_ANSI_P, text: "p", flags: .maskAlternate, command: "pinOrUnpin")
    expectation(for: NSPredicate { _, _ in item.exists && item.label != previousLabel }, evaluatedWith: item)
    waitForExpectations(timeout: 3)
    waitForSearch()
  }

  private func hoverAndClick(_ element: XCUIElement) {
    let coordinate = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    coordinate.hover()
    usleep(200_000)
    coordinate.click()
  }

  private func scrollIntoViewIfNeeded(_ element: XCUIElement) {
    guard element.exists else {
      return
    }

    let container = app.scrollViews["history-scroll-view"].firstMatch
    guard container.exists else {
      return
    }

    var attempts = 0
    while !container.frame.contains(element.frame) && attempts < 15 {
      // Negative deltaY scrolls down (reveals elements below the viewport).
      let delta: CGFloat = element.frame.midY > container.frame.midY ? -10 : 10
      container.scroll(byDeltaX: 0, deltaY: delta)
      usleep(100_000)
      attempts += 1
    }
  }

  private func hover(_ element: XCUIElement) {
    element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).hover()
    usleep(50_000)
    element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
    usleep(200_000)
  }

  private func search(_ string: String) {
    // NOTE: app.typeText is broken in Sonoma and causes some
    //       Chars to be submitted with a .command mask (e.g. 'p', 'k' or 'j')
    string.forEach {
      app.typeKey("\($0)", modifierFlags: [])
    }
    assertSearchFieldValue(string)
    waitForSearch(queryLength: string.utf16.count)
  }

  private func waitForSearch(queryLength: Int? = nil) {
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
      clipboardState["searching"] as? Bool == false &&
        (queryLength == nil || clipboardState["queryLength"] as? Int == queryLength)
    }, object: nil)
    _ = XCTWaiter.wait(for: [ready], timeout: 3)
    XCTAssertEqual(clipboardState["searching"] as? Bool, false, "\(clipboardState)")
    if let queryLength { XCTAssertEqual(clipboardState["queryLength"] as? Int, queryLength) }
  }

  private func assertExists(_ element: XCUIElement) {
    expectation(for: NSPredicate(format: "exists = 1"), evaluatedWith: element)
    waitForExpectations(timeout: 3)
  }

  private func assertNotExists(_ element: XCUIElement) {
    expectation(for: NSPredicate(format: "exists = 0"), evaluatedWith: element)
    waitForExpectations(timeout: 3)
  }

  private func assertNotVisible(_ element: XCUIElement) {
    expectation(
      for: NSPredicate(format: "(exists = 0) || (isHittable = 0)"), evaluatedWith: element)
    waitForExpectations(timeout: 3)
  }

  private func assertPasteboardDataEquals(
    _ expected: Data?, forType: NSPasteboard.PasteboardType = .string
  ) {
    let predicate = NSPredicate { (object, _) -> Bool in
      guard let copy = object as? Data else {
        return false
      }

      return self.pasteboard.data(forType: forType) == copy
    }
    expectation(for: predicate, evaluatedWith: expected)
    waitForExpectations(timeout: 3)
  }

  private func assertPasteboardDataCountEquals(
    _ expected: Int, forType: NSPasteboard.PasteboardType = .string
  ) {
    let predicate = NSPredicate { (object, _) -> Bool in
      guard let count = object as? Int else {
        return false
      }

      return self.pasteboard.data(forType: forType)!.count == count
    }
    expectation(for: predicate, evaluatedWith: expected)
    waitForExpectations(timeout: 3)
  }

  private func assertPasteboardStringEquals(_ expected: String?, forType: NSPasteboard.PasteboardType = .string) {
      let predicate = NSPredicate { (object, _) -> Bool in
        guard let copy = object as? String else {
          return false
        }
        return self.pasteboard.string(forType: forType) == copy
      }
      let ready = XCTNSPredicateExpectation(predicate: predicate, object: expected)
      _ = XCTWaiter.wait(for: [ready], timeout: 3)
      XCTAssertEqual(pasteboard.string(forType: forType), expected, "Native input state: \(inputState)")
    }

  private func assertSearchFieldValue(_ string: String) {
    let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", string), object: searchField)
    _ = XCTWaiter.wait(for: [expected], timeout: 3)
    XCTAssertTrue(searchField.exists, "Search field disappeared during input")
    XCTAssertEqual(searchField.value as? String, string)
  }

  private func confirmClear() {
    let button = app.buttons["confirmation-confirm"].firstMatch
    expectation(for: NSPredicate(format: "isHittable = 1"), evaluatedWith: button)
    waitForExpectations(timeout: 3)
    button.click()
    assertPopupDismissed()
  }
}
// swiftlint:enable type_body_length
// swiftlint:enable file_length
