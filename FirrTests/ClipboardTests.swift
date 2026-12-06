import XCTest
@testable import Firr

// swiftlint:disable type_body_length
@MainActor
class ClipboardTests: XCTestCase {
  let clipboard = Clipboard.shared
  let pasteboard = Clipboard.defaultPasteboard
  let image = NSImage(named: "NSInfo")!
  let coloredString = NSAttributedString(string: "foo",
                                         attributes: [.foregroundColor: NSColor.red])

  let dynamicType = NSPasteboard.PasteboardType(rawValue: "dyn.ah62d4qmxhk4d425try1g44pdsm11g55gsu1e82xnqzv")
  let customType = NSPasteboard.PasteboardType(rawValue: "org.maccy.ConfidentialType")
  let fileURLType = NSPasteboard.PasteboardType.fileURL
  let htmlType = NSPasteboard.PasteboardType.html
  let rtfType = NSPasteboard.PasteboardType.rtf
  let stringType = NSPasteboard.PasteboardType.string
  let tiffType = NSPasteboard.PasteboardType.tiff
  let transientType = NSPasteboard.PasteboardType.transient
  let unknownType = NSPasteboard.PasteboardType(rawValue: "com.apple.AnnotationKit.AnnotationItem")

  let savedEnabledTypes = Preferences[.enabledPasteboardTypes]
  let savedIgnoreEvents = Preferences[.ignoreEvents]
  let savedIgnoreAllAppsExceptListed = Preferences[.ignoreAllAppsExceptListed]
  let savedIgnoredApps = Preferences[.ignoredApps]
  let savedIgnoredPasteboardTypes = Preferences[.ignoredPasteboardTypes]

  override func setUp() {
    super.setUp()
    Preferences[.ignoreAllAppsExceptListed] = false
    Preferences[.ignoreEvents] = false
  }

  override func tearDown() async throws {
    try await super.tearDown()
    Preferences[.enabledPasteboardTypes] = savedEnabledTypes
    Preferences[.ignoreEvents] = savedIgnoreEvents
    Preferences[.ignoreOnlyNextEvent] = false
    Preferences[.ignoreAllAppsExceptListed] = savedIgnoreAllAppsExceptListed
    Preferences[.ignoredApps] = savedIgnoredApps
    Preferences[.ignoredPasteboardTypes] = savedIgnoredPasteboardTypes
    clipboard.clearHooks()
    clipboard.stop()
  }

