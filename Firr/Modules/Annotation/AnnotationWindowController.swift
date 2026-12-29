import AppKit
import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum AnnotationExport {
  static let editableObjectsType = NSPasteboard.PasteboardType("com.thekarchan.Firr.editable-objects")
  /// A new content-addressed image record, never a mutation of the source record.
  static func publish(image: CGImage, preencodedPNG: Data? = nil, copy: Bool, recordCopy: Bool = false, history: History = .shared,
                      clipboard: Clipboard = .shared, archive: CanvasArchive? = nil,
                      store: CanvasDocumentStore = .shared, editableObjects: Bool = false,
                      beforePublish: (() throws -> Void)? = nil) throws -> HistoryItem {
    let asset = if let preencodedPNG {
      try Storage.shared.assets.save(pngData: preencodedPNG, image: image)
    } else {
      try Storage.shared.assets.save(image: image)
    }
    var contents = [HistoryItemContent(asset: asset)]
    if editableObjects, archive != nil {
      // Only a reference leaves the app; source resources stay in its private document store.
      contents.append(HistoryItemContent(type: editableObjectsType.rawValue, value: Data(asset.fingerprint.utf8)))
    }
    let item = HistoryItem(contents: contents)
    item.application = Bundle.main.bundleIdentifier
    // Saving/exporting to history is not itself another clipboard copy.
    item.numberOfCopies = copy || recordCopy ? 1 : 0
    let publish = {
      try beforePublish?()
      return try history.add(item).item
    }
    let saved: HistoryItem
    do {
      if let archive {
        saved = try store.withStoredArchive(archive, key: asset.fingerprint, publish: publish)
      } else { saved = try publish() }
    } catch {
      LocalDiagnostics.shared.error(error, component: .storage)
      // A rejected export must not accumulate unreferenced PNGs outside the canvas quota.
      try? Storage.shared.collectUnusedImages()
      throw error
    }
    if copy && !clipboard.copy(saved, recordCopy: false) { throw Clipboard.Failure.cannotCopy }
    return saved
  }
}

/// Holds controllers only while windows are open. Image decoding starts at the explicit entry point.
@MainActor final class AnnotationEditorCoordinator {
  static let shared = AnnotationEditorCoordinator()
  private var recentID: UUID?
  private var editors: [UUID: AnnotationWindowController] = [:]
  private let editorLimit: Int
  init(editorLimit: Int = 8) { self.editorLimit = max(1, editorLimit) }
  var openEditorCount: Int { editors.count }
  func open(item: HistoryItem) {
    guard Preferences[.annotationModuleEnabled] else { return }
    do {
      if let fingerprint = item.imageAsset?.fingerprint,
        let existing = editors.values.first(where: { $0.sourceFingerprints.contains(fingerprint) }) {
        existing.showWindow(nil); existing.window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return
      }
      guard let content = item.contents.first(where: \.isImage),
            let data = content.resolvedData(in: Storage.shared.assets) else { throw ImageAssetStore.Failure.invalidImage }
      let image = try Self.decode(data)
      AppState.shared.popup.close()
      let session: AnnotationSession
      var recoveryMessage: String?
      do {
        let archive = try item.imageAsset.flatMap { try CanvasDocumentStore.shared.read(key: $0.fingerprint) }
        session = try archive.map { try AnnotationSession(archive: $0) } ?? AnnotationSession(image: image)
      } catch CanvasDocumentStore.Failure.unsupportedVersion(let version) {
        throw CanvasDocumentStore.Failure.unsupportedVersion(version)
      } catch {
        LocalDiagnostics.shared.error(error, component: .annotation)
        session = AnnotationSession(image: image)
        recoveryMessage = CanvasDocumentStore.Failure.invalidArchive.localizedDescription
      }
      guard let controller = open(session: session) else { return }
      if let recoveryMessage { session.message = recoveryMessage }
      if let fingerprint = item.imageAsset?.fingerprint { controller.sourceFingerprints.insert(fingerprint) }
    } catch {
      LocalDiagnostics.shared.error(error, component: .annotation)
      OCRResultPresenter.shared.showError(error.localizedDescription)
    }
  }
  static func decode(_ data: Data) throws -> CGImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw ImageAssetStore.Failure.invalidImage }
    try AnnotationRenderer.validateSize(CGSize(width: width, height: height))
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true
          ] as CFDictionary) else { throw ImageAssetStore.Failure.invalidImage }
    return image
  }
  func open(image: CGImage) { _ = open(session: AnnotationSession(image: image)) }
  @discardableResult func open(session: AnnotationSession, draftID: UUID = UUID()) -> AnnotationWindowController? {
    guard editors.count < editorLimit else {
      OCRResultPresenter.shared.showError(NSLocalizedString("Close a canvas before opening another. Up to 8 canvases can be open at once.", comment: ""))
      return nil
    }
    IdleMemoryReclaimer.shared.cancelPending()
    let id = UUID()
    let controller = AnnotationWindowController(session: session, draftID: draftID) { [weak self] in self?.editors[id] = nil }
    controller.onActivate = { [weak self] in self?.recentID = id }
    editors[id] = controller; recentID = id
    controller.showWindow(nil); controller.window?.makeKeyAndOrderFront(nil)
    ActionTiming.windowState("annotation", visible: true)
    NSApp.activate(ignoringOtherApps: true)
    controller.scheduleDraft()
    return controller
  }
  var captureTarget: AnnotationWindowController? {
    if let controller = NSApp.keyWindow?.windowController as? AnnotationWindowController { return controller }
    return recentID.flatMap { editors[$0] } ?? editors.values.first
  }
  func closeAndCopyActiveEditor() {
    captureTarget?.closeAndCopy()
  }
  func discardDraftsForQuit() {
    for controller in editors.values { controller.discardDraft() }
  }
  func offerRecovery(store: CanvasDocumentStore = .shared,
                     confirm: (@MainActor () -> Bool)? = nil) {
    let ids = store.draftIDs()
    guard !ids.isEmpty else { return }
    if let confirm, !confirm() {
      ids.forEach { store.removeDraft($0) }
      return
    }
    for id in ids {
      guard editors.count < editorLimit else { break }
      do {
        if let archive = try store.read(key: id.uuidString, draft: true) {
          _ = open(session: try AnnotationSession(archive: archive), draftID: id)
        } else {
          store.removeDraft(id)
        }
      } catch CanvasDocumentStore.Failure.unsupportedVersion {
        // Keep newer-version drafts intact for a future compatible app.
        continue
      } catch {
        store.removeDraft(id)
      }
    }
  }
  #if DEBUG
  /// Explicit validation input: synthetic pixels, no screen capture or general pasteboard.
  func openValidationFixture() {
    do {
      if CommandLine.arguments.contains("annotation-fixture-image") {
        guard Bundle.main.bundleIdentifier?.hasPrefix("local.Firr") == true,
              let url = Bundle.main.url(forResource: "FirrValidationFixture", withExtension: "png") else {
          throw AnnotationRenderer.Failure.cannotRender
        }
        open(image: try Self.decode(Data(contentsOf: url)))
        return
      }
      guard let context = CGContext.makeSRGB(width: 1200, height: 800) else { throw AnnotationRenderer.Failure.cannotRender }
      context.setFillColor(NSColor.white.cgColor)
      context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      ("Firr — 图片标注验收" as NSString).draw(at: CGPoint(x: 70, y: 650), withAttributes: [
        .font: NSFont.systemFont(ofSize: 48, weight: .bold), .foregroundColor: NSColor.black
      ])
      ("LOCAL NOTE 4827\n箭头 · 矩形 · 文字 · 高亮 · 序号" as NSString).draw(at: CGPoint(x: 70, y: 430), withAttributes: [
        .font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black
      ])
      NSGraphicsContext.restoreGraphicsState()
      context.setFillColor(NSColor.systemBlue.cgColor)
      context.fill(CGRect(x: 70, y: 100, width: 360, height: 200))
      context.setFillColor(NSColor.systemOrange.cgColor)
      context.fill(CGRect(x: 740, y: 100, width: 360, height: 200))
      guard let image = context.makeImage() else { throw AnnotationRenderer.Failure.cannotRender }
      let item = try AnnotationExport.publish(image: image, copy: false)
      open(item: item)
    } catch { NSLog("Annotation fixture failed: %@", error.localizedDescription) }
  }
  #endif
}

