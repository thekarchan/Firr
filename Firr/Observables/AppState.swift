import AppKit
import Foundation
import SwiftUI

@Observable
class AppState: Sendable {
  static let shared = AppState(history: History.shared, footer: Footer())

  let multiSelectionEnabled = false

  var appDelegate: AppDelegate?
  var popup: Popup
  var history: History
  var footer: Footer
  var navigator: NavigationManager
  var preview: SlideoutController

  var isEditingItem: Bool = false
  var isSearchFocused: Bool = true {
    didSet {
      if isSearchFocused {
        preview.cancelAutoOpen()
        if preview.state.isOpen {
          preview.togglePreview(trigger: .autoOpen)
        }
      } else if oldValue, !isEditingItem, !navigator.isKeyboardNavigating,
                !navigator.isMultiSelectInProgress, !navigator.isDragAndDropInProgress,
                navigator.leadHistoryItem != nil, appDelegate?.panel?.isPresented == true {
        // SwiftUI can deliver queued search-focus changes after a row hover.
        // Restore auto-open once focus leaves search in the same pointer context.
        preview.startAutoOpen()
      }
    }
  }
  private(set) var searchFocusRequest: UInt64 = 0
  func requestSearchFocus() {
    isSearchFocused = true
    searchFocusRequest &+= 1
  }

  var isPresentingFooterSubmenu = false
  var suppressPopupAutoClose: Bool {
    return navigator.isDragAndDropInProgress || isEditingItem || isPresentingFooterSubmenu
  }

  func hoverSelection(id: UUID) {
    guard !navigator.isDragAndDropInProgress,
          history.items.contains(where: { $0.id == id }) || footer.items.contains(where: { $0.id == id }) ||
            history.pasteStack?.id == id else { return }
    popup.noteInteraction()
    isSearchFocused = false
    if !navigator.isKeyboardNavigating && !navigator.isMultiSelectInProgress {
      navigator.selectWithoutScrolling(id: id)
    } else {
      navigator.hoverSelectionWhileKeyboardNavigating = id
    }
    // The initially highlighted row has no selection change to restart its preview.
    if navigator.leadHistoryItem?.id == id && !navigator.isMultiSelectInProgress {
      preview.startAutoOpen()
    }
  }

  var searchVisible: Bool {
    if !Preferences[.showSearch] { return false }
    switch Preferences[.searchVisibility] {
    case .always: return true
    case .duringSearch: return !history.searchQuery.isEmpty
    }
  }

  var menuIconText: String {
    var title = history.firstUnpinnedItem?.text.shortened(to: 100)
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    title.unicodeScalars.removeAll(where: CharacterSet.newlines.contains)
    return title.shortened(to: 20)
  }

  private let about = About()
  private var settingsWindowController: NativeSettingsWindowController?
  // Reuse native window chrome; closed panes and their hosting graphs are still released.
  private var settingsWindowShell: NSWindow?

  init(history: History, footer: Footer) {
    self.history = history
    self.footer = footer
    popup = Popup()
    navigator = NavigationManager(history: history, footer: footer)
    preview = SlideoutController(
      onContentResize: { contentWidth in
        Preferences[.windowSize].width = contentWidth
      },
      onSlideoutResize: { previewWidth in
        Preferences[.previewWidth] = previewWidth
      })
    preview.contentWidth = Preferences[.windowSize].width
    preview.slideoutWidth = Preferences[.previewWidth]
  }

  @MainActor
  func select(flags modifierFlags: NSEvent.ModifierFlags) {
    if !navigator.selection.isEmpty {
      if navigator.isMultiSelectInProgress {
        navigator.isManualMultiSelect = false
        history.startPasteStack(selection: &navigator.selection, flags: modifierFlags)
      } else {
        history.select(navigator.selection.first, flags: modifierFlags)
      }
    } else if let item = footer.selectedItem {
      // TODO: Use item.suppressConfirmation, but it's not updated!
      if item.confirmation != nil, Preferences[.suppressClearAlert] == false {
        item.showConfirmation = true
      } else {
        item.action()
      }
    } else {
      Clipboard.shared.copyInFirr(history.searchQuery)
      history.searchQuery = ""
    }
  }

  @MainActor
  func editSelectedImage(using coordinator: AnnotationEditorCoordinator = .shared) {
    guard !isEditingItem, Preferences[.annotationModuleEnabled],
          let item = navigator.leadHistoryItem, item.hasImage else { return }
    // Capture the keyboard-highlighted item before closing releases the history UI.
    let imageItem = item.item
    popup.close()
    coordinator.open(item: imageItem)
  }

  @MainActor
  func togglePin() {
    withTransaction(Transaction()) {
      navigator.selection.forEach { _, item in
        history.togglePin(item)
      }
    }
  }

  @MainActor
  func removePasteStack() {
    history.interruptPasteStack()
    navigator.highlightFirst()
  }

  @MainActor
  func deleteSelection() {
    guard let leadItem = navigator.leadHistoryItem else { return }
    let nextUnselectedItem = history.nearestVisible(to: leadItem) { !$0.isSelected }

    withTransaction(Transaction()) {
      navigator.selection.forEach { _, item in
        history.delete(item)
      }
      navigator.select(item: nextUnselectedItem)
    }
  }

  func openAbout() {
    about.openAbout(nil)
  }

  @MainActor
  func openPreferences() { // swiftlint:disable:this function_body_length
    let startedAt = ContinuousClock.now
    IdleMemoryReclaimer.shared.cancelPending()
    if SettingsProcessRole.isEnabled {
      SettingsHostClient.shared.open { [weak self] in self?.openPreferencesInProcess(recovered: true) }
      ActionTiming.record("settings.showWindow", from: startedAt)
      return
    }
    openPreferencesInProcess()
  }

  @MainActor
  func openPreferencesInProcess(recovered: Bool = false) {
    let startedAt = ContinuousClock.now
    IdleMemoryReclaimer.shared.cancelPending()
    if settingsWindowController == nil {
      let hadShell = settingsWindowShell != nil
      settingsWindowController = NativeSettingsWindowController(panes: SettingsUI.standardPanes(), reusing: settingsWindowShell)
      settingsWindowShell = settingsWindowController?.window
      if recovered, !hadShell, let frame = SettingsHostClient.shared.lastWindowFrame { settingsWindowController?.restoreFrame(frame) }
    }
    settingsWindowController?.onClose = { [weak self] in self?.settingsWindowController = nil }
    settingsWindowController?.window?.subtitle = recovered ? NSLocalizedString("Settings recovered after a window error.", comment: "") : ""
    settingsWindowController?.show()
    settingsWindowController?.window?.orderFrontRegardless()
    ActionTiming.record("settings.showWindow", from: startedAt)
  }

  func quit() {
    NSApp.terminate(self)
  }
}
