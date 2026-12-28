import AppKit

nonisolated struct StorageType: Sendable {
  static let files = StorageType(types: [.fileURL])
  static let images = StorageType(types: [.png, .tiff, .jpeg, .heic])
  static let text = StorageType(types: [.html, .rtf, .string])
  static let all = StorageType(types: files.types + images.types + text.types)

  var types: [NSPasteboard.PasteboardType]
}

nonisolated extension Preferences.Keys {
#if DEBUG
  // UI Tests bundle preferences
  static let testingSuiteName = testSuiteName(bundleIdentifier: Bundle.main.bundleIdentifier,
    namespace: ProcessInfo.processInfo.environment["FIRR_TEST_NAMESPACE"])
  static func testSuiteName(bundleIdentifier: String?, namespace: String?) -> String {
    let base = "\(bundleIdentifier ?? "com.thekarchan.Firr").uitests"
    guard let namespace, namespace.hasPrefix("local.Firr."), namespace.count <= 128,
      namespace.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
        || (97...122).contains($0) || $0 == 45 || $0 == 46 }) else { return base }
    return base + "." + namespace
  }

  // When UI tests run with the `enable-testing` argument, window and pin
  // preferences are stored in a separate xcuitest bundle
  private static let preferencesStore = SettingsProcessRole.isWorker ? SettingsWorkerMirror.store
    : PreferenceStore(AppEnvironment.current.isTesting
      ? (UserDefaults(suiteName: testingSuiteName) ?? .standard)
      : .standard)
#else
  private static let preferencesStore = SettingsProcessRole.isWorker ? SettingsWorkerMirror.store : PreferenceStore(.standard)