  func testChangesListenerAndAddHooks() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreStringWithOnlySpaces() {
    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString(" ", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreStringWithOnlyNewlines() {
    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("\n", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testDoesNotIgnoreRTF() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    let rtf = NSAttributedString(string: "foo").rtf(
      from: NSRange(0...2),
      documentAttributes: [:]
    )
    pasteboard.declareTypes([.rtf], owner: nil)
    pasteboard.setData(rtf, forType: .rtf)
    waitForExpectations(timeout: 2)
  }

  func testDoesNotIgnoreHTML() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.html], owner: nil)
    pasteboard.setString("foo", forType: .html)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreEventsIsEnabled() {
    Preferences[.ignoreEvents] = true

    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("foo", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreOnlyNextEventIsEnabled() {
    Preferences[.ignoreEvents] = true
    Preferences[.ignoreOnlyNextEvent] = true

    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("foo", forType: .string)
    waitForExpectations(timeout: 2)

    XCTAssertFalse(Preferences[.ignoreEvents])
    XCTAssertFalse(Preferences[.ignoreOnlyNextEvent])
  }

  func testIgnoreApplication() throws {
    Preferences[.ignoredApps] = [try frontmostAppBundleIdentifier()]

    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreAllApplicationsExcept() throws {
    Preferences[.ignoreAllAppsExceptListed] = true
    Preferences[.ignoredApps] = [try frontmostAppBundleIdentifier()]

    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIdlePollingDoesNotFetchForegroundMetadata() {
    Preferences[.ignoredApps] = []
    let board = NSPasteboard.withUniqueName()
    var reads = 0
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: {
      reads += 1; return "test.allowed"
    }, workspaceNotifications: NotificationCenter())
    defer { monitor.stop(); board.releaseGlobally() }
    monitor.start()
    for _ in 0..<120 { monitor.checkForChangesInPasteboard() }
    XCTAssertEqual(reads, 1)
    board.clearContents(); board.setString("new copy", forType: .string)
    monitor.checkForChangesInPasteboard()
    XCTAssertEqual(reads, 3, "A new copy still checks the source before and after decoding")
  }

  func testForegroundNotificationUpdatesSourceEvenWithoutAnotherCopy() {
    let board = NSPasteboard.withUniqueName()
    let notifications = NotificationCenter()
    var foreground: String? = "test.ignored"
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: { foreground }, workspaceNotifications: notifications)
    defer { monitor.stop(); board.releaseGlobally() }
    Preferences[.ignoredApps] = ["test.ignored"]
    var captured: [HistoryItem] = []
    monitor.onNewCopy { captured.append($0) }
    monitor.start()
    foreground = "test.allowed"
    notifications.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
    board.clearContents(); board.setString("allowed copy", forType: .string)
    monitor.checkForChangesInPasteboard()
    XCTAssertEqual(captured.count, 1)
    XCTAssertEqual(captured.first?.application, "test.allowed")
  }

  func testPendingCopyCannotEscapeIgnoredAppDuringForegroundSwitch() {
    let board = NSPasteboard.withUniqueName()
    let notifications = NotificationCenter()
    var foreground: String? = "test.ignored"
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: { foreground }, workspaceNotifications: notifications)
    defer { monitor.stop() }
    Preferences[.ignoredApps] = ["test.ignored"]
    var captured = 0
    monitor.onNewCopy { _ in captured += 1 }
    monitor.start()
    board.clearContents(); XCTAssertTrue(board.setString("private marker", forType: .string))
    foreground = "test.allowed"
    notifications.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
    monitor.checkForChangesInPasteboard()
    XCTAssertEqual(captured, 0)
    XCTAssertEqual(monitor.changeCount, board.changeCount)

    // A subsequent copy in the allowed app must not remain suppressed.
    board.clearContents(); board.setString("allowed marker", forType: .string)
    monitor.checkForChangesInPasteboard()
    XCTAssertEqual(captured, 1)
  }

  func testPollingDetectsForegroundSwitchEvenBeforeWorkspaceNotification() {
    let board = NSPasteboard.withUniqueName()
    var foreground: String? = "test.ignored"
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: { foreground }, workspaceNotifications: NotificationCenter())
    defer { monitor.stop() }
    Preferences[.ignoredApps] = ["test.ignored"]
    var captured = 0
    monitor.onNewCopy { _ in captured += 1 }
    monitor.start()
    board.clearContents(); XCTAssertTrue(board.setString("private marker", forType: .string))
    foreground = "test.allowed"
    monitor.checkForChangesInPasteboard()
    XCTAssertEqual(captured, 0)
  }

  func testAllowedCopyAcrossForegroundSwitchDoesNotInventASource() {
    let board = NSPasteboard.withUniqueName()
    var foreground: String? = "test.first"
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: { foreground }, workspaceNotifications: NotificationCenter())
    defer { monitor.stop() }
    Preferences[.ignoredApps] = []
    var captured: [HistoryItem] = []
    monitor.onNewCopy { captured.append($0) }
    monitor.start()
    board.clearContents(); XCTAssertTrue(board.setString("marker", forType: .string))
    foreground = "test.second"
    monitor.checkForChangesInPasteboard()
    XCTAssertEqual(captured.count, 1)
    XCTAssertNil(captured.first?.application)
  }

