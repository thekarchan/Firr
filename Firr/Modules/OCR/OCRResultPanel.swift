import AppKit
import SwiftUI
import Observation
import QuartzCore

nonisolated enum OCRTextFormatting {
  private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

  @MainActor static func defaultOutput(_ text: String) -> String {
    Preferences[.ocrRemoveLineBreaks] ? cutBreaks(text) : text
  }

  @MainActor static func defaultHTML(text: String, html: String? = nil) -> String? {
    guard !Preferences[.ocrRemoveLineBreaks] else { return nil }
    return html ?? OCRTableLayout.html(forTSV: text)
  }

  static func cutBreaks(_ text: String) -> String {
    let source = text.contains("\t")
      ? OCRTableLayout.parseTSV(text).flatMap { $0 }.joined(separator: "\n")
      : text
    let lines = source.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    return lines.reduce("") { result, line in
      guard !result.isEmpty else { return line }
      let latin = result.last?.isASCII == true && line.first?.isASCII == true
      return result + (latin ? " " : "") + line
    }
  }
  static func mayCopy(startChangeCount: Int, currentChangeCount: Int) -> Bool { startChangeCount == currentChangeCount }

  static func webURL(in text: String) -> URL? {
    let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !address.isEmpty, !address.contains(where: \.isWhitespace), !address.contains("\\") else { return nil }

    let url: URL?
    if let explicit = URL(string: address), let scheme = explicit.scheme?.lowercased(),
       scheme == "http" || scheme == "https" {
      url = explicit
    } else {
      let range = NSRange(address.startIndex..., in: address)
      guard let match = linkDetector?.firstMatch(in: address, range: range), match.range == range else { return nil }
      url = match.url
    }
    guard let url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = url.host, !host.isEmpty else { return nil }
    return url
  }
}

/// Keeps the recognized line structure intact so the toggle is reversible.
@MainActor @Observable final class OCRResultDisplayState {
  enum CopyTarget: Equatable {
    case original
    case translation
  }

  let originalText: String
  let originalHTML: String?
  let isTranslation: Bool
  let targetLanguage: String
  var rawTranslatedText: String?
  var rawTranslatedHTML: String?
  var translationError: String
  var copiedTarget: CopyTarget
  private(set) var removesBreaks: Bool
  var isExpanded = false
  var originalOverflows = false
  var translationOverflows = false
  var hasOverflow: Bool { originalOverflows || translationOverflows }
  var copied: Bool
  var error = ""
  var isError: Bool = false
  var isNotice: Bool = false

  var webURL: URL? {
    guard !isNotice, !isError, !isTranslation else { return nil }
    return OCRTextFormatting.webURL(in: originalText)
  }
  var text: String { removesBreaks ? OCRTextFormatting.cutBreaks(originalText) : originalText }
  var activeOriginalHTML: String? {
    removesBreaks ? nil : (originalHTML ?? OCRTableLayout.html(forTSV: originalText))
  }
  var displayedTranslatedText: String {
    guard let rawTranslatedText else { return "" }
    return removesBreaks ? OCRTextFormatting.cutBreaks(rawTranslatedText) : rawTranslatedText
  }
  var activeTranslatedHTML: String? {
    guard !removesBreaks, let rawTranslatedText else { return nil }
    return rawTranslatedHTML ?? OCRTableLayout.repopulateHTML(originalHTML, translatedTSV: rawTranslatedText)
  }
  var buttonTitle: String { removesBreaks ? "Add break" : "Cut break" }
  var hasLineBreaks: Bool {
    originalText.rangeOfCharacter(from: .newlines) != nil
      || originalText.contains("\t")
      || rawTranslatedText?.rangeOfCharacter(from: .newlines) != nil
      || rawTranslatedText?.contains("\t") == true
  }

