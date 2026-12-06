import SwiftUI

struct IgnoreSettingsPane: View {
  private enum Page: String, CaseIterable {
    case applications = "ApplicationsTab"
    case pasteboardTypes = "PasteboardTypesTab"
    case regexps = "RegexpTab"
  }
  @State private var selection = Page.applications

  var body: some View {
    SettingsUI.Container {
      VStack(spacing: 12) {
        Picker(selection: $selection) {
          ForEach(Page.allCases, id: \.self) { page in
            Text(LocalizedStringKey(page.rawValue), tableName: "IgnoreSettings").tag(page)
          }
        } label: {
          Text("Title", tableName: "IgnoreSettings")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // Keep each page's editing state while excluding inactive controls from
        // keyboard interaction and accessibility. Avoid nested NSTabView layout.
        ZStack {
          page(.applications) { IgnoreApplicationsSettingsView() }
          page(.pasteboardTypes) { IgnorePasteboardTypesSettingsView() }
          page(.regexps) { IgnoreRegexpsSettingsView() }
        }
      }
      .frame(maxWidth: .infinity, minHeight: 400)
    }
  }

  private func page<Content: View>(_ page: Page, @ViewBuilder content: () -> Content) -> some View {
    content()
      .opacity(selection == page ? 1 : 0)
      .disabled(selection != page)
      .allowsHitTesting(selection == page)
      .accessibilityHidden(selection != page)
  }
}

#Preview {
  IgnoreSettingsPane()
    .environment(\.locale, .init(identifier: "en"))
}
