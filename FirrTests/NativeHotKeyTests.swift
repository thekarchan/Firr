import Testing
import AppKit
import SwiftUI
@testable import Firr

extension NativeApplicationTests {

@Suite(.serialized) @MainActor struct CommandQuitHoldTests {
  private func key(_ type: NSEvent.EventType = .keyDown, keyCode: UInt16? = nil,
                   flags: NSEvent.ModifierFlags = .command, isRepeat: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
      timestamp: 0, windowNumber: 0, context: nil, characters: "q", charactersIgnoringModifiers: "q",
      isARepeat: isRepeat, keyCode: keyCode ?? HotKeys.quitKeyCode))
  }

  @Test func earlyReleaseNeverApprovesQuitEvenAfterTheOldDeadline() throws {
    var quits = 0
    let controller = CommandQuitHoldController(isKeyPressed: { _ in true }, terminate: { quits += 1 })
    defer { controller.stop() }
    #expect(controller.handle(try key()) == nil)
    let deadline = try #require(controller.deadline)
    controller.advanceHold(to: deadline.advanced(by: .milliseconds(-1)))
    #expect(controller.isHolding && !controller.terminationApproved && quits == 0)
    #expect(controller.handle(try key(.keyUp)) == nil)
    controller.advanceHold(to: deadline)
    #expect(!controller.isHolding && !controller.terminationApproved && quits == 0)
  }

  @Test func aFullSecondApprovesExactlyOnceAndRepeatDoesNotExtendTheDeadline() throws {
    var quits = 0
    let controller = CommandQuitHoldController(isKeyPressed: { _ in true }, terminate: { quits += 1 })
    defer { controller.stop() }
    let before = ContinuousClock.now
    _ = controller.handle(try key())
    let after = ContinuousClock.now
    let deadline = try #require(controller.deadline)
    #expect(deadline >= before.advanced(by: .seconds(1)) && deadline <= after.advanced(by: .seconds(1)))
    _ = controller.handle(try key(isRepeat: true))
    #expect(controller.deadline == deadline)
    controller.advanceHold(to: deadline.advanced(by: .nanoseconds(-1)))
    #expect(quits == 0)
    controller.advanceHold(to: deadline)
    controller.advanceHold(to: deadline.advanced(by: .seconds(1)))
    #expect(quits == 1 && controller.terminationApproved && !controller.isHolding)
    #expect(controller.terminationReply(for: nil) == .terminateNow)
  }

  @Test(arguments: [NSEvent.EventType.flagsChanged, .keyDown])
  func releasingCommandOrPressingAnotherKeyCancels(_ interruption: NSEvent.EventType) throws {
    let controller = CommandQuitHoldController(isKeyPressed: { _ in true }, terminate: { Issue.record("Interrupted hold quit") })
    defer { controller.stop() }
    _ = controller.handle(try key())
    let deadline = try #require(controller.deadline)
    _ = controller.handle(try key(interruption, keyCode: 53, flags: []))
    controller.advanceHold(to: deadline)
    #expect(!controller.isHolding && !controller.terminationApproved)
  }

  @Test func physicalReleaseAlsoCancelsWhenKeyUpDeliveryWasDelayed() throws {
    let controller = CommandQuitHoldController(isKeyPressed: { _ in false }, terminate: { Issue.record("Released key quit") })
    defer { controller.stop() }
    _ = controller.handle(try key())
    controller.advanceHold(to: try #require(controller.deadline))
    #expect(!controller.isHolding && !controller.terminationApproved)
  }

  @Test func cancellationRestartsAFullSecondRatherThanReusingTheOldDeadline() throws {
    var quits = 0
    let controller = CommandQuitHoldController(isKeyPressed: { _ in true }, terminate: { quits += 1 })
    defer { controller.stop() }
    _ = controller.handle(try key())
    let firstDeadline = try #require(controller.deadline)
    controller.cancel()
    _ = controller.handle(try key())
    let secondDeadline = try #require(controller.deadline)
    #expect(secondDeadline > firstDeadline)
    controller.advanceHold(to: firstDeadline)
    #expect(controller.isHolding && quits == 0)
    controller.advanceHold(to: secondDeadline)
    #expect(quits == 1)
  }

  @Test func repeatsOtherModifiersAndShortcutRecordingCannotStartAHold() throws {
    let controller = CommandQuitHoldController(isKeyPressed: { _ in true }, terminate: { Issue.record("Unexpected quit") })
    defer { controller.stop() }
    _ = controller.handle(try key(isRepeat: true))
    #expect(!controller.isHolding)
    #expect(controller.handle(try key(flags: [.command, .shift])) != nil)
    #expect(!controller.isHolding)
    HotKeys.beginRecording()
    defer { HotKeys.endRecording() }
    #expect(controller.handle(try key()) != nil)
    #expect(controller.terminationReply(for: try key()) == .terminateCancel)
    #expect(!controller.isHolding)
  }

  @Test func losingActivationCancelsAnInProgressHold() throws {
    let controller = CommandQuitHoldController(isKeyPressed: { _ in true }, terminate: { Issue.record("Inactive app quit") })
    controller.start()
    defer { controller.stop() }
    _ = controller.handle(try key())
    let deadline = try #require(controller.deadline)
    NotificationCenter.default.post(name: NSApplication.willResignActiveNotification, object: NSApp)
    controller.advanceHold(to: deadline)
    #expect(!controller.isHolding && !controller.terminationApproved)
  }

  @Test func nativeQuitFallbackGatesCommandQButKeepsNonKeyboardTermination() throws {
    let controller = CommandQuitHoldController(isKeyPressed: { _ in true }, terminate: {})
    defer { controller.stop() }
    #expect(controller.terminationReply(for: nil) == .terminateNow)
    #expect(controller.terminationReply(for: try key()) == .terminateCancel)
    #expect(controller.isHolding && !controller.terminationApproved)
  }

  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func hintPanelShowsPromptWithoutDurationOrProgressBar(_ appearance: NSAppearance.Name) throws {
    let previous = NSApp.appearance
    NSApp.appearance = NSAppearance(named: appearance)
    defer { NSApp.appearance = previous }
    let controller = CommandQuitHoldController(isKeyPressed: { _ in true }, terminate: {})
    defer { controller.stop() }
    _ = controller.handle(try key())
    let panel = try #require(controller.hintPanel)
    #expect(panel.isVisible)
    #expect(!panel.styleMask.contains(.titled) && !panel.canBecomeKey && !panel.canBecomeMain)
    #expect(panel.frame.width == 250 && panel.frame.height >= 52 && panel.ignoresMouseEvents)
    let icon = try #require(panel.contentView?.subviews.compactMap { $0 as? NSImageView }.first)
    #expect(icon.image?.name() == .firrStatusBar && icon.image?.isTemplate == true)
    #expect(icon.frame.size == CGSize(width: 24, height: 24))
    let screen = NSScreen.hintScreenFrame(for: NSApp.keyWindow?.frame)
    #expect(panel.frame.midX == screen.midX && panel.frame.maxY == screen.maxY - 60)
    let subviews = panel.contentView?.subviews ?? []
    let indicators = subviews.compactMap { $0 as? NSProgressIndicator }
    #expect(indicators.isEmpty)
    let labels = subviews.compactMap { $0 as? NSTextField }
    #expect(!labels.isEmpty)
    let prompt = labels.first?.stringValue ?? ""
    #expect(prompt == NSLocalizedString("Hold ⌘Q to quit", comment: ""))
    #expect(!prompt.contains("1s") && !prompt.contains("1 s"))
    try recordPromptPreview(window: panel, name: "quit-" + String(describing: appearance))
  }

  @Test func earlyReleaseKeepsPromptVisibleAsReminder() throws {
    let controller = CommandQuitHoldController(isKeyPressed: { _ in true }, terminate: {})
    defer { controller.stop() }
    _ = controller.handle(try key())
    #expect(controller.hintPanel?.isVisible == true)
    _ = controller.handle(try key(.keyUp))
    #expect(!controller.isHolding)
    #expect(controller.hintPanel?.isVisible == true)
    controller.cancel(showReminder: false)
    #expect(controller.hintPanel?.isVisible == false)
  }
}

