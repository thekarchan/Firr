import AppKit
import Observation
import SwiftData
import os
import UniformTypeIdentifiers

@MainActor @Observable final class ModuleCoordinator {
  enum CaptureKind { case image, text, translation }
  struct CaptureConfiguration {
    var isEnabled = true
    var delaySeconds = 0
  }
  private final class OCRJob {
    let id = UUID()
    let startedAt: ContinuousClock.Instant
    let enqueuedAt = ContinuousClock.now
    let image: CGImage?
    let itemID: PersistentIdentifier?
    let fingerprint: String
    let url: URL
    private(set) var copyText: Bool
    private(set) var translateText: Bool
    let targetLanguage: String
    private var copyStartChangeCount: Int?
    let temporary: Bool
    let resultAnchor: CGRect?
    let languages: [String]
    private(set) var needsFeedback: Bool
    private(set) var resolved = false
    let visionOnly: Bool
    private var completions: [(Result<String, Error>) -> Void] = []

    init(itemID: PersistentIdentifier?, fingerprint: String, url: URL, copyText: Bool, translateText: Bool = false,
         targetLanguage: String = "auto", temporary: Bool = false, resultAnchor: CGRect? = nil,
         languages: [String], image: CGImage? = nil, visionOnly: Bool = false, startedAt: ContinuousClock.Instant = .now, completion: ((Result<String, Error>) -> Void)?) {
      self.image = image; self.visionOnly = visionOnly; self.startedAt = startedAt
      self.itemID = itemID; self.fingerprint = fingerprint; self.url = url
      self.copyText = copyText; self.translateText = translateText; self.targetLanguage = targetLanguage; self.languages = languages
      self.temporary = temporary; self.resultAnchor = resultAnchor
      copyStartChangeCount = copyText ? Clipboard.shared.currentChangeCount : nil
      needsFeedback = copyText && completion == nil
      if let completion { completions.append(completion) }
    }
    func join(copyText: Bool, translateText: Bool = false, completion: ((Result<String, Error>) -> Void)?) {
      if copyText && !self.copyText { copyStartChangeCount = Clipboard.shared.currentChangeCount }
      self.copyText = self.copyText || copyText
      self.translateText = self.translateText || translateText
      needsFeedback = needsFeedback || (copyText && completion == nil)
      if let completion { completions.append(completion) }
    }
    @MainActor func copyResultIfUnchanged(_ item: HistoryItem) -> Bool {
      let clipboard = Clipboard.shared
      // Recognition and translation suspend. Check again just before writing.
      guard let copyStartChangeCount,
            OCRTextFormatting.mayCopy(startChangeCount: copyStartChangeCount, currentChangeCount: clipboard.currentChangeCount) else { return false }
      return clipboard.copy(item, recordCopy: false)
    }
    func finish(_ result: Result<String, Error>) {
      guard !resolved else { return }
      resolved = true
      if temporary { try? FileManager.default.removeItem(at: url) }
      let callbacks = completions
      completions.removeAll()
      let callbackStart = ContinuousClock.now
      callbacks.forEach { $0(result) }
      ActionTiming.ocr(id: id, stage: "callback", milliseconds: ActionTiming.milliseconds(since: callbackStart))
      let outcome: String
      switch result {
      case .success: outcome = "complete"
      case .failure(let error): outcome = error is CancellationError ? "cancelled" : "failed"
      }
      ActionTiming.ocr(id: id, stage: outcome, milliseconds: ActionTiming.milliseconds(since: startedAt))
    }
  }
  static let shared = ModuleCoordinator()
  private(set) var isSelecting = false
  private(set) var isCapturing = false
  private(set) var isRecognizing = false
  private(set) var message = ""
  private(set) var hasPendingScreenshot = false
  @ObservationIgnored private var pendingScreenshot: CGImage?
  @ObservationIgnored private var pendingScreenshotSession: AnnotationSession?
  @ObservationIgnored private var hiddenWindows: [NSWindow] = []
  @ObservationIgnored private weak var appendTarget: AnnotationWindowController?
  @ObservationIgnored private var scrollingCapture: ScrollingCaptureController?
  @ObservationIgnored private var selection: RegionSelection?
  @ObservationIgnored private var windowSelection: WindowSelection?
  @ObservationIgnored private var savePanel: NSSavePanel?
  @ObservationIgnored private var captureTask: Task<Void, Never>?
  @ObservationIgnored private var workerTask: Task<Void, Never>?
  @ObservationIgnored private var feedbackTask: Task<Void, Never>?
  @ObservationIgnored private var progressPanel: OCRProgressPanel?
  @ObservationIgnored private let firstRecognitionNotice = OCRFirstRecognitionNotice()
  @ObservationIgnored private var pending: [OCRJob] = []
  @ObservationIgnored private var activeJob: OCRJob?
  @ObservationIgnored private var captureKind: CaptureKind?
  @ObservationIgnored private(set) var lastRegion: CGRect?
  @ObservationIgnored private var started = false
  private let logger = Logger(subsystem: "com.thekarchan.Firr", category: "Modules")
  private let captureConfiguration: @MainActor (CaptureKind) -> CaptureConfiguration
  private let waitForCaptureDelay: @MainActor (Duration) async throws -> Void
  private let captureImage: (@MainActor (CaptureKind, CaptureMode) async throws -> CGImage)?
  private let recognizeText: @MainActor (URL, [String], UUID, Bool) async throws -> OCRRecognizedContent
  private let recognizeVisionText: @MainActor (URL, [String], UUID, Bool) async throws -> OCRRecognizedContent
  private let translateText: @MainActor (String, String) async throws -> String