  init(
    text: String,
    html: String? = nil,
    copied: Bool,
    isError: Bool = false,
    error: String = "",
    isNotice: Bool = false,
    isTranslation: Bool = false,
    translatedText: String? = nil,
    translatedHTML: String? = nil,
    translationError: String = "",
    targetLanguage: String = "auto",
    copiedTarget: CopyTarget = .translation
  ) {
    originalText = text
    originalHTML = html
    removesBreaks = Preferences[.ocrRemoveLineBreaks]
    self.copied = copied
    self.isError = isError
    self.error = error
    self.isNotice = isNotice
    self.isTranslation = isTranslation
    self.rawTranslatedText = translatedText
    self.rawTranslatedHTML = translatedHTML
    self.translationError = translationError
    self.targetLanguage = targetLanguage
    self.copiedTarget = copiedTarget
  }

  func toggleBreaks() { removesBreaks.toggle() }
}

@MainActor final class OCRResultPresenter {
  static let shared = OCRResultPresenter()
  private static let dismissShortcut = HotKeys.Name("firr.dismissOCRResult",
    initial: HotKeys.Shortcut(.escape, modifiers: []))
  private let environment: AppEnvironment
  private(set) var current: OCRResultPanel?
  init(environment: AppEnvironment = .current) { self.environment = environment }

  func dismiss() {
    current?.close()
    current = nil
  }

  func show(text: String, html: String? = nil, copied: Bool, anchor sourceAnchor: CGRect? = nil) {
    guard !environment.isRunningUnitTests else { return }
    // One result at a time; a newer result replaces the old overlay.
    let anchor = sourceAnchor ?? Self.currentPageFrame()
    current?.close()
    let panel = OCRResultPanel(text: text, html: html, copied: copied, anchor: anchor) { [weak self] in self?.resultDidClose() }
    presentResult(panel)
  }

  func showTranslation(
    originalText: String,
    originalHTML: String? = nil,
    translatedText: String?,
    translatedHTML: String? = nil,
    copied: Bool,
    translationError: String = "",
    targetLanguage: String = "auto",
    anchor sourceAnchor: CGRect? = nil
  ) {
    guard !environment.isRunningUnitTests else { return }
    let anchor = sourceAnchor ?? Self.currentPageFrame()
    current?.close()
    let panel = OCRResultPanel(
      text: originalText,
      html: originalHTML,
      copied: copied,
      isTranslation: true,
      translatedText: translatedText,
      translatedHTML: translatedHTML,
      translationError: translationError,
      targetLanguage: targetLanguage,
      anchor: anchor
    ) { [weak self] in self?.resultDidClose() }
    presentResult(panel)
  }

  private func presentResult(_ panel: OCRResultPanel) {
    current = panel
    panel.present()
    // The panel leaves the user's app focused. Register Escape only for the lifetime of the result.
    HotKeys.onKeyDown(for: Self.dismissShortcut) { [weak self] in
      guard let self, self.current?.window?.isVisible == true else { return }
      if DesktopColorPicker.shared.isActive { DesktopColorPicker.shared.finish(); return }
      if ModuleCoordinator.shared.isSelecting { ModuleCoordinator.shared.cancelCapture(); return }
      self.dismiss()
    }
    panel.restartDismissal()
  }

  private func resultDidClose() {
    HotKeys.remove(Self.dismissShortcut)
    current = nil
  }

  func showNotice(_ message: String, isError: Bool = false, anchor sourceAnchor: CGRect? = nil) {
    guard !environment.isRunningUnitTests else { return }
    let anchor = sourceAnchor ?? Self.currentPageFrame()
    current?.close()
    let panel = OCRResultPanel(
      text: isError ? "" : message,
      copied: false,
      isError: isError,
      error: isError ? message : "",
      isNotice: true,
      anchor: anchor
    ) { [weak self] in self?.current = nil }
    current = panel
    panel.present()
    panel.restartDismissal()
  }

  func showError(_ message: String, anchor sourceAnchor: CGRect? = nil) {
    showNotice(message, isError: true, anchor: sourceAnchor)
  }

