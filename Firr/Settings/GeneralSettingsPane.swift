import SwiftUI

struct GeneralSettingsPane: View {
  private let services = SettingsServices.shared

  @Preference(.searchMode) private var searchMode
  @Preference(.pasteByDefault) private var pasteByDefault
  @Preference(.removeFormattingByDefault) private var removeFormattingByDefault
  @Preference(.playSounds) private var playSounds
  @Preference(.showNotificationOnCopy) private var showNotificationOnCopy

  @State private var copyModifier = HistoryItemAction.copy.modifierFlags.description
  @State private var pasteModifier = HistoryItemAction.paste.modifierFlags.description
  @State private var pasteWithoutFormatting = HistoryItemAction.pasteWithoutFormatting.modifierFlags.description

  var body: some View {
    SettingsUI.Container {
      // 1. Startup & System
      SettingsUI.Card {
        Label(Text("Title", tableName: "GeneralSettings"), systemImage: "gearshape")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          Toggle(isOn: Binding(get: { services.loginEnabled }, set: { services.setLoginEnabled($0) })) {
            Text("LaunchAtLogin", tableName: "GeneralSettings")
          }
          if let loginError = services.loginError {
            Text(loginError).font(.caption).foregroundStyle(.secondary)
          }

          Divider()

          Toggle(isOn: $playSounds) {
            Text("PlaySoundOnCopy", tableName: "GeneralSettings")
          }

          Toggle(isOn: $showNotificationOnCopy) {
            Text("ShowNotificationOnCopy", tableName: "GeneralSettings")
          }

          HStack {
            Button {
              services.openNotificationsSettings()
            } label: {
              Text("NotificationsAndSounds", tableName: "GeneralSettings")
            }
            .buttonStyle(.link)
            Spacer()
          }
        }
      }

      // 2. Shortcuts & Actions
      SettingsUI.Card {
        Label(NSLocalizedString("Shortcuts & Actions", comment: ""), systemImage: "keyboard")
          .font(.headline)
      } content: {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
          GridRow {
            Label {
              Text("Open", tableName: "GeneralSettings")
            } icon: {
              Image(systemName: "command")
            }
            .gridColumnAlignment(.leading)
            Spacer()
            HotKeys.Recorder(for: .popup, onChange: services.popupShortcutChanged)
              .help(NSLocalizedString("OpenTooltip", tableName: "GeneralSettings", comment: ""))
              .accessibilityLabel(Text("Open", tableName: "GeneralSettings"))
              .frame(width: 130)
              .gridColumnAlignment(.trailing)
          }

          GridRow {
            Label {
              Text("Pin", tableName: "GeneralSettings")
            } icon: {
              Image(systemName: "pin")
            }
            .gridColumnAlignment(.leading)
            Spacer()
            HotKeys.Recorder(for: .pin)
              .help(NSLocalizedString("PinTooltip", tableName: "GeneralSettings", comment: ""))
              .accessibilityLabel(Text("Pin", tableName: "GeneralSettings"))
              .frame(width: 130)
              .gridColumnAlignment(.trailing)
          }

          GridRow {
            Label {
              Text("Delete", tableName: "GeneralSettings")
            } icon: {
              Image(systemName: "trash")
            }
            .gridColumnAlignment(.leading)
            Spacer()
            HotKeys.Recorder(for: .delete)
              .help(NSLocalizedString("DeleteTooltip", tableName: "GeneralSettings", comment: ""))
              .accessibilityLabel(Text("Delete", tableName: "GeneralSettings"))
              .frame(width: 130)
              .gridColumnAlignment(.trailing)
          }

          GridRow {
            Label {
              Text("ShowPreview", tableName: "GeneralSettings")
            } icon: {
              Image(systemName: "eye")
            }
            .gridColumnAlignment(.leading)
            Spacer()
            HotKeys.Recorder(for: .togglePreview)
              .help(NSLocalizedString("ShowPreviewTooltip", tableName: "GeneralSettings", comment: ""))
              .accessibilityLabel(Text("ShowPreview", tableName: "GeneralSettings"))
              .frame(width: 130)
              .gridColumnAlignment(.trailing)
          }
        }
      }

      // 3. Search
      SettingsUI.Card {
        Label(Text("Search", tableName: "GeneralSettings"), systemImage: "magnifyingglass")
          .font(.headline)
      } content: {
        SettingsUI.Row {
          Text("Search", tableName: "GeneralSettings")
        } control: {
          Picker("", selection: $searchMode) {
            ForEach(Search.Mode.allCases) { mode in
              Text(mode.description)
            }
          }
          .labelsHidden()
          .accessibilityLabel(Text("Search", tableName: "GeneralSettings"))
          .fixedSize()
        }
      }

      // 4. Behavior
      SettingsUI.Card {
        Label(Text("Behavior", tableName: "GeneralSettings"), systemImage: "doc.on.clipboard")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          Toggle(isOn: $pasteByDefault) {
            Text("PasteAutomatically", tableName: "GeneralSettings")
          }
          .onChange(of: pasteByDefault) { _, _ in
            refreshModifiers()
          }

          Toggle(isOn: $removeFormattingByDefault) {
            Text("PasteWithoutFormatting", tableName: "GeneralSettings")
          }
          .onChange(of: removeFormattingByDefault) { _, _ in
            refreshModifiers()
          }

          Text(String(
            format: NSLocalizedString("Modifiers", tableName: "GeneralSettings", comment: ""),
            copyModifier, pasteModifier, pasteWithoutFormatting
          ))
          .fixedSize(horizontal: false, vertical: true)
          .foregroundStyle(.gray)
          .controlSize(.small)
        }
      }
    }
    .onAppear { services.refreshStatus() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in services.refreshStatus() }
  }

  private func refreshModifiers() {
    copyModifier = HistoryItemAction.copy.modifierFlags.description
    pasteModifier = HistoryItemAction.paste.modifierFlags.description
    pasteWithoutFormatting = HistoryItemAction.pasteWithoutFormatting.modifierFlags.description
  }
}

#Preview {
  GeneralSettingsPane()
    .environment(\.locale, .init(identifier: "en"))
}
