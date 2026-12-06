import AppKit.NSEvent

struct KeyShortcut: Identifiable {
  static func create(character: String) -> [KeyShortcut] {
    let key = Key(character: character, virtualKeyCode: nil)
    return [
      KeyShortcut(key: key),
      KeyShortcut(key: key, modifierFlags: [.option]),
      KeyShortcut(key: key, modifierFlags: [Preferences[.pasteByDefault] ? .command : .option, .shift])
    ]
  }

  let id = UUID()

  var key: Key?
  var carbonKeyCode: Int?
  var modifierFlags: NSEvent.ModifierFlags = [.command]

  init(key: Key? = nil, modifierFlags: NSEvent.ModifierFlags = [.command]) {
    self.key = key
    self.modifierFlags = modifierFlags
  }

  init(_ shortcut: HotKeys.Shortcut) {
    self.key = shortcut.key
    self.carbonKeyCode = shortcut.carbonKeyCode
    self.modifierFlags = shortcut.modifiers
  }

  var keyLabel: String {
    let code: Int?
    if let carbonKeyCode {
      code = carbonKeyCode
    } else if let key {
      code = Int(KeyboardMap.shared.keyCode(for: key))
    } else {
      return ""
    }
    guard let code else { return "" }
    if let special = HotKeys.Shortcut.specialKeyLabels[code] {
      return special
    }
    guard let character = KeyboardMap.shared.currentASCIICapableCharacter(
      for: code,
      modifiers: .cocoa([])
    ) else {
      return ""
    }
    return character.capitalized
  }

  var description: String {
    let label = keyLabel
    guard !label.isEmpty else { return "" }
    return "\(modifierFlags.description)\(label)"
  }

  func isVisible(_ all: [KeyShortcut], _ pressedModifierFlags: NSEvent.ModifierFlags) -> Bool {
    if all.count == 1 {
      return true
    }

    if modifierFlags == [.command], pressedModifierFlags.isEmpty {
      return true
    }

    if modifierFlags == [.command], !pressedModifierFlags.isEmpty,
       !all.contains(where: { $0.id != id && $0.modifierFlags == pressedModifierFlags }) {
      return true
    }

    return modifierFlags == pressedModifierFlags
  }
}