  /// The scheduling path can run against controlled time and an image provider without requesting screen access.
  init(captureConfiguration: @escaping @MainActor (CaptureKind) -> CaptureConfiguration = { kind in
    CaptureConfiguration(isEnabled: kind == .image ? Preferences[.captureModuleEnabled] : Preferences[.ocrModuleEnabled],
                         delaySeconds: Preferences[.captureDelay])
  }, waitForCaptureDelay: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
       captureImage: (@MainActor (CaptureKind, CaptureMode) async throws -> CGImage)? = nil,
       recognizeStructuredText: @escaping @MainActor (URL, [String], UUID, Bool) async throws -> OCRRecognizedContent = { url, languages, id, interactive in
         try await OCRService.recognizeStructured(url: url, languages: languages, id: id, interactive: interactive, lineBreakMode: Preferences[.ocrLineBreakMode])
       },
       recognizeStructuredVisionText: @escaping @MainActor (URL, [String], UUID, Bool) async throws -> OCRRecognizedContent = { url, languages, id, interactive in
         try await OCRService.recognizeStructured(url: url, languages: languages, id: id, interactive: interactive, visionOnly: true, lineBreakMode: Preferences[.ocrLineBreakMode])
       },
       translateText: @escaping @MainActor (String, String) async throws -> String = { text, target in
         try await TranslationService.translate(text: text, preferredTarget: target)
       }) {
    self.captureConfiguration = captureConfiguration
    self.waitForCaptureDelay = waitForCaptureDelay
    self.captureImage = captureImage
    self.recognizeText = recognizeStructuredText
    self.recognizeVisionText = recognizeStructuredVisionText
    self.translateText = translateText
  }

  convenience init(
    captureConfiguration: @escaping @MainActor (CaptureKind) -> CaptureConfiguration = { kind in
      CaptureConfiguration(isEnabled: kind == .image ? Preferences[.captureModuleEnabled] : Preferences[.ocrModuleEnabled],
                           delaySeconds: Preferences[.captureDelay])
    },
    waitForCaptureDelay: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    captureImage: (@MainActor (CaptureKind, CaptureMode) async throws -> CGImage)? = nil,
    recognizeText: @escaping @MainActor (URL, [String], UUID, Bool) async throws -> String,
    recognizeVisionText: (@MainActor (URL, [String], UUID, Bool) async throws -> String)? = nil,
    translateText: @escaping @MainActor (String, String) async throws -> String = { text, target in
      try await TranslationService.translate(text: text, preferredTarget: target)
    }
  ) {
    self.init(
      captureConfiguration: captureConfiguration,
      waitForCaptureDelay: waitForCaptureDelay,
      captureImage: captureImage,
      recognizeStructuredText: { url, languages, id, interactive in
        let text = try await recognizeText(url, languages, id, interactive)
        return OCRRecognizedContent(text: text, html: OCRTableLayout.html(forTSV: text))
      },
      recognizeStructuredVisionText: { url, languages, id, interactive in
        if let recognizeVisionText {
          let text = try await recognizeVisionText(url, languages, id, interactive)
          return OCRRecognizedContent(text: text, html: OCRTableLayout.html(forTSV: text))
        }
        return try await OCRService.recognizeStructured(url: url, languages: languages, id: id, interactive: interactive, visionOnly: true, lineBreakMode: Preferences[.ocrLineBreakMode])
      },
      translateText: translateText
    )
  }