@Suite(.serialized) @MainActor struct NativeHotKeyTests {
  @Test func loadsLegacyShortcutJSONAndClearedValue() {
    let name = "local.Firr.HotKeyTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let key = "KeyboardShortcuts_capture"
    let action = HotKeys.Name("capture", initial: HotKeys.Shortcut(.c, modifiers: [.command,.shift]))
    #expect(HotKeys.Shortcut(name: action, defaults: defaults) == action.initial)
    defaults.set("{\"carbonKeyCode\":8,\"carbonModifiers\":768}", forKey: key)
    let shortcut = HotKeys.Shortcut(name: action, defaults: defaults)
    #expect(shortcut?.carbonKeyCode == 8)
    #expect(shortcut?.modifiers == [.command,.shift])
    defaults.set("", forKey: key)
    #expect(HotKeys.Shortcut(name: action, defaults: defaults) == nil)
    defaults.set("{\"carbonKeyCode\":999,\"carbonModifiers\":768}", forKey: key)
    #expect(HotKeys.Shortcut(name: action, defaults: defaults) == nil)
    defaults.set("{\"carbonKeyCode\":8,\"carbonModifiers\":4294967296}", forKey: key)
    #expect(HotKeys.Shortcut(name: action, defaults: defaults) == nil)
    defaults.set("{\"carbonKeyCode\":8,\"carbonModifiers\":-1}", forKey: key)
    #expect(HotKeys.Shortcut(name: action, defaults: defaults) == nil)
  }

  @Test func unitTestsUseAnIndependentPasteboard() {
    #expect(AppEnvironment.current.isRunningUnitTests)
    #expect(Clipboard.defaultPasteboard.name != NSPasteboard.general.name)
  }

  @Test func launchEnvironmentSeparatesTestStorageFromUIPresentation() {
    let application = AppEnvironment(arguments: ["Firr"], environment: [:])
    let uiTests = AppEnvironment(arguments: ["Firr", "enable-testing"], environment: [:])
    let unitTests = AppEnvironment(arguments: ["Firr", "enable-testing"],
                                   environment: ["XCTestConfigurationFilePath": "/test/configuration"])
    let hostedTests = AppEnvironment(arguments: ["Firr"],
                                     environment: ["XCTestConfigurationFilePath": "/test/configuration"])
    #expect(!application.isTesting && !application.isRunningUnitTests)
    #expect(uiTests.isTesting && !uiTests.isRunningUnitTests)
    #expect(unitTests.isTesting && unitTests.isRunningUnitTests)
    #expect(hostedTests.isTesting && hostedTests.isRunningUnitTests)
  }

  @Test func modifierMappingPreservesFourModifiers() {
    let flags: NSEvent.ModifierFlags = [.command,.option,.control,.shift]
    let shortcut = HotKeys.Shortcut(code: 8, modifiers: HotKeys.Shortcut.carbonFlags(flags))
    #expect(shortcut.modifiers == flags)
    #expect(Key(QWERTYKeyCode: 8) == .c)
    #expect(Key(character: "V", virtualKeyCode: nil) == .v)
    #expect(Key(QWERTYKeyCode: 200) == nil)
  }