#endif

  static let clipboardModuleEnabled = Preferences.Key<Bool>("firr.clipboardEnabled", default: true, store: preferencesStore)
  static let diagnosticsEnabled = Preferences.Key<Bool>("firr.diagnosticsEnabled", default: true, store: preferencesStore)
  static let captureModuleEnabled = Preferences.Key<Bool>("firr.captureEnabled", default: true, store: preferencesStore)
  static let ocrModuleEnabled = Preferences.Key<Bool>("firr.ocrEnabled", default: true, store: preferencesStore)
  static let annotationModuleEnabled = Preferences.Key<Bool>("firr.annotationEnabled", default: true, store: preferencesStore)
  static let annotationAlwaysOnTop = Preferences.Key<Bool>("firr.annotationAlwaysOnTop", default: false, store: preferencesStore)
  static let invertZoomScrollDirection = Preferences.Key<Bool>("firr.invertZoomScrollDirection", default: false, store: preferencesStore)
  static let annotationToolbarConfiguration = Preferences.Key<AnnotationToolbarConfiguration>("firr.annotationToolbarConfiguration", default: .default, store: preferencesStore)
  static let appAppearance = Preferences.Key<AppAppearance>("firr.appAppearance", default: .system, store: preferencesStore)
  static let translucentPanelBackground = Preferences.Key<Bool>("firr.translucentPanelBackground", default: true, store: preferencesStore)
  static let appLanguage = Preferences.Key<String>("firr.appLanguage", default: "", store: preferencesStore)
  static let editAfterCapture = Preferences.Key<Bool>("firr.editAfterCapture", default: true, store: preferencesStore)
  static let captureFolderBookmark = Preferences.Key<String>("firr.captureFolderBookmark", default: "", store: preferencesStore)
  static let annotationLastSaveDirectory = Preferences.Key<String>("firr.annotation.lastSaveDirectory", default: "", store: preferencesStore)
  static let saveAfterCapture = Preferences.Key<Bool>("firr.saveAfterCapture", default: false, store: preferencesStore)
  static let setupGuideSeen = Preferences.Key<Bool>("firr.setupGuideSeen", default: false, store: preferencesStore)
  static let captureDelay = Preferences.Key<Int>("firr.captureDelay", default: 0, store: preferencesStore)
  static let captureCornerStyle = Preferences.Key<CaptureCornerStyle>("firr.captureCornerStyle", default: .rounded, store: preferencesStore)
  static let annotationBlurIntensity = Preferences.Key<Double>("firr.annotation.blurIntensity", default: 10, store: preferencesStore)
  static let annotationEraseIntensity = Preferences.Key<Double>("firr.annotation.eraseIntensity", default: 10, store: preferencesStore)
  static let annotationBlurTextIntensity = Preferences.Key<Double>("firr.annotation.blurTextIntensity", default: 10, store: preferencesStore)
  static let annotationEraseTextIntensity = Preferences.Key<Double>("firr.annotation.eraseTextIntensity", default: 10, store: preferencesStore)
  static let annotationPixelateIntensity = Preferences.Key<Double>("firr.annotation.pixelateIntensity", default: 10, store: preferencesStore)
  static let annotationToolColors = Preferences.Key<[String: AnnotationColor]>("firr.annotation.toolColors", default: [:], store: preferencesStore)
  static let annotationShapeFillColors = Preferences.Key<[String: AnnotationColor]>("firr.annotation.shapeFillColors", default: [:], store: preferencesStore)
  static let annotationToolStrokeWidths = Preferences.Key<[String: Double]>("firr.annotation.toolStrokeWidths", default: [:], store: preferencesStore)
  static let annotationFontSize = Preferences.Key<Double>("firr.annotation.fontSize", default: 36, store: preferencesStore)
  static let annotationSpotlightShape = Preferences.Key<AnnotationSpotlightShape>("firr.annotation.spotlightShape", default: .rectangle, store: preferencesStore)
  static let annotationArrowStyle = Preferences.Key<AnnotationArrowStyle>("firr.annotation.arrowStyle", default: .line, store: preferencesStore)
  static let annotationShapeTool = Preferences.Key<String>("firr.annotation.shapeTool", default: AnnotationTool.rectangle.rawValue, store: preferencesStore)
  static let ocrLanguages = Preferences.Key<[String]>("firr.ocrLanguages", default: [], store: preferencesStore)
  static let ocrRemoveLineBreaks = Preferences.Key<Bool>("firr.ocrRemoveLineBreaks", default: false, store: preferencesStore)
  static let ocrLineBreakMode = Preferences.Key<String>("firr.ocrLineBreakMode", default: "auto", store: preferencesStore)
  static let translationTargetLanguage = Preferences.Key<String>("firr.translationTargetLanguage", default: "auto", store: preferencesStore)
  static let clearOnQuit = Preferences.Key<Bool>("clearOnQuit", default: false, store: preferencesStore)
  static let clearSystemClipboard = Preferences.Key<Bool>("clearSystemClipboard", default: false, store: preferencesStore)
  static let clipboardCheckInterval = Preferences.Key<Double>("clipboardCheckInterval", default: 0.5, store: preferencesStore)
  static let enabledPasteboardTypes = Preferences.Key<Set<NSPasteboard.PasteboardType>>(
    "enabledPasteboardTypes", default: Set(StorageType.all.types), store: preferencesStore
  )
  static let highlightMatch = Preferences.Key<HighlightMatch>("highlightMatch", default: .bold, store: preferencesStore)
  static let ignoreAllAppsExceptListed = Preferences.Key<Bool>("ignoreAllAppsExceptListed", default: false, store: preferencesStore)
  static let ignoreEvents = Preferences.Key<Bool>("ignoreEvents", default: false, store: preferencesStore)
  static let ignoreOnlyNextEvent = Preferences.Key<Bool>("ignoreOnlyNextEvent", default: false, store: preferencesStore)
  static let ignoreRegexp = Preferences.Key<[String]>("ignoreRegexp", default: [], store: preferencesStore)
  static let ignoredApps = Preferences.Key<[String]>("ignoredApps", default: [], store: preferencesStore)
  static let ignoredPasteboardTypes = Preferences.Key<Set<String>>(
    "ignoredPasteboardTypes",
    default: Set([
      "Pasteboard generator type",
      "com.agilebits.onepassword",
      "com.typeit4me.clipping",
      "de.petermaurer.TransientPasteboardType",
      "net.antelle.keeweb"
    ]),
    store: preferencesStore
  )
  static let imageMaxHeight = Preferences.Key<Int>("imageMaxHeight", default: 40, store: preferencesStore)
  static let menuIcon = Preferences.Key<MenuIcon>("menuIcon", default: .firr, store: preferencesStore)
  static let migrations = Preferences.Key<[String: Bool]>("migrations", default: [:], store: preferencesStore)
  static let pasteByDefault = Preferences.Key<Bool>("pasteByDefault", default: false, store: preferencesStore)
  static let pinOrder = Preferences.Key<PinOrder>("pinOrder", default: PinOrder(), store: preferencesStore)
  static let pinTo = Preferences.Key<PinsPosition>("pinTo", default: .top, store: preferencesStore)
  static let popupPosition = Preferences.Key<PopupPosition>("popupPosition", default: .cursor, store: preferencesStore)
  static let popupScreen = Preferences.Key<Int>("popupScreen", default: 0, store: preferencesStore)
  static let openPreviewAutomatically = Preferences.Key<Bool>("openPreviewAutomatically", default: true, store: preferencesStore)
  static let previewDelay = Preferences.Key<Int>("previewDelay", default: 200, store: preferencesStore)
  static let removeFormattingByDefault = Preferences.Key<Bool>("removeFormattingByDefault", default: false, store: preferencesStore)
  static let searchMode = Preferences.Key<Search.Mode>("searchMode", default: .exact, store: preferencesStore)
  static let showFooter = Preferences.Key<Bool>("showFooter", default: true, store: preferencesStore)
  static let showInStatusBar = Preferences.Key<Bool>("showInStatusBar", default: true, store: preferencesStore)
  static let showRecentCopyInMenuBar = Preferences.Key<Bool>("showRecentCopyInMenuBar", default: false, store: preferencesStore)
  static let showSearch = Preferences.Key<Bool>("showSearch", default: true, store: preferencesStore)
  static let searchVisibility = Preferences.Key<SearchVisibility>("searchVisibility", default: .always, store: preferencesStore)
  static let showSpecialSymbols = Preferences.Key<Bool>("showSpecialSymbols", default: true, store: preferencesStore)
  static let showTitle = Preferences.Key<Bool>("showTitle", default: true, store: preferencesStore)
  static let size = Preferences.Key<Int>("historySize", default: 200, store: preferencesStore)
  static let sortBy = Preferences.Key<Sorter.By>("sortBy", default: .lastCopiedAt, store: preferencesStore)
  static let suppressClearAlert = Preferences.Key<Bool>("suppressClearAlert", default: false, store: preferencesStore)
  static let windowSize = Preferences.Key<NSSize>("windowSize", default: NSSize(width: 450, height: 800), store: preferencesStore)
  static let windowPosition = Preferences.Key<NSPoint>("windowPosition", default: NSPoint(x: 0.5, y: 0.8), store: preferencesStore)
  static let showApplicationIcons = Preferences.Key<Bool>("showApplicationIcons", default: false, store: preferencesStore)
  static let showHexColorSwatch = Preferences.Key<Bool>("showHexColorSwatch", default: true, store: preferencesStore)
  static let previewWidth = Preferences.Key<CGFloat>("previewWidth", default: 400, store: preferencesStore)
  static let playSounds = Preferences.Key<Bool>("playSounds", default: false, store: preferencesStore)
  static let showNotificationOnCopy = Preferences.Key<Bool>("showNotificationOnCopy", default: false, store: preferencesStore)
}