/// Route Escape and canvas tool shortcut keys even when a toolbar button owns focus. Sheets and popovers keep native cancellation.
@MainActor final class AnnotationEditorWindow: NSWindow {
  // Reject direct AppKit requests too, including title-bar minimization.
  override func miniaturize(_ sender: Any?) {}
  override var undoManager: UndoManager? { (windowController as? AnnotationWindowController)?.session.undoManager }

  override func resignKey() {
    super.resignKey()
    if let controller = windowController as? AnnotationWindowController {
      controller.session.isSpaceHeld = false
      controller.session.setSensitiveWindowActive(false)
    }
  }

  override func sendEvent(_ event: NSEvent) {
    if let controller = windowController as? AnnotationWindowController {
      switch event.type {
      case .leftMouseDown, .rightMouseDown, .otherMouseDown:
        controller.session.sensitiveInteraction(began: true)
      case .leftMouseUp, .rightMouseUp, .otherMouseUp:
        controller.session.sensitiveInteraction(began: false)
      case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel, .magnify, .rotate, .keyDown:
        controller.session.sensitiveInteraction()
      default: break
      }
    }
    // keyCode is only valid for key events; native mouse handling must reach AppKit.
    guard event.type == .keyDown || event.type == .keyUp else {
      super.sendEvent(event)
      return
    }
    if attachedSheet == nil, let controller = windowController as? AnnotationWindowController {
      if event.keyCode == 49,
         event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
         !(firstResponder is NSTextView || firstResponder is NSTextField) {
        if event.type == .keyDown {
          if !controller.session.isSpaceHeld {
            controller.session.isSpaceHeld = true
            NSCursor.openHand.set()
          }
          return
        } else if event.type == .keyUp {
          controller.session.isSpaceHeld = false
          NSCursor.arrow.set()
          return
        }
      }

      if event.type == .keyDown {
        if (event.keyCode == 36 || event.keyCode == 76),
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           controller.session.isEditingAnnotation {
          if controller.session.insertNewlineInPendingText?() != true {
            controller.session.commitPendingText?()
          }
          return
        }
        let commandFlags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if commandFlags == .command, event.charactersIgnoringModifiers?.lowercased() == "s" {
          controller.saveImage()
          return
        }
        if commandFlags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "c" {
          controller.copyImage()
          return
        }
        if event.modifierFlags.contains(.command) && event.modifierFlags.intersection([.control, .option]).isEmpty,
           !(firstResponder is NSTextView || firstResponder is NSTextField) {
          let lowered = event.charactersIgnoringModifiers?.lowercased()
          if lowered == "z" {
            controller.session.endImageEffectAdjustment()
            if event.modifierFlags.contains(.shift) { controller.session.undoManager.redo() }
            else { controller.session.undoManager.undo() }
            return
          }
          if event.charactersIgnoringModifiers == "=" || event.charactersIgnoringModifiers == "+" {
            controller.session.zoomIn()
            return
          }
          if event.charactersIgnoringModifiers == "-" {
            controller.session.zoomOut()
            return
          }
          if event.charactersIgnoringModifiers == "0" {
            controller.session.zoomToFit()
            return
          }
          if event.charactersIgnoringModifiers == "1" {
            controller.session.zoomToActual()
            return
          }
          if lowered == "a", !event.modifierFlags.contains(.shift) {
            controller.session.selectAllMarks()
            return
          }
          if lowered == "c", !event.modifierFlags.contains(.shift) {
            controller.copyEditableSelection()
            return
          }
          if lowered == "v", !event.modifierFlags.contains(.shift) {
            controller.pasteImage()
            return
          }
          if lowered == "d", !event.modifierFlags.contains(.shift) {
            controller.copyAndPasteSelection()
            return
          }
        }

        if event.keyCode == 53,
          event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
          if let dismissedAt = controller.session.dismissedStylePanelEscapeTimestamp {
            controller.session.dismissedStylePanelEscapeTimestamp = nil
            if dismissedAt == event.timestamp { return }
          }
          if !controller.session.isEditingAnnotation, controller.session.dismissStylePanel?() == true { return }
          if controller.session.cancelCurrentOperation?() != true { controller.session.onEscape?() }
          return
        }

        if event.keyCode == 48, controller.session.tool == .eyedropper,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           !(firstResponder is NSTextView || firstResponder is NSTextField) {
          controller.session.copyDisplayedColor()
          return
        }
        if !(firstResponder is NSTextView || firstResponder is NSTextField || firstResponder is NSSlider),
           controller.session.nudgeSelection(keyCode: event.keyCode, modifiers: event.modifierFlags) { return }

        if (event.keyCode == 51 || event.keyCode == 117),
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           !(firstResponder is NSTextView || firstResponder is NSTextField),
           !controller.session.isEditingAnnotation {
          if controller.session.selectedRegionEffect != nil {
            controller.session.deleteSelectedImageEffect()
            return
          } else if controller.session.hasEditableSelection ||
            (controller.session.tool == .select && controller.session.selectionRegion != nil) {
            controller.session.requestDeleteSelection()
            return
          }
        }

        if !(firstResponder is NSTextView || firstResponder is NSTextField),
           KeyChord(event) == .pickColor {
          controller.session.commitPendingText?()
          controller.session.tool = controller.session.tool == .eyedropper ? .select : .eyedropper
          return
        }
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           !(firstResponder is NSTextView || firstResponder is NSTextField),
           let char = event.charactersIgnoringModifiers?.lowercased().first,
           controller.session.handleToolShortcut(char) {
          return
        }
      }
    }
    super.sendEvent(event)
  }
}