  func start() {
    guard !started else { return }
    started = true
    HotKeys.onKeyDown(for: .captureRegion, timedAction: { [weak self] receivedAt in
      self?.begin(.image, inputStartedAt: receivedAt)
    })
    HotKeys.onKeyDown(for: .pickColor) { DesktopColorPicker.shared.toggle() }
    HotKeys.onKeyDown(for: .captureScroll) { [weak self] in self?.begin(.image, mode: .scrolling) }
    HotKeys.onKeyDown(for: .captureScreen) { [weak self] in self?.begin(.image, mode: .screen) }
    HotKeys.onKeyDown(for: .captureWindow) { [weak self] in self?.begin(.image, mode: .window) }
    HotKeys.onKeyDown(for: .captureRepeat) { [weak self] in self?.begin(.image, mode: .repeatLast) }
    HotKeys.onKeyDown(for: .recognizeRegion) { [weak self] in self?.begin(.text) }
    HotKeys.onKeyDown(for: .translateRegion) { [weak self] in self?.begin(.translation) }
    applyClipboardState()
    applyCaptureState()
    applyOCRState()
    Task { [weak self] in
      for await _ in Preferences.updates(.clipboardModuleEnabled, initial: false) { self?.applyClipboardState() }
    }
    Task { [weak self] in
      for await _ in Preferences.updates(.clipboardCheckInterval, initial: false) { self?.applyClipboardState(restart: true) }
    }
    Task { [weak self] in
      for await _ in Preferences.updates(.captureModuleEnabled, initial: false) { self?.applyCaptureState() }
    }
    Task { [weak self] in
      for await _ in Preferences.updates(.ocrModuleEnabled, initial: false) { self?.applyOCRState() }
    }
  }
  private func applyClipboardState(restart: Bool = false) {
    if Preferences[.clipboardModuleEnabled] {
      if restart { Clipboard.shared.restart() } else { Clipboard.shared.start() }
    } else { Clipboard.shared.stop() }
  }
  private func applyCaptureState() {
    if Preferences[.captureModuleEnabled] {
      [.captureRegion, .captureScreen, .captureWindow, .captureScroll, .captureRepeat].forEach { HotKeys.enable($0) }
    }
    else {
      HotKeys.disable([.captureRegion, .captureScreen, .captureWindow, .captureScroll, .captureRepeat])
      if captureKind == .image { cancelCapture() }
    }
  }
  private func applyOCRState() {
    if Preferences[.ocrModuleEnabled] {
      HotKeys.enable(.recognizeRegion)
      HotKeys.enable(.translateRegion)
    }
    else {
      HotKeys.disable([.recognizeRegion, .translateRegion])
      OCRWarmup.shared.cancel()
      if captureKind == .text || captureKind == .translation { cancelCapture() }
      cancelOCR()
      Task { await OCRWorkerPool.shared.invalidateSession() }
    }
  }

  func begin(_ kind: CaptureKind, mode: CaptureMode = .region, inputStartedAt: ContinuousClock.Instant? = nil) {
    IdleMemoryReclaimer.shared.cancelPending()
    let startedAt = inputStartedAt ?? .now
    guard captureConfiguration(kind).isEnabled else { return }
    guard !isSelecting && !isCapturing && scrollingCapture == nil else { return }
    let mode = kind == .translation ? CaptureMode.region : mode
    captureKind = kind
    let delay = kind == .image && mode != .scrolling ? captureConfiguration(kind).delaySeconds : 0
    if delay > 0 {
      isCapturing = true
      captureTask = Task { [weak self] in
        guard let self else { return }
        do {
          try await self.waitForCaptureDelay(.seconds(delay))
          try Task.checkCancellation()
        } catch {
          self.isCapturing = false; self.captureTask = nil; self.captureKind = nil
          if !(error is CancellationError) { self.report(error, capture: true) }
          return
        }
        // End ownership of the countdown before the flow creates its selection/capture task.
        self.captureTask = nil
        self.isCapturing = false
        self.startCaptureFlow(kind, mode: mode, startedAt: startedAt, inputStartedAt: inputStartedAt)
      }
      return
    }
    startCaptureFlow(kind, mode: mode, startedAt: startedAt, inputStartedAt: inputStartedAt)
  }

  func beginAppendCapture(for controller: AnnotationWindowController) {
    appendTarget = controller
    begin(.image, mode: .region)
  }

  static func shouldHideWindows(for mode: CaptureMode) -> Bool {
    mode != .region
  }

