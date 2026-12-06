import SwiftUI

struct FooterItemView: View {
  @Bindable var item: FooterItem
  @Preference(.captureModuleEnabled) private var captureEnabled
  @Preference(.ocrModuleEnabled) private var ocrEnabled
  @Environment(AppState.self) private var appState

  var body: some View {
    ConfirmationView(item: item) {
      ListItemView(
        id: item.id,
        selectionId: item.id,
        shortcuts: item.shortcuts,
        isSelected: item.isSelected,
        accessibilityLabel: NSLocalizedString(item.title, comment: "")
      ) {
        Text(LocalizedStringKey(item.title))
      }
      .overlay(alignment: .trailing) {
        if !item.submenu.isEmpty {
          Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.trailing, 10)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
      }
      .background {
        if !item.submenu.isEmpty { FooterSubmenuAnchor(item: item) }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(NSLocalizedString(item.title, comment: "")))
    }
    .disabled(!item.isEnabled(captureEnabled: captureEnabled, ocrEnabled: ocrEnabled))
    .onHover { hovering in
      if hovering && appState.preview.state.isOpen {
        appState.preview.togglePreview()
      }
    }
  }
}

/// SwiftUI owns the footer row; AppKit supplies hover-triggered menu tracking and screen-edge placement.
private struct FooterSubmenuAnchor: NSViewRepresentable {
  let item: FooterItem

  func makeNSView(context: Context) -> FooterSubmenuAnchorView { FooterSubmenuAnchorView(item: item) }
  func updateNSView(_ view: FooterSubmenuAnchorView, context: Context) {}
  static func dismantleNSView(_ view: FooterSubmenuAnchorView, coordinator: ()) {
    view.dismissSubmenu()
    view.item.action = {}
  }
}

/// Keep the row, actual menu, and the small horizontal crossing gap interactive.
/// A keyboard-opened menu stays open until the pointer is actually used.
nonisolated struct FooterSubmenuHoverState {
  static let exitDelay: Duration = .milliseconds(180)
  private let initialPointer: CGPoint
  private var followsPointer: Bool
  private var exitDeadline: ContinuousClock.Instant?

  init(pointer: CGPoint, followsPointer: Bool) {
    initialPointer = pointer; self.followsPointer = followsPointer
  }

  mutating func shouldDismiss(pointer: CGPoint, row: CGRect, submenu: CGRect,
                              now: ContinuousClock.Instant = .now) -> Bool {
    guard !submenu.isEmpty else { return false }
    let opensRight = submenu.midX >= row.midX
    let rowEdge = opensRight ? row.maxX : row.minX
    let menuEdge = opensRight ? submenu.minX : submenu.maxX
    let bridge = CGRect(x: min(rowEdge, menuEdge), y: row.minY - 4,
      width: abs(menuEdge - rowEdge), height: row.height + 8)
    if row.insetBy(dx: -2, dy: -2).contains(pointer)
      || submenu.insetBy(dx: -4, dy: -4).contains(pointer) || bridge.contains(pointer) {
      followsPointer = true; exitDeadline = nil
      return false
    }
    if !followsPointer {
      guard hypot(pointer.x - initialPointer.x, pointer.y - initialPointer.y) > 1 else { return false }
      followsPointer = true
    }
    if let exitDeadline { return now >= exitDeadline }
    exitDeadline = now.advanced(by: Self.exitDelay)
    return false
  }
}

final class FooterSubmenuAnchorView: NSView, NSMenuItemValidation {
  let item: FooterItem
  private var isHovered = false
  private var pendingItem: FooterItem?
  private var isPresenting = false
  private var hoverTimer: Timer?
  private var hoverState: FooterSubmenuHoverState?
  private let pointerLocation: @MainActor () -> CGPoint

