import SwiftUI

struct IgnoreEditableListView<Trailing: View>: View {
  let items: [String]
  let placeholder: String
  let descriptionKey: LocalizedStringKey
  let onAdd: (String) -> Void
  let onReplace: (String, String) -> Void
  let onRemove: (String) -> Void
  @ViewBuilder let trailingControl: () -> Trailing

  @FocusState private var focus: String.ID?
  @State private var edit = ""
  @State private var selection = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      List(selection: $selection) {
        ForEach(items) { item in
          TextField("", text: Binding(
            get: { item },
            set: {
              guard !$0.isEmpty, item != $0 else { return }
              edit = $0
            })
          )
          .frame(height: 32)
          .padding(.horizontal, 5)
          .onSubmit {
            onReplace(item, edit)
          }
          .focused($focus, equals: item)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.15), lineWidth: 1))
      .onDeleteCommand { onRemove(selection) }

      HStack {
        ControlGroup {
          Button("", systemImage: "plus") {
            onAdd(placeholder)
            focus = placeholder
          }
          Button("", systemImage: "minus") {
            onRemove(selection)
          }
          .disabled(selection.isEmpty)
        }
        .frame(width: 50)

        Spacer()
        trailingControl()
      }

      Text(descriptionKey, tableName: "IgnoreSettings")
        .fixedSize(horizontal: false, vertical: true)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(12)
  }
}

struct IgnorePasteboardTypesSettingsView: View {
  @Preference(.ignoredPasteboardTypes) private var ignoredPasteboardTypes

  var body: some View {
    IgnoreEditableListView(
      items: ignoredPasteboardTypes.sorted(),
      placeholder: "xxx.yyy.zzz",
      descriptionKey: "IgnoredPasteboardTypesDescription",
      onAdd: { ignoredPasteboardTypes.insert($0) },
      onReplace: { old, new in
        ignoredPasteboardTypes.remove(old)
        ignoredPasteboardTypes.insert(new)
      },
      onRemove: { ignoredPasteboardTypes.remove($0) }
    ) {
      Button {
        Preferences.reset(.ignoredPasteboardTypes)
      } label: {
        Text("IgnoredPasteboardTypesReset", tableName: "IgnoreSettings")
      }
    }
  }
}

#Preview {
  IgnorePasteboardTypesSettingsView()
    .environment(\.locale, .init(identifier: "en"))
}