  @Test func failedNativeRegistrationIsVisibleAndClearsAfterSuccessfulRetry() {
    let shortcut = HotKeys.Shortcut(code: 90, modifiers: HotKeys.Shortcut.carbonFlags([.command,.option,.control,.shift]))
    let first = HotKeys.Name("local.Firr.RegistrationFirst.\(UUID().uuidString)", initial: shortcut)
    let second = HotKeys.Name("local.Firr.RegistrationSecond.\(UUID().uuidString)", initial: shortcut)
    defer { HotKeys.remove(first); HotKeys.remove(second) }
    HotKeys.onKeyDown(for: first) {}
    #expect(HotKeys.registrationFailure(for: first) == nil)
    let recorder = ShortcutRecorderButton(title: "", target: nil, action: nil)
    recorder.name = second; recorder.updateTitle()
    #expect(recorder.toolTip == nil)

    // Carbon rejects duplicate combinations within this process. No user shortcut is changed.
    HotKeys.onKeyDown(for: second) {}
    #expect(HotKeys.registrationFailure(for: second) != nil)
    #expect(recorder.title.contains(shortcut.description) && recorder.title.contains("⚠︎"))
    let expectedHelp = NSLocalizedString("This shortcut could not be registered. Choose another shortcut.", comment: "")
    #expect(recorder.toolTip == expectedHelp)
    #expect(recorder.accessibilityHelp() == expectedHelp)

    HotKeys.disable(first)
    HotKeys.enable(second)
    #expect(HotKeys.registrationFailure(for: second) == nil)
    #expect(recorder.title == shortcut.description)
    #expect(recorder.toolTip == nil && recorder.accessibilityHelp() == nil)
  }

  @Test func disablingOrRemovingAnUnavailableActionClearsItsFeedback() {
    let action = HotKeys.Name("local.Firr.InvalidRegistration.\(UUID().uuidString)",
      initial: HotKeys.Shortcut(code: Int.max, modifiers: 0))
    defer { HotKeys.remove(action) }
    HotKeys.onKeyDown(for: action) {}
    #expect(HotKeys.registrationFailure(for: action) != nil)
    HotKeys.disable(action)
    #expect(HotKeys.registrationFailure(for: action) == nil)
    HotKeys.enable(action)
    #expect(HotKeys.registrationFailure(for: action) != nil)
    HotKeys.remove(action)
    #expect(HotKeys.registrationFailure(for: action) == nil)
  }

  @Test func registrationNotificationsDoNotRetainARecorder() {
    let action = HotKeys.Name("local.Firr.RecorderLifetime.\(UUID().uuidString)",
      initial: HotKeys.Shortcut(code: 90, modifiers: -1))
    defer { HotKeys.remove(action) }
    weak var recorder: ShortcutRecorderButton?
    autoreleasepool {
      let button = ShortcutRecorderButton(title: "", target: nil, action: nil)
      button.name = action; button.updateTitle(); recorder = button
    }
    #expect(recorder == nil)
    HotKeys.onKeyDown(for: action) {}
    #expect(HotKeys.registrationFailure(for: action) != nil)
  }

  @Test func longAndUnicodeFuzzyQueriesDoNotOverflow() {
    let matcher = NativeFuzzyMatcher(threshold: 0.7)
    let text = String(repeating: "漢字📷", count: 40)
    let pattern = matcher.createPattern(from: text)
    #expect(matcher.search(pattern, in: text)?.score == 0)
    #expect(matcher.search(pattern, in: "prefix " + text) != nil)
    #expect(matcher.search(matcher.createPattern(from: ""), in: text) == nil)
    #expect(matcher.search(matcher.createPattern(from: "abc"), in: "") == nil)
  }

  @Test func recordingShortcutCannotAssignCommandQ() {
    let shortcut = HotKeys.Shortcut(code: Int(HotKeys.quitKeyCode), modifiers: HotKeys.Shortcut.carbonFlags(.command))
    #expect(!HotKeys.isAvailable(shortcut, for: .captureScreen))
  }

  @Test func applicationTerminatesImmediatelyWithoutPrompt() {
    let delegate = AppDelegate()
    #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
  }

  @Test func footerItemsAndKeyChordsHaveAssignedShortcuts() {
    let shortcutKeys = [
      HotKeys.Name.captureRegion,
      .captureScreen,
      .captureWindow,
      .captureScroll,
      .pickColor,
      .recognizeRegion,
      .translateRegion
    ].map { "KeyboardShortcuts_" + $0.rawValue }
    var saved: [String: Any?] = [:]
    for key in shortcutKeys {
      saved[key] = UserDefaults.standard.object(forKey: key)
      UserDefaults.standard.removeObject(forKey: key)
    }
    defer {
      for (key, value) in saved {
        if let value { UserDefaults.standard.set(value, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
      }
    }

    let footer = Footer()
    let titles = [
      "Capture region",
      "Capture current screen",
      "Capture window",
      "Scrolling capture",
      "Pick color from screen",
      "Recognize region",
      "Translate region"
    ]
    for title in titles {
      let item = footer.items.first(where: { $0.title == title })
      #expect(item != nil)
      #expect(item?.shortcuts.isEmpty == false)
    }

    #expect(KeyChord(.a, [.command, .control, .option]) == .captureRegion)
    #expect(KeyChord(.s, [.command, .control, .option]) == .captureScreen)
    #expect(KeyChord(.w, [.command, .control, .option]) == .captureWindow)
    #expect(KeyChord(.x, [.command, .control, .option]) == .captureScroll)
    #expect(KeyChord(.p, [.command, .control, .option]) == .pickColor)
    #expect(KeyChord(.o, [.command, .control, .option]) == .recognizeRegion)
    #expect(KeyChord(.t, [.command, .control, .option]) == .translateRegion)
    #expect(HotKeys.Name.translateRegion.initial == HotKeys.Shortcut(.t, modifiers: [.command, .control, .option]))
  }

  @Test func captureSubmenuOrdersAndRoutesTheExistingActions() throws {
    var calls: [String] = []
    let footer = Footer { kind, mode in calls.append("\(kind):\(mode)") }
    let capture = try #require(footer.items.first(where: { $0.title == "Capture" }))
    #expect(footer.items[2] === capture && capture.isVisible)
    #expect(capture.submenu.map(\.title) == ["Capture region", "Capture current screen", "Capture window",
      "Scrolling capture", "Recognize region", "Translate region"])
    let anchor = FooterSubmenuAnchorView(item: capture)
    let menu = anchor.makeMenu()
    let entries = menu.items.filter { !$0.isSeparatorItem }
    #expect(entries.count == 6 && menu.items[4].isSeparatorItem)
    for (entry, child) in zip(entries, capture.submenu) {
      #expect(entry.representedObject as? FooterItem === child)
      #expect(entry.target === anchor && entry.action != nil)
      #expect(entry.identifier?.rawValue == child.shortcutName?.rawValue)
      child.action()
    }
    #expect(calls == ["image:region", "image:screen", "image:window", "image:scrolling", "text:region", "translation:region"])
  }

