import AppKit.NSRunningApplication
import Observation

enum PopupState {
  // Default; shortcut will toggle the popup
  case toggle
  // In this mode, every additional press of the main key
  // will cycle to the next item in the paste history list.
  // Releasing the modifier keys will accept selection and close the popup
  case cycle
  // Transition state when the shortcut is first pressed and
  // we don't know whether we are in "toggle" or "cycle" mode.
  case opening
}

@MainActor @Observable
class Popup {
  static let verticalSeparatorPadding = 6.0
  static let horizontalSeparatorPadding = 6.0
  static let verticalPadding: CGFloat = 5
  static let horizontalPadding: CGFloat = 5
  static let minimumPreviewHeight: CGFloat = 150

  // Radius used for items inset by the padding. Ensures they visually have the same curvature
  // as the menu.
  static let cornerRadius: CGFloat = if #available(macOS 26.0, *) {
    7
  } else {
    4
  }

  static let itemHeight: CGFloat = if #available(macOS 26.0, *) {
    24
  } else {
    22
  }

  var needsResize = false
  private var historyListHeight: CGFloat?
  var height: CGFloat {
    historyListHeight.map { suitableHeight(for: $0) } ?? 0
  }
  var headerHeight: CGFloat = 0
  var extraTopHeight: CGFloat = 0
  var extraBottomHeight: CGFloat = 0
  var footerHeight: CGFloat = 0

  var minimumHeight: CGFloat {
    // Reserve space for 3 items
    return suitableHeight(for: 3 * Popup.itemHeight)
  }

  private(set) var presentationGeneration: UInt64 = 0
  private(set) var presentationHasInteraction = false
  private(set) var interactionRevision: UInt64 = 0
  private var initializedPresentation: UInt64?

  func isCurrentPresentation(_ generation: UInt64) -> Bool { generation == presentationGeneration }
  func permitsInitialFocus(_ generation: UInt64) -> Bool {
    isCurrentPresentation(generation) && !presentationHasInteraction
  }
  func noteInteraction() { presentationHasInteraction = true; interactionRevision &+= 1 }
  func beginPresentation() {
    presentationGeneration &+= 1
    presentationHasInteraction = false
    initializedPresentation = nil
    let appState = AppState.shared
    appState.isSearchFocused = true
    appState.navigator.hoverSelectionWhileKeyboardNavigating = nil
    appState.navigator.isKeyboardNavigating = true
  }

  func completePresentation(_ generation: UInt64) {
    guard permitsInitialFocus(generation), initializedPresentation != generation else { return }
    initializedPresentation = generation
    let appState = AppState.shared
    appState.navigator.select(item: appState.history.firstUnpinnedItem ?? appState.history.firstPinnedItem)
    appState.preview.resetAutoOpenSuppression()
    needsResize = true
  }

  func followInitialHistoryData() {
    guard initializedPresentation == presentationGeneration, !presentationHasInteraction,
          AppState.shared.history.searchQuery.isEmpty else { return }
    let state = AppState.shared
    state.navigator.select(item: state.history.firstUnpinnedItem ?? state.history.firstPinnedItem)
  }

  private var eventsMonitor: Any?

  private var state: PopupState = .toggle

  init() {
    HotKeys.onKeyDown(for: .popup, action: handleFirstKeyDown)
    initEventsMonitor()
  }

  isolated deinit {
      deinitEventsMonitor()
  }

  func initEventsMonitor() {
    guard eventsMonitor == nil else { return }

    self.eventsMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.flagsChanged, .keyDown],
      handler: handleEvent
    )
  }

  func deinitEventsMonitor() {
    guard let eventsMonitor else { return }

    NSEvent.removeMonitor(eventsMonitor)
    self.eventsMonitor = nil
  }

  func open(height: CGFloat, at popupPosition: PopupPosition = Preferences[.popupPosition]) {
    AppState.shared.appDelegate?.panel.open(height: height, at: popupPosition)
  }

  func reset() {
    presentationGeneration &+= 1
    presentationHasInteraction = false
    AppState.shared.history.searchQuery = ""
    state = .toggle
    AppState.shared.history.releaseImageCaches()
    HotKeys.enable(.popup)
  }

  func close() {
    AppState.shared.appDelegate?.panel.close()  // close() calls reset
  }

  func isClosed() -> Bool {
    AppState.shared.appDelegate?.panel?.isPresented != true
  }

  var maxAvailableHeight: CGFloat {
    let mouseLoc = NSEvent.mouseLocation
    let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
      ?? NSScreen.forPopup
      ?? NSScreen.main
    let screenHeight = screen?.visibleFrame.height ?? 800
    return max(500, screenHeight - 60)
  }

  func preferredHeight(for newHeight: CGFloat) -> CGFloat {
    var height = newHeight

    var minHeight = self.minimumHeight
    // If the preview is non-empty make sure the window accomodates for it to be visible.
    if AppState.shared.preview.state.isOpen && AppState.shared.navigator.leadSelection != nil {
      minHeight = max(minHeight, Self.minimumPreviewHeight)
    }
    minHeight = max(headerHeight + Self.verticalPadding, minHeight)

    let maxHeight = maxAvailableHeight
    height = max(height, minHeight)
    height = min(height, maxHeight)
    return height
  }

  private func suitableHeight(for historyListHeight: CGFloat) -> CGFloat {
    let paddingMargin = Popup.verticalPadding * 2 + Popup.verticalSeparatorPadding * 4 + 8
    return historyListHeight + headerHeight + extraTopHeight + extraBottomHeight + footerHeight + paddingMargin
  }

  func resize(height: CGFloat) {
    historyListHeight = height
    AppState.shared.appDelegate?.panel.verticallyResize(to: preferredHeight(for: self.height))
    needsResize = false
  }

  private func handleFirstKeyDown() {
    if let editor = AnnotationWindowController.editorForHistoryShortcut(HotKeys.Name.popup.shortcut,
      keyWindow: NSApp.keyWindow, applicationIsActive: NSApp.isActive) {
      editor.copyImage()
      return
    }
    guard !AppState.shared.isEditingItem else { return }

    if isClosed() {
      open(height: height)
      // A fast release can reach the previous app while the panel is opening.
      // Do not leave the next ordinary character in shortcut-cycle mode.
      state = NSEvent.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) ? .toggle : .opening
      return
    }

    // Firr was not opened via shortcut. We assume toggle mode and close it
    close()
  }

  func handleEvent(_ event: NSEvent) -> NSEvent? {
    #if DEBUG
    let validationInput = UITestState.capture(event)
    defer { UITestState.delivered(validationInput) }
    #endif
    // This monitor owns history navigation only while the history window is open.
    // In particular, a closed popup must not consume the editor's local copy command.
    guard !isClosed(), !AppState.shared.isEditingItem,
          NSApp.keyWindow === AppState.shared.appDelegate?.panel else { return event }

    switch event.type {
    case .keyDown:
      return handleKeyDown(event)
    case .flagsChanged:
      return handleFlagsChanged(event)
    default:
      return event
    }
  }

  private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
    if state == .opening && allModifiersReleased(event) { state = .toggle }
    noteInteraction()
    if let input = NSApp.keyWindow?.firstResponder as? NSTextInputClient, input.hasMarkedText() { return event }
    if state == .toggle, !isHotKeyModifiers(event.modifierFlags),
       NSApp.keyWindow?.firstResponder is NSTextView, HistoryKeyRouter.isTextEditingShortcut(event) { return event }
    if isHotKeyCode(Int(event.keyCode)) {
      if let item = AppState.shared.history.shortcutItem(for: event) {
        AppState.shared.navigator.select(item: item)
        let modifierFlags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let generation = presentationGeneration
        Task { @MainActor in
          guard self.isCurrentPresentation(generation) else { return }
          AppState.shared.history.select(item, flags: modifierFlags)
        }
        return nil
      }

      if state == .opening {
        state = .cycle
        // Next 'if' will highlight next item and then return nil
      }

      if state == .cycle {
        AppState.shared.navigator.highlightNext(allowCycle: true)
        return nil
      }

      if state == .toggle && isHotKeyModifiers(event.modifierFlags) {
        close()
        return nil
      }
    }

    return routeHistoryKey(event) ? nil : event
  }

  func routeHistoryKey(_ event: NSEvent) -> Bool {
    guard !isClosed(), NSApp.keyWindow === AppState.shared.appDelegate?.panel else { return false }
    let marked = (NSApp.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    return HistoryKeyRouter.handle(event, hasMarkedText: marked,
      hasTextInputFocus: NSApp.keyWindow?.firstResponder is NSTextView)
  }

  private func handleFlagsChanged(_ event: NSEvent) -> NSEvent? {
    // If we are in cycle mode, releasing modifiers triggers a selection
    if state == .cycle && allModifiersReleased(event) {
      let modifierFlags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      let generation = presentationGeneration
      DispatchQueue.main.async {
        guard self.isCurrentPresentation(generation) else { return }
        AppState.shared.select(flags: modifierFlags)
      }
      return nil
    }

    // Otherwise if in opening mode, enter toggle mode
    if state == .opening && allModifiersReleased(event) {
      state = .toggle
      return event
    }

    return event
  }

  private func isHotKeyCode(_ keyCode: Int) -> Bool {
    guard let shortcut = HotKeys.Name.popup.shortcut else {
      return false
    }

    return shortcut.key?.rawValue == keyCode
  }

  private func isHotKeyModifiers(_ modifiers: NSEvent.ModifierFlags) -> Bool {
    guard let shortcut = HotKeys.Name.popup.shortcut else {
      return false
    }

    let routing: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    return modifiers.intersection(routing) == shortcut.modifiers.intersection(routing)
  }

  private func allModifiersReleased(_ event: NSEvent) -> Bool {
    return event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
  }
}
