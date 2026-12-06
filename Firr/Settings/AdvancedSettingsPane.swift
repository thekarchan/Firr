import SwiftUI

struct AdvancedSettingsPane: View {
  @Preference(.ignoreEvents) private var ignoreEvents
  @Preference(.clearOnQuit) private var clearOnQuit
  @Preference(.clearSystemClipboard) private var clearSystemClipboard
  @Preference(.diagnosticsEnabled) private var diagnosticsEnabled
  @State private var services = SettingsServices.shared

  var body: some View {
    SettingsUI.Container {
      // 1. Pause & CLI
      SettingsUI.Card {
        Label(Text("TurnOff", tableName: "AdvancedSettings"), systemImage: "pause.circle")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          Toggle(isOn: $ignoreEvents) {
            Text("TurnOff", tableName: "AdvancedSettings")
          }

          Text("TurnOffDescription", tableName: "AdvancedSettings")
            .fixedSize(horizontal: false, vertical: true)
            .font(.caption)
            .foregroundStyle(.secondary)

          Text("TurnOffShellScript", tableName: "AdvancedSettings")
            .font(.system(size: 11, design: .monospaced))
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.12), lineWidth: 1))
            .textSelection(.enabled)

          Text("TurnOffViaMenuIconDescription", tableName: "AdvancedSettings")
            .fixedSize(horizontal: false, vertical: true)
            .font(.caption)
            .foregroundStyle(.secondary)

          Text("TurnOffNextShellScript", tableName: "AdvancedSettings")
            .font(.system(size: 11, design: .monospaced))
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.12), lineWidth: 1))
            .textSelection(.enabled)
        }
      }

      // 2. Privacy & Cleanup
      SettingsUI.Card {
        Label(Text("ClearHistoryOnQuit", tableName: "AdvancedSettings"), systemImage: "lock.shield")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          Toggle(isOn: $clearOnQuit) {
            Text("ClearHistoryOnQuit", tableName: "AdvancedSettings")
          }
          .help(NSLocalizedString("ClearHistoryOnQuitTooltip", tableName: "AdvancedSettings", comment: ""))

          Toggle(isOn: $clearSystemClipboard) {
            Text("ClearSystemClipboard", tableName: "AdvancedSettings")
          }
          .help(NSLocalizedString("ClearSystemClipboardTooltip", tableName: "AdvancedSettings", comment: ""))
        }
      }
      SettingsUI.Card {
        Label("Local diagnostics", systemImage: "stethoscope").font(.headline)
      } content: {
        Toggle("Record errors and memory diagnostics", isOn: $diagnosticsEnabled)
        Text("Keep the last 30 days locally. Clipboard contents, recognized text and screenshots are not recorded.")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Button("Export diagnostics…") { services.perform(.exportDiagnostics) }
          .disabled(services.diagnosticsExporting)
        if services.diagnosticsExporting {
          FastSpinner().controlSize(.small).accessibilityLabel(Text("Exporting diagnostics…"))
        }
        if !services.diagnosticsStatus.isEmpty {
          Text(services.diagnosticsStatus).font(.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
}

#Preview {
  AdvancedSettingsPane()
    .environment(\.locale, .init(identifier: "en"))
}