/// Owns in-flight Photos sharing exports independently of editor window lifetime
/// so closing the canvas immediately after initiating export never aborts the import.
@MainActor final class PhotosExportManager: NSObject, NSSharingServiceDelegate {
  static let shared = PhotosExportManager()

  private struct ActiveExport {
    let service: NSSharingService
    let file: URL
    let timeoutTask: Task<Void, Never>
  }

  private var activeExports: [ObjectIdentifier: ActiveExport] = [:]

  var activeCount: Int { activeExports.count }

  func export(file: URL, using service: NSSharingService, timeout: Duration = .seconds(30)) {
    let id = ObjectIdentifier(service)
    finish(id)
    service.delegate = self
    let timeoutTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: timeout) } catch { return }
      self?.finish(id)
    }
    activeExports[id] = ActiveExport(service: service, file: file, timeoutTask: timeoutTask)
    service.perform(withItems: [file])
  }

  func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
    finish(ObjectIdentifier(sharingService))
  }

  func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
    LocalDiagnostics.shared.error(error, component: .annotation)
    finish(ObjectIdentifier(sharingService))
  }

  func finish(_ service: NSSharingService) {
    finish(ObjectIdentifier(service))
  }

  private func finish(_ id: ObjectIdentifier) {
    guard let entry = activeExports.removeValue(forKey: id) else { return }
    entry.timeoutTask.cancel()
    entry.service.delegate = nil
    try? FileManager.default.removeItem(at: entry.file)
  }
}

@MainActor final class AnnotationWindowController: NSWindowController, NSWindowDelegate {
  let session: AnnotationSession
  let renderer = AnnotationRenderer()
  private let onClose: () -> Void
  let draftID: UUID
  var sourceFingerprints: Set<String> = []
  var onActivate: (() -> Void)?
  private var draftTask: Task<Void, Never>?
  private var repairExportTask: Task<Void, Never>?
  private var savePreparationTask: Task<(image: CGImage, pngData: Data, encodedResources: [UUID: Data]), Error>?
  private var recognitionID: UUID?
  private var closing = false
  var makePhotosService: () -> NSSharingService? = { NSSharingService(named: .addToIPhoto) }
  var photosExportManager: PhotosExportManager = .shared
  private var windowLevelObservation: Preferences.Observation?
  private var surfaceStyleObservation: Preferences.Observation?
  private var activationObservers = Set<AnyCancellable>()
  static let savedWindowFrameKey = Preferences.Key<String>("firr.annotationWindowFrame", default: "",
    store: Preferences.Keys.ocrModuleEnabled.store)

  struct WindowPlacementResult {
    let frame: CGRect
    let initialZoom: CGFloat
    let isMinimumSize: Bool
  }

  static func initialWindowPlacement(for session: AnnotationSession, visibleFrame: CGRect? = nil,
                                     backingScale: CGFloat? = nil) -> WindowPlacementResult {
    let mouseLoc = NSEvent.mouseLocation
    let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
      ?? NSScreen.main
      ?? NSScreen.screens.first
    let visible = visibleFrame ?? screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    let proposedScale = backingScale ?? screen?.backingScaleFactor ?? 2.0
    let scale = proposedScale.isFinite && proposedScale > 0 ? proposedScale : 2.0

    let geometry = session.document.geometry(for: session.bounds.size)
    let saved = NSRectFromString(Preferences[savedWindowFrameKey])

    let sizing = AnnotationWindowPlacement.resolveSizing(
      imagePixelSize: geometry.size,
      scale: scale,
      savedWindowFrame: saved,
      screenVisibleFrame: visible
    )

    let targetFrameSize = NSWindow.frameRect(
      forContentRect: CGRect(origin: .zero, size: sizing.contentSize),
      styleMask: [.titled, .closable, .resizable]
    ).size

    let x = round(visible.midX - targetFrameSize.width / 2)
    let y = round(visible.midY - targetFrameSize.height / 2)
    let natural = CGRect(origin: CGPoint(x: x, y: y), size: targetFrameSize)

    let occupied = NSApp.orderedWindows.filter { $0.windowController is AnnotationWindowController }.map(\.frame)
    let minimum = NSWindow.frameRect(
      forContentRect: CGRect(origin: .zero, size: AnnotationWindowPlacement.minContentSize),
      styleMask: [.titled, .closable, .resizable]
    ).size

    let frame = AnnotationWindowPlacement.frame(
      natural: natural,
      saved: saved,
      visible: visible,
      occupied: occupied,
      minimumSize: minimum,
      targetSize: targetFrameSize
    )
    let content = NSWindow.contentRect(forFrameRect: frame, styleMask: [.titled, .closable, .resizable])
    let canvasHeight = max(1, content.height - AnnotationWindowPlacement.toolbarHeight - AnnotationWindowPlacement.separatorHeight)
    let fitsAtActualSize = geometry.size.width / scale <= content.width && geometry.size.height / scale <= canvasHeight
    return WindowPlacementResult(
      frame: frame,
      initialZoom: fitsAtActualSize ? sizing.initialZoom : 0,
      isMinimumSize: sizing.isMinimumSize
    )
  }

