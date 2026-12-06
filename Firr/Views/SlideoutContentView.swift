import SwiftUI

struct SlideoutContentView: View {
  @Environment(\.scenePhase) private var scenePhase
  @Environment(AppState.self) var appState

  var body: some View {
    VStack {
      ToolbarView()

      if scenePhase == .active, let item = appState.navigator.leadHistoryItem {
        PreviewItemView(item: item)
      } else if scenePhase == .active, let pasteStack = appState.history.pasteStack,
        appState.navigator.pasteStackSelected {
        PasteStackPreviewView(pasteStack: pasteStack)
      } else {
        EmptyView()
      }
    }
    .padding(.horizontal)
    .padding(.bottom)
    .padding(.top, Popup.verticalPadding)
  }

}
