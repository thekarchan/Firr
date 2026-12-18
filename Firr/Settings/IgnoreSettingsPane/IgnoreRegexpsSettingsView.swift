import SwiftUI

struct IgnoreRegexpsSettingsView: View {
  @Preference(.ignoreRegexp) private var ignoredRegexps

  var body: some View {
    IgnoreEditableListView(
      items: ignoredRegexps,
      placeholder: "^[a-zA-Z0-9]{50}$",
      descriptionKey: "IgnoredRegexpsDescription",
      onAdd: { ignoredRegexps.append($0) },
      onReplace: { old, new in
        ignoredRegexps.removeAll { $0 == old }
        ignoredRegexps.append(new)
      },
      onRemove: { target in ignoredRegexps.removeAll { $0 == target } },
      trailingControl: { EmptyView() }
    )
  }
}

#Preview {
  IgnoreRegexpsSettingsView()
    .environment(\.locale, .init(identifier: "en"))
}
