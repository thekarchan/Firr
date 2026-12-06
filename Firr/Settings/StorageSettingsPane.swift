import SwiftUI

struct StorageSettingsPane: View {
  @Observable
  class ViewModel {
    var saveFiles = false {
      didSet {
        do {
          if saveFiles {
            Preferences[.enabledPasteboardTypes].formUnion(StorageType.files.types)
          } else {
            Preferences[.enabledPasteboardTypes].subtract(StorageType.files.types)
          }
        }
      }
    }

    var saveImages = false {
      didSet {
        do {
          if saveImages {
            Preferences[.enabledPasteboardTypes].formUnion(StorageType.images.types)
          } else {
            Preferences[.enabledPasteboardTypes].subtract(StorageType.images.types)
          }
        }
      }
    }

    var saveText = false {
      didSet {
        do {
          if saveText {
            Preferences[.enabledPasteboardTypes].formUnion(StorageType.text.types)
          } else {
            Preferences[.enabledPasteboardTypes].subtract(StorageType.text.types)
          }
        }
      }
    }

    private var observer: Preferences.Observation?

    init() {
      let types = Preferences[.enabledPasteboardTypes]
      saveFiles = types.isSuperset(of: StorageType.files.types)
      saveImages = types.isSuperset(of: StorageType.images.types)
      saveText = types.isSuperset(of: StorageType.text.types)
      observer = Preferences.observe(.enabledPasteboardTypes) { [weak self] change in
        guard let self else { return }
        self.saveFiles = change.newValue.isSuperset(of: StorageType.files.types)
        self.saveImages = change.newValue.isSuperset(of: StorageType.images.types)
        self.saveText = change.newValue.isSuperset(of: StorageType.text.types)
      }
    }

    isolated deinit {
      observer?.invalidate()
    }
  }

  @Preference(.size) private var size
  @Preference(.sortBy) private var sortBy

  @State private var viewModel = ViewModel()
  private let services = SettingsServices.shared

  private let sizeFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.minimum = 1
    formatter.maximum = 999
    return formatter
  }()

  var body: some View {
    SettingsUI.Container {
      // 1. Content to save
      SettingsUI.Card {
        Label(Text("Save", tableName: "StorageSettings"), systemImage: "tray.and.arrow.down")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          Toggle(
            isOn: $viewModel.saveFiles,
            label: { Text("Files", tableName: "StorageSettings") }
          )
          Toggle(
            isOn: $viewModel.saveImages,
            label: { Text("Images", tableName: "StorageSettings") }
          )
          Toggle(
            isOn: $viewModel.saveText,
            label: { Text("Text", tableName: "StorageSettings") }
          )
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
          SettingsUI.Row {
            Text("Size", tableName: "StorageSettings")
              .help(NSLocalizedString("SizeTooltip", tableName: "StorageSettings", comment: ""))
          } control: {
            HStack(spacing: 8) {
              TextField("", value: $size, formatter: sizeFormatter)
                .frame(width: 70, height: 24)
                .multilineTextAlignment(.trailing)
                .help(NSLocalizedString("SizeTooltip", tableName: "StorageSettings", comment: ""))
                .accessibilityLabel(Text("Size", tableName: "StorageSettings"))
              Stepper("", value: $size, in: 1...999)
                .labelsHidden()
                .frame(height: 24)
                .accessibilityLabel(Text("Size", tableName: "StorageSettings"))
            }
            .frame(height: 24)
          }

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
