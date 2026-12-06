import SwiftUI

struct HistoryItemView: View {
  @Preference(.annotationModuleEnabled) private var annotationEnabled
  @Bindable var item: HistoryItemDecorator
  var previous: HistoryItemDecorator?
  var next: HistoryItemDecorator?
  var index: Int

  private var selectionAppearance: SelectionAppearance {
    let previousSelected = previous?.isSelected ?? false
    let nextSelected = next?.isSelected ?? false
    switch (previousSelected, nextSelected) {
    case (true, false):
      return .topConnection
    case (false, true):
      return .bottomConnection
    case (true, true):
      return .topBottomConnection
    default:
      return .none
    }
  }

  @Preference(.showHexColorSwatch) private var showHexColorSwatch
  @Environment(\.scenePhase) private var scenePhase
  @Environment(AppState.self) private var appState

  private var colorSwatchImage: NSImage? {
    guard showHexColorSwatch else { return nil }
    return ColorImage.from(item.title)
  }

  private func performSelect() {
    if NSEvent.modifierFlags.contains(.command) && appState.multiSelectionEnabled {
      appState.navigator.addToSelection(item: item)
    } else {
      let flags = NSEvent.ModifierFlags.currentModifierFlags
      Task {
        appState.history.select(item, flags: flags)
      }
    }
  }

  var body: some View {
    ListItemView(
      id: item.id,
      selectionId: item.id,
      appIcon: item.applicationImage,
      image: item.thumbnailImage,
      imageSize: item.thumbnailLayoutSize,
      imageCaption: item.hasImage ? (item.item.ocrText.isEmpty ? item.title : item.item.ocrText).shortened(to: 100) : nil,
      accessoryImage: item.thumbnailImage != nil ? nil : colorSwatchImage,
      attributedTitle: item.attributedTitle,
      shortcuts: item.shortcuts,
      isSelected: item.isSelected,
      selectionIndex: item.multiSelectionIndex,
      selectionAppearance: selectionAppearance,
      accessibilityLabel: item.accessibilityLabel
    ) {
      Text(verbatim: item.title)
    }
    .contextMenu {
      if item.hasImage {
        Button("Edit annotations…") { AnnotationEditorCoordinator.shared.open(item: item.item) }
          .disabled(!annotationEnabled)
        Button("Copy recognized text") {
          ModuleCoordinator.shared.copyRecognizedText(for: item.item)
        }.disabled(!Preferences[.ocrModuleEnabled])
      }
      if HistoryBrowserSearch.canSearch(item.item) {
        let browsers = HistoryBrowserSearch.availableBrowsers()
        Section("Paste and Search") {
          ForEach(browsers) { browser in
            Button {
              do {
                try HistoryBrowserSearch.search(item.item, in: browser)
              } catch HistoryBrowserSearch.Failure.accessibilityRequired {
                appState.popup.close()
                OCRResultPresenter.shared.showNotice(HistoryBrowserSearch.Failure.accessibilityRequired.localizedDescription)
                Accessibility.requestAccess()
              } catch {
                OCRResultPresenter.shared.showError(error.localizedDescription)
              }
            } label: {
              Label {
                Text(verbatim: browser.name)
              } icon: {
                Image(nsImage: HistoryBrowserSearch.icon(for: browser))
                  .resizable().frame(width: 16, height: 16)
              }
            }
          }
          if browsers.isEmpty { Text("No browsers available").disabled(true) }
        }
      }
    }
    .accessibilityIdentifier("copy-history-item")
    .buttonAction(performSelect)
    .onAppear { if scenePhase == .active { item.ensureThumbnailImage() } }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { item.ensureThumbnailImage() } else { item.cleanupImages() }
    }
    .onDisappear { item.cleanupImages() }
    .accessibilityAction(named: Text(item.isPinned ? "history_item_unpin_action" : "history_item_pin_action")) {
      appState.history.togglePin(item)
    }
    .accessibilityAction(named: Text("history_item_delete_action")) {
      appState.history.delete(item)
    }
  }
}