  func testPendingCopyFromUnlistedAppCannotEnterWhitelistAfterSwitch() {
    let board = NSPasteboard.withUniqueName()
    var foreground: String? = "test.unlisted"
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: { foreground }, workspaceNotifications: NotificationCenter())
    defer { monitor.stop() }
    Preferences[.ignoreAllAppsExceptListed] = true
    Preferences[.ignoredApps] = ["test.allowed"]
    var captured = 0
    monitor.onNewCopy { _ in captured += 1 }
    monitor.start()
    board.clearContents(); XCTAssertTrue(board.setString("private marker", forType: .string))
    foreground = "test.allowed"
    monitor.checkForChangesInPasteboard()
    XCTAssertEqual(captured, 0)
  }

  func testUnknownSourceCannotBypassApplicationRestrictions() {
    let board = NSPasteboard.withUniqueName()
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: { nil }, workspaceNotifications: NotificationCenter())
    defer { monitor.stop() }
    var captured = 0
    monitor.onNewCopy { _ in captured += 1 }
    monitor.start()
    for whitelist in [false, true] {
      Preferences[.ignoreAllAppsExceptListed] = whitelist
      Preferences[.ignoredApps] = ["test.ignored"]
      board.clearContents(); board.setString("unknown marker", forType: .string)
      monitor.checkForChangesInPasteboard()
    }
    XCTAssertEqual(captured, 0)
  }

  func testForegroundChangeDuringClipboardReadDoesNotPublish() {
    let board = NSPasteboard.withUniqueName()
    var reads = 0
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: {
      reads += 1
      return reads <= 2 ? "test.allowed" : "test.ignored"
    }, workspaceNotifications: NotificationCenter())
    defer { monitor.stop() }
    Preferences[.ignoredApps] = ["test.ignored"]
    var captured = 0
    monitor.onNewCopy { _ in captured += 1 }
    monitor.start()
    board.clearContents(); XCTAssertTrue(board.setString("marker", forType: .string))
    monitor.checkForChangesInPasteboard()
    XCTAssertEqual(reads, 3)
    XCTAssertEqual(captured, 0)
  }

  func testStopRemovesForegroundObservers() {
    let board = NSPasteboard.withUniqueName()
    let notifications = NotificationCenter()
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: { "test.allowed" }, workspaceNotifications: notifications)
    Preferences[.ignoredApps] = []
    var captured = 0
    monitor.onNewCopy { _ in captured += 1 }
    monitor.start(); monitor.stop()
    board.clearContents(); XCTAssertTrue(board.setString("marker", forType: .string))
    notifications.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
    XCTAssertEqual(captured, 0)
    XCTAssertNotEqual(monitor.changeCount, board.changeCount)
  }

  func testIgnoreTransientTypes() {
    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string, transientType], owner: nil)
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreCustomTypes() {
    Preferences[.ignoredPasteboardTypes] = [customType.rawValue]

    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string, customType], owner: nil)
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreCopiesWithUnknownTypes() {
    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([unknownType], owner: nil)
    pasteboard.setString(" ", forType: unknownType)
    waitForExpectations(timeout: 2)
  }

  func testCopy() {
    let imageData = image.tiffRepresentation!
    let contents = [
      HistoryItemContent(type: stringType.rawValue, value: "foo".data(using: .utf8)!),
      HistoryItemContent(type: tiffType.rawValue, value: imageData),
      HistoryItemContent(type: fileURLType.rawValue, value: "file://foo.bar".data(using: .utf8)!)
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.application = "com.foo.bar"
    clipboard.copy(item)
    XCTAssertEqual(pasteboard.string(forType: .string), "foo")
    XCTAssertEqual(pasteboard.data(forType: .tiff), imageData)
    XCTAssertEqual(pasteboard.string(forType: .fileURL), "file://foo.bar")
    XCTAssertEqual(pasteboard.string(forType: .fromFirr), "")
    XCTAssertEqual(pasteboard.string(forType: .source), "com.foo.bar")
  }

  func testCopyString() {
    clipboard.copyInFirr("foo")
    XCTAssertEqual(pasteboard.string(forType: .string), "foo")
    XCTAssertEqual(pasteboard.string(forType: .source), NSPasteboard.PasteboardType.fromFirr.rawValue)
  }

  func testCopyWithoutFormatting() {
    let contents = [
      HistoryItemContent(type: stringType.rawValue, value: "foo".data(using: .utf8)!),
      HistoryItemContent(type: fileURLType.rawValue, value: "file://foo.bar".data(using: .utf8)!),
      HistoryItemContent(type: rtfType.rawValue,
                         value: coloredString.rtf(from: NSRange(location: 0, length: coloredString.length),
                                                  documentAttributes: [:]))
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.application = "com.foo.bar"
    clipboard.copy(item, removeFormatting: true)
    XCTAssertEqual(pasteboard.string(forType: .string), "foo")
    XCTAssertEqual(pasteboard.string(forType: .fromFirr), "")
    XCTAssertEqual(pasteboard.string(forType: .source), "com.foo.bar")
    XCTAssertEqual(pasteboard.string(forType: .fileURL), "file://foo.bar")
    XCTAssertNil(pasteboard.data(forType: .rtf))
  }

  func testHandlesItemsWithoutData() {
    let hookExpectation = expectation(description: "Hook is called")
    pasteboard.clearContents()
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.fileURL, .string], owner: nil)
    // fileURL is left without data
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testMergesMultipleItems() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (item: HistoryItem) in
      XCTAssertEqual(
        Set(item.contents.map({ $0.type })),
        Set([self.tiffType.rawValue, self.stringType.rawValue])
      )
      hookExpectation.fulfill()
    })

    let item1 = NSPasteboardItem()
    item1.setString("foo", forType: .string)
    let item2 = NSPasteboardItem()
    item2.setData(image.tiffRepresentation!, forType: .tiff)

    clipboard.start()
    pasteboard.clearContents()
    pasteboard.writeObjects([item1, item2])

    waitForExpectations(timeout: 2)
  }

  func testRemovesDisabledTypes() {
    Preferences[.enabledPasteboardTypes] = [.fileURL]

    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (item: HistoryItem) in
      XCTAssertEqual(item.contents.map({ $0.type }), [self.fileURLType.rawValue])
      hookExpectation.fulfill()
    })

    let item = NSPasteboardItem()
    item.setString("foo", forType: .string)
    item.setData(image.tiffRepresentation!, forType: .tiff)
    item.setData("file://foo.bar".data(using: .utf8)!, forType: .fileURL)

    clipboard.start()
    pasteboard.clearContents()
    pasteboard.writeObjects([item])

    waitForExpectations(timeout: 2)
  }

  func testRemovesDynamicTypes() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (item: HistoryItem) in
      XCTAssertEqual(item.contents.map({ $0.type }), [self.stringType.rawValue])
      hookExpectation.fulfill()
    })

    let item = NSPasteboardItem()
    item.setString("foo", forType: .string)
    item.setData("".data(using: .utf8)!, forType: dynamicType)

    clipboard.start()
    pasteboard.clearContents()
    pasteboard.writeObjects([item])

    waitForExpectations(timeout: 2)
  }

  func testDoesNotStoreSafariWebArchive() {
    let webArchive = NSPasteboard.PasteboardType.safariWebArchve
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (item: HistoryItem) in
      XCTAssertEqual(Set(item.contents.map(\.type)), [self.stringType.rawValue])
      hookExpectation.fulfill()
    })

    let item = NSPasteboardItem()
    item.setString("hello from safari", forType: .string)
    item.setData(Data(repeating: 0x61, count: 1024 * 1024), forType: webArchive)

    clipboard.start()
    pasteboard.clearContents()
    pasteboard.writeObjects([item])

    waitForExpectations(timeout: 2)
  }

  func testMalformedIgnoreRegexDoesNotDisableSubsequentValidIgnoreRules() {
    let board = NSPasteboard.withUniqueName()
    let monitor = Clipboard(pasteboard: board, frontmostBundleIdentifier: { "test.allowed" }, workspaceNotifications: NotificationCenter())
    defer {
      monitor.stop()
      Preferences[.ignoreRegexp] = []
    }
    Preferences[.ignoredApps] = []
    Preferences[.ignoreRegexp] = ["[unterminated", #"secret-\d+"#]
    var captured: [String] = []
    monitor.onNewCopy { item in
      if let text = item.text { captured.append(text) }
    }
    monitor.start()

    board.clearContents()
    XCTAssertTrue(board.setString("token secret-42", forType: .string))
    monitor.checkForChangesInPasteboard()
    XCTAssertTrue(captured.isEmpty)

    board.clearContents()
    XCTAssertTrue(board.setString("ordinary note", forType: .string))
    monitor.checkForChangesInPasteboard()
    XCTAssertEqual(captured, ["ordinary note"])
  }

  func testCopySucceedsWhenAuxiliaryNonImagePayloadIsUnresolvable() {
    let board = NSPasteboard.withUniqueName()
    board.clearContents()
    board.setString("existing clipboard content", forType: .string)
    let initialCount = board.changeCount

    let item = HistoryItem(contents: [
      HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("restored text".utf8)),
      HistoryItemContent(type: "org.chromium.internal.source-rfh-token", value: nil)
    ])

    let clipboardInstance = Clipboard(pasteboard: board, frontmostBundleIdentifier: { "test.app" }, workspaceNotifications: NotificationCenter())
    let copied = clipboardInstance.copy(item, recordCopy: false)
    XCTAssertTrue(copied)
    XCTAssertNotEqual(board.changeCount, initialCount)
    XCTAssertEqual(board.string(forType: .string), "restored text")
  }

  func testCopyFailsWhenAllPayloadsAreUnresolvable() {
    let board = NSPasteboard.withUniqueName()
    board.clearContents()
    board.setString("retain content", forType: .string)
    let initialCount = board.changeCount

    let item = HistoryItem(contents: [
      HistoryItemContent(type: "org.chromium.internal.source-rfh-token", value: nil)
    ])

    let clipboardInstance = Clipboard(pasteboard: board, frontmostBundleIdentifier: { "test.app" }, workspaceNotifications: NotificationCenter())
    let copied = clipboardInstance.copy(item, recordCopy: false)
    XCTAssertFalse(copied)
    XCTAssertEqual(board.changeCount, initialCount)
    XCTAssertEqual(board.string(forType: .string), "retain content")
  }

  private func frontmostAppBundleIdentifier() throws -> String {
    guard let bundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
      throw XCTSkip("No frontmost application to attribute a copy to")
    }

    return bundleIdentifier
  }
}
// swiftlint:enable type_body_length
