import SwiftUI

struct StorageSettingsPane: View {
  @Preference(.enabledPasteboardTypes) private var enabledPasteboardTypes
  @Preference(.size) private var size
  @Preference(.sortBy) private var sortBy

  private let services = SettingsServices.shared

  private func binding(for type: StorageType) -> Binding<Bool> {
    Binding(
      get: { enabledPasteboardTypes.isSuperset(of: type.types) },
      set: { enabled in
        if enabled { enabledPasteboardTypes.formUnion(type.types) }
        else { enabledPasteboardTypes.subtract(type.types) }
      }
    )
  }

  var body: some View {
    SettingsUI.Container {
      // 1. Content to save
      SettingsUI.Card {
        Label(Text("Save", tableName: "StorageSettings"), systemImage: "tray.and.arrow.down")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          Toggle(isOn: binding(for: .files), label: { Text("Files", tableName: "StorageSettings") })
          Toggle(isOn: binding(for: .images), label: { Text("Images", tableName: "StorageSettings") })
          Toggle(isOn: binding(for: .text), label: { Text("Text", tableName: "StorageSettings") })
          Text("SaveDescription", tableName: "StorageSettings")
            .fixedSize(horizontal: false, vertical: true)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      // 2. Capacity & Usage Stats
      SettingsUI.Card {
        Label(Text("Size", tableName: "StorageSettings"), systemImage: "chart.bar.xaxis")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          SettingsUI.NumericStepperRow(
            "Size",
            tableName: "StorageSettings",
            tooltip: NSLocalizedString("SizeTooltip", tableName: "StorageSettings", comment: ""),
            value: $size,
            range: 1...999
          )

          Divider()

          SettingsUI.Row {
            Text("CurrentSizeTooltip", tableName: "StorageSettings")
              .font(.subheadline)
          } control: {
            Text(services.storageSize.isEmpty ? "—" : services.storageSize)
              .font(.subheadline.monospacedDigit())
              .foregroundStyle(.secondary)
              .padding(.horizontal, 8)
              .frame(height: 24)
              .background(Color(nsColor: .controlBackgroundColor))
              .clipShape(RoundedRectangle(cornerRadius: 6))
              .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.15), lineWidth: 1))
          }
        }
      }

      // 3. Sorting
      SettingsUI.Card {
        Label(Text("SortBy", tableName: "StorageSettings"), systemImage: "arrow.up.arrow.down")
          .font(.headline)
      } content: {
        SettingsUI.Row {
          Text("SortBy", tableName: "StorageSettings")
        } control: {
          Picker("", selection: $sortBy) {
            ForEach(Sorter.By.allCases) { mode in
              Text(mode.description)
            }
          }
          .labelsHidden()
          .fixedSize()
          .help(NSLocalizedString("SortByTooltip", tableName: "StorageSettings", comment: ""))
          .accessibilityLabel(Text("SortBy", tableName: "StorageSettings"))
        }
      }
    }
    .onAppear {
      services.refreshStorage()
    }
  }
}

#Preview {
  StorageSettingsPane()
    .environment(\.locale, .init(identifier: "en"))
}