nonisolated extension Preferences.Key where Value == Bool {
  static var playSounds: Self { Preferences.Keys.playSounds }
  static var showNotificationOnCopy: Self { Preferences.Keys.showNotificationOnCopy }
  static var clipboardModuleEnabled: Self { Preferences.Keys.clipboardModuleEnabled }
  static var diagnosticsEnabled: Self { Preferences.Keys.diagnosticsEnabled }
  static var captureModuleEnabled: Self { Preferences.Keys.captureModuleEnabled }
  static var ocrModuleEnabled: Self { Preferences.Keys.ocrModuleEnabled }
  static var ocrRemoveLineBreaks: Self { Preferences.Keys.ocrRemoveLineBreaks }
  static var annotationModuleEnabled: Self { Preferences.Keys.annotationModuleEnabled }
  static var annotationAlwaysOnTop: Self { Preferences.Keys.annotationAlwaysOnTop }
  static var invertZoomScrollDirection: Self { Preferences.Keys.invertZoomScrollDirection }
  static var editAfterCapture: Self { Preferences.Keys.editAfterCapture }
  static var saveAfterCapture: Self { Preferences.Keys.saveAfterCapture }
  static var setupGuideSeen: Self { Preferences.Keys.setupGuideSeen }
  static var clearOnQuit: Self { Preferences.Keys.clearOnQuit }
  static var clearSystemClipboard: Self { Preferences.Keys.clearSystemClipboard }
  static var ignoreAllAppsExceptListed: Self { Preferences.Keys.ignoreAllAppsExceptListed }
  static var ignoreEvents: Self { Preferences.Keys.ignoreEvents }
  static var ignoreOnlyNextEvent: Self { Preferences.Keys.ignoreOnlyNextEvent }
  static var pasteByDefault: Self { Preferences.Keys.pasteByDefault }
  static var openPreviewAutomatically: Self { Preferences.Keys.openPreviewAutomatically }
  static var removeFormattingByDefault: Self { Preferences.Keys.removeFormattingByDefault }
  static var showFooter: Self { Preferences.Keys.showFooter }
  static var showInStatusBar: Self { Preferences.Keys.showInStatusBar }
  static var showRecentCopyInMenuBar: Self { Preferences.Keys.showRecentCopyInMenuBar }
  static var showSearch: Self { Preferences.Keys.showSearch }
  static var showSpecialSymbols: Self { Preferences.Keys.showSpecialSymbols }
  static var showTitle: Self { Preferences.Keys.showTitle }
  static var suppressClearAlert: Self { Preferences.Keys.suppressClearAlert }
  static var showApplicationIcons: Self { Preferences.Keys.showApplicationIcons }
  static var showHexColorSwatch: Self { Preferences.Keys.showHexColorSwatch }
  static var translucentPanelBackground: Self { Preferences.Keys.translucentPanelBackground }
}