  @Test(arguments: [false, true], [false, true])
  func captureSubmenuUsesEachModulesEnablement(_ captureEnabled: Bool, _ ocrEnabled: Bool) throws {
    let footer = Footer { _, _ in }
    let capture = try #require(footer.items.first(where: { $0.title == "Capture" }))
    #expect(capture.isEnabled(captureEnabled: captureEnabled, ocrEnabled: ocrEnabled))
    for (index, child) in capture.submenu.enumerated() {
      #expect(child.isEnabled(captureEnabled: captureEnabled, ocrEnabled: ocrEnabled) == (index < 4 ? captureEnabled : ocrEnabled))
    }
  }

  @Test func captureSubmenuReadsCustomizedAndClearedShortcutsWhenOpening() throws {
    let name = HotKeys.Name("local.Firr.CaptureMenuTest.\(UUID().uuidString)")
    let key = "KeyboardShortcuts_" + name.rawValue
    defer { UserDefaults.standard.removeObject(forKey: key) }
    let child = FooterItem(title: "Capture region", shortcutName: name) {}
    let parent = FooterItem(title: "Capture", submenu: [child]) {}
    let anchor = FooterSubmenuAnchorView(item: parent)
    HotKeys.set(.init(.r, modifiers: [.command, .shift]), for: name)
    let customized = try #require(anchor.makeMenu().items.first)
    #expect(customized.keyEquivalent == "r" && customized.keyEquivalentModifierMask == [.command, .shift])
    HotKeys.set(.init(code: 97, modifiers: 0), for: name)
    let functionKey = try #require(anchor.makeMenu().items.first)
    #expect(functionKey.keyEquivalent == String(UnicodeScalar(NSF6FunctionKey)!))
    HotKeys.set(nil, for: name)
    let cleared = try #require(anchor.makeMenu().items.first)
    #expect(cleared.keyEquivalent.isEmpty && cleared.keyEquivalentModifierMask.isEmpty && cleared.isEnabled)
  }

  @Test func pickColorFooterItemIsVisibleInMenuBarAndSyncsCustomizedShortcuts() throws {
    let key = "KeyboardShortcuts_" + HotKeys.Name.pickColor.rawValue
    let previous = UserDefaults.standard.object(forKey: key)
    defer {
      if let previous { UserDefaults.standard.set(previous, forKey: key) }
      else { UserDefaults.standard.removeObject(forKey: key) }
      NotificationCenter.default.post(name: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"), object: nil, userInfo: ["name": HotKeys.Name.pickColor])
    }
    UserDefaults.standard.removeObject(forKey: key)
    let footer = Footer()
    let pickColorItem = try #require(footer.items.first(where: { $0.title == "Pick color from screen" }))
    #expect(pickColorItem.isVisible)
    #expect(pickColorItem.shortcutName == .pickColor)
    #expect(pickColorItem.shortcuts.first?.description == "⌃⌥⌘P")
    #expect(KeyChord(.p, [.command, .control, .option]) == .pickColor)

    let custom = HotKeys.Shortcut(.c, modifiers: [.command, .control, .shift])
    HotKeys.set(custom, for: .pickColor)
    #expect(pickColorItem.shortcuts.first?.description == custom.description)
    let shortcutView = KeyboardShortcutView(shortcut: pickColorItem.shortcuts.first)
    #expect(shortcutView.modifiers == "⌃⇧⌘" && shortcutView.character == "C")
    #expect(KeyChord(.c, [.command, .control, .shift]) == .pickColor)
    #expect(KeyChord(.p, [.command, .control, .option]) != .pickColor)

    let functionShortcut = HotKeys.Shortcut(code: 97, modifiers: HotKeys.Shortcut.carbonFlags([.command]))
    HotKeys.set(functionShortcut, for: .pickColor)
    let fnView = KeyboardShortcutView(shortcut: pickColorItem.shortcuts.first)
    #expect(fnView.modifiers == "⌘" && fnView.character == "F6")

    HotKeys.set(nil, for: .pickColor)
    #expect(pickColorItem.shortcuts.isEmpty)
    #expect(KeyChord(.c, [.command, .control, .shift]) != .pickColor)
  }

  @Test func searchFocusControlsPreviewAutoOpenAndPopupAdaptsHeight() {
    let appState = AppState.shared
    appState.isSearchFocused = true
    #expect(appState.isSearchFocused)
    appState.preview.startAutoOpen()
    #expect(!appState.preview.state.isOpen)

    let popup = appState.popup
    #expect(popup.maxAvailableHeight >= 350)
    let preferred = popup.preferredHeight(for: 5000)
    #expect(preferred <= popup.maxAvailableHeight)
    #expect(preferred >= popup.minimumHeight)
  }
}

@Suite(.serialized) @MainActor struct HistoryAnnotationShortcutTests {
  @Test(arguments: [UInt16(36), 76])
  func controlReturnAndKeypadEnterSelectTheAnnotationAction(_ code: UInt16) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
      modifierFlags: [.control, .capsLock, .numericPad], timestamp: 0, windowNumber: 0,
      context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
    #expect(KeyChord(event) == .editSelectedImage)
    for modifiers: NSEvent.ModifierFlags in [[], .command, .option, [.control, .shift]] {
      #expect(KeyChord(code == 36 ? .return : .keypadEnter, modifiers) == .selectCurrentItem)
    }
  }

