
extension KeyboardMap {
  func key(shortcut: HotKeys.Name) -> Key? {
    if let shortcut = HotKeys.Shortcut(name: shortcut) {
      return KeyboardMap.shared.key(for: shortcut.carbonKeyCode)
    } else {
      return nil
    }
  }
}
