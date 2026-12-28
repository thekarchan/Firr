import Foundation

/// The parent accepts only the existing typed settings keys, preserving their codecs and defaults.
@MainActor enum SettingsPreferenceCatalog {
  struct Entry {
    let name: String
    let encode: () -> Data?
    let apply: (Data?) -> Bool

    init<Value>(_ key: Preferences.Key<Value>, store: PreferenceStore? = nil,
                validate: @escaping (Value) -> Bool = { _ in true }) {
      let key = store.map { Preferences.Key(key.name, default: key.defaultValue, store: $0) } ?? key
      name = key.name
      encode = { try? PropertyListSerialization.data(fromPropertyList: Preferences[key].preferenceObject,
                                                     format: .binary, options: 0) }
      apply = { data in
        guard let data else { Preferences.reset(key); return true }
        guard data.count <= SettingsWire.maximumFrameBytes,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let value = Value.readPreference(object), validate(value) else { return false }
        Preferences[key] = value
        return true
      }
    }
  }

  static func entries(store: PreferenceStore? = nil) -> [Entry] {
    func entry<Value>(_ key: Preferences.Key<Value>) -> Entry { Entry(key, store: store) }
    return [
      entry(.clipboardModuleEnabled), entry(.captureModuleEnabled), entry(.ocrModuleEnabled),
      entry(.annotationModuleEnabled), entry(.annotationAlwaysOnTop), entry(.invertZoomScrollDirection), entry(.editAfterCapture),
      entry(.saveAfterCapture), entry(.ocrLanguages), entry(.ocrRemoveLineBreaks),
      Entry(.ocrLineBreakMode, store: store, validate: { ["auto", "smart", "physical", "natural"].contains($0) }),
      Entry(.translationTargetLanguage, store: store, validate: { ["auto", "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"].contains($0) }),
      Entry(.captureDelay, store: store, validate: { [0, 3, 5, 10].contains($0) }),
      entry(.captureCornerStyle),
      entry(.clearOnQuit), entry(.clearSystemClipboard), entry(.diagnosticsEnabled),
      Entry(.clipboardCheckInterval, store: store, validate: { $0.isFinite && $0 > 0 }),
      entry(.enabledPasteboardTypes), entry(.appAppearance), entry(.translucentPanelBackground), entry(.highlightMatch), entry(.ignoreAllAppsExceptListed), entry(.ignoreEvents),
      entry(.ignoreRegexp), entry(.ignoredApps), entry(.ignoredPasteboardTypes),
      Entry(.imageMaxHeight, store: store, validate: { (1...200).contains($0) }),
      entry(.menuIcon), entry(.pasteByDefault), entry(.pinTo), entry(.pinOrder),
      entry(.popupPosition), entry(.popupScreen),
      entry(.openPreviewAutomatically),
      Entry(.previewDelay, store: store, validate: { (200...100_000).contains($0) }),
      entry(.removeFormattingByDefault), entry(.searchMode), entry(.showFooter), entry(.showInStatusBar),
      entry(.showRecentCopyInMenuBar), entry(.showSearch), entry(.searchVisibility),
      entry(.showSpecialSymbols), entry(.showTitle),
      Entry(.size, store: store, validate: { (1...999).contains($0) }),
      entry(.sortBy), entry(.suppressClearAlert), entry(.windowSize), entry(.windowPosition),
      entry(.showApplicationIcons), entry(.showHexColorSwatch), entry(.previewWidth),
      entry(.playSounds), entry(.showNotificationOnCopy)
    ]
  }

  static func snapshot(_ entries: [Entry]) -> [String: Data] {
    Dictionary(uniqueKeysWithValues: entries.compactMap { entry in entry.encode().map { (entry.name, $0) } })
  }

  static func apply(name: String, data: Data?, entries: [Entry]) -> Bool {
    entries.first(where: { $0.name == name })?.apply(data) ?? false
  }
}