  @Test func arrowNavigationOpensTheHighlightedImageWithoutCopyingAndReusesItsEditor() throws {
    try withFixture { state, history, panel, coordinator in
      let first = try addImage(width: 32, to: history)
      let second = try addImage(width: 48, to: history)
      _ = try history.addText("keyboard navigation text")
      state.navigator.highlightFirst()
      state.navigator.highlightNext()
      state.navigator.highlightNext()
      #expect(state.navigator.leadHistoryItem?.id == first.id)
      state.navigator.highlightPrevious()
      #expect(state.navigator.leadHistoryItem?.id == second.id)
      let board = Clipboard.defaultPasteboard
      try #require(board.name != NSPasteboard.general.name)
      board.clearContents(); board.setString("preserve clipboard", forType: .string)
      let changeCount = board.changeCount, copies = second.item.numberOfCopies
      state.editSelectedImage(using: coordinator)
      let editor = try #require(coordinator.captureTarget)
      #expect(coordinator.openEditorCount == 1 && editor.session.image.width == 48)
      #expect(editor.window?.isVisible == true && !panel.isPresented)
      #expect(board.changeCount == changeCount && board.string(forType: .string) == "preserve clipboard")
      #expect(second.item.numberOfCopies == copies)
      panel.isPresented = true
      state.editSelectedImage(using: coordinator)
      #expect(coordinator.openEditorCount == 1 && coordinator.captureTarget === editor)
      #expect(!panel.isPresented && board.changeCount == changeCount)
    }
  }

  @Test func popupMonitorRoutesControlReturnBeforeTheSearchFieldAndIgnoresClosedHistory() throws {
    try withFixture { state, history, panel, _ in
      let coordinator = AnnotationEditorCoordinator.shared
      try #require(coordinator.openEditorCount == 0)
      let image = try addImage(width: 48, to: history)
      state.navigator.select(item: image)
      let board = Clipboard.defaultPasteboard
      let changeCount = board.changeCount
      let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: .control, timestamp: 0, windowNumber: panel.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
      defer { if coordinator.openEditorCount > 0 { coordinator.captureTarget?.window?.close() } }
      let textInput = NSTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 40))
      panel.contentView = textInput
      try #require(panel.makeFirstResponder(textInput))
      textInput.setMarkedText("组合", selectedRange: NSRange(location: 2, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      try #require(textInput.hasMarkedText())
      #expect(state.popup.handleEvent(event) === event)
      #expect(coordinator.openEditorCount == 0 && board.changeCount == changeCount)
      textInput.unmarkText()
      #expect(state.popup.handleEvent(event) == nil)
      #expect(coordinator.openEditorCount == 1 && !panel.isPresented)
      #expect(board.changeCount == changeCount)
      #expect(state.popup.handleEvent(event) === event)
      panel.isPresented = true; state.isEditingItem = true
      #expect(state.popup.handleEvent(event) === event)
      #expect(coordinator.openEditorCount == 1)
    }
  }

  @Test(arguments: ["empty", "text", "footer", "disabled", "editing"])
  func unavailableAnnotationTargetsDoNotCloseTheListOrWriteTheClipboard(_ target: String) throws {
    try withFixture { state, history, panel, coordinator in
      let image = try addImage(width: 32, to: history)
      state.navigator.select(item: image)
      switch target {
      case "empty": state.navigator.select()
      case "text": state.navigator.select(item: try history.addText("text only"))
      case "footer": state.navigator.select(footerItem: state.footer.items.first)
      case "disabled": Preferences[.annotationModuleEnabled] = false
      case "editing": state.isEditingItem = true
      default: break
      }
      let changeCount = Clipboard.defaultPasteboard.changeCount
      state.editSelectedImage(using: coordinator)
      #expect(coordinator.openEditorCount == 0 && panel.isPresented)
      #expect(Clipboard.defaultPasteboard.changeCount == changeCount)
    }
  }

  @Test(arguments: [UInt16(36), 76])
  func commandReturnAndKeypadEnterOnSelectedImageOpenAnnotationEditor(_ code: UInt16) throws {
    try withFixture { state, history, panel, _ in
      let coordinator = AnnotationEditorCoordinator.shared
      try #require(coordinator.openEditorCount == 0)
      let image = try addImage(width: 48, to: history)
      state.navigator.select(item: image)
      let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: [.command, .capsLock, .numericPad], timestamp: 0, windowNumber: panel.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
      defer { if coordinator.openEditorCount > 0 { coordinator.captureTarget?.window?.close() } }
      #expect(state.popup.handleEvent(event) == nil)
      #expect(coordinator.openEditorCount == 1 && !panel.isPresented)
    }
  }

  @Test
  func commandReturnOnTextItemDoesNotOpenAnnotationEditor() throws {
    try withFixture { state, history, panel, coordinator in
      let textItem = try history.addText("sample text")
      state.navigator.select(item: textItem)
      let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: .command, timestamp: 0, windowNumber: panel.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
      let board = Clipboard.defaultPasteboard
      let changeCount = board.changeCount
      #expect(KeyChord(event) == .selectCurrentItem)
      #expect(state.popup.handleEvent(event) == nil)
      #expect(coordinator.openEditorCount == 0)
      #expect(board.changeCount > changeCount && board.string(forType: .string) == "sample text")
    }
  }

  private func addImage(width: Int, to history: History) throws -> HistoryItemDecorator {
    let context = try #require(CGContext(data: nil, width: width, height: 24, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(NSColor.red.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: 24))
    let image = try #require(context.makeImage())
    let asset = try Storage.shared.assets.save(image: image)
    return try history.add(HistoryItem(contents: [HistoryItemContent(asset: asset)]))
  }

