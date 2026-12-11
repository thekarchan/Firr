import AppKit
import SwiftUI

struct AppLanguage: Identifiable, Hashable, Sendable {
  var id: String { code }
  let code: String
  let displayName: String
}

@MainActor
enum LanguageManager {
  static let initialLanguage: String = Preferences[.appLanguage]

  static var availableLanguages: [AppLanguage] = {
    let localizations = Bundle.main.localizations.filter { $0 != "Base" }
    var list: [AppLanguage]
    if localizations.isEmpty {
      let fallbackCodes = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "de", "fr", "es", "it", "ru"]
      list = fallbackCodes.map { code in
        let name = Locale(identifier: code).localizedString(forIdentifier: code)?.capitalized ?? code
        return AppLanguage(code: code, displayName: name)
      }
    } else {
      list = localizations.map { code in
        let name = Locale(identifier: code).localizedString(forIdentifier: code)?.capitalized ?? code
        return AppLanguage(code: code, displayName: name)
      }
    }
    list.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    return list
  }()

  static var needsRestart: Bool {
    Preferences[.appLanguage] != initialLanguage
  }

  static func updateLanguage(_ code: String) {
    Preferences[.appLanguage] = code
    let bundleID = Bundle.main.bundleIdentifier ?? "com.thekarchan.Firr"
    if code.isEmpty {
      UserDefaults.standard.removeObject(forKey: "AppleLanguages")
      var domain = UserDefaults.standard.persistentDomain(forName: bundleID) ?? [:]
      domain.removeValue(forKey: "AppleLanguages")
      UserDefaults.standard.setPersistentDomain(domain, forName: bundleID)
    } else {
      UserDefaults.standard.set([code], forKey: "AppleLanguages")
      var domain = UserDefaults.standard.persistentDomain(forName: bundleID) ?? [:]
      domain["AppleLanguages"] = [code]
      UserDefaults.standard.setPersistentDomain(domain, forName: bundleID)
    }
    UserDefaults.standard.synchronize()
  }

  static func relaunch() {
    let url = Bundle.main.bundleURL
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
      DispatchQueue.main.async {
        NSApp.terminate(nil)
      }
    }
  }
}

struct AppearanceSettingsPane: View {
  static var previewDelayTooltip: String {
    String(format: NSLocalizedString("PreviewDelayTooltip", tableName: "AppearanceSettings", comment: ""),
           Preferences.Keys.previewDelay.defaultValue)
  }
  @Preference(.appAppearance) private var appAppearance
  @Preference(.appLanguage) private var appLanguage
  @Preference(.popupPosition) private var popupAt
  @Preference(.popupScreen) private var popupScreen
  @Preference(.pinTo) private var pinTo
  @Preference(.imageMaxHeight) private var imageHeight
  @Preference(.openPreviewAutomatically) private var openPreviewAutomatically
  @Preference(.previewDelay) private var previewDelay
  @Preference(.highlightMatch) private var highlightMatch
  @Preference(.showInStatusBar) private var showInStatusBar
  @Preference(.showRecentCopyInMenuBar) private var showRecentCopyInMenuBar
  @Preference(.showSearch) private var showSearch
  @Preference(.searchVisibility) private var searchVisibility
  @Preference(.showTitle) private var showTitle
  @Preference(.showApplicationIcons) private var showApplicationIcons
  @Preference(.showSpecialSymbols) private var showSpecialSymbols
  @Preference(.showHexColorSwatch) private var showHexColorSwatch
  @Preference(.showFooter) private var showFooter
  @Preference(.windowPosition) private var windowPosition

  @State private var screens = NSScreen.screens

