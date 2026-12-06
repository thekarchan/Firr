import SwiftUI

struct IgnoreRegexpsSettingsView: View {
  @Preference(.ignoreRegexp) private var ignoredRegexps

  @FocusState private var focus: String.ID?
  @State private var edit = ""
  @State private var selection = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      List(selection: $selection) {
        ForEach(ignoredRegexps) { regexp in
          TextField("", text: Binding(
            get: { regexp },
            set: {
              guard !$0.isEmpty, regexp != $0 else { return }
              edit = $0
            })
          )
          .frame(height: 32)
          .padding(.horizontal, 5)
          .onSubmit {
            remove(regexp)
            ignoredRegexps.append(edit)
          }.focused($focus, equals: regexp)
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
            ignoredRegexps.append("^[a-zA-Z0-9]{50}$")
            focus = "^[a-zA-Z0-9]{50}$"
          }
          Button("", systemImage: "minus") {
            remove(selection)
          }
          .disabled(selection.isEmpty)
        }
        .frame(width: 50)

        Spacer()
      }

      Text("IgnoredRegexpsDescription", tableName: "IgnoreSettings")
        .fixedSize(horizontal: false, vertical: true)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(12)
  }

  private func remove(_ regexp: String?) {
    guard let regexp else { return }

    ignoredRegexps.removeAll(where: { $0 == regexp })
  }
}

#Preview {
  IgnoreRegexpsSettingsView()
    .environment(\.locale, .init(identifier: "en"))
}