  private func withFixture(_ body: (AppState, History, FloatingPanel<ContentView>, AnnotationEditorCoordinator) throws -> Void) throws {
    let state = AppState.shared
    let savedHistory = state.history, savedNavigator = state.navigator, savedFooter = state.footer
    let savedDelegate = state.appDelegate, savedEditing = state.isEditingItem
    let savedEnabled = Preferences[.annotationModuleEnabled], savedPreview = Preferences[.openPreviewAutomatically]
    let savedSize = Preferences[.windowSize], savedEditorFrame = Preferences[AnnotationWindowController.savedWindowFrameKey]
    Preferences[.annotationModuleEnabled] = true; Preferences[.openPreviewAutomatically] = false
    state.preview.cancelAutoOpen()
    let history = History(), footer = Footer(), coordinator = AnnotationEditorCoordinator()
    history.clearAll()
    state.history = history; state.footer = footer
    state.navigator = NavigationManager(history: history, footer: footer); state.isEditingItem = false
    let panel = FloatingPanel(contentRect: CGRect(x: 100, y: 100, width: 450, height: 350), onClose: {}) { ContentView() }
    let delegate = AppDelegate(); delegate.panel = panel; state.appDelegate = delegate
    // Install cleanup before any focus precondition can throw. A failed native
    // presentation must not leak the fixture's AppState into later tests.
    defer {
      if coordinator.openEditorCount > 0 { coordinator.captureTarget?.window?.close() }
      panel.close(); history.clearAll()
      state.history = savedHistory; state.navigator = savedNavigator; state.footer = savedFooter
      state.appDelegate = savedDelegate; state.isEditingItem = savedEditing
      Preferences[.annotationModuleEnabled] = savedEnabled; Preferences[.openPreviewAutomatically] = savedPreview
      Preferences[.windowSize] = savedSize; Preferences[AnnotationWindowController.savedWindowFrameKey] = savedEditorFrame
    }
    panel.isPresented = true
    panel.orderFrontRegardless(); panel.makeKey()
    try #require(NSApp.keyWindow === panel)
    try body(state, history, panel, coordinator)
  }
}

@Suite(.serialized) @MainActor struct FooterSubmenuHoverTests {
  @Test(arguments: [false, true], [CGPoint.zero, CGPoint(x: -1440, y: 1080)])
  func rowSubmenuAndCrossingGapStayOpenButOtherRowsDismiss(_ opensLeft: Bool, _ offset: CGPoint) {
    let row = CGRect(x: 300, y: 300, width: 260, height: 24).offsetBy(dx: offset.x, dy: offset.y)
    let submenu = CGRect(x: opensLeft ? 56 : 564, y: 180, width: 240, height: 170).offsetBy(dx: offset.x, dy: offset.y)
    let gap = CGPoint(x: (opensLeft ? 298 : 562) + offset.x, y: row.midY)
    let now = ContinuousClock.now
    var state = FooterSubmenuHoverState(pointer: CGPoint(x: row.midX, y: row.midY), followsPointer: true)
    func decision(pointer: CGPoint, now: ContinuousClock.Instant) -> Bool {
      state.shouldDismiss(pointer: pointer, row: row, submenu: submenu, now: now)
    }
    for point in [CGPoint(x: row.midX, y: row.midY), gap, CGPoint(x: submenu.midX, y: submenu.midY)] {
      #expect(!decision(pointer: point, now: now))
      #expect(!decision(pointer: point, now: now.advanced(by: .seconds(2))))
    }
    let preferencesRow = CGPoint(x: row.midX, y: row.minY - 15)
    #expect(!decision(pointer: preferencesRow, now: now))
    #expect(!decision(pointer: preferencesRow, now: now.advanced(by: .milliseconds(179))))
    #expect(decision(pointer: preferencesRow, now: now.advanced(by: .milliseconds(180))))
  }

  @Test func returningToTheChildResetsTheExitDeadlineAndKeyboardOpeningDoesNotRequireHover() {
    let row = CGRect(x: 100, y: 300, width: 260, height: 24)
    let submenu = CGRect(x: 364, y: 180, width: 240, height: 170)
    let outside = CGPoint(x: 20, y: 20), inside = CGPoint(x: submenu.midX, y: submenu.midY)
    let now = ContinuousClock.now
    var state = FooterSubmenuHoverState(pointer: outside, followsPointer: false)
    func decision(pointer: CGPoint, now: ContinuousClock.Instant) -> Bool {
      state.shouldDismiss(pointer: pointer, row: row, submenu: submenu, now: now)
    }
    #expect(!decision(pointer: outside, now: now.advanced(by: .seconds(3))))
    #expect(!decision(pointer: inside, now: now))
    #expect(!decision(pointer: outside, now: now))
    #expect(!decision(pointer: inside, now: now.advanced(by: .milliseconds(170))))
    #expect(!decision(pointer: outside, now: now.advanced(by: .milliseconds(200))))
    #expect(!decision(pointer: outside, now: now.advanced(by: .milliseconds(379))))
    #expect(decision(pointer: outside, now: now.advanced(by: .milliseconds(380))))
  }

