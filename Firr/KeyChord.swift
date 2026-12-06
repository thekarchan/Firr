import AppKit.NSEvent

enum KeyChord: CaseIterable {
  static var pasteKey: Key { pasteMenuItem?.key ?? Key.v }
  static var pasteKeyModifiers: NSEvent.ModifierFlags { pasteMenuItem?.keyEquivalentModifierMask ?? .command }
  private static var pasteMenuItem: NSMenuItem? {
    NSApp.mainMenu?.items
      .flatMap { $0.submenu?.items ?? [] }
      .first { $0.action == #selector(NSText.paste) }
  }

  static var deleteKey: Key? { KeyboardMap.shared.key(shortcut: .delete) }
  static var deleteModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .delete)?.modifiers }

  static var pinKey: Key? { KeyboardMap.shared.key(shortcut: .pin) }
  static var pinModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .pin)?.modifiers }

  static var previewKey: Key? { KeyboardMap.shared.key(shortcut: .togglePreview) }
  static var previewModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .togglePreview)?.modifiers }

  static var captureRegionKey: Key? { KeyboardMap.shared.key(shortcut: .captureRegion) }
  static var captureRegionModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .captureRegion)?.modifiers }

  static var captureScreenKey: Key? { KeyboardMap.shared.key(shortcut: .captureScreen) }
  static var captureScreenModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .captureScreen)?.modifiers }

  static var captureWindowKey: Key? { KeyboardMap.shared.key(shortcut: .captureWindow) }
  static var captureWindowModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .captureWindow)?.modifiers }

  static var captureScrollKey: Key? { KeyboardMap.shared.key(shortcut: .captureScroll) }
  static var captureScrollModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .captureScroll)?.modifiers }

  static var pickColorKey: Key? { KeyboardMap.shared.key(shortcut: .pickColor) }
  static var pickColorModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .pickColor)?.modifiers }

  static var recognizeRegionKey: Key? { KeyboardMap.shared.key(shortcut: .recognizeRegion) }
  static var recognizeRegionModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .recognizeRegion)?.modifiers }

  static var translateRegionKey: Key? { KeyboardMap.shared.key(shortcut: .translateRegion) }
  static var translateRegionModifiers: NSEvent.ModifierFlags? { HotKeys.Shortcut(name: .translateRegion)?.modifiers }

  case clearHistory
  case clearHistoryAll
  case clearSearch
  case deleteCurrentItem
  case deleteOneCharFromSearch
  case deleteLastWordFromSearch
  case ignored
  case moveToNext
  case moveToLast
  case moveToPrevious
  case moveToFirst
  case extendToNext
  case extendToLast
  case extendToPrevious
  case extendToFirst
  case openPreferences
  case pinOrUnpin
  case selectCurrentItem
  case editSelectedImage
  case close
  case togglePreview
  case captureRegion
  case captureScreen
  case captureWindow
  case captureScroll
  case pickColor
  case recognizeRegion
  case translateRegion
  case unknown

  init(_ event: NSEvent?) {
    guard let event, event.type == .keyDown else {
      self = .unknown
      return
    }

    let modifierFlags = event.modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .numericPad, .function])
    var key: Key?

    if KeyboardLayout.current.commandSwitchesToQWERTY, modifierFlags.contains(.command) {
      key = Key(QWERTYKeyCode: Int(event.keyCode))
    } else {
      key = KeyboardMap.shared.key(for: Int(event.keyCode))
    }

    guard let key else {
      self = .unknown
      return
    }

    self.init(key, modifierFlags)
  }

  // swiftlint:disable:next cyclomatic_complexity function_body_length
  init(_ key: Key, _ modifierFlags: NSEvent.ModifierFlags) {
    switch (key, modifierFlags) {
    case (.delete, [.command, .option]):
      self = .clearHistory
    case (.delete, [.command, .option, .shift]):
      self = .clearHistoryAll
    case (.u, [.control]):
      self = .clearSearch
    case (KeyChord.deleteKey, KeyChord.deleteModifiers):
      self = .deleteCurrentItem
    case (.h, [.control]):
      self = .deleteOneCharFromSearch
    case (.w, [.control]):
      self = .deleteLastWordFromSearch
    case (.downArrow, [.shift]),
         (.n, [.control, .shift]):
      self = AppState.shared.multiSelectionEnabled ? .extendToNext : .moveToNext
    case (.downArrow, []),
         (.n, [.control]),
         (.j, [.control]):
      self = .moveToNext
    case (.downArrow, [.command, .shift]),
         (.downArrow, [.option, .shift]),
         (.n, [.control, .option, .shift]):
      self = AppState.shared.multiSelectionEnabled ? .extendToLast : .moveToLast
    case (.downArrow, _) where modifierFlags.contains(.command) || modifierFlags.contains(.option),
         (.n, [.control, .option]),
         (.pageDown, []):
      self = .moveToLast
    case (.upArrow, [.shift]),
         (.p, [.control, .shift]):
      self = AppState.shared.multiSelectionEnabled ? .extendToPrevious : .moveToPrevious
    case (.upArrow, []),
         (.p, [.control]):
      self = .moveToPrevious
    case (.k, [.control]) where !AppState.shared.navigator.isFirstItemHighlighted:
      // See https://github.com/p0deje/Maccy/issues/1055
      self = .moveToPrevious
    case (.upArrow, [.command, .shift]),
         (.upArrow, [.option, .shift]),
         (.p, [.control, .option, .shift]):
      self = AppState.shared.multiSelectionEnabled ? .extendToFirst : .moveToFirst
    case (.upArrow, _) where modifierFlags.contains(.command) || modifierFlags.contains(.option),
         (.p, [.control, .option]),
         (.pageUp, []):
      self = .moveToFirst
    case (KeyChord.pinKey, KeyChord.pinModifiers):
      self = .pinOrUnpin
    case (.comma, [.command]):
      self = .openPreferences
    case (.return, [.control]),
         (.legacyEnter, [.control]),
         (.keypadEnter, [.control]):
      self = .editSelectedImage
    case (.return, _),
         (.legacyEnter, _),
         (.keypadEnter, _):
      self = .selectCurrentItem
    case (.escape, _):
      self = .close
    case (KeyChord.previewKey, KeyChord.previewModifiers):
      self = .togglePreview
    case (KeyChord.captureRegionKey, KeyChord.captureRegionModifiers):
      self = .captureRegion
    case (KeyChord.captureScreenKey, KeyChord.captureScreenModifiers):
      self = .captureScreen
    case (KeyChord.captureWindowKey, KeyChord.captureWindowModifiers):
      self = .captureWindow
    case (KeyChord.captureScrollKey, KeyChord.captureScrollModifiers):
      self = .captureScroll
    case (KeyChord.pickColorKey, KeyChord.pickColorModifiers):
      self = .pickColor
    case (KeyChord.recognizeRegionKey, KeyChord.recognizeRegionModifiers):
      self = .recognizeRegion
    case (KeyChord.translateRegionKey, KeyChord.translateRegionModifiers):
      self = .translateRegion
    case (_, _) where !modifierFlags.isDisjoint(with: [.command, .control, .option]):
      self = .ignored
    default:
      self = .unknown
    }
  }
}