nonisolated extension Preferences.Key where Value == Double {
  static var clipboardCheckInterval: Self { Preferences.Keys.clipboardCheckInterval }
  static var annotationFontSize: Self { Preferences.Keys.annotationFontSize }
}

nonisolated extension Preferences.Key where Value == Set<NSPasteboard.PasteboardType> {
  static var enabledPasteboardTypes: Self { Preferences.Keys.enabledPasteboardTypes }
}

nonisolated extension Preferences.Key where Value == HighlightMatch {
  static var highlightMatch: Self { Preferences.Keys.highlightMatch }
}

nonisolated extension Preferences.Key where Value == [String] {
  static var ocrLanguages: Self { Preferences.Keys.ocrLanguages }
  static var ignoreRegexp: Self { Preferences.Keys.ignoreRegexp }
  static var ignoredApps: Self { Preferences.Keys.ignoredApps }
}

nonisolated extension Preferences.Key where Value == Set<String> {
  static var ignoredPasteboardTypes: Self { Preferences.Keys.ignoredPasteboardTypes }
}

nonisolated extension Preferences.Key where Value == Int {
  static var captureDelay: Self { Preferences.Keys.captureDelay }
  static var imageMaxHeight: Self { Preferences.Keys.imageMaxHeight }
  static var popupScreen: Self { Preferences.Keys.popupScreen }
  static var previewDelay: Self { Preferences.Keys.previewDelay }
  static var size: Self { Preferences.Keys.size }
}

nonisolated extension Preferences.Key where Value == MenuIcon {
  static var menuIcon: Self { Preferences.Keys.menuIcon }
}

nonisolated extension Preferences.Key where Value == [String: Bool] {
  static var migrations: Self { Preferences.Keys.migrations }
}

nonisolated extension Preferences.Key where Value == PinOrder {
  static var pinOrder: Self { Preferences.Keys.pinOrder }
}

nonisolated extension Preferences.Key where Value == PinsPosition {
  static var pinTo: Self { Preferences.Keys.pinTo }
}

nonisolated extension Preferences.Key where Value == PopupPosition {
  static var popupPosition: Self { Preferences.Keys.popupPosition }
}

nonisolated extension Preferences.Key where Value == Search.Mode {
  static var searchMode: Self { Preferences.Keys.searchMode }
}

nonisolated extension Preferences.Key where Value == SearchVisibility {
  static var searchVisibility: Self { Preferences.Keys.searchVisibility }
}

nonisolated extension Preferences.Key where Value == Sorter.By {
  static var sortBy: Self { Preferences.Keys.sortBy }
}

nonisolated extension Preferences.Key where Value == NSSize {
  static var windowSize: Self { Preferences.Keys.windowSize }
}

nonisolated extension Preferences.Key where Value == NSPoint {
  static var windowPosition: Self { Preferences.Keys.windowPosition }
}

nonisolated extension Preferences.Key where Value == CGFloat {
  static var previewWidth: Self { Preferences.Keys.previewWidth }
}

nonisolated extension Preferences.Key where Value == String {
  static var captureFolderBookmark: Self { Preferences.Keys.captureFolderBookmark }
  static var annotationLastSaveDirectory: Self { Preferences.Keys.annotationLastSaveDirectory }
  static var appLanguage: Self { Preferences.Keys.appLanguage }
  static var translationTargetLanguage: Self { Preferences.Keys.translationTargetLanguage }
  static var ocrLineBreakMode: Self { Preferences.Keys.ocrLineBreakMode }
  static var annotationShapeTool: Self { Preferences.Keys.annotationShapeTool }
}

nonisolated extension Preferences.Key where Value == [String: AnnotationColor] {
  static var annotationToolColors: Self { Preferences.Keys.annotationToolColors }
  static var annotationShapeFillColors: Self { Preferences.Keys.annotationShapeFillColors }
}

nonisolated extension Preferences.Key where Value == [String: Double] {
  static var annotationToolStrokeWidths: Self { Preferences.Keys.annotationToolStrokeWidths }
}

nonisolated extension Preferences.Key where Value == AnnotationSpotlightShape {
  static var annotationSpotlightShape: Self { Preferences.Keys.annotationSpotlightShape }
}

nonisolated extension Preferences.Key where Value == AnnotationArrowStyle {
  static var annotationArrowStyle: Self { Preferences.Keys.annotationArrowStyle }
}

nonisolated extension Preferences.Key where Value == AppAppearance {
  static var appAppearance: Self { Preferences.Keys.appAppearance }
}

nonisolated extension Preferences.Key where Value == CaptureCornerStyle {
  static var captureCornerStyle: Self { Preferences.Keys.captureCornerStyle }
}