  @Test(arguments: [false, true])
  func realNativeMenuTrackingClosesAfterExitAndReleasesItsHoverMonitor(_ visitChild: Bool) throws {
    let state = AppState.shared
    let savedDelegate = state.appDelegate
    let savedPresenting = state.isPresentingFooterSubmenu
    state.appDelegate = nil
    var actions = 0, samples = 0
    var sawTrackingState = false, sawChildFrame = false, timedOut = false
    let child = FooterItem(title: "Capture region") { actions += 1 }
    let item = FooterItem(title: "Capture", submenu: [child]) {}
    let window = NSWindow(contentRect: CGRect(x: 100, y: 400, width: 300, height: 120),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let surface = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 120))
    window.contentView = surface
    let start = ContinuousClock.now
    weak var anchorReference: FooterSubmenuAnchorView?
    let anchor = FooterSubmenuAnchorView(item: item, pointerLocation: {
      samples += 1; sawTrackingState = sawTrackingState || state.isPresentingFooterSubmenu
      if visitChild, ContinuousClock.now < start.advanced(by: .milliseconds(280)),
         let frame = anchorReference?.menu?.accessibilityFrame(), !frame.isEmpty {
        sawChildFrame = true
        return CGPoint(x: frame.midX, y: frame.midY)
      }
      return CGPoint(x: -10000, y: -10000)
    })
    anchorReference = anchor
    anchor.frame = CGRect(x: 10, y: 40, width: 280, height: 24)
    surface.addSubview(anchor); window.orderFrontRegardless()
    let watchdog = Timer(timeInterval: 1.5, repeats: false) { _ in
      MainActor.assumeIsolated { timedOut = true; anchor.dismissSubmenu() }
    }
    RunLoop.main.add(watchdog, forMode: .eventTracking); RunLoop.main.add(watchdog, forMode: .common)
    defer {
      watchdog.invalidate(); anchor.dismissSubmenu(); window.close()
      state.appDelegate = savedDelegate; state.isPresentingFooterSubmenu = savedPresenting
    }
    anchor.showSubmenu(openedByHover: true)
    #expect(!timedOut && samples > 1 && sawTrackingState)
    #expect(anchor.menu == nil && !state.isPresentingFooterSubmenu && actions == 0)
    if visitChild { #expect(sawChildFrame) }
    let stoppedSamples = samples
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    #expect(samples == stoppedSamples)
  }
}