  private func startCaptureFlow(_ kind: CaptureKind, mode: CaptureMode, startedAt: ContinuousClock.Instant, inputStartedAt: ContinuousClock.Instant?) {
    guard captureConfiguration(kind).isEnabled else { captureKind = nil; appendTarget = nil; return }
    let mode = mode == .repeatLast && lastRegion == nil ? CaptureMode.region : mode
    if let captureImage {
      performCapture(kind) { try await captureImage(kind, mode) }
      return
    }
    OCRResultPresenter.shared.dismiss()
    if kind == .translation || Self.shouldHideWindows(for: mode) {
      AppState.shared.popup.close()
    }
    guard CapturePermission.ensureAccess() else { captureKind = nil; restoreCaptureWindows(); return }
    let displays = ScreenCaptureService.displays
    guard !displays.isEmpty else { captureKind = nil; restoreCaptureWindows(); return }
    message = ""
    let hadActiveEditor = (appendTarget == nil && kind == .image && AnnotationEditorCoordinator.shared.captureTarget != nil)
    if hadActiveEditor {
      AnnotationEditorCoordinator.shared.closeAndCopyActiveEditor()
    }
    if Self.shouldHideWindows(for: mode) {
      hiddenWindows = NSApp.windows.filter { $0.isVisible && !$0.isMiniaturized }
      hiddenWindows.forEach { $0.orderOut(nil) }
      SettingsHostClient.shared.hideForCapture()
    }
    captureKind = kind
    if mode == .screen {
      guard let plan = CapturePlan.screen(at: NSEvent.mouseLocation, displays: displays) else {
        restoreCaptureWindows(); captureKind = nil; return
      }
      performCapture(kind, scale: plan.scale) { try await ScreenCaptureService.capture(plan: plan, excluding: []) }
      return
    }
    if mode == .repeatLast {
      guard let lastRegion = self.lastRegion, let plan = CapturePlan(region: lastRegion, displays: displays) else {
        restoreCaptureWindows()
        captureKind = nil
        startCaptureFlow(kind, mode: .region, startedAt: startedAt, inputStartedAt: inputStartedAt)
        return
      }
      performCapture(kind, scale: plan.scale) {
        guard displays == ScreenCaptureService.displays else { throw ScreenCaptureService.Failure.displayChanged }
        return try await ScreenCaptureService.capture(plan: plan, excluding: [])
      }
      return
    }
    if mode == .window {
      isSelecting = true
      let picker = WindowSelection()
      windowSelection = picker
      picker.show { [weak self] result in
        guard let self else { return }
        self.isSelecting = false; self.windowSelection = nil
        switch result {
        case .success(let filter):
          self.performCapture(kind, scale: CGFloat(filter.pointPixelScale)) { try await ScreenCaptureService.capture(window: filter) }
        case .failure(let error): self.restoreCaptureWindows(); self.captureKind = nil; self.report(error, capture: true)
        case nil: self.restoreCaptureWindows(); self.captureKind = nil
        }
      }
      return
    }
    if mode == .scrolling {
      isSelecting = true
      let windowFrames = ScreenCaptureService.onScreenWindowFrames(for: displays)
      let selection = RegionSelection(displays: displays, windowFrames: windowFrames,
                                      cornerStyle: Preferences[.captureCornerStyle]) {
        ActionTiming.record(inputStartedAt == nil ? "capture.actionToFirstDraw" : "capture.hotkeyToFirstDraw", from: startedAt)
      }
      self.selection = selection
      selection.show { [weak self] result in
        guard let self else { return }
        self.selection = nil
        self.isSelecting = false
        guard let result, let plan = CapturePlan(region: result.region, displays: displays) else {
          self.restoreCaptureWindows(); self.captureKind = nil; return
        }
        self.lastRegion = result.region
        let controller = ScrollingCaptureController(plan: plan, excluding: result.excludedWindows) { [weak self] result in
          guard let self else { return }
          self.scrollingCapture = nil
          switch result {
          case .success(let image): self.performCapture(kind, scale: plan.scale, requiresLiveCapture: false) { image }
          case .failure(let error): self.restoreCaptureWindows(); self.report(error, capture: true)
          case nil: self.restoreCaptureWindows()
          }
        }
        self.scrollingCapture = controller
      }
      return
    }
    isSelecting = true
    captureTask = Task { [weak self] in
      guard let self else { return }
      do {
        if hadActiveEditor || self.appendTarget != nil || !self.hiddenWindows.isEmpty {
          try await Task.sleep(for: .milliseconds(100))
        }
        let windowFrames = ScreenCaptureService.onScreenWindowFrames(for: displays)
        let frozenList = try await ScreenCaptureService.captureDisplays()
        try Task.checkCancellation()
        guard !frozenList.isEmpty else {
          self.restoreCaptureWindows(); self.captureKind = nil; self.isSelecting = false
          return
        }
        let frozenMap = Dictionary(uniqueKeysWithValues: frozenList.map { ($0.0.id, $0.1) })
        let selection = RegionSelection(displays: displays, frozenImages: frozenMap,
                                        windowFrames: windowFrames,
                                        cornerStyle: Preferences[.captureCornerStyle]) {
          ActionTiming.record(inputStartedAt == nil ? "capture.actionToFirstDraw" : "capture.hotkeyToFirstDraw", from: startedAt)
        }
        self.selection = selection
        let subRegionTask = Task.detached(priority: .userInitiated) {
          ScreenCaptureService.detectSubRegions(in: frozenMap, displays: displays)
        }
        selection.show { [weak self] result in
          subRegionTask.cancel()
          guard let self else { return }
          self.selection = nil
          self.isSelecting = false
          guard let result, let plan = CapturePlan(region: result.region, displays: displays) else {
            self.restoreCaptureWindows(); self.captureKind = nil; return
          }
          self.lastRegion = result.region
          let cornerOverride: CaptureCornerOverride = result.matchedCornerRadius.map { .fixedPoints($0) } ?? .preferenceDefault
          self.performCapture(kind, scale: plan.scale, requiresLiveCapture: false, cornerOverride: cornerOverride) {
            guard displays == ScreenCaptureService.displays else { throw ScreenCaptureService.Failure.displayChanged }
            if let composed = ScreenCaptureService.compose(plan: plan, from: frozenMap) {
              return composed
            }
            return try await ScreenCaptureService.capture(plan: plan, excluding: result.excludedWindows)
          }
        }
        Task { [weak selection] in
          let subRegions = await subRegionTask.value
          guard !Task.isCancelled else { return }
          selection?.setDetectedSubRegions(subRegions)
        }
      } catch {
        self.restoreCaptureWindows(); self.captureKind = nil; self.isSelecting = false
        if !(error is CancellationError) { self.report(error, capture: true) }
      }
    }
  }