  convenience init(image: CGImage, onClose: @escaping () -> Void) {
    self.init(session: AnnotationSession(image: image), onClose: onClose)
  }
  init(session: AnnotationSession, draftID: UUID = UUID(), onClose: @escaping () -> Void) {
    self.session = session; self.draftID = draftID
    self.onClose = onClose
    let placement = Self.initialWindowPlacement(for: session)
    let frame = placement.frame
    session.applyInitialZoom(placement.initialZoom)
    let contentRect = NSWindow.contentRect(forFrameRect: frame, styleMask: [.titled, .closable, .resizable])
    let titlebarHeight = max(0, frame.height - contentRect.height)
    let minimumContentSize = CGSize(width: min(AnnotationWindowPlacement.minContentSize.width, contentRect.width),
      height: min(AnnotationWindowPlacement.minContentSize.height, contentRect.height) + titlebarHeight)
    let window = AnnotationEditorWindow(contentRect: frame,
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    window.title = "Firr"
    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    window.contentMinSize = minimumContentSize
    window.setFrame(frame, display: true)
    super.init(window: window)
    window.delegate = self
    session.onEscape = { [weak self] in self?.window?.performClose(nil) }
    session.onCopy = { [weak self] in _ = self?.copyEditableSelection() }
    session.onPaste = { [weak self] in self?.pasteImage() }
    session.onCopyAndPaste = { [weak self] in self?.copyAndPasteSelection() }
    session.onRecognize = { [weak self] region in self?.recognize(region: region) }
    session.onCancelRecognition = { [weak self] in self?.recognitionID = nil }
    session.onChange = { [weak self] in self?.scheduleDraft() }
    session.onAppendScreenshot = { [weak self] in self?.startAppendScreenshot() }
    let hosting = NSHostingController(rootView: AnnotationEditorView(
      session: session, renderer: renderer,
      copy: { [weak self] in self?.copyImage() },
      save: { [weak self] in self?.saveImage() },
      saveToPhotos: { [weak self] in self?.saveToPhotos() },
      copyText: { [weak self] in self?.copyText() },
      close: { [weak self] in self?.window?.performClose(nil) },
      addScreenshot: { [weak self] in self?.startAppendScreenshot() }))
    hosting.sizingOptions = []
    window.contentViewController = hosting
    window.contentMinSize = minimumContentSize
    // Installing the hosting controller may apply its initial preferred size.
    window.setFrame(frame, display: false)
    window.hidesOnDeactivate = false
    window.applyFirrPanelSurfaceStyle()
    updateWindowLevel()
    windowLevelObservation = Preferences.observe(.annotationAlwaysOnTop) { [weak self] _ in self?.updateWindowLevel() }
    surfaceStyleObservation = Preferences.observe(.translucentPanelBackground) { [weak self] change in
      self?.window?.applyFirrPanelSurfaceStyle(translucent: change.newValue)
    }
    for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
      NotificationCenter.default.publisher(for: name, object: NSApp)
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateWindowLevel() } }
        .store(in: &activationObservers)
    }
  }
  func updateWindowLevel(applicationIsActive: Bool? = nil) {
    guard !closing else { return }
    window?.level = Preferences[.annotationAlwaysOnTop] || (applicationIsActive ?? NSApp.isActive) ? .floating : .normal
  }
  required init?(coder: NSCoder) { nil }
  /// Resolve the shared history/editor shortcut without changing its saved binding.
  /// A sheet or another key window retains its own command routing.
  static func editorForHistoryShortcut(_ shortcut: HotKeys.Shortcut?, keyWindow: NSWindow?,
                                      applicationIsActive: Bool) -> AnnotationWindowController? {
    guard applicationIsActive,
          shortcut?.modifiers == [.command, .shift],
          shortcut?.toKeyEquivalent() == KeyEquivalent("c"),
          let keyWindow, keyWindow.attachedSheet == nil,
          let controller = keyWindow.windowController as? AnnotationWindowController else { return nil }
    return controller
  }
  private func afterImageRepair(_ action: @escaping @MainActor (AnnotationWindowController) -> Void) -> Bool {
    guard let pending = session.imageRepairTask, let operation = session.pendingImageRepairIdentifier else { return false }
    repairExportTask?.cancel()
    repairExportTask = Task { [weak self] in
      await pending.value
      guard !Task.isCancelled, let self, !self.closing, self.session.lastCompletedImageRepair == operation else { return }
      self.repairExportTask = nil
      action(self)
    }
    return true
  }
  func copyImage() { _ = publishCopy(entireCanvas: false) }
  @discardableResult
  func closeAndCopy() -> Bool {
    if afterImageRepair({ _ = $0.closeAndCopy() }) { return true }
    guard window?.attachedSheet == nil else { return false }
    _ = publishCopy(entireCanvas: true)
    closing = true
    window?.close()
    return true
  }
  func startAppendScreenshot() {
    guard !ModuleCoordinator.shared.isCapturing else { return }
    session.commitPendingText?()
    window?.orderOut(nil)
    ModuleCoordinator.shared.beginAppendCapture(for: self)
  }
  @discardableResult func copyEditableSelection() -> Bool {
    publishCopy(entireCanvas: false, editableObjects: session.hasEditableSelection)
  }
  func copyAndPasteSelection() {
    if afterImageRepair({ $0.copyAndPasteSelection() }) { return }
    guard session.hasEditableSelection, copyEditableSelection() else { return }
    pasteImage()
  }
  @discardableResult func publishCopy(entireCanvas: Bool, editableObjects: Bool = false) -> Bool {
    if afterImageRepair({ _ = $0.publishCopy(entireCanvas: entireCanvas, editableObjects: editableObjects) }) { return false }
    session.commitPendingText?()
    do {
      let objectsOnly = editableObjects && !entireCanvas && session.hasEditableSelection
      let image = try renderer.render(session: session, selection: !entireCanvas, objectsOnly: objectsOnly)
      let entire = entireCanvas || session.selectedBounds == nil
      let preencodedPNG = try session.cachedResource(for: image) ?? AnnotationRenderer.pngData(for: image)
      session.cacheEncodedResource(preencodedPNG, ifMatching: image)
      let archive = try session.archive()
      let savedArchive = entire ? archive : CanvasArchive(primaryID: archive.primaryID, resources: archive.resources,
        timeline: [renderer.selectionDocument(session: session, objectsOnly: objectsOnly)], index: 0)
      let item = try AnnotationExport.publish(image: image, preencodedPNG: preencodedPNG, copy: false, recordCopy: true, archive: savedArchive, editableObjects: objectsOnly)
      if entire, let key = item.imageAsset?.fingerprint { sourceFingerprints.insert(key) }
      guard Clipboard.shared.copy(item, recordCopy: false) else { throw Clipboard.Failure.cannotCopy }
      if entire { session.markExported() }
      session.message = NSLocalizedString("Annotated image saved to history and copied.", comment: "")
      if Preferences[.ocrModuleEnabled] { ModuleCoordinator.shared.enqueueOCR(for: item) }
      return true
    } catch {
      LocalDiagnostics.shared.error(error, component: .annotation)
      session.message = error.localizedDescription; return false
    }
  }
  func copyText() {
    session.requestRecognition()
  }
  func recognize(region: CGRect?, perform: ((CGImage, @escaping (Result<String, Error>) -> Void) -> Void)? = nil) {
    let startedAt = ContinuousClock.now
    guard Preferences[.ocrModuleEnabled] else { session.isRecognizing = false; return }
    let id = UUID(); recognitionID = id
    var document = session.renderingDocument
    if let region {
      document.crop = region.integral.intersection(session.bounds)
      document.padding = 0; document.shadow = false; document.border = false
    }
    let source = session.image, images = session.sourceImages, pendingPrivacy = session.hasPendingPrivacyRedaction
    // Keep preparation alive if the editor closes, as with an already-submitted OCR job.
    Task { @MainActor [self] in
      await Task.yield()
      guard recognitionID == id, session.isRecognizing, Preferences[.ocrModuleEnabled] else { return }
      let finish: (Result<String, Error>) -> Void = { [weak self] result in
        guard let self, self.recognitionID == id else { return }
        self.recognitionID = nil
        self.session.isRecognizing = false
        switch result {
        case .success(let text): self.session.message = NSLocalizedString(text.isEmpty ? "No text found in this region." : "Text saved and copied.", comment: "")
        case .failure(let error): self.session.message = error is CancellationError ? NSLocalizedString("Recognition cancelled.", comment: "") : error.localizedDescription
        }
      }
      do {
        if pendingPrivacy { throw AnnotationRenderer.Failure.pendingPrivacyReview }
        let image = try renderer.render(image: source, document: document, images: images)
        let anchor = window.map { $0.convertToScreen($0.contentLayoutRect) }
        if let perform { perform(image, finish) }
        else { ModuleCoordinator.shared.recognize(image: image, resultAnchor: anchor, startedAt: startedAt, completion: finish) }
      } catch {
        LocalDiagnostics.shared.error(error, component: .annotation)
        finish(.failure(error))
      }
    }
  }
  func pasteImage() {
    let board = Clipboard.defaultPasteboard
    do {
      if let key = board.string(forType: AnnotationExport.editableObjectsType),
         let archive = try CanvasDocumentStore.shared.read(key: key) {
        try session.pasteEditableObjects(from: archive)
        return
      }
      let targetOrigin = session.currentMouseCanvasPoint ?? session.selectionRegion?.origin ?? session.imagePasteOrigin
      let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
      guard urls.count <= 1 else { session.message = NSLocalizedString("Add one image at a time.", comment: ""); return }
      if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
        try session.append(AnnotationEditorCoordinator.decode(data), at: targetOrigin); return
      }
      let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
      guard files.count == 1, let url = files.first else { throw ImageAssetStore.Failure.invalidImage }
      let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
      try session.append(AnnotationEditorCoordinator.decode(Data(contentsOf: url)), at: targetOrigin)
    } catch {
      LocalDiagnostics.shared.error(error, component: .annotation)
      session.message = error.localizedDescription
    }
  }
  func scheduleDraft() {
    guard !AppEnvironment.current.isRunningUnitTests, !closing else { return }
    draftTask?.cancel()
    draftTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      guard let self, !self.closing else { return }
      let snapshot = self.session.prepareDraftSnapshot()
      let key = self.draftID.uuidString
      let store = CanvasDocumentStore.shared
      let storeRoot = store.root
      let byteLimit = store.byteLimit
      do {
        if !snapshot.missingImages.isEmpty {
          let encoded = try await Task.detached(priority: .utility) { () throws -> [UUID: Data] in
            var newlyEncoded: [UUID: Data] = [:]
            for (id, image) in snapshot.missingImages {
              try Task.checkCancellation()
              newlyEncoded[id] = try AnnotationRenderer.pngData(for: image)
            }
            return newlyEncoded
          }.value
          guard !Task.isCancelled, !self.closing else { return }
          self.session.cacheEncodedResources(encoded)
        }
        guard !Task.isCancelled, !self.closing else { return }
        let validated = try self.session.archive().validated()
        let url = try store.draftLocation(for: key)
        try await Task.detached(priority: .utility) {
          try Task.checkCancellation()
          try CanvasDocumentStore.writeValidatedArchive(validated, to: url, root: storeRoot, byteLimit: byteLimit)
        }.value
        if self.closing {
          store.removeDraft(self.draftID)
        }
      } catch is CancellationError {
        return
      } catch {
        guard !self.closing else { return }
        LocalDiagnostics.shared.error(error, component: .storage)
        self.session.message = error.localizedDescription
      }
      self.draftTask = nil
    }
  }
  func discardDraft() {
    draftTask?.cancel(); draftTask = nil
    CanvasDocumentStore.shared.removeDraft(draftID)
  }
  func windowDidBecomeKey(_ notification: Notification) {
    session.setSensitiveWindowActive(NSApp.isActive)
    onActivate?()
  }
  func windowDidResignKey(_ notification: Notification) { session.setSensitiveWindowActive(false) }
  func saveToPhotos() {
    if afterImageRepair({ $0.saveToPhotos() }) { return }
    guard !session.isSavingToPhotos else { return }
    guard !session.hasPendingPrivacyRedaction else {
      session.message = AnnotationRenderer.Failure.pendingPrivacyReview.localizedDescription
      return
    }
    do {
      session.commitPendingText?()
      guard let service = makePhotosService() else {
        session.message = NSLocalizedString("Photos is unavailable. Save the image to a file instead.", comment: "")
        return
      }
      let image = try renderer.render(session: session)
      let pngData = try session.cachedResource(for: image) ?? AnnotationRenderer.pngData(for: image)
      session.cacheEncodedResource(pngData, ifMatching: image)
      let archive = try session.archive()
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-Photos-\(UUID().uuidString).png")
      let item: HistoryItem
      do {
        item = try AnnotationExport.publish(image: image, preencodedPNG: pngData, copy: true, recordCopy: true, archive: archive) {
          try pngData.write(to: file, options: .atomic)
        }
      } catch {
        try? FileManager.default.removeItem(at: file)
        throw error
      }
      if let fingerprint = item.imageAsset?.fingerprint { sourceFingerprints.insert(fingerprint) }
      session.markExported()
      if Preferences[.ocrModuleEnabled] { ModuleCoordinator.shared.enqueueOCR(for: item) }
      photosExportManager.export(file: file, using: service)
      closing = true
      window?.close()
    } catch {
      LocalDiagnostics.shared.error(error, component: .annotation)
      session.message = error.localizedDescription
    }
  }

  func makeSavePanel() -> (panel: NSSavePanel, accessedDirectory: URL?) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = CaptureFolder.filename()
    let directory = CaptureFolder.preferredSaveDirectoryURL
    let accessedDirectory = directory?.startAccessingSecurityScopedResource() == true ? directory : nil
    panel.directoryURL = directory
    panel.canCreateDirectories = true
    return (panel, accessedDirectory)
  }

  func saveImage() {
    if afterImageRepair({ $0.saveImage() }) { return }
    guard !session.hasPendingPrivacyRedaction else {
      session.message = AnnotationRenderer.Failure.pendingPrivacyReview.localizedDescription
      return
    }
    guard let window else { return }
    session.commitPendingText?()
    // Pre-render and encode PNG in the background while the user chooses a destination
    // so confirming the save panel completes nearly instantaneously.
    savePreparationTask?.cancel()
    if let renderedImage = try? renderer.render(session: session) {
      let cachedPNG = session.cachedResource(for: renderedImage)
      let missingImages = session.prepareDraftSnapshot().missingImages
      savePreparationTask = Task.detached(priority: .userInitiated) {
        try Task.checkCancellation()
        let pngData = try cachedPNG ?? AnnotationRenderer.pngData(for: renderedImage)
        var encodedResources: [UUID: Data] = [:]
        for (id, source) in missingImages {
          try Task.checkCancellation()
          if source === renderedImage {
            encodedResources[id] = pngData
          } else {
            encodedResources[id] = try AnnotationRenderer.pngData(for: source)
          }
        }
        return (renderedImage, pngData, encodedResources)
      }
    } else {
      savePreparationTask = nil
    }
    let (panel, accessedDirectory) = makeSavePanel()
    panel.beginSheetModal(for: window) { [weak self] response in
      guard let self else {
        accessedDirectory?.stopAccessingSecurityScopedResource()
        return
      }
      guard response == .OK, let url = panel.url else {
        self.savePreparationTask?.cancel()
        self.savePreparationTask = nil
        accessedDirectory?.stopAccessingSecurityScopedResource()
        return
      }
      let preparation = self.savePreparationTask
      self.savePreparationTask = nil
      Task { @MainActor [weak self] in
        defer { accessedDirectory?.stopAccessingSecurityScopedResource() }
        guard let self, !self.closing else { return }
        if let prepared = try? await preparation?.value {
          self.session.cacheEncodedResources(prepared.encodedResources)
          _ = self.completeSaveToFolder(to: url, prepared: (prepared.image, prepared.pngData))
        } else {
          _ = self.completeSaveToFolder(to: url)
        }
      }
    }
  }
  @discardableResult func completeSaveToFolder(to url: URL, prepared: (image: CGImage, pngData: Data)? = nil) -> Bool {
    do {
      _ = try writePNG(to: url, prepared: prepared)
      CaptureFolder.rememberSaveDirectory(for: url)
      closing = true
      window?.close()
      return true
    } catch {
      LocalDiagnostics.shared.error(error, component: .annotation)
      session.message = error.localizedDescription
      return false
    }
  }
  @discardableResult func writePNG(to url: URL, prepared: (image: CGImage, pngData: Data)? = nil) throws -> HistoryItem {
    session.commitPendingText?()
    let image: CGImage
    let data: Data
    if let prepared {
      image = prepared.image
      data = prepared.pngData
    } else {
      image = try renderer.render(session: session)
      data = try session.cachedResource(for: image) ?? AnnotationRenderer.pngData(for: image)
    }
    session.cacheEncodedResource(data, ifMatching: image)
    let item = try AnnotationExport.publish(image: image, preencodedPNG: data, copy: true, recordCopy: true, archive: session.archive()) {
      try data.write(to: url, options: .atomic)
    }
    if let key = item.imageAsset?.fingerprint {
      sourceFingerprints.insert(key)
    }
    session.markExported()
    if Preferences[.ocrModuleEnabled] { ModuleCoordinator.shared.enqueueOCR(for: item) }
    return item
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if afterImageRepair({ _ = $0.closeAndCopy() }) { return false }
    guard sender.attachedSheet == nil else { return false }
    guard publishCopy(entireCanvas: true) else { return false }
    closing = true
    return true
  }
  func windowWillClose(_ notification: Notification) {
    ActionTiming.windowState("annotation", visible: false)
    closing = true; discardDraft()
    savePreparationTask?.cancel(); savePreparationTask = nil
    windowLevelObservation?.invalidate(); windowLevelObservation = nil
    surfaceStyleObservation?.invalidate(); surfaceStyleObservation = nil
    activationObservers.removeAll()
    if let window { Preferences[Self.savedWindowFrameKey] = NSStringFromRect(window.frame) }
    session.cancelTextDetection()
    session.cancelPrivacyRedaction()
    session.cancelImageRepair(); renderer.cancelRepairPreparation()
    repairExportTask?.cancel(); repairExportTask = nil
    session.onChange = nil; session.onToolChange = nil; session.cancelCurrentOperation = nil; session.onEscape = nil; session.onCopy = nil; session.onPaste = nil; session.onCopyAndPaste = nil; session.onRecognize = nil; session.onCancelRecognition = nil
    session.commitPendingText = nil; session.dismissStylePanel = nil
    session.undoManager.removeAllActions()
    AnnotationColorPanelRelay.shared.detach(for: session)
    if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }
    window?.contentViewController = nil
    window?.contentView = nil
    window?.delegate = nil
    onClose()
    IdleMemoryReclaimer.shared.scheduleAfterClose()
  }
}