@Suite(.serialized) @MainActor struct HistoryInputRoutingTests {
  private func key(_ code: UInt16, _ character: String, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
      windowNumber: 0, context: nil, characters: character, charactersIgnoringModifiers: character,
      isARepeat: false, keyCode: code))
  }

  private func fixture(_ body: (AppState, History) async throws -> Void) async throws {
    let state = AppState.shared
    let oldHistory = state.history, oldNavigator = state.navigator, oldPreview = state.preview
    let oldDelegate = state.appDelegate, oldFocus = state.isSearchFocused, oldEditing = state.isEditingItem
    let oldPaste = Preferences[.pasteByDefault], oldPinTo = Preferences[.pinTo], oldOrder = Preferences[.pinOrder]
    let oldWindowSize = Preferences[.windowSize], oldWindowPosition = Preferences[.windowPosition]
    let oldPin = HotKeys.Name.pin.shortcut
    let history = History(); history.clearAll()
    state.history = history; state.navigator = NavigationManager(history: history, footer: state.footer)
    state.preview = SlideoutController(onContentResize: { _ in }, onSlideoutResize: { _ in })
    state.preview.contentWidth = 500
    state.appDelegate = nil; state.isEditingItem = false
    Preferences[.pasteByDefault] = false; Preferences[.pinTo] = .top
    HotKeys.set(.init(.p, modifiers: .option), for: .pin)
    defer {
      history.searchQuery = ""; history.finishPendingSearchForInput(); history.clearAll()
      state.popup.reset(); state.preview.disableAutoOpen()
      state.history = oldHistory; state.navigator = oldNavigator; state.preview = oldPreview
      state.appDelegate = oldDelegate; state.isSearchFocused = oldFocus; state.isEditingItem = oldEditing
      Preferences[.pasteByDefault] = oldPaste; Preferences[.pinTo] = oldPinTo; Preferences[.pinOrder] = oldOrder
      Preferences[.windowSize] = oldWindowSize; Preferences[.windowPosition] = oldWindowPosition
      HotKeys.set(oldPin, for: .pin)
    }
    try await body(state, history)
  }

  @Test func reactivationKeepsTheCurrentPresentationAndSelection() async throws {
    try await fixture { state, history in
      let item = try history.addText("fixture")
      let delegate = AppDelegate()
      state.appDelegate = delegate
      #expect(state.popup.isClosed())
      let panel = FloatingPanel(contentRect: CGRect(x: 100, y: 100, width: 500, height: 350), onClose: { state.popup.reset() }) { ContentView() }
      delegate.panel = panel; state.appDelegate = delegate
      defer { panel.close(); state.appDelegate = nil }
      panel.open(height: 350)
      let generation = state.popup.presentationGeneration
      state.popup.noteInteraction(); state.navigator.select(item: item)
      panel.setFrameOrigin(CGPoint(x: 130, y: 150))
      let frame = panel.frame
      #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
      #expect(panel.isPresented && state.popup.presentationGeneration == generation)
      #expect(panel.frame == frame)
      #expect(state.navigator.leadSelection == item.id)
    }
  }

  @Test func temporaryKeyHandoffPreservesHistoryButAnOutsideWindowClosesIt() async throws {
    try await fixture { state, history in
      _ = try history.addText("focus fixture")
      let panel = FloatingPanel(contentRect: CGRect(x: 100, y: 100, width: 500, height: 350),
        onClose: { state.popup.reset() }) { Text("Focus fixture") }
      let other = NSWindow(contentRect: CGRect(x: 700, y: 100, width: 100, height: 100),
        styleMask: [.titled], backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      defer { other.close(); panel.close() }
      panel.open(height: 350)
      let generation = state.popup.presentationGeneration
      other.makeKeyAndOrderFront(nil)
      panel.makeKey()
      try #require(panel.isKeyWindow)
      try await Task.sleep(for: .milliseconds(30))
      #expect(panel.isPresented && panel.isKeyWindow)
      #expect(state.popup.presentationGeneration == generation)
      other.makeKeyAndOrderFront(nil)
      try await Task.sleep(for: .milliseconds(30))
      #expect(!panel.isPresented)
    }
  }

  @Test func nativeTextEditingShortcutsDoNotSelectPinnedHistoryItems() async throws {
    try await fixture { state, history in
      _ = try history.addText("fixture")
      state.popup.beginPresentation(); state.popup.completePresentation(state.popup.presentationGeneration); history.searchQuery = "query"
      for (code, character) in [(UInt16(0), "a"), (8, "c"), (9, "v"), (7, "x"), (6, "z")] {
        #expect(!HistoryKeyRouter.handle(try key(code, character, flags: .command), hasTextInputFocus: true))
      }
      #expect(history.searchQuery == "query")
    }
  }

  @Test func startupCopiesSelectTheNewestOnlyUntilTheFirstInteraction() async throws {
    try await fixture { state, history in
      state.popup.beginPresentation(); state.popup.completePresentation(state.popup.presentationGeneration)
      _ = try history.addText("first")
      let newest = try history.addText("second")
      #expect(state.navigator.leadSelection == newest.id)
      state.popup.noteInteraction()
      _ = try history.addText("third")
      #expect(state.navigator.leadSelection == newest.id)
    }
  }

  @Test func lazyLoadingCompletesBeforeInitialSelectionIsCaptured() async throws {
    try await fixture { state, history in
      let older = try history.addText("older fixture")
      let newer = try history.addText("newer fixture")
      let olderID = older.item.id, newerID = newer.item.id
      state.popup.beginPresentation()
      try history.loadIfNeeded()
      state.popup.completePresentation(state.popup.presentationGeneration)
      #expect(state.navigator.leadHistoryItem?.item.id == newerID)
      #expect(state.navigator.leadSelection == history.firstUnpinnedItem?.id)
      state.hoverSelection(id: older.id) // callback from the obsolete pre-load row
      #expect(state.navigator.leadHistoryItem?.item.id == newerID)
      #expect(HistoryKeyRouter.handle(try key(38, "j", flags: .control)))
      #expect(state.navigator.leadHistoryItem?.item.id == olderID)
    }
  }

  @Test func initialSelectionExistsBeforeViewConstructionCanDeliverInteraction() async throws {
    try await fixture { state, history in
      let latest = try history.addText("latest fixture")
      let panel = FloatingPanel(contentRect: CGRect(x: 100, y: 100, width: 500, height: 350), onClose: {}) {
        #expect(state.navigator.leadSelection == latest.id)
        state.popup.noteInteraction()
        return ContentView()
      }
      defer { panel.close() }
      panel.open(height: 350)
      #expect(state.navigator.leadSelection == latest.id)
    }
  }

  @Test(arguments: [UInt16(36), 52, 76])
  func everyReturnVariantCopiesTheCurrentSelection(_ code: UInt16) async throws {
    #expect(KeyChord(try key(code, "\r", flags: .control)) == .editSelectedImage)
    try await fixture { state, history in
      _ = try history.addText("return fixture")
      state.popup.beginPresentation(); state.popup.completePresentation(state.popup.presentationGeneration)
      #expect(HistoryKeyRouter.handle(try key(code, "\r", flags: .numericPad)))
      #expect(Clipboard.defaultPasteboard.string(forType: .string) == "return fixture")
    }
  }

  @Test func controlJAndWRouteBeforeNativeTextCommands() async throws {
    try await fixture { state, history in
      let older = try history.addText("older result"), newer = try history.addText("newer result")
      state.popup.beginPresentation(); state.popup.completePresentation(state.popup.presentationGeneration)
      #expect(state.navigator.leadSelection == newer.id)
      #expect(HistoryKeyRouter.handle(try key(38, "j", flags: [.control, .capsLock])))
      #expect(state.navigator.leadSelection == older.id)
      history.searchQuery = "foo bar"
      #expect(HistoryKeyRouter.handle(try key(13, "w", flags: .control)))
      #expect(history.searchQuery == "foo " && state.isSearchFocused)
    }
  }

  @Test func pinDuringPendingSearchUsesTheFilteredSelectionAndClearsQuery() async throws {
    try await fixture { state, history in
      let wanted = try history.addText("wanted fixture")
      _ = try history.addText("other fixture")
      state.popup.beginPresentation(); state.popup.completePresentation(state.popup.presentationGeneration); history.searchQuery = "wanted"
      #expect(HistoryKeyRouter.handle(try key(35, "p", flags: .option)))
      #expect(wanted.isPinned && history.searchQuery.isEmpty)
    }
  }

  @Test func immediateNumericCopyUsesCurrentEventAndLatestSearch() async throws {
    try await fixture { state, history in
      _ = try history.addText("wanted fixture")
      _ = try history.addText("other fixture")
      state.popup.beginPresentation(); state.popup.completePresentation(state.popup.presentationGeneration); history.searchQuery = "wanted"
      #expect(HistoryKeyRouter.handle(try key(18, "1", flags: [.command, .numericPad, .function])))
      try await Task.sleep(for: .milliseconds(100))
      #expect(Clipboard.defaultPasteboard.string(forType: .string) == "wanted fixture")
    }
  }

  @Test func compositionAndEditingDeferWithoutMutatingSearchOrSelection() async throws {
    try await fixture { state, history in
      _ = try history.addText("fixture"); state.popup.beginPresentation(); state.popup.completePresentation(state.popup.presentationGeneration)
      history.searchQuery = "composition"
      let selected = state.navigator.leadSelection
      #expect(!HistoryKeyRouter.handle(try key(13, "w", flags: .control), hasMarkedText: true))
      #expect(history.searchQuery == "composition" && state.navigator.leadSelection == selected)
      state.isEditingItem = true
      #expect(!HistoryKeyRouter.handle(try key(13, "w", flags: .control)))
      state.isEditingItem = false
      #expect(history.searchQuery == "composition")
    }
  }

  @Test func latePresentationAndSearchCallbacksCannotUndoNavigation() async throws {
    try await fixture { state, history in
      let older = try history.addText("fixture older")
      _ = try history.addText("fixture newer")
      state.popup.beginPresentation(); state.popup.completePresentation(state.popup.presentationGeneration)
      let generation = state.popup.presentationGeneration
      #expect(state.popup.permitsInitialFocus(generation))
      history.searchQuery = "fixture"
      #expect(HistoryKeyRouter.handle(try key(38, "j", flags: .control)))
      #expect(!state.popup.permitsInitialFocus(generation))
      try await Task.sleep(for: .milliseconds(300))
      #expect(state.navigator.leadSelection == older.id)
      state.popup.reset()
      #expect(!state.popup.isCurrentPresentation(generation))
    }
  }
}

}
