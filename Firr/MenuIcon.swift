import AppKit

enum MenuIcon: String, CaseIterable, Identifiable, Preferences.Serializable {
  // Preserve the existing serialized preference when renaming the app.
  case firr = "maccy"
  case clipboard
  case scissors
  case paperclip

  var id: Self { self }

  @MainActor var image: NSImage {
    switch self {
    case .firr:
      let image = NSImage(named: .firrStatusBar)!
      image.isTemplate = true
      image.size = NSSize(width: 20, height: 20)
      return image
    case .clipboard:
      return NSImage(named: .clipboard)!
    case .scissors:
      return NSImage(named: .scissors)!
    case .paperclip:
      return NSImage(named: .paperclip)!
    }
  }
}