nonisolated struct AnnotationWindowSizingResult: Equatable, Sendable {
  let contentSize: CGSize
  let initialZoom: CGFloat
  let isMinimumSize: Bool
}

nonisolated enum AnnotationWindowPlacement {
  static let minContentSize = CGSize(width: 516, height: 260)
  static let defaultContentSize = CGSize(width: 720, height: 409)
  static let toolbarHeight: CGFloat = 49
  static let separatorHeight: CGFloat = 1
  static var defaultCanvasSize: CGSize {
    CGSize(width: defaultContentSize.width, height: defaultContentSize.height - toolbarHeight - separatorHeight)
  }
  static var minCanvasSize: CGSize {
    CGSize(width: minContentSize.width, height: minContentSize.height - toolbarHeight - separatorHeight)
  }

  @MainActor static func resolveSizing(
    imagePixelSize: CGSize,
    scale: CGFloat,
    savedWindowFrame: CGRect,
    screenVisibleFrame: CGRect
  ) -> AnnotationWindowSizingResult {
    let scale = scale > 0 ? scale : 2.0
    let naturalWidth = max(1, imagePixelSize.width) / scale
    let naturalHeight = max(1, imagePixelSize.height) / scale

    let maxContentWidth = max(minContentSize.width, screenVisibleFrame.width - 80)
    let maxContentHeight = max(minContentSize.height, screenVisibleFrame.height - 80)

    let minimumWindowSize = NSWindow.frameRect(
      forContentRect: CGRect(origin: .zero, size: minContentSize),
      styleMask: [.titled, .closable, .resizable]
    ).size

    let validSaved = savedWindowFrame.width.isFinite &&
      savedWindowFrame.height.isFinite &&
      savedWindowFrame.width > minimumWindowSize.width + 1 &&
      savedWindowFrame.height > minimumWindowSize.height + 1

    let currentContentSize: CGSize
    if validSaved {
      let savedContentRect = NSWindow.contentRect(
        forFrameRect: savedWindowFrame,
        styleMask: [.titled, .closable, .resizable]
      )
      currentContentSize = CGSize(
        width: min(maxContentWidth, max(minContentSize.width, savedContentRect.width)),
        height: min(maxContentHeight, max(minContentSize.height, savedContentRect.height))
      )
    } else {
      currentContentSize = CGSize(
        width: min(maxContentWidth, max(minContentSize.width, defaultContentSize.width)),
        height: min(maxContentHeight, max(minContentSize.height, defaultContentSize.height))
      )
    }

    let currentCanvasWidth = currentContentSize.width
    let currentCanvasHeight = currentContentSize.height - toolbarHeight - separatorHeight

    // 1. 若图片小于或等于当前编辑画板尺寸（点数宽 ≤ 画布宽 且 高 ≤ 画布高）：以编辑面板默认大小展示，内部 100% 原始比例居中展示
    if naturalWidth <= currentCanvasWidth && naturalHeight <= currentCanvasHeight {
      return AnnotationWindowSizingResult(
        contentSize: currentContentSize,
        initialZoom: 1.0,
        isMinimumSize: currentContentSize == minContentSize
      )
    }

    // 2. 若图片超过当前编辑画板尺寸：以编辑面板大小展示，内部自适应 Fit 缩放完整呈现
    return AnnotationWindowSizingResult(
      contentSize: currentContentSize,
      initialZoom: 0.0,
      isMinimumSize: currentContentSize == minContentSize
    )
  }

  static func frame(natural: CGRect, saved: CGRect, visible: CGRect, occupied: [CGRect],
                    minimumSize: CGSize = CGSize(width: 480, height: 282),
                    targetSize: CGSize? = nil) -> CGRect {
    let validSaved = saved.minX.isFinite && saved.minY.isFinite && saved.width.isFinite && saved.height.isFinite && saved.width >= minimumSize.width && saved.height >= minimumSize.height
    let size = targetSize ?? (validSaved ? saved.size : natural.size)
    let width = min(visible.width, max(minimumSize.width, size.width)), height = min(visible.height, max(minimumSize.height, size.height))
    func clamped(_ origin: CGPoint) -> CGRect {
      CGRect(x: min(max(visible.minX, origin.x), visible.maxX - width),
             y: min(max(visible.minY, origin.y), visible.maxY - height), width: width, height: height)
    }
    guard let recent = occupied.first else { return clamped(validSaved ? saved.origin : natural.origin) }
    let candidate = clamped(CGPoint(x: recent.minX + 24, y: recent.minY - 24))
    func isOccupied(_ frame: CGRect) -> Bool {
      occupied.contains { abs($0.minX - frame.minX) < 2 && abs($0.minY - frame.minY) < 2 }
    }
    if !isOccupied(candidate) { return candidate }
    // Wrap across the visible screen when the next diagonal position is occupied.
    let columns = max(1, Int((visible.width - width) / 24) + 1)
    let rows = max(1, Int((visible.height - height) / 24) + 1)
    for index in 0..<(columns * rows) {
      let frame = clamped(CGPoint(x: visible.minX + CGFloat(index % columns) * 24,
                                 y: visible.maxY - height - CGFloat(index / columns) * 24))
      if !isOccupied(frame) { return frame }
    }
    return candidate
  }
}

