import SwiftUI

@Observable
class Footer: ItemsContainer {
  var items: [FooterItem] = []
  @ObservationIgnored private var shortcutObserver: (any NSObjectProtocol)?

  var selectedItem: FooterItem? {
    willSet {
      selectedItem?.isSelected = false
      newValue?.isSelected = true
    }
  }

  var suppressClearAlert = Binding<Bool>(
    get: { Preferences[.suppressClearAlert] },
    set: { Preferences[.suppressClearAlert] = $0 }
  )

  private var showFooter: Bool {
    return Preferences[.showFooter]
  }
  var containerVisible: Bool {
    return showFooter
  }

  isolated deinit {
    if let shortcutObserver {
      NotificationCenter.default.removeObserver(shortcutObserver)
    }
  }

  func refreshShortcuts(for name: HotKeys.Name? = nil) {
    for item in items where item.shortcutName != nil && (name == nil || item.shortcutName == name) {
      item.refreshShortcuts()
    }
  }

  init(beginCapture: @escaping (ModuleCoordinator.CaptureKind, CaptureMode) -> Void = {
    ModuleCoordinator.shared.begin($0, mode: $1)
  }) { // swiftlint:disable:this function_body_length
    items = [
      FooterItem(
        title: "clear",
        shortcuts: [KeyShortcut(key: .delete, modifierFlags: [.command, .option])],
        help: "clear_tooltip",
        confirmation: .init(
          message: "clear_alert_message",
          comment: "Any quarantined history, including its pinned items, will also be deleted. This cannot be undone.",
          confirm: "clear_alert_confirm",
          cancel: "clear_alert_cancel"
        ),
        suppressConfirmation: suppressClearAlert
      ) {
        if Thread.isMainThread {
          MainActor.assumeIsolated {
            AppState.shared.history.clear()
          }
        } else {
          Task { @MainActor in
            AppState.shared.history.clear()
          }
        }
      },
      FooterItem(
        title: "clear_all",
        shortcuts: [KeyShortcut(key: .delete, modifierFlags: [.command, .option, .shift])],
        help: "clear_all_tooltip",
        confirmation: .init(
          message: "clear_alert_message",
          comment: "Any quarantined history, including its pinned items, will also be deleted. This cannot be undone.",
          confirm: "clear_alert_confirm",
          cancel: "clear_alert_cancel"
        ),
        suppressConfirmation: suppressClearAlert
      ) {
        if Thread.isMainThread {
          MainActor.assumeIsolated {
            AppState.shared.history.clearAll()
          }
        } else {
          Task { @MainActor in
            AppState.shared.history.clearAll()
          }
        }
      },
      FooterItem(
        title: "Capture region",
        isVisible: false, shortcutName: .captureRegion
      ) { beginCapture(.image, .region) },
      FooterItem(
        title: "Capture current screen",
        isVisible: false, shortcutName: .captureScreen
      ) { beginCapture(.image, .screen) },
      FooterItem(
        title: "Capture window",
        isVisible: false, shortcutName: .captureWindow
      ) { beginCapture(.image, .window) },
      FooterItem(
        title: "Scrolling capture",
        isVisible: false, shortcutName: .captureScroll
      ) { beginCapture(.image, .scrolling) },
      FooterItem(
        title: "Pick color from screen",
        isVisible: true, shortcutName: .pickColor
      ) {
        if Thread.isMainThread {
          MainActor.assumeIsolated {
            AppState.shared.popup.close()
            DesktopColorPicker.shared.toggle()
          }
        } else {
          Task { @MainActor in
            AppState.shared.popup.close()
            DesktopColorPicker.shared.toggle()
          }
        }
      },
      FooterItem(
        title: "Recognize region",
        isVisible: false, shortcutName: .recognizeRegion
      ) { beginCapture(.text, .region) },
      FooterItem(
        title: "Translate region",
        isVisible: false, shortcutName: .translateRegion
      ) { beginCapture(.translation, .region) },
      FooterItem(
        title: "preferences",
        shortcuts: [KeyShortcut(key: .comma)]
      ) {
        Task { @MainActor in
          AppState.shared.openPreferences()
        }
      },
      FooterItem(
        title: "about",
        help: "about_tooltip"
      ) {
        AppState.shared.openAbout()
      },
      FooterItem(
        title: "quit",
        shortcuts: [KeyShortcut(key: .q)],
        help: "quit_tooltip"
      ) {
        AppState.shared.quit()
      }
    ]
    let captureItems = items.filter { !$0.isVisible && $0.shortcutName != nil }
    items.insert(FooterItem(title: "Capture", submenu: captureItems) {}, at: 2)
    shortcutObserver = NotificationCenter.default.addObserver(
      forName: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"),
      object: nil,
      queue: .main
    ) { [weak self] notification in
      let changedName = notification.userInfo?["name"] as? HotKeys.Name
      MainActor.assumeIsolated {
        self?.refreshShortcuts(for: changedName)
      }
    }
  }
}