  init(item: FooterItem, pointerLocation: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation }) {
    self.item = item
    self.pointerLocation = pointerLocation
    super.init(frame: .zero)
    item.action = { [weak self] in self?.showSubmenu() }
  }
  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { dismissSubmenu() }
    super.viewWillMove(toWindow: newWindow)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.isHovered else { return }
      self.showSubmenu(openedByHover: true)
    }
  }
  override func mouseExited(with event: NSEvent) { isHovered = false }

  func makeMenu() -> NSMenu {
    let menu = NSMenu(title: NSLocalizedString(item.title, comment: ""))
    for child in item.submenu {
      if child.shortcutName == .recognizeRegion { menu.addItem(.separator()) }
      let shortcut = child.shortcutName?.shortcut
      let entry = NSMenuItem(title: NSLocalizedString(child.title, comment: ""),
        action: #selector(choose(_:)), keyEquivalent: shortcut.map(Self.keyEquivalent) ?? "")
      entry.keyEquivalentModifierMask = shortcut?.modifiers ?? []
      entry.identifier = child.shortcutName.map { NSUserInterfaceItemIdentifier($0.rawValue) }
      entry.target = self
      entry.representedObject = child
      entry.isEnabled = child.isEnabled
      menu.addItem(entry)
    }
    return menu
  }

  private static func keyEquivalent(_ shortcut: HotKeys.Shortcut) -> String {
    let special: [Int: Int] = [36: 13, 76: 3, 48: 9, 49: 32, 51: 8, 53: 27,
      126: NSUpArrowFunctionKey, 125: NSDownArrowFunctionKey, 123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey,
      116: NSPageUpFunctionKey, 121: NSPageDownFunctionKey, 115: NSHomeFunctionKey, 119: NSEndFunctionKey]
    if let value = special[shortcut.carbonKeyCode], let scalar = UnicodeScalar(value) { return String(scalar) }
    let functionCodes = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    if let index = functionCodes.firstIndex(of: shortcut.carbonKeyCode), let scalar = UnicodeScalar(NSF1FunctionKey + index) {
      return String(scalar)
    }
    return KeyboardMap.shared.currentASCIICapableCharacter(for: shortcut.carbonKeyCode, modifiers: .cocoa([]))?.lowercased() ?? ""
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { (menuItem.representedObject as? FooterItem)?.isEnabled == true }

  @objc private func choose(_ sender: NSMenuItem) {
    guard let child = sender.representedObject as? FooterItem, child.isEnabled else { return }
    pendingItem = child
    menu?.cancelTracking()
  }

  func dismissSubmenu() {
    hoverTimer?.invalidate(); hoverTimer = nil; hoverState = nil
    menu?.cancelTrackingWithoutAnimation()
  }

  private func monitorPointer() {
    guard let submenu = menu, let window, window.isVisible else { dismissSubmenu(); return }
    let row = window.convertToScreen(convert(bounds, to: nil))
    if hoverState?.shouldDismiss(pointer: pointerLocation(), row: row, submenu: submenu.accessibilityFrame()) == true {
      dismissSubmenu()
    }
  }

  func showSubmenu(openedByHover: Bool = false) {
    guard window?.isVisible == true, !isPresenting else { return }
    isPresenting = true
    pendingItem = nil
    let appState = AppState.shared
    appState.isPresentingFooterSubmenu = true
    let submenu = makeMenu()
    menu = submenu
    hoverState = FooterSubmenuHoverState(pointer: pointerLocation(),
      followsPointer: openedByHover || NSApp.currentEvent?.type != .keyDown)
    // NSMenu runs a nested event-tracking loop; ordinary async delays may not run there.
    let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.monitorPointer() }
    }
    hoverTimer = timer
    RunLoop.main.add(timer, forMode: .eventTracking)
    RunLoop.main.add(timer, forMode: .common)
    submenu.popUp(positioning: nil, at: NSPoint(x: bounds.maxX + 4, y: bounds.maxY), in: self)
    timer.invalidate(); hoverTimer = nil; hoverState = nil
    menu = nil
    isPresenting = false
    appState.isPresentingFooterSubmenu = false
    if let chosen = pendingItem {
      pendingItem = nil
      // Finish menu tracking and close the history panel before capture/recognition starts.
      appState.popup.close()
      DispatchQueue.main.async { if chosen.isEnabled { chosen.action() } }
    } else if window?.isKeyWindow == false {
      appState.popup.close()
    }
  }
}
