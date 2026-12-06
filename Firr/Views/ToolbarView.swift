import SwiftUI

private struct KeyboardShortcutHelpModifier: ViewModifier {
  let name: HotKeys.Name?
  let functionName: String

  // Use the same localized description for visual help and the accessibility label.
  private var resolvedText: String {
    let cleanName = functionName.trimmingCharacters(in: CharacterSet(charactersIn: ".。"))
    if let name, let shortcut = HotKeys.Shortcut(name: name) {
      return "\(cleanName) (\(shortcut.description))"
    }
    return cleanName
  }

  func body(content: Content) -> some View {
    content
      .firrHelp(resolvedText)
      .accessibilityLabel(Text(resolvedText))
  }
}

extension View {
  func shortcutKeyHelp(
    name: HotKeys.Name? = nil,
    key: String? = nil,
    tableName: String = "PreviewItemView",
    replacementKey: String = "",
    title: String? = nil
  ) -> some View {
    let resolvedTitle: String
    if let title {
      resolvedTitle = title
    } else if let key {
      resolvedTitle = NSLocalizedString(key, tableName: tableName, comment: "")
    } else {
      resolvedTitle = ""
    }

    return self.modifier(
      KeyboardShortcutHelpModifier(
        name: name,
        functionName: resolvedTitle
      )
    )
  }
}

struct ToolbarButton<Label: View>: View {
  let action: @MainActor () -> Void
  let label: () -> Label

  var body: some View {
    Button(action: action) {
      label()
        .frame(width: 23, height: 23, alignment: .center)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .excludeFromWindowMovableByBackground()
  }
}

struct ToolbarView: View {
  @Preference(.ocrModuleEnabled) private var ocrEnabled
  @State private var appState = AppState.shared
  @State private var editingItem: HistoryItemDecorator?

  @Namespace var unionNamespace

  enum Section: Hashable {
    case itemOptions
  }

  private var shouldUnpin: Bool {
    return appState.navigator.selection.items.allSatisfy { $0.isPinned }
  }

  private var pinActionDisabled: Bool {
    return appState.navigator.selection.items.contains { $0.isPinned }
      && appState.navigator.selection.items.contains { !$0.isPinned }
  }

  private var selectedImageItem: HistoryItemDecorator? {
    guard appState.navigator.selection.count == 1,
          let item = appState.navigator.selection.first,
          item.hasImage else {
      return nil
    }

    return item
  }

  private var editItemEnabled: Bool {
    guard appState.navigator.selection.count == 1 else { return false }
    guard let item = appState.navigator.selection.first else { return false }
    return item.hasPlainText || item.hasRichText || item.hasImage
  }

  private var editableItem: HistoryItemDecorator? {
    guard editItemEnabled else { return nil }
    return appState.navigator.selection.first
  }

  var body: some View {
    HStack(alignment: .center, spacing: 0) {
      if !appState.navigator.selection.isEmpty {
        Spacer()

        if selectedImageItem != nil {
          ToolbarButton {
            guard let item = selectedImageItem else { return }
            ModuleCoordinator.shared.copyRecognizedText(for: item.item)
          } label: {
            Image(systemName: "text.viewfinder")
          }
          .disabled(!ocrEnabled)
          .shortcutKeyHelp(title: NSLocalizedString("CopyExtractedText", tableName: "PreviewItemView", comment: ""))
          .accessibilityIdentifier("copy-recognized-text")
        }

        ToolbarButton {
          withAnimation(FirrAnimation.snappy) {
            appState.togglePin()
          }
        } label: {
          if (appState.navigator.selection.items.allSatisfy { $0.isPinned }) {
            Image(systemName: "pin.slash.fill")
          } else {
            Image(systemName: "pin")
          }
        }
        .disabled(pinActionDisabled)
        .shortcutKeyHelp(
          name: .pin,
          title: shouldUnpin
            ? NSLocalizedString("history_item_unpin_action", comment: "")
            : NSLocalizedString("history_item_pin_action", comment: "")
        )

        ToolbarButton {
          appState.isEditingItem = true
          editingItem = editableItem
        } label: {
          Image(systemName: "pencil.and.list.clipboard")
        }
        .disabled(!editItemEnabled)
        .shortcutKeyHelp(title: NSLocalizedString("EditItem", tableName: "PreviewItemView", comment: ""))
        .accessibilityIdentifier("edit-item")

        ToolbarButton {
          appState.deleteSelection()
        } label: {
          Image(systemName: "trash")
        }
        .shortcutKeyHelp(
          name: .delete,
          title: NSLocalizedString("history_item_delete_action", comment: "")
        )
      }

      if appState.navigator.pasteStackSelected {
        ToolbarButton {
          appState.removePasteStack()
        } label: {
          Image(systemName: "stop")
        }
        .shortcutKeyHelp(title: NSLocalizedString("toolbar_remove_paste_stack_action", comment: ""))
      }
    }
    .sheet(item: $editingItem, onDismiss: {
      finishEditingPinnedItem()
    }) { item in
      ItemEditorView(for: item)
    }
  }

  private func finishEditingPinnedItem() {
    editingItem = nil
    appState.isEditingItem = false
  }
}
