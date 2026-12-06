import SwiftUI

private struct HoverSelectionModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  var id: UUID
  @State private var presentationGeneration = AppState.shared.popup.presentationGeneration

  func body(content: Content) -> some View {
    content.onHover { hovering in
      if hovering && appState.popup.isCurrentPresentation(presentationGeneration) { appState.hoverSelection(id: id) }
    }
  }
}

extension View {
  func hoverSelectionId(_ id: UUID) -> some View {
    modifier(HoverSelectionModifier(id: id))
  }
}