  private static func currentPageFrame() -> CGRect {
    let frontmost = NSWorkspace.shared.frontmostApplication
    if frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
      let window = NSApp.keyWindow, window.isVisible, !(window is OCRResultOverlayWindow) {
      return window.convertToScreen(window.contentLayoutRect)
    }
    // The existing window-frame helper reads public window geometry without requesting AX access.
    if let frame = frontmost?.windowFrame, frame.width >= 160, frame.height >= 100 { return frame }
    return (NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main)?.visibleFrame
      ?? NSScreen.fallbackVisibleFrame
  }
}

/// A non-key panel keeps the user's editor/caret active, including when its button is clicked.
@MainActor private final class OCRResultOverlayWindow: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

@MainActor final class OCRResultPanel: NSWindowController, NSWindowDelegate {
  static let displayDuration: Duration = .seconds(5)
  static let resultWidth: CGFloat = 420
  let state: OCRResultDisplayState
  private let onClose: () -> Void
  private let dismissAfter: Duration
  private var dismissalTask: Task<Void, Never>?
  private var dismissalGeneration = 0
  private var transitionGeneration = 0
  private let screenFrame: CGRect
  private(set) var isClosed = false
  private(set) var isDismissing = false
  private(set) var isHovered = false
  private var isInitializing = true
  private var isOpeningURL = false
  private let handleOpenSettings: (@MainActor () -> Void)?

