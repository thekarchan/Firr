import SwiftUI

@Observable
class FooterItem: Equatable, Identifiable, HasVisibility {
  struct Confirmation {
    var message: LocalizedStringKey
    var comment: LocalizedStringKey
    var confirm: LocalizedStringKey
    var cancel: LocalizedStringKey
  }

  static func == (lhs: FooterItem, rhs: FooterItem) -> Bool {
    return lhs.id == rhs.id
  }

  let id = UUID()

  var title: String
  var shortcuts: [KeyShortcut] = []
  var help: LocalizedStringKey?
  var isSelected: Bool = false
  var confirmation: Confirmation?
  var showConfirmation: Bool = false
  var suppressConfirmation: Binding<Bool>?
  var isVisible: Bool = true
  var shortcutName: HotKeys.Name?
  var submenu: [FooterItem]
  @ObservationIgnored var action: () -> Void

  var isEnabled: Bool {
    isEnabled(captureEnabled: Preferences[.captureModuleEnabled], ocrEnabled: Preferences[.ocrModuleEnabled])
  }

  func isEnabled(captureEnabled: Bool, ocrEnabled: Bool) -> Bool {
    guard let shortcutName else { return true }
    if [.captureRegion, .captureScreen, .captureWindow, .captureScroll].contains(shortcutName) { return captureEnabled }
    if [.recognizeRegion, .translateRegion].contains(shortcutName) { return ocrEnabled }
    return true
  }

  init(
    title: String,
    shortcuts: [KeyShortcut] = [],
    help: LocalizedStringKey? = nil,
    confirmation: Confirmation? = nil,
    suppressConfirmation: Binding<Bool>? = nil,
    isVisible: Bool = true,
    shortcutName: HotKeys.Name? = nil,
    submenu: [FooterItem] = [],
    action: @escaping () -> Void
  ) {
    self.title = title
    self.shortcuts = shortcuts.isEmpty ? (shortcutName?.shortcut.map { [KeyShortcut($0)] } ?? []) : shortcuts
    self.help = help
    self.confirmation = confirmation
    self.suppressConfirmation = suppressConfirmation
    self.isVisible = isVisible
    self.shortcutName = shortcutName
    self.submenu = submenu
    self.action = action
  }

  func refreshShortcuts() {
    guard let shortcutName else { return }
    shortcuts = shortcutName.shortcut.map { [KeyShortcut($0)] } ?? []
  }
}
