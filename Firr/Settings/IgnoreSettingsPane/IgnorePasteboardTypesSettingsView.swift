import SwiftUI

struct IgnorePasteboardTypesSettingsView: View {
  @Preference(.ignoredPasteboardTypes) private var ignoredPasteboardTypes

  @FocusState private var focus: String.ID?
  @State private var edit = ""
  @State private var selection = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      List(selection: $selection) {
        ForEach(ignoredPasteboardTypes.sorted()) { type in
          TextField("", text: Binding(
            get: { type },
            set: {
              guard !$0.isEmpty, type != $0 else { return }
              edit = $0
            })
          )
          .frame(height: 32)
          .padding(.horizontal, 5)
          .onSubmit {
            remove(type)
            ignoredPasteboardTypes.insert(edit)
          }
          .focused($focus, equals: type)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.15), lineWidth: 1))
      .onDeleteCommand {
        remove(selection)
      }

      HStack {
        ControlGroup {
          Button("", systemImage: "plus") {
            ignoredPasteboardTypes.insert("xxx.yyy.zzz")
            focus = "xxx.yyy.zzz"
          }
          Button("", systemImage: "minus") {
            remove(selection)
          }
          .disabled(selection.isEmpty)
        }
        .frame(width: 50)

        Spacer()

        Button {
          Preferences.reset(.ignoredPasteboardTypes)
        } label: {
          Text("IgnoredPasteboardTypesReset", tableName: "IgnoreSettings")
        }
      }

      Text("IgnoredPasteboardTypesDescription", tableName: "IgnoreSettings")
        .fixedSize(horizontal: false, vertical: true)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(12)
  }

  private func remove(_ type: String?) {
    guard let type else { return }

    ignoredPasteboardTypes.remove(type)
  }
}

#Preview {
  IgnorePasteboardTypesSettingsView()
    .environment(\.locale, .init(identifier: "en"))
}