  init(
    text: String,
    html: String? = nil,
    copied: Bool,
    isError: Bool = false,
    error: String = "",
    isNotice: Bool = false,
    isTranslation: Bool = false,
    translatedText: String? = nil,
    translatedHTML: String? = nil,
    translationError: String = "",
    targetLanguage: String = "auto",
    anchor: CGRect? = nil,
    dismissAfter: Duration = OCRResultPanel.displayDuration,
    openSettings: (@MainActor () -> Void)? = nil,
    onClose: @escaping () -> Void
  ) {
    self.onClose = onClose
    self.dismissAfter = dismissAfter
    self.handleOpenSettings = openSettings
    state = OCRResultDisplayState(
      text: text,
      html: html,
      copied: copied,
      isError: isError,
      error: error,
      isNotice: isNotice,
      isTranslation: isTranslation,
      translatedText: translatedText,
      translatedHTML: translatedHTML,
      translationError: translationError,
      targetLanguage: targetLanguage,
      copiedTarget: isTranslation && translatedText != nil ? .translation : .original
    )
    let visible = NSScreen.hintScreenFrame(for: anchor)
    screenFrame = visible
    let frame = Self.overlayFrame(anchor: anchor ?? visible, visibleFrame: visible, isTranslation: isTranslation)
    let panel = OCRResultOverlayWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: true)
    panel.title = NSLocalizedString(isTranslation ? "Translation" : (isNotice || isError ? "Notice" : "Recognized text"), comment: "")
    panel.isReleasedWhenClosed = false; panel.isFloatingPanel = true; panel.hidesOnDeactivate = false
    panel.level = .statusBar; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
    panel.isExcludedFromWindowsMenu = true; panel.animationBehavior = .none
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    super.init(window: panel)
    panel.delegate = self
    panel.contentViewController = NSHostingController(rootView:
      OCRResultView(
        state: state,
        toggle: { [weak self] in self?.toggleBreaks() },
        copyOriginal: { [weak self] in self?.copyOriginal() },
        copyTranslation: { [weak self] in self?.copyTranslation() },
        openWebURL: { [weak self] in Task { await self?.openRecognizedURL() } },
        openSettings: { [weak self] in self?.openTranslationSettings() },
        maximumHeight: Self.maximumExpandedHeight(screenFrame: visible)
      )
      .background(OCRResultHoverTracking { [weak self] in self?.setHovered($0) })
      .frame(width: frame.width)
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
        self?.resizeToContent(height: height)
      })
    let height = panel.contentViewController?.view.fittingSize.height ?? frame.height
    panel.setFrame(ScreenHintPlacement.frame(size: CGSize(width: frame.width, height: ceil(height)), screenFrame: visible), display: false)
    isInitializing = false
  }
  required init?(coder: NSCoder) { nil }

  static func overlayFrame(anchor: CGRect, visibleFrame: CGRect, isTranslation: Bool = false) -> CGRect {
    let size = CGSize(width: resultWidth, height: isTranslation ? 236 : 52)
    return ScreenHintPlacement.frame(size: size, screenFrame: visibleFrame)
  }

  static func maximumExpandedHeight(screenFrame: CGRect) -> CGFloat {
    max(1, min(floor(screenFrame.height * 0.5), screenFrame.height - ScreenHintPlacement.topInset - 20))
  }

  private func resizeToContent(height: CGFloat) {
    guard !isInitializing, let window, !isClosed, height.isFinite, height > 0 else { return }
    let frame = ScreenHintPlacement.frame(size: CGSize(width: window.frame.width, height: ceil(height)), screenFrame: screenFrame)
    if abs(window.frame.height - frame.height) > 0.5 { window.setFrame(frame, display: true) }
  }

  func present() {
    guard let window, !isClosed else { return }
    window.alphaValue = 0
    window.orderFrontRegardless()
    fade(to: 1)
  }

  private func fade(to alpha: CGFloat, completion: (@MainActor @Sendable () -> Void)? = nil) {
    guard let window else { completion?(); return }
    transitionGeneration += 1
    let generation = transitionGeneration
    guard window.isVisible else { window.alphaValue = alpha; completion?(); return }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.1 : 0.18
      context.timingFunction = FirrAnimation.customEaseOutMedia
      window.animator().alphaValue = alpha
    } completionHandler: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.transitionGeneration == generation, !self.isClosed else { return }
        completion?()
      }
    }
  }

  private func dismissSmoothly() {
    isDismissing = true
    fade(to: 0) { [weak self] in self?.close() }
  }

  func toggleBreaks() {
    guard !isClosed, !state.originalText.isEmpty else { return }
    restartDismissal()
    state.toggleBreaks()
    if state.isTranslation {
      state.copied = false
      return
    }
    copyToPasteboard(state.text, html: state.activeOriginalHTML, target: .original)
  }

  func setHovered(_ hovered: Bool) {
    guard !isClosed, isHovered != hovered else { return }
    isHovered = hovered
    state.isExpanded = hovered
    restartDismissal()
  }

  func copyOriginal() {
    guard !isClosed, !state.originalText.isEmpty else { return }
    restartDismissal()
    copyToPasteboard(state.text, html: state.activeOriginalHTML, target: .original)
  }

  func copyTranslation() {
    guard !isClosed, !state.displayedTranslatedText.isEmpty else { return }
    restartDismissal()
    copyToPasteboard(state.displayedTranslatedText, html: state.activeTranslatedHTML, target: .translation)
  }

  func openRecognizedURL(using openURL: (URL) async -> Bool = OCRResultPanel.openInDefaultBrowser) async {
    guard !isClosed, !isOpeningURL, let url = state.webURL else { return }
    isOpeningURL = true
    restartDismissal()
    let opened = await openURL(url)
    isOpeningURL = false
    guard !isClosed else { return }
    if opened {
      close()
    } else {
      state.error = NSLocalizedString("Unable to open the website.", comment: "")
      restartDismissal()
    }
  }

  private static func openInDefaultBrowser(_ url: URL) async -> Bool {
    let workspace = NSWorkspace.shared
    // Look up the scheme without a domain so Universal Links cannot choose a different app.
    guard let scheme = url.scheme, let schemeURL = URL(string: "\(scheme):"),
          let browser = workspace.urlForApplication(toOpen: schemeURL) else { return false }
    return (try? await workspace.open([url], withApplicationAt: browser, configuration: .init())) != nil
  }

  static func openSystemTranslationSettings(workspace: NSWorkspace = .shared) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension"),
       workspace.open(url) {
      return
    }
    if let fallback = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings") {
      workspace.open(fallback)
    }
  }

  func openTranslationSettings() {
    restartDismissal()
    if let handleOpenSettings {
      handleOpenSettings()
    } else {
      Self.openSystemTranslationSettings()
    }
  }

  func applyViewTranslation(_ translated: String) {
    guard !isClosed, state.isTranslation, state.rawTranslatedText == nil, !translated.isEmpty else { return }
    state.rawTranslatedText = translated
    state.rawTranslatedHTML = OCRTableLayout.repopulateHTML(state.originalHTML, translatedTSV: translated)
    state.translationError = ""
    restartDismissal()
    do {
      _ = try History.shared.addText(
        state.displayedTranslatedText,
        html: state.activeTranslatedHTML,
        application: Bundle.main.bundleIdentifier
      )
      state.error = ""
    } catch {
      state.copied = false
      state.error = error.localizedDescription
    }
  }

  private func copyToPasteboard(_ content: String, html: String?, target: OCRResultDisplayState.CopyTarget) {
    do {
      let item = try History.shared.addText(content, html: html, application: Bundle.main.bundleIdentifier).item
      guard Clipboard.shared.copy(item, recordCopy: false) else { throw Clipboard.Failure.cannotCopy }
      state.copied = true
      state.copiedTarget = target
      state.error = ""
    } catch {
      state.copied = false
      state.error = error.localizedDescription
    }
  }

  func restartDismissal() {
    guard !isClosed else { return }
    isDismissing = false
    if window?.isVisible == true { fade(to: 1) }
    dismissalTask?.cancel()
    dismissalTask = nil
    dismissalGeneration += 1
    guard !isHovered, !isOpeningURL else { return }
    let generation = dismissalGeneration
    let deadline = ContinuousClock.now.advanced(by: dismissAfter)
    dismissalTask = Task { [weak self] in
      do { try await Task.sleep(until: deadline, tolerance: .milliseconds(10), clock: .continuous) } catch { return }
      guard let self, !Task.isCancelled, self.dismissalGeneration == generation else { return }
      self.dismissSmoothly()
    }
  }
  override func close() {
    guard !isClosed else { return }
    isClosed = true; isDismissing = false; isHovered = false; state.isExpanded = false
    dismissalGeneration += 1; transitionGeneration += 1
    dismissalTask?.cancel(); dismissalTask = nil
    window?.orderOut(nil); window?.delegate = nil; window?.contentViewController = nil
    super.close(); onClose()
  }
  func windowWillClose(_ notification: Notification) { close() }
}

