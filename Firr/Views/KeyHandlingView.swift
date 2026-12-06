import SwiftUI

struct KeyHandlingView<Content: View>: View {
  @FocusState.Binding var searchFocused: Bool
  @ViewBuilder let content: () -> Content
  @Environment(AppState.self) private var appState
  @State private var presentationGeneration = AppState.shared.popup.presentationGeneration

  var body: some View {
    content()
      .onChange(of: appState.searchFocusRequest) { _, _ in
        if appState.popup.isCurrentPresentation(presentationGeneration) { searchFocused = true }
      }
      .onKeyPress { _ in
        guard appState.popup.isCurrentPresentation(presentationGeneration),
              let event = NSApp.currentEvent else { return .ignored }
        return appState.popup.routeHistoryKey(event) ? .handled : .ignored
      }
  }
}

/// Both the local event monitor and SwiftUI fallback use the same command path.
@MainActor enum HistoryKeyRouter {
  static func isTextEditingShortcut(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    guard flags == .command || flags == [.command, .shift] else { return false }
    let key = KeyboardLayout.current.commandSwitchesToQWERTY && flags.contains(.command)
      ? Key(QWERTYKeyCode: Int(event.keyCode)) : KeyboardMap.shared.key(for: Int(event.keyCode))
    guard let key else { return false }
    return flags == .command && [Key.a, .c, .v, .x, .z].contains(key)
      || flags == [.command, .shift] && key == .z
  }

  static func handle(_ event: NSEvent, appState: AppState = .shared, hasMarkedText: Bool = false,
                     hasTextInputFocus: Bool = false) -> Bool {
    guard event.type == .keyDown, !appState.isEditingItem, !hasMarkedText else { return false }
    if hasTextInputFocus && isTextEditingShortcut(event) { return false }
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    let chord = KeyChord(event)
    if chord != .unknown && chord != .ignored ||
        !event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
      appState.popup.noteInteraction()
      appState.history.finishPendingSearchForInput()
    }
    switch chord {
    case .clearHistory:
      if let item = appState.footer.items.first(where: { $0.title == "clear" }),
         item.confirmation != nil,
         let suppressConfirmation = item.suppressConfirmation {
        if suppressConfirmation.wrappedValue {
          item.action()
        } else {
          item.showConfirmation = true
        }
        return true
      } else {
        return false
      }
    case .clearHistoryAll:
      if let item = appState.footer.items.first(where: { $0.title == "clear_all" }),
         item.confirmation != nil,
         let suppressConfirmation = item.suppressConfirmation {
        if suppressConfirmation.wrappedValue {
          item.action()
        } else {
          item.showConfirmation = true
        }
        return true
      } else {
        return false
      }
    case .clearSearch:
      appState.history.searchQuery = ""
      return true
    case .deleteCurrentItem:
      if appState.navigator.pasteStackSelected {
        appState.removePasteStack()
      } else {
        appState.deleteSelection()
      }
      return true
    case .deleteOneCharFromSearch:
      appState.requestSearchFocus()
      _ = appState.history.searchQuery.popLast()
      return true
    case .deleteLastWordFromSearch:
      appState.requestSearchFocus()
      let newQuery = appState.history.searchQuery.split(separator: " ").dropLast().joined(separator: " ")
      if newQuery.isEmpty {
        appState.history.searchQuery = ""
      } else {
        appState.history.searchQuery = "\(newQuery) "
      }

      return true
    case .moveToNext:
      guard NSApp.characterPickerWindow == nil else {
        return false
      }

      appState.isSearchFocused = false
      appState.navigator.highlightNext()
      return true
    case .moveToLast:
      guard NSApp.characterPickerWindow == nil else {
        return false
      }

      appState.isSearchFocused = false
      appState.navigator.highlightLast()
      return true
    case .moveToPrevious:
      guard NSApp.characterPickerWindow == nil else {
        return false
      }

      if appState.navigator.isFirstItemHighlighted {
        appState.requestSearchFocus()
        return true
      }

      appState.isSearchFocused = false
      appState.navigator.highlightPrevious()
      return true
    case .moveToFirst:
      guard NSApp.characterPickerWindow == nil else {
        return false
      }

      appState.isSearchFocused = false
      appState.navigator.highlightFirst()
      return true
    case .extendToNext:
      guard NSApp.characterPickerWindow == nil else {
        return false
      }
      guard AppState.shared.multiSelectionEnabled else {
        return false
      }
      appState.navigator.extendHighlightToNext()
      return true
    case .extendToLast:
      guard NSApp.characterPickerWindow == nil else {
        return false
      }
      guard AppState.shared.multiSelectionEnabled else {
        return false
      }
      appState.navigator.extendHighlightToLast()
      return true
    case .extendToPrevious:
      guard NSApp.characterPickerWindow == nil else {
        return false
      }
      guard AppState.shared.multiSelectionEnabled else {
        return false
      }
      appState.navigator.extendHighlightToPrevious()
      return true
    case .extendToFirst:
      guard NSApp.characterPickerWindow == nil else {
        return false
      }
      guard AppState.shared.multiSelectionEnabled else {
        return false
      }
      appState.navigator.extendHighlightToFirst()
      return true
    case .openPreferences:
      appState.openPreferences()
      return true
    case .pinOrUnpin:
      appState.togglePin()
      return true
    case .editSelectedImage:
      appState.editSelectedImage()
      return true
    case .selectCurrentItem:
      if (modifiers == .command || modifiers == [.command, .control])
        && Preferences[.annotationModuleEnabled]
        && appState.navigator.leadHistoryItem?.hasImage == true {
        appState.editSelectedImage()
        return true
      }
      appState.select(flags: modifiers)
      return true
    case .close:
      appState.popup.close()
      return true
    case .togglePreview:
      appState.preview.togglePreview()
      return true
    case .captureRegion:
      appState.popup.close()
      ModuleCoordinator.shared.begin(.image)
      return true
    case .captureScreen:
      appState.popup.close()
      ModuleCoordinator.shared.begin(.image, mode: .screen)
      return true
    case .captureWindow:
      appState.popup.close()
      ModuleCoordinator.shared.begin(.image, mode: .window)
      return true
    case .captureScroll:
      appState.popup.close()
      ModuleCoordinator.shared.begin(.image, mode: .scrolling)
      return true
    case .pickColor:
      appState.popup.close()
      DesktopColorPicker.shared.toggle()
      return true
    case .recognizeRegion:
      appState.popup.close()
      ModuleCoordinator.shared.begin(.text)
      return true
    case .translateRegion:
      appState.popup.close()
      ModuleCoordinator.shared.begin(.translation)
      return true
    default:
      ()
    }

    if let item = appState.history.shortcutItem(for: event) {
      appState.navigator.select(item: item)
      let flags = modifiers
      let generation = appState.popup.presentationGeneration
      Task { @MainActor in
        guard appState.popup.isCurrentPresentation(generation) else { return }
        appState.history.select(item, flags: flags)
      }
      return true
    }

    return false
  }
}
