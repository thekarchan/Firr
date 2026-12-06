import SwiftData
import SwiftUI

struct ContentView: View {
  @State private var appState = AppState.shared
  @State private var modifierFlags = ModifierFlags()
  @State private var scenePhase: ScenePhase = .background

  @FocusState private var searchFocused: Bool
  @State private var presentationGeneration = AppState.shared.popup.presentationGeneration

  var body: some View {
    ZStack {
      if #available(macOS 26.0, *) {
        GlassEffectView()
      } else {
        VisualEffectView()
      }

      KeyHandlingView(searchFocused: $searchFocused) {
        VStack(spacing: 0) {
          SlideoutView(controller: appState.preview) {
            HeaderView(
              controller: appState.preview,
              searchFocused: $searchFocused
            )

            VStack(alignment: .leading, spacing: 0) {
              HistoryListView()

              FooterView(footer: appState.footer)
            }
            .animation(FirrAnimation.snappy, value: appState.history.items)
            .animation(
              FirrAnimation.snappy,
              value: appState.history.pasteStack?.id
            )
            .padding(.horizontal, Popup.horizontalPadding)
            .onAppear {
              if appState.popup.isCurrentPresentation(presentationGeneration), !appState.isEditingItem {
                searchFocused = true
              }
              if appState.appDelegate?.panel?.isKeyWindow == true { scenePhase = .active }
            }
            .onMouseMove {
              guard appState.popup.isCurrentPresentation(presentationGeneration) else { return }
              appState.popup.noteInteraction()
              appState.navigator.isKeyboardNavigating = false
            }
          } slideout: {
            SlideoutContentView()
          }
          .frame(minHeight: 0)
          .layoutPriority(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .animation(FirrAnimation.snappy, value: appState.searchVisible)
    .environment(appState)
    .environment(modifierFlags)
    .environment(\.scenePhase, scenePhase)
    .onChange(of: appState.isEditingItem) { _, isEditingItem in
      guard appState.popup.isCurrentPresentation(presentationGeneration) else { return }
      // A sheet's text controls otherwise remain the logical focus target after
      // dismissal, preventing the popup's key handler from receiving shortcuts.
      searchFocused = !isEditingItem
    }
    .onChange(of: searchFocused) { _, newValue in
      guard appState.popup.isCurrentPresentation(presentationGeneration) else { return }
      if !newValue || !appState.popup.presentationHasInteraction || appState.isSearchFocused {
        appState.isSearchFocused = newValue
      }
    }
    // FloatingPanel is not a scene, so let's implement custom scenePhase..
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
      guard !appState.isEditingItem, appState.popup.isCurrentPresentation(presentationGeneration) else { return }

      if let window = $0.object as? NSWindow,
         let bundleIdentifier = Bundle.main.bundleIdentifier,
         window.identifier == NSUserInterfaceItemIdentifier(bundleIdentifier) {
        scenePhase = .active
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
      guard !appState.isEditingItem, appState.popup.isCurrentPresentation(presentationGeneration) else { return }

      if let window = $0.object as? NSWindow,
         let bundleIdentifier = Bundle.main.bundleIdentifier,
         window.identifier == NSUserInterfaceItemIdentifier(bundleIdentifier) {
        scenePhase = .background
        modifierFlags.flags = []
      }
    }
  }
}

#Preview {
  ContentView()
    .environment(\.locale, .init(identifier: "en"))
    .modelContainer(Storage.shared.container)
}