/// SwiftUI hover tracking may require an active window. This panel intentionally
/// never becomes key, so its tracking area must remain active in the background.
private struct OCRResultHoverTracking: NSViewRepresentable {
  let changed: (Bool) -> Void
  func makeNSView(context: Context) -> HoverView {
    let view = HoverView()
    view.identifier = NSUserInterfaceItemIdentifier("ocr-result-hover-tracker")
    view.setAccessibilityElement(false)
    view.changed = changed
    return view
  }
  func updateNSView(_ view: HoverView, context: Context) { view.changed = changed }
  static func dismantleNSView(_ view: HoverView, coordinator: ()) { view.changed(false) }

  final class HoverView: NSView {
    var changed: (Bool) -> Void = { _ in }
    private var area: NSTrackingArea?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
      if let area { removeTrackingArea(area) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                owner: self, userInfo: nil)
      addTrackingArea(area); self.area = area
      super.updateTrackingAreas()
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.window, window.isVisible else { return }
        self.changed(self.visibleRect.contains(self.convert(window.mouseLocationOutsideOfEventStream, from: nil)))
      }
    }
    override func mouseEntered(with event: NSEvent) { changed(true) }
    override func mouseExited(with event: NSEvent) { changed(false) }
  }
}

private struct OCRResultView: View {
  @Bindable var state: OCRResultDisplayState
  let toggle: () -> Void
  let copyOriginal: () -> Void
  let copyTranslation: () -> Void
  let openWebURL: () -> Void
  var openSettings: () -> Void = { OCRResultPanel.openSystemTranslationSettings() }
  let maximumHeight: CGFloat
  @State private var bodyHeight: CGFloat = 1
  @State private var headerHeight: CGFloat = 24
  @State private var isHoveringSettingsLink = false