  private enum CaptureCornerOverride {
    case preferenceDefault
    case fixedPoints(CGFloat)
  }

  private func performCapture(_ kind: CaptureKind, scale: CGFloat? = nil, requiresLiveCapture: Bool = true,
                              cornerOverride: CaptureCornerOverride = .preferenceDefault,
                              operation: @escaping @MainActor () async throws -> CGImage) {
    let startedAt = ContinuousClock.now
    isCapturing = true
    captureTask = Task { [weak self] in
      guard let self else { return }
      var captured = false
      defer { self.restoreCaptureWindows(restoreSettingsFocus: !captured); self.captureTask = nil; self.isCapturing = false; self.captureKind = nil }
      do {
        if requiresLiveCapture {
          try await SettingsHostClient.shared.waitUntilHiddenForCapture()
          if !self.hiddenWindows.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
          }
        }
        let image = try await operation()
        ActionTiming.record("ocr.capture", from: startedAt)
        captured = true
        try Task.checkCancellation()
        if kind == .text { self.recognize(image: image, startedAt: startedAt); return }
        if kind == .translation { self.recognize(image: image, translate: true, startedAt: startedAt); return }
        if let target = self.appendTarget {
          self.appendTarget = nil
          try target.session.append(image)
          target.showWindow(nil); target.window?.makeKeyAndOrderFront(nil)
          return
        }
        let resolvedScale = scale ?? ScreenCaptureService.displays.first?.scale ?? 2
        let cornerRadius: CGFloat?
        switch cornerOverride {
        case .preferenceDefault:
          cornerRadius = Preferences[.captureCornerStyle] == .rounded
            ? CaptureCornerStyle.pixelRadius(for: resolvedScale) : nil
        case .fixedPoints(let points):
          cornerRadius = points > 0 ? min(64, (points * resolvedScale).rounded()) : nil
        }
        let session = AnnotationSession(image: image, initialCornerRadius: cornerRadius,
                                        styleDefaults: AnnotationToolStyleDefaults(persistent: true))
        let publishedImage = cornerRadius == nil ? image : try AnnotationRenderer().render(session: session)
        var preencodedPNG: Data?
        if CaptureOutput.configured == .file {
          self.pendingScreenshot = publishedImage
          self.pendingScreenshotSession = session
          self.hasPendingScreenshot = true
          preencodedPNG = try await self.saveScreenshot(publishedImage)
        }
        let saved = try AnnotationExport.publish(
          image: publishedImage,
          preencodedPNG: preencodedPNG,
          copy: true,
          archive: cornerRadius == nil ? nil : (try? session.archive())
        )
        self.pendingScreenshot = nil
        self.pendingScreenshotSession = nil
        self.hasPendingScreenshot = false
        ActionTiming.record("capture.imageToClipboard", from: startedAt)
        self.message = NSLocalizedString("Screenshot saved and copied.", comment: "")
        if Preferences[.ocrModuleEnabled] { self.enqueueOCR(for: saved) }
        if CaptureOutput.configured == .editor && Preferences[.annotationModuleEnabled] {
          let controller = AnnotationEditorCoordinator.shared.open(session: session)
          if let fingerprint = saved.imageAsset?.fingerprint { controller?.sourceFingerprints.insert(fingerprint) }
          return
        }
      } catch is CancellationError { }
      catch { self.report(error, capture: true) }
    }
  }

  @discardableResult
  private func saveScreenshot(_ image: CGImage) async throws -> Data {
    try Task.checkCancellation()
    let folder: URL
    if let configured = CaptureFolder.configuredURL { folder = configured }
    else if let selected = try await CaptureFolder.choose() { folder = selected }
    else { throw CancellationError() }
    try Task.checkCancellation()
    let pngData = try AnnotationRenderer.pngData(for: image)
    try CaptureFolder.save(image, pngData: pngData, to: folder)
    message = NSLocalizedString("Screenshot saved to file and copied.", comment: "")
    return pngData
  }
  func retryPendingScreenshot() {
    guard let image = pendingScreenshot, !isCapturing else { return }
    let session = pendingScreenshotSession
    isCapturing = true
    captureTask = Task { [weak self] in
      guard let self else { return }
      defer { self.isCapturing = false; self.captureTask = nil }
      do {
        let pngData = try await self.saveScreenshot(image)
        let archive = session?.document.imageCornerStyle == .rounded ? (try? session?.archive()) : nil
        _ = try AnnotationExport.publish(image: image, preencodedPNG: pngData, copy: true, archive: archive)
        self.pendingScreenshot = nil; self.pendingScreenshotSession = nil; self.hasPendingScreenshot = false
      } catch is CancellationError { }
      catch { self.report(error, capture: true) }
    }
  }
  func openPendingScreenshot() {
    guard let image = pendingScreenshot else { return }
    if let session = pendingScreenshotSession {
      _ = AnnotationEditorCoordinator.shared.open(session: session)
    } else {
      AnnotationEditorCoordinator.shared.open(image: image)
    }
    pendingScreenshot = nil; pendingScreenshotSession = nil; hasPendingScreenshot = false
  }
  private func restoreCaptureWindows(restoreSettingsFocus: Bool = true) {
    let windows = hiddenWindows
    hiddenWindows = []
    windows.forEach { $0.orderFront(nil) }
    if let target = appendTarget {
      target.showWindow(nil); target.window?.makeKeyAndOrderFront(nil)
      appendTarget = nil
    }
    SettingsHostClient.shared.restoreAfterCapture(focus: restoreSettingsFocus)
  }

  func cancelCapture() {
    selection?.cancel()
    selection = nil
    windowSelection?.cancel()
    windowSelection = nil
    scrollingCapture?.cancel(); scrollingCapture = nil
    restoreCaptureWindows()
    savePanel?.cancel(nil)
    isSelecting = false
    captureTask?.cancel()
  }

  func copyRecognizedText(for item: HistoryItem) {
    guard Preferences[.ocrModuleEnabled], item.hasImage else { return }
    let text = item.ocrText
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      enqueueOCR(for: item, copyText: true)
      return
    }
    do {
      let cachedHTML = OCRTableHTMLCache.html(for: item.imageAsset?.fingerprint)
      let deliveredHTML = OCRTextFormatting.defaultHTML(text: text, html: cachedHTML)
      let saved = try History.shared.addText(
        OCRTextFormatting.defaultOutput(text),
        html: deliveredHTML,
        application: Bundle.main.bundleIdentifier
      ).item
      let copied = Clipboard.shared.copy(saved, recordCopy: false)
      OCRResultPresenter.shared.show(text: text, html: cachedHTML ?? OCRTableLayout.html(forTSV: text), copied: copied)
    } catch {
      OCRResultPresenter.shared.showError(error.localizedDescription)
    }
  }

  func enqueueOCR(for item: HistoryItem, copyText: Bool = false,
                  completion: ((Result<String, Error>) -> Void)? = nil) {
    guard Preferences[.ocrModuleEnabled], let asset = item.imageAsset,
          let url = try? Storage.shared.assets.url(for: asset.originalPath) else {
      completion?(.failure(CancellationError())); return
    }
    if !copyText && ["complete", "empty"].contains(item.ocrState) { completion?(.success(item.ocrText)); return }
    let languages = Preferences[.ocrLanguages]
    if let job = ([activeJob].compactMap { $0 } + pending).first(where: {
      !$0.resolved && !(self.activeJob?.id == $0.id && self.workerTask?.isCancelled == true) && $0.itemID == item.persistentModelID && $0.fingerprint == asset.fingerprint && $0.languages == languages
    }) {
      job.join(copyText: copyText, completion: completion)
      if copyText, activeJob?.id != job.id {
        pending.removeAll { $0.id == job.id }
        submit(job)
      }
      if job.needsFeedback { scheduleFeedback() }
      return
    }
    item.ocrState = "pending"
    do { try Storage.shared.context.save() }
    catch { Storage.shared.context.rollback(); completion?(.failure(error)); report(error); return }
    submit(OCRJob(itemID: item.persistentModelID, fingerprint: asset.fingerprint, url: url,
                  copyText: copyText, languages: languages, completion: completion))
    if copyText && completion == nil { scheduleFeedback() }
    processNext()
  }

  func recognize(image: CGImage, translate: Bool = false, visionOnly: Bool = false, resultAnchor: CGRect? = nil, startedAt: ContinuousClock.Instant = .now,
                 completion: ((Result<String, Error>) -> Void)? = nil) {
    guard Preferences[.ocrModuleEnabled] else { completion?(.failure(CancellationError())); return }
    let languages = Preferences[.ocrLanguages]
    let targetLanguage = Preferences[.translationTargetLanguage]
    if let job = ([activeJob].compactMap { $0 } + pending).first(where: {
      !$0.resolved && $0.image === image && $0.languages == languages && $0.translateText == translate && $0.visionOnly == visionOnly &&
        (!translate || $0.targetLanguage == targetLanguage) &&
        !(self.activeJob?.id == $0.id && self.workerTask?.isCancelled == true)
    }) {
      job.join(copyText: true, translateText: translate, completion: completion)
      scheduleFeedback()
      return
    }
    let url = FileManager.default.temporaryDirectory.appending(path: "Firr-OCR-\(UUID().uuidString).tiff")
    let job = OCRJob(itemID: nil, fingerprint: "", url: url, copyText: true, translateText: translate,
                     targetLanguage: targetLanguage, temporary: true, resultAnchor: resultAnchor,
                     languages: languages, image: image, visionOnly: visionOnly, startedAt: startedAt, completion: completion)
    ActionTiming.ocr(id: job.id, stage: "capture", milliseconds: ActionTiming.milliseconds(since: startedAt))
    submit(job)
    scheduleFeedback(); processNext()
  }

  /// One running child plus at most one latest interactive and one latest index
  /// request. Identical in-flight work joins above; cancelled work is never a result.
  private func submit(_ job: OCRJob) {
    let obsolete = pending.filter { $0.copyText == job.copyText || job.copyText }
    pending.removeAll { candidate in obsolete.contains { $0.id == candidate.id } }
    if let activeJob, job.copyText || !activeJob.copyText {
      markCancelled(activeJob)
      workerTask?.cancel()
    }
    if job.copyText { pending.insert(job, at: 0) } else { pending.append(job) }
    for old in obsolete { markCancelled(old); old.finish(.failure(CancellationError())) }
  }

  private func markCancelled(_ job: OCRJob) {
    if let id = job.itemID, let item = try? OCRMetadata.item(id: id, in: Storage.shared), item.ocrState == "pending" {
      item.ocrState = "cancelled"
      try? Storage.shared.context.save()
    }
  }

  var pendingOCRCount: Int { pending.count }

  private var hasInteractiveRecognition: Bool {
    (pending + [activeJob].compactMap { $0 }).contains { $0.needsFeedback && !$0.resolved }
  }
  private func scheduleFeedback() {
    guard !AppEnvironment.current.isRunningUnitTests, feedbackTask == nil, progressPanel == nil else { return }
    feedbackTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
      guard let self else { return }
      self.feedbackTask = nil
      guard self.hasInteractiveRecognition else { return }
      let anchor = self.activeJob?.resultAnchor ?? (self.pending.first(where: { $0.needsFeedback && !$0.resolved })?.resultAnchor)
      let panel = OCRProgressPanel(anchor: anchor) { [weak self] in self?.cancelOCR() }
      self.progressPanel = panel
      panel.showWindow(nil)
    }
  }
  private func hideFeedback() {
    feedbackTask?.cancel(); feedbackTask = nil
    progressPanel?.close(); progressPanel = nil
  }

  private func processNext() {
    guard workerTask == nil, !pending.isEmpty, Preferences[.ocrModuleEnabled] else { return }
    let job = pending.removeFirst()
    activeJob = job
    isRecognizing = true
    workerTask = Task { [weak self] in
      guard let self else { return }
      self.firstRecognitionNotice.begin(interactive: job.copyText && !AppEnvironment.current.isRunningUnitTests,
        anchor: job.resultAnchor, onShow: { [weak self] in self?.hideFeedback() },
        cancel: { [weak self] in self?.cancelOCR() })
      defer {
        self.firstRecognitionNotice.finish()
        if self.activeJob?.id == job.id {
          self.workerTask = nil; self.activeJob = nil; self.isRecognizing = false
          if !self.hasInteractiveRecognition { self.hideFeedback() }
          self.processNext()
          // Closing a canvas may enqueue image indexing. Retry idle relief once
          // the final child exits; the earlier window-close attempt was ineligible.
          if self.workerTask == nil { IdleMemoryReclaimer.shared.scheduleAfterClose() }
        }
      }
      do {
        ActionTiming.ocr(id: job.id, stage: "queue", milliseconds: ActionTiming.milliseconds(since: job.enqueuedAt))
        let prepareStart = ContinuousClock.now
        if let image = job.image { try await OCRService.prepare(image: image, at: job.url) }
        ActionTiming.ocr(id: job.id, stage: "encode", milliseconds: ActionTiming.milliseconds(since: prepareStart))
        let recognize = job.visionOnly ? self.recognizeVisionText : self.recognizeText
        let recognized = try await recognize(job.url, job.languages, job.id, job.copyText)
        let text = recognized.text
        let rawHTML = recognized.html ?? OCRTableLayout.html(forTSV: text)
        try Task.checkCancellation()
        guard self.activeJob?.id == job.id, Preferences[.ocrModuleEnabled] else {
          job.finish(.failure(CancellationError())); return
        }
        let deliveryStart = ContinuousClock.now
        if let itemID = job.itemID {
          _ = try OCRMetadata.apply(text: text, id: itemID, fingerprint: job.fingerprint, in: Storage.shared)
          OCRTableHTMLCache.store(rawHTML, for: job.fingerprint)
          History.shared.refreshSearchResults()
        }
        if job.copyText {
          if text.isEmpty {
            self.message = NSLocalizedString("No text found in this region.", comment: "")
            OCRResultPresenter.shared.show(text: "", copied: false, anchor: job.resultAnchor)
          }
          else if job.translateText {
            do {
              let translated = try await self.translateText(text, job.targetLanguage)
              try Task.checkCancellation()
              guard self.activeJob?.id == job.id, Preferences[.ocrModuleEnabled] else {
                job.finish(.failure(CancellationError())); return
              }
              guard translated.contains(where: { !$0.isWhitespace }) else { throw TranslationService.Failure.translationFailed }
              let translatedHTML = OCRTableLayout.repopulateHTML(rawHTML, translatedTSV: translated)
              let deliveredHTML = OCRTextFormatting.defaultHTML(text: translated, html: translatedHTML)
              let saved = try History.shared.addText(
                OCRTextFormatting.defaultOutput(translated),
                html: deliveredHTML,
                application: Bundle.main.bundleIdentifier
              ).item
              let copied = job.copyResultIfUnchanged(saved)
              OCRResultPresenter.shared.showTranslation(
                originalText: text,
                originalHTML: rawHTML,
                translatedText: translated,
                translatedHTML: translatedHTML,
                copied: copied,
                targetLanguage: job.targetLanguage,
                anchor: job.resultAnchor
              )
              self.message = copied
                ? NSLocalizedString("Translation copied to the clipboard", comment: "")
                : NSLocalizedString("Translation saved to history", comment: "")
              ActionTiming.ocr(id: job.id, stage: "delivery", milliseconds: ActionTiming.milliseconds(since: deliveryStart))
              job.finish(.success(translated))
              return
            } catch is CancellationError {
              throw CancellationError()
            } catch {
              // Frameworks can return a wrapped failure when a task is cancelled.
              // A cancelled translation must not publish its fallback original.
              try Task.checkCancellation()
              guard self.activeJob?.id == job.id, Preferences[.ocrModuleEnabled] else { throw CancellationError() }
              LocalDiagnostics.shared.error(error, component: .translation)
              _ = try History.shared.addText(
                OCRTextFormatting.defaultOutput(text),
                html: OCRTextFormatting.defaultHTML(text: text, html: rawHTML),
                application: Bundle.main.bundleIdentifier
              )
              OCRResultPresenter.shared.showTranslation(
                originalText: text,
                originalHTML: rawHTML,
                translatedText: nil,
                copied: false,
                translationError: error.localizedDescription,
                targetLanguage: job.targetLanguage,
                anchor: job.resultAnchor
              )
              self.message = error.localizedDescription
            }
          }
          else {
            let deliveredHTML = OCRTextFormatting.defaultHTML(text: text, html: rawHTML)
            let saved = try History.shared.addText(
              OCRTextFormatting.defaultOutput(text),
              html: deliveredHTML,
              application: Bundle.main.bundleIdentifier
            ).item
            let copied = job.copyResultIfUnchanged(saved)
            OCRResultPresenter.shared.show(text: text, html: rawHTML, copied: copied, anchor: job.resultAnchor)
            self.message = NSLocalizedString("Text saved and copied.", comment: "")
          }
        }
        ActionTiming.ocr(id: job.id, stage: "delivery", milliseconds: ActionTiming.milliseconds(since: deliveryStart))
        job.finish(.success(text))
      } catch is CancellationError {
        self.markCancelled(job)
        job.finish(.failure(CancellationError()))
      }
      catch {
        LocalDiagnostics.shared.error(error, component: .ocr)
        if let id = job.itemID, let item = try? OCRMetadata.item(id: id, in: Storage.shared) {
          item.ocrState = "failed"
          try? Storage.shared.context.save()
        }
        if job.copyText {
          OCRResultPresenter.shared.showError(error.localizedDescription, anchor: job.resultAnchor)
          self.message = error.localizedDescription
        } else {
          self.report(error)
        }
        job.finish(.failure(error))
      }
    }
  }

  func cancelOCR() {
    hideFeedback()
    firstRecognitionNotice.finish()
    pending.forEach { $0.finish(.failure(CancellationError())) }
    let jobs = pending + [activeJob].compactMap { $0 }
    pending.removeAll()
    workerTask?.cancel()
    // Keep the cancelled task until its child exits, so there is never a second
    // simultaneous recognizer if the module is immediately switched back on.
    for job in jobs {
      if let id = job.itemID, let item = try? OCRMetadata.item(id: id, in: Storage.shared), item.ocrState == "pending" {
        item.ocrState = "cancelled"
      }
    }
    try? Storage.shared.context.save()
  }

  func shutdown() {
    OCRWarmup.shared.cancel()
    DesktopColorPicker.shared.finish()
    cancelCapture()
    cancelOCR()
    Task { await OCRWorkerPool.shared.invalidateSession() }
    Clipboard.shared.stop()
  }
  private func report(_ error: Error, capture: Bool = false) {
    LocalDiagnostics.shared.error(error, component: capture ? .capture : .app)
    logger.error("Feature action failed: \(error.localizedDescription)")
    message = error.localizedDescription
    if capture || activeJob?.copyText == true { showMessage(permissionRecovery: capture && CapturePermission.isPermissionError(error)) }
  }
  private func showMessage(permissionRecovery: Bool = false) {
    guard !AppEnvironment.current.isRunningUnitTests else { return }
    if permissionRecovery {
      OCRResultPresenter.shared.showNotice(
        NSLocalizedString("Screen Recording permission is required. Enable Firr in System Settings → Privacy & Security → Screen Recording.", comment: ""),
        isError: true
      )
      CapturePermission.openSettings()
    } else {
      OCRResultPresenter.shared.showNotice(message, isError: true)
    }
  }
}
