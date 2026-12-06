import SwiftUI

struct SearchFieldView: View {
  var placeholder: LocalizedStringKey
  @Binding var query: String

  @Environment(AppState.self) private var appState
  @State private var presentationGeneration = AppState.shared.popup.presentationGeneration

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: Popup.cornerRadius, style: .continuous)
        .fill(Color.secondary)
        .opacity(0.1)
        .frame(height: 23)

      HStack {
        Image(systemName: "magnifyingglass")
          .frame(width: 11, height: 11)
          .padding(.leading, 5)
          .opacity(0.8)
          .accessibilityHidden(true)

        TextField(placeholder, text: $query)
          .accessibilityIdentifier("history-search-field")
          .disableAutocorrection(true)
          .lineLimit(1)
          .textFieldStyle(.plain)
          .onSubmit {
            guard appState.popup.isCurrentPresentation(presentationGeneration),
                  let event = NSApp.currentEvent else { return }
            _ = appState.popup.routeHistoryKey(event)
          }
          .onChange(of: query) {
            guard appState.popup.isCurrentPresentation(presentationGeneration) else { return }
            appState.isSearchFocused = true
          }

        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .frame(width: 11, height: 11)
              .padding(.trailing, 5)
          }
          .buttonStyle(.plain)
          .opacity(0.9)
          .firrHelp(NSLocalizedString("search_clear_accessibility_label", comment: ""))
          .accessibilityLabel(Text("search_clear_accessibility_label"))
        }
      }
    }
    .simultaneousGesture(TapGesture().onEnded {
      guard appState.popup.isCurrentPresentation(presentationGeneration) else { return }
      appState.isSearchFocused = true
    })
  }
}

#Preview {
  return List {
    SearchFieldView(placeholder: "search_placeholder", query: .constant(""))
    SearchFieldView(placeholder: "search_placeholder", query: .constant("search"))
  }
  .frame(width: 300)
  .environment(\.locale, .init(identifier: "en"))
}