nonisolated enum AnnotationToolbarItem: Hashable, Identifiable, Sendable {
  case action(AnnotationToolbarAction)
  case tool(AnnotationTool)
  case shape
  case privacy(PrivacyRedactionKind)
  var id: Self { self }
}

/// One width calculation drives both the visible controls and their overflow menu.
nonisolated struct AnnotationToolbarLayout: Equatable, Sendable {
  static let orderedItems: [AnnotationToolbarItem] = [
    .action(.save), .action(.saveToPhotos), .action(.copy),
    .tool(.ocr), .tool(.select), .tool(.arrow), .tool(.text), .shape, .tool(.spotlight),
    .tool(.step), .tool(.eyedropper),
    .tool(.freeDraw), .tool(.highlighter), .tool(.blur), .tool(.pixelate),
    .privacy(.faces), .privacy(.avatars), .privacy(.sensitiveText),
    .tool(.ruler), .tool(.crop), .tool(.capture)
  ]
  static let buttonSide: CGFloat = 32
  static let spacing: CGFloat = 4
  static let horizontalPadding: CGFloat = 8
  static let compactStatusWidth: CGFloat = buttonSide + spacing + 48
  static let recognitionActivityWidth: CGFloat = 16 + spacing + buttonSide + spacing

  let visibleItems: [AnnotationToolbarItem]
  let overflowItems: [AnnotationToolbarItem]
  let usesCompactStatus: Bool
  var entries: [AnnotationToolbarEntry] = []
  var hasStatusSeparator = true
  var showsInlineProperties = false

  static func requiredWidth(itemCount: Int, statusWidth: CGFloat) -> CGFloat {
    let separatorWidth = 1 + 2 * spacing
    let toolsWidth = CGFloat(itemCount) * buttonSide + CGFloat(max(0, itemCount - 1)) * spacing
    return 2 * horizontalPadding + 2 * separatorWidth + toolsWidth
      + buttonSide + spacing + 5 * spacing + statusWidth
  }

  static func resolve(width: CGFloat, fullStatusWidth: CGFloat?, activeTool: AnnotationTool,
                      isRecognizing: Bool = false, isOCRRecognizing: Bool = false,
                      configuration: AnnotationToolbarConfiguration = .default,
                      inlinePropertiesWidth: CGFloat? = nil) -> Self {
    let validPropertiesWidth: CGFloat? = {
      guard let inlinePropertiesWidth, inlinePropertiesWidth.isFinite, inlinePropertiesWidth > 0 else { return nil }
      return inlinePropertiesWidth
    }()
    let reservedWidth = validPropertiesWidth.map { max(0, $0 - spacing) } ?? 0

    if reservedWidth > 0 {
      let tentative = resolveTools(width: width, fullStatusWidth: fullStatusWidth, activeTool: activeTool,
        isRecognizing: isRecognizing, isOCRRecognizing: isOCRRecognizing, configuration: configuration,
        reservedPropertiesWidth: reservedWidth)
      let statusWidth = (tentative.usesCompactStatus ? compactStatusWidth : fullStatusWidth ?? compactStatusWidth)
        + (isRecognizing ? recognitionActivityWidth : 0)
      let occupied = requiredWidth(items: tentative.visibleItems, configuration: configuration, statusWidth: statusWidth)
      if occupied + reservedWidth <= width {
        var layout = tentative
        layout.showsInlineProperties = true
        return layout
      }
    }

    var layout = resolveTools(width: width, fullStatusWidth: fullStatusWidth, activeTool: activeTool,
      isRecognizing: isRecognizing, isOCRRecognizing: isOCRRecognizing, configuration: configuration,
      reservedPropertiesWidth: 0)
    let statusWidth = (layout.usesCompactStatus ? compactStatusWidth : fullStatusWidth ?? compactStatusWidth)
      + (isRecognizing ? recognitionActivityWidth : 0)
    let occupied = requiredWidth(items: layout.visibleItems, configuration: configuration, statusWidth: statusWidth)
    if let validPropertiesWidth {
      layout.showsInlineProperties = occupied + max(0, validPropertiesWidth - spacing) <= width
    }
    return layout
  }

  private static func resolveTools(width: CGFloat, fullStatusWidth: CGFloat?, activeTool: AnnotationTool,
                      isRecognizing: Bool, isOCRRecognizing: Bool,
                      configuration: AnnotationToolbarConfiguration,
                      reservedPropertiesWidth: CGFloat = 0) -> Self {
    let configuration = configuration.normalized
    if configuration.isCustomized {
      return resolveCustomized(width: width, fullStatusWidth: fullStatusWidth,
        isRecognizing: isRecognizing, configuration: configuration,
        reservedPropertiesWidth: reservedPropertiesWidth)
    }
    let availableToolsWidth = max(0, width - reservedPropertiesWidth)
    let usesCompactStatus = fullStatusWidth.map {
      requiredWidth(itemCount: orderedItems.count, statusWidth: $0) > availableToolsWidth
    } ?? true
    let statusWidth = (usesCompactStatus ? compactStatusWidth : (fullStatusWidth ?? compactStatusWidth))
      + (isRecognizing ? recognitionActivityWidth : 0)
    let count = (1...orderedItems.count).last {
      requiredWidth(itemCount: $0, statusWidth: statusWidth) <= availableToolsWidth
    } ?? 1
    // Keep the three automatic-redaction icons directly accessible at every
    // supported window width, while the remaining tools share the overflow menu.
    let privacyItems = orderedItems.filter { if case .privacy = $0 { return true }; return false }
    let actions = AnnotationToolbarAction.allCases.map { AnnotationToolbarItem.action($0) }
    let pinned: [AnnotationToolbarItem] = actions + (isOCRRecognizing ? [.tool(.ocr)] : [])
      + Array(privacyItems.prefix(max(0, count - actions.count - 1 - (isOCRRecognizing ? 1 : 0))))
    let otherItems = orderedItems.filter { !privacyItems.contains($0) && !pinned.contains($0) }
    var visible = Array(otherItems.prefix(max(0, count - pinned.count))) + pinned
    let active: AnnotationToolbarItem = activeTool.isShape ? .shape : .tool(activeTool)
    if !visible.contains(active) {
      if let index = visible.lastIndex(where: { !pinned.contains($0) }) {
        visible[index] = active
      } else if !visible.isEmpty {
        visible[visible.count - 1] = active
      }
    }
    let selected = Set(visible)
    let items = orderedItems.filter { selected.contains($0) }
    return Self(visibleItems: items,
                overflowItems: orderedItems.filter { !selected.contains($0) },
                usesCompactStatus: usesCompactStatus,
                entries: configuration.displayedEntries(visibleItems: items).tools)
  }

  static func requiredWidth(items: [AnnotationToolbarItem], configuration: AnnotationToolbarConfiguration,
                            statusWidth: CGFloat) -> CGFloat {
    let displayed = configuration.displayedEntries(visibleItems: items)
    let entriesWidth = displayed.tools.reduce(CGFloat.zero) { $0 + ($1.isSeparator ? 1 + 2 * spacing : buttonSide) }
    let statusSeparatorWidth: CGFloat = displayed.statusSeparator ? 1 + 2 * spacing : 0
    let gaps = CGFloat(2 + displayed.tools.count + (displayed.statusSeparator ? 1 : 0)) * spacing
    return 2 * horizontalPadding + entriesWidth + buttonSide
      + spacing + statusWidth + statusSeparatorWidth + gaps
  }

  private static func resolveCustomized(width: CGFloat, fullStatusWidth: CGFloat?, isRecognizing: Bool,
                                        configuration: AnnotationToolbarConfiguration,
                                        reservedPropertiesWidth: CGFloat = 0) -> Self {
    let residents = configuration.residentItems
    let availableWidth = max(0, width - reservedPropertiesWidth)
    let compact = fullStatusWidth.map { requiredWidth(items: residents, configuration: configuration, statusWidth: $0) > availableWidth } ?? true
    let statusWidth = (compact ? compactStatusWidth : fullStatusWidth ?? compactStatusWidth)
      + (isRecognizing ? recognitionActivityWidth : 0)
    let count = (0...residents.count).last {
      requiredWidth(items: Array(residents.prefix($0)), configuration: configuration, statusWidth: statusWidth) <= availableWidth
    } ?? 0
    let visible = Array(residents.prefix(count)), selected = Set(visible)
    let displayed = configuration.displayedEntries(visibleItems: visible)
    return Self(visibleItems: visible, overflowItems: configuration.entries.compactMap(\.item).filter { !selected.contains($0) },
      usesCompactStatus: compact, entries: displayed.tools, hasStatusSeparator: displayed.statusSeparator)
  }
}