  private var headerStatusKey: String {
    if state.isNotice { return state.isError ? "Error" : "Notice" }
    if state.isError { return "Text recognition failed" }
    if state.originalText.isEmpty { return "No text found in this region." }
    if state.isTranslation {
      if state.copied {
        return state.copiedTarget == .translation
          ? "Translation copied to the clipboard"
          : "Original text copied to the clipboard"
      }
      return "Click to copy"
    }
    return state.copied ? "Copied to clipboard" : "Recognized text saved to history"
  }

  private var showsBreakToggle: Bool { !state.isNotice && !state.isError && !state.originalText.isEmpty }
  private var showsHeader: Bool { (!state.isNotice && showsBreakToggle) || state.isTranslation }
  // Measure the fixed first row so translated status text and long localized
  // button titles never reduce the scroll viewport by an assumed height.
  private var maximumBodyHeight: CGFloat {
    max(1, maximumHeight - 28 - (showsHeader ? headerHeight + 8 : 0))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if showsHeader {
        HStack(alignment: .center, spacing: 12) {
          applicationIcon
          Text(LocalizedStringKey(headerStatusKey))
            .font(.callout.weight(state.isTranslation ? .semibold : .regular))
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
          if showsBreakToggle {
            Button(LocalizedStringKey(state.buttonTitle), action: toggle)
              .buttonStyle(.bordered).controlSize(.small).disabled(!state.hasLineBreaks)
              .fixedSize()
              .accessibilityIdentifier("ocr-result-breaks")
          }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
      }
      OCRResultScrollView(contentHeight: bodyHeight, expanded: state.isExpanded,
                          showsScroller: state.isExpanded && bodyHeight > maximumBodyHeight) {
        Group {
          if state.isTranslation { translationBody }
          else { compactBody }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .firrTheme()
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
      }
      .frame(height: min(bodyHeight, maximumBodyHeight))
      .accessibilityIdentifier("ocr-result-body")
    }
    .padding(14)
    .background {
      // Filling the shape explicitly avoids the material background's system outline.
      OCRPopupMaterial()
    }
    .firrTheme()
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(LocalizedStringKey(headerStatusKey)))
  }