  private let imageHeightFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.minimum = 1
    formatter.maximum = 200
    return formatter
  }()

  private let previewDelayFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.minimum = 200
    formatter.maximum = 100_000
    return formatter
  }()

  private var languageBinding: Binding<String> {
    Binding(
      get: { appLanguage },
      set: { newCode in
        LanguageManager.updateLanguage(newCode)
      }
    )
  }

  var body: some View {
    SettingsUI.Container {
      // 1. Appearance
      SettingsUI.Card {
        Label(Text("AppearanceCardTitle", tableName: "AppearanceSettings"), systemImage: "circle.lefthalf.filled")
          .font(.headline)
      } content: {
        SettingsUI.Row {
          Text("Appearance", tableName: "AppearanceSettings")
            .help(NSLocalizedString("AppearanceTooltip", tableName: "AppearanceSettings", comment: ""))
        } control: {
          Picker("", selection: $appAppearance) {
            ForEach(AppAppearance.allCases) { appearance in
              Text(appearance.description).tag(appearance)
            }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
          .help(NSLocalizedString("AppearanceTooltip", tableName: "AppearanceSettings", comment: ""))
          .accessibilityLabel(Text("Appearance", tableName: "AppearanceSettings"))
        }
      }

      // 2. Language
      SettingsUI.Card {
        Label(Text("LanguageCardTitle", tableName: "AppearanceSettings"), systemImage: "globe")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          SettingsUI.Row {
            Text("Language", tableName: "AppearanceSettings")
              .help(NSLocalizedString("LanguageTooltip", tableName: "AppearanceSettings", comment: ""))
          } control: {
            Picker("", selection: languageBinding) {
              Text("LanguageSystemDefault", tableName: "AppearanceSettings").tag("")
              Divider()
              ForEach(LanguageManager.availableLanguages) { lang in
                Text(lang.displayName).tag(lang.code)
              }
            }
            .labelsHidden()
            .fixedSize()
            .help(NSLocalizedString("LanguageTooltip", tableName: "AppearanceSettings", comment: ""))
            .accessibilityLabel(Text("Language", tableName: "AppearanceSettings"))
          }

          if LanguageManager.needsRestart {
            Divider()

            HStack(spacing: 8) {
              Text("LanguageRestartHint", tableName: "AppearanceSettings")
                .font(.caption)
                .foregroundStyle(.secondary)
              Spacer()
              Button(action: LanguageManager.relaunch) {
                Text("Restart", tableName: "AppearanceSettings")
              }
              .controlSize(.small)
            }
          }
        }
      }

      // 2. Window & Positioning
      SettingsUI.Card {
        Label(Text("PopupAt", tableName: "AppearanceSettings"), systemImage: "macwindow.on.rectangle")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          SettingsUI.Row {
            Text("PopupAt", tableName: "AppearanceSettings")
              .help(NSLocalizedString("PopupAtTooltip", tableName: "AppearanceSettings", comment: ""))
          } control: {
            HStack(spacing: 8) {
              Picker("", selection: $popupAt) {
                ForEach(PopupPosition.allCases) { position in
                  if position == .center || position == .lastPosition, screens.count > 1 {
                    screenPicker(for: position)
                  } else {
                    Text(position.description)
                  }
                }
              }
              .labelsHidden()
              .fixedSize()
              .help(NSLocalizedString("PopupAtTooltip", tableName: "AppearanceSettings", comment: ""))
              .accessibilityLabel(Text("PopupAt", tableName: "AppearanceSettings"))

              if popupAt == .lastPosition {
                Button {
                  _windowPosition.reset()
                } label: {
                  Image(systemName: "arrow.uturn.backward.circle.fill")
                    .imageScale(.large)
                }
                .buttonStyle(.borderless)
                .help(NSLocalizedString("PopupAtLastLocationReset", tableName: "AppearanceSettings", comment: ""))
                .disabled(windowPosition == _windowPosition.defaultValue)
              }
            }
          }

          Divider()

          SettingsUI.Row {
            Text("PinTo", tableName: "AppearanceSettings")
              .help(NSLocalizedString("PinToTooltip", tableName: "AppearanceSettings", comment: ""))
          } control: {
            Picker("", selection: $pinTo) {
              ForEach(PinsPosition.allCases) { position in
                Text(position.description)
              }
            }
            .labelsHidden()
            .fixedSize()
            .help(NSLocalizedString("PinToTooltip", tableName: "AppearanceSettings", comment: ""))
            .accessibilityLabel(Text("PinTo", tableName: "AppearanceSettings"))
          }
        }
      }

      // 2. Menu Bar
      SettingsUI.Card {
        Label(Text("ShowMenuIcon", tableName: "AppearanceSettings"), systemImage: "menubar.rectangle")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          Toggle(isOn: $showInStatusBar) {
            Text("ShowMenuIcon", tableName: "AppearanceSettings")
          }

          Divider()

          Toggle(isOn: $showRecentCopyInMenuBar) {
            Text("ShowRecentCopyInMenuBar", tableName: "AppearanceSettings")
          }
        }
      }

      // 3. List & Items Styling
      SettingsUI.Card {
        Label(Text("ShowApplicationIcons", tableName: "AppearanceSettings"), systemImage: "list.bullet.rectangle")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          SettingsUI.Row {
            Text("ImageHeight", tableName: "AppearanceSettings")
              .help(NSLocalizedString("ImageHeightTooltip", tableName: "AppearanceSettings", comment: ""))
          } control: {
            HStack(spacing: 8) {
              TextField("", value: $imageHeight, formatter: imageHeightFormatter)
                .frame(width: 70, height: 24)
                .multilineTextAlignment(.trailing)
                .help(NSLocalizedString("ImageHeightTooltip", tableName: "AppearanceSettings", comment: ""))
                .accessibilityLabel(Text("ImageHeight", tableName: "AppearanceSettings"))
              Stepper("", value: $imageHeight, in: 1...200)
                .labelsHidden()
                .frame(height: 24)
                .accessibilityLabel(Text("ImageHeight", tableName: "AppearanceSettings"))
            }
            .frame(height: 24)
          }

          Divider()

          SettingsUI.Row {
            Text("HighlightMatches", tableName: "AppearanceSettings")
              .help(NSLocalizedString("HighlightMatchesTooltip", tableName: "AppearanceSettings", comment: ""))
          } control: {
            Picker("", selection: $highlightMatch) {
              ForEach(HighlightMatch.allCases) { match in
                Text(match.description)
              }
            }
            .labelsHidden()
            .fixedSize()
            .help(NSLocalizedString("HighlightMatchesTooltip", tableName: "AppearanceSettings", comment: ""))
            .accessibilityLabel(Text("HighlightMatches", tableName: "AppearanceSettings"))
          }

          Divider()

          Toggle(isOn: $showApplicationIcons) {
            Text("ShowApplicationIcons", tableName: "AppearanceSettings")
          }

          Toggle(isOn: $showSpecialSymbols) {
            Text("ShowSpecialSymbols", tableName: "AppearanceSettings")
          }
          .help(NSLocalizedString("ShowSpecialSymbolsTooltip", tableName: "AppearanceSettings", comment: ""))

          Toggle(isOn: $showHexColorSwatch) {
            Text("ShowHexColorSwatch", tableName: "AppearanceSettings")
          }
          .help(NSLocalizedString("ShowHexColorSwatchTooltip", tableName: "AppearanceSettings", comment: ""))
        }
      }

      // 4. Preview Window
      SettingsUI.Card {
        Label(Text("OpenPreviewAutomatically", tableName: "AppearanceSettings"), systemImage: "eye")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          Toggle(isOn: $openPreviewAutomatically) {
            Text("OpenPreviewAutomatically", tableName: "AppearanceSettings")
          }

          Divider()

          SettingsUI.Row {
            Text("PreviewDelay", tableName: "AppearanceSettings")
              .help(Self.previewDelayTooltip)
          } control: {
            HStack(spacing: 8) {
              TextField("", value: $previewDelay, formatter: previewDelayFormatter)
                .frame(width: 70, height: 24)
                .multilineTextAlignment(.trailing)
                .help(Self.previewDelayTooltip)
                .accessibilityLabel(Text("PreviewDelay", tableName: "AppearanceSettings"))
              Stepper("", value: $previewDelay, in: 50...100_000, step: 50)
                .labelsHidden()
                .frame(height: 24)
                .accessibilityLabel(Text("PreviewDelay", tableName: "AppearanceSettings"))
            }
            .frame(height: 24)
          }
          .disabled(!openPreviewAutomatically)
        }
      }

      // 5. Search Bar & Footer
      SettingsUI.Card {
        Label(Text("ShowSearchField", tableName: "AppearanceSettings"), systemImage: "character.textbox")
          .font(.headline)
      } content: {
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Toggle(isOn: $showSearch) {
              Text("ShowSearchField", tableName: "AppearanceSettings")
            }
            Spacer()
            Picker("", selection: $searchVisibility) {
              ForEach(SearchVisibility.allCases) { type in
                Text(type.description)
              }
            }
            .labelsHidden()
            .disabled(!showSearch)
            .fixedSize()
            .accessibilityLabel(Text("ShowSearchField", tableName: "AppearanceSettings"))
          }

          Toggle(isOn: $showTitle) {
            Text("ShowTitleBeforeSearchField", tableName: "AppearanceSettings")
          }
          .disabled(!showSearch)

          Divider()

          Toggle(isOn: $showFooter) {
            Text("ShowFooter", tableName: "AppearanceSettings")
          }

          Text("OpenPreferencesWarning", tableName: "AppearanceSettings")
            .fixedSize(horizontal: false, vertical: true)
            .opacity(showFooter ? 0 : 1)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
      screens = NSScreen.screens
    }
  }

  @ViewBuilder
  private func screenPicker(for position: PopupPosition) -> some View {
    let screenBinding: Binding<Int> = Binding {
      return popupScreen
    } set: {
      popupScreen = $0
      popupAt = position
    }

    Picker(selection: screenBinding) {
      Text(labelForScreen(index: 0))
        .tag(0)

      ForEach(screens.indices, id: \.self) { index in
        Text(labelForScreen(index: index + 1))
          .tag(index + 1)
      }
    } label: {
      if popupAt == position {
        Text("\(position.description) (\(labelForScreen(index: popupScreen)))")
      } else {
        Text(position.description)
      }
    }
  }

  private func labelForScreen(index screenIndex: Int) -> String {
    switch screenIndex {
    case 0:
      return String(localized: "ActiveScreen", table: "AppearanceSettings")
    case _:
      return screens[screenIndex - 1].localizedName
    }
  }
}

#Preview {
  AppearanceSettingsPane()
    .environment(\.locale, .init(identifier: "en"))
}
