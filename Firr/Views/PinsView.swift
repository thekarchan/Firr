import SwiftUI
import UniformTypeIdentifiers

private enum PinReorderDrag {
  static let contentType = UTType(exportedAs: "com.thekarchan.Firr.pin-reorder")
}

struct PinsView: View {
  @Environment(AppState.self) private var appState

  var items: [HistoryItemDecorator]
  @State private var draggedItems: [HistoryItemDecorator] = []

  private var isDragAndDropEnabled: Bool {
    appState.history.searchQuery.isEmpty
  }

  var body: some View {
    LazyVStack(spacing: 0) {
      if isDragAndDropEnabled {
        historyList(for: items, draggable: true)
        .draggableContainer(
          items: items,
          contentType: PinReorderDrag.contentType,
          dragPreview: { draggedItems in
            historyList(for: draggedItems, draggable: false)
            .background(.regularMaterial)
            .clipShape(SelectionAppearance.none.rect(cornerRadius: Popup.cornerRadius))
          },
          selection: Binding(
            get: { appState.navigator.selection },
            set: { appState.navigator.selection = $0 }
          ),
          draggedItems: $draggedItems,
          moveAction: { source, destination in
            withAnimation(FirrAnimation.snappy) {
              move(from: source, to: destination)
            }
          }
        )
      } else {
        historyList(for: items, draggable: false)
      }
    }
    .excludeFromWindowMovableByBackground()
  }

  private func historyList(for listItems: [HistoryItemDecorator], draggable: Bool) -> some View {
    MultipleSelectionListView(items: listItems) { prev, item, next, index in
      let row = HistoryItemView(item: item, previous: prev, next: next, index: index)
      if draggable {
        row.draggableItem(item)
      } else {
        row
      }
    }
  }

  func move(from source: IndexSet, to destination: Int) {
    appState.history.movePin(from: source, to: destination)
  }
}