  private var compactBody: some View {
    HStack(alignment: .top, spacing: 12) {
      if !showsHeader { applicationIcon }
      VStack(alignment: .leading, spacing: 4) {
        if state.isError {
          resultText(state.error.isEmpty ? NSLocalizedString("An unknown error occurred.", comment: "") : state.error) {
            state.originalOverflows = $0
          }
        } else if state.originalText.isEmpty {
          resultText(NSLocalizedString("No text found in this region.", comment: "")) {
            state.originalOverflows = $0
          }
        } else if let webURL = state.webURL {
          OCRWebAddressLink(
            text: state.text,
            url: webURL,
            expanded: state.isExpanded,
            overflowChanged: { state.originalOverflows = $0 },
            action: openWebURL
          )
        } else {
          resultText(state.text) {
            state.originalOverflows = $0
          }
        }
        if !state.isError && !state.error.isEmpty {
          Text(state.error).font(.caption).foregroundStyle(.red).lineLimit(2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var applicationIcon: some View {
    FirrLogoBadge()
  }

  private func resultText(_ text: String, weight: Font.Weight = .regular,
                          overflowChanged: @escaping (Bool) -> Void) -> some View {
    OCRResultText(text: text, expanded: state.isExpanded, weight: weight, overflowChanged: overflowChanged)
  }

  private var translationBody: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Original").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      Button(action: copyOriginal) {
        resultText(state.text) { state.originalOverflows = $0 }
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text("Original"))
      .accessibilityValue(Text(state.text))
      .accessibilityHint(Text("Copy Original"))
      .accessibilityIdentifier("translation-result-original")
      Divider()
      Text("Translation").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if !state.displayedTranslatedText.isEmpty {
        Button(action: copyTranslation) {
          resultText(state.displayedTranslatedText, weight: .medium) { state.translationOverflows = $0 }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Translation"))
        .accessibilityValue(Text(state.displayedTranslatedText))
        .accessibilityHint(Text("Copy Translation"))
        .accessibilityIdentifier("translation-result-translated")
      } else {
        resultText(state.translationError.isEmpty
          ? NSLocalizedString("Unable to translate text. Check system language settings and try again.", comment: "")
          : state.translationError) { state.translationOverflows = $0 }
          .foregroundStyle(.secondary)
        translationSettingsLink
      }
      if !state.error.isEmpty {
        Text(state.error).font(.caption).foregroundStyle(.red).lineLimit(1)
      }
    }
  }

  private var translationSettingsLink: some View {
    Button(action: openSettings) {
      HStack(spacing: 4) {
        Text(NSLocalizedString("System Settings → General → Language & Region → Translation Languages", comment: ""))
          .font(.caption)
          .underline()
          .fixedSize(horizontal: false, vertical: true)
        Image(systemName: "arrow.up.forward.app")
          .font(.caption)
      }
      .foregroundStyle(isHoveringSettingsLink ? Color.accentColor : Color.accentColor.opacity(0.85))
    }
    .buttonStyle(.plain)
    .onHover { isHoveringSettingsLink = $0 }
    .accessibilityLabel(Text(NSLocalizedString("System Settings → General → Language & Region → Translation Languages", comment: "")))
    .accessibilityHint(Text(NSLocalizedString("Open System Settings", comment: "")))
    .accessibilityIdentifier("translation-settings-link")
  }
}

/// Own the native scroll view so system overlay-scroller preferences cannot hide
/// the scrollbar requested for long results. SwiftUI still owns text and layout.
private struct OCRResultScrollView<Content: View>: NSViewRepresentable {
  let contentHeight: CGFloat
  let expanded: Bool
  let showsScroller: Bool
  @ViewBuilder let content: () -> Content

  func makeNSView(context: Context) -> ResultScrollView<Content> {
    ResultScrollView(content: content())
  }

  func updateNSView(_ view: ResultScrollView<Content>, context: Context) {
    view.hostingView.rootView = OCRResultScrollDocument(content: content())
    view.contentHeight = contentHeight
    view.allowsScrolling = expanded && showsScroller
    view.hasVerticalScroller = showsScroller
    view.synchronizeDocument()
    if !expanded { view.contentView.scroll(to: .zero); view.reflectScrolledClipView(view.contentView) }
  }
}

private struct OCRResultScrollDocument<Content: View>: View {
  let content: Content

  var body: some View {
    // The hosted document can still have the previous height during a layout pass.
    content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

private final class ResultScrollView<Content: View>: NSScrollView {
  let hostingView: NSHostingView<OCRResultScrollDocument<Content>>
  var contentHeight: CGFloat = 1
  var allowsScrolling = false

  init(content: Content) {
    hostingView = NSHostingView(rootView: OCRResultScrollDocument(content: content))
    super.init(frame: .zero)
    drawsBackground = false; borderType = .noBorder
    scrollerStyle = .legacy; autohidesScrollers = false
    hasHorizontalScroller = false
    documentView = hostingView
  }
  required init?(coder: NSCoder) { nil }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func scrollWheel(with event: NSEvent) {
    if allowsScrolling { super.scrollWheel(with: event) }
  }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize); synchronizeDocument()
  }
  override func tile() { super.tile(); synchronizeDocument() }

  func synchronizeDocument() {
    let size = CGSize(width: max(1, contentSize.width), height: max(1, contentHeight))
    if hostingView.frame.size != size { hostingView.setFrameSize(size) }
  }
}

/// Measure both variants at the actual text-column width. Counting newlines misses
/// wrapping, especially for CJK text and long paragraphs without explicit breaks.
private struct OCRResultText: View {
  let text: String
  var isUnderlined: Bool = false
  let expanded: Bool
  let weight: Font.Weight
  let overflowChanged: (Bool) -> Void
  @State private var previewHeight: CGFloat = 0
  @State private var ninthLineHeight: CGFloat = 0

  private var overflows: Bool { ninthLineHeight > previewHeight + 0.5 }
  private var fadeHeight: CGFloat { max(0, ninthLineHeight - previewHeight) }

  private func label(limit: Int?) -> some View {
    Text(text)
      .underline(isUnderlined)
      .font(.callout.weight(weight))
      .lineLimit(limit)
      .truncationMode(.tail)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  var body: some View {
    label(limit: nil)
      .frame(height: expanded || ninthLineHeight == 0 ? nil : ninthLineHeight, alignment: .top)
      .clipped()
      .mask {
        if !expanded && overflows && fadeHeight > 0 {
          VStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
              .frame(height: fadeHeight)
          }
        } else { Rectangle() }
      }
      .overlay {
        GeometryReader { geometry in
          ZStack(alignment: .topLeading) {
            label(limit: 8)
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
            label(limit: 9)
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ninthLineHeight = $0 }
          }
          .frame(width: geometry.size.width, alignment: .topLeading)
          .hidden().accessibilityHidden(true).allowsHitTesting(false)
        }
      }
      .onChange(of: overflows) { _, overflows in overflowChanged(overflows) }
  }
}

private struct OCRWebAddressLink: View {
  let text: String
  let url: URL
  let expanded: Bool
  var weight: Font.Weight = .regular
  let overflowChanged: (Bool) -> Void
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      OCRResultText(
        text: text,
        isUnderlined: isHovered,
        expanded: expanded,
        weight: weight,
        overflowChanged: overflowChanged
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(OCRLinkCursorTracking(isHovered: $isHovered))
    .onHover { inside in
      isHovered = inside
      if inside {
        NSCursor.pointingHand.set()
      } else {
        NSCursor.arrow.set()
      }
    }
    .onDisappear {
      if isHovered {
        NSCursor.arrow.set()
      }
    }
    .help(url.absoluteString)
    .accessibilityLabel(Text(text))
    .accessibilityHint(Text(NSLocalizedString("Open in Browser", comment: "")))
    .accessibilityIdentifier("ocr-result-web-link")
  }
}

private struct OCRLinkCursorTracking: NSViewRepresentable {
  @Binding var isHovered: Bool

  func makeNSView(context: Context) -> CursorTrackingView {
    let view = CursorTrackingView()
    view.identifier = NSUserInterfaceItemIdentifier("ocr-link-cursor-tracker")
    view.setAccessibilityElement(false)
    view.onHoverChange = { [weak view] hovered in
      guard view != nil else { return }
      DispatchQueue.main.async {
        isHovered = hovered
      }
    }
    return view
  }

  func updateNSView(_ view: CursorTrackingView, context: Context) {
    view.onHoverChange = { [weak view] hovered in
      guard view != nil else { return }
      DispatchQueue.main.async {
        isHovered = hovered
      }
    }
  }

  static func dismantleNSView(_ view: CursorTrackingView, coordinator: ()) {
    view.cleanup()
  }

  final class CursorTrackingView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    private var area: NSTrackingArea?
    private var isCurrentlyHovered = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
      if let area { removeTrackingArea(area) }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
        owner: self,
        userInfo: nil
      )
      addTrackingArea(area)
      self.area = area
      super.updateTrackingAreas()

      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.window, window.isVisible else { return }
        let mousePos = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let inside = self.visibleRect.contains(mousePos)
        if self.isCurrentlyHovered != inside {
          self.setHovered(inside)
        }
      }
    }

    override func cursorUpdate(with event: NSEvent) {
      if isCurrentlyHovered {
        NSCursor.pointingHand.set()
      }
    }

    override func mouseEntered(with event: NSEvent) {
      setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
      setHovered(false)
    }

    private func setHovered(_ hovered: Bool) {
      guard isCurrentlyHovered != hovered else { return }
      isCurrentlyHovered = hovered
      if hovered {
        NSCursor.pointingHand.set()
      } else {
        NSCursor.arrow.set()
      }
      onHoverChange?(hovered)
    }

    func cleanup() {
      if isCurrentlyHovered {
        NSCursor.arrow.set()
        isCurrentlyHovered = false
      }
    }

    deinit {
      if isCurrentlyHovered {
        DispatchQueue.main.async {
          NSCursor.arrow.set()
        }
      }
    }
  }
}
