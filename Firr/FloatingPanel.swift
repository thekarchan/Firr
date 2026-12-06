import SwiftUI

// An NSPanel subclass that implements floating panel traits.
// https://stackoverflow.com/questions/46023769/how-to-show-a-window-without-stealing-focus-on-macos
class FloatingPanel<Content: View>: NSPanel, NSWindowDelegate {
  var isPresented: Bool = false
  var statusBarButton: NSStatusBarButton?
  let onClose: () -> Void
  private let makeContent: () -> Content
  private let prepareContent: (() -> Void)?
  private let measureContentHeight: ((NSView) -> CGFloat)?
  private var hasHostedContent = false
  private var isClosing = false

  override var isMovable: Bool {
    get { Preferences[.popupPosition] != .statusItem }
    set {}
  }

  init(
    contentRect: NSRect,
    identifier: String = "",
    statusBarButton: NSStatusBarButton? = nil,
    onClose: @escaping () -> Void,
    prepareContent: (() -> Void)? = nil,
    measureContentHeight: ((NSView) -> CGFloat)? = nil,
    view: @escaping () -> Content
  ) {
    self.onClose = onClose
    self.makeContent = view
    self.prepareContent = prepareContent
    self.measureContentHeight = measureContentHeight

    super.init(
        contentRect: contentRect,
        styleMask: [.nonactivatingPanel, .resizable, .closable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )

    self.statusBarButton = statusBarButton
    self.identifier = NSUserInterfaceItemIdentifier(identifier)

    Preferences[.windowSize] = contentRect.size
    delegate = self

    animationBehavior = .none
    isFloatingPanel = true
    // TODO: Automatically detect Chrome autofill that uses window layer 999 and set to screenSaver (1000). See #1403.
    level = .statusBar
    collectionBehavior = [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary]
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isMovableByWindowBackground = true
    hidesOnDeactivate = false
    backgroundColor = .clear
    titlebarSeparatorStyle = .none

    // Hide all traffic light buttons
    standardWindowButton(.closeButton)?.isHidden = true
    standardWindowButton(.miniaturizeButton)?.isHidden = true
    standardWindowButton(.zoomButton)?.isHidden = true

    // Build the history view on first presentation, just as after closing it.
    // Launching for capture/OCR need not instantiate its SwiftUI graph.
  }

  private func installContent() {
    contentView = NSHostingView(
      rootView: FloatingPanelRootView(
        content: makeContent(),
        onWindowDragEnded: { [weak self] in
          self?.saveWindowPosition()
        }
      )
    )
    hasHostedContent = true
    applyRoundedCorners()
  }

  private func applyRoundedCorners() {
    let radius = Popup.cornerRadius + Popup.horizontalPadding

    for view in [contentView, contentView?.superview].compactMap({ $0 }) {
      view.wantsLayer = true
      view.layer?.cornerRadius = radius
      view.layer?.cornerCurve = .continuous
      view.layer?.masksToBounds = true
    }
  }

  func toggle(height: CGFloat, at popupPosition: PopupPosition = Preferences[.popupPosition]) {
    if isPresented {
      close()
    } else {
      open(height: height, at: popupPosition)
    }
  }

  func open(height: CGFloat, at popupPosition: PopupPosition = Preferences[.popupPosition]) {
    IdleMemoryReclaimer.shared.cancelPending()
    if !isPresented {
      prepareContent?()
      AppState.shared.popup.beginPresentation()
      // The loaded model is authoritative before SwiftUI can emit appearance,
      // hover or focus callbacks from the newly installed graph.
      AppState.shared.popup.completePresentation(AppState.shared.popup.presentationGeneration)
    }
    if !hasHostedContent { installContent() }
    let size = Preferences[.windowSize]
    let miniumHeight: CGFloat = AppState.shared.popup.minimumHeight
    let maxHeight = AppState.shared.popup.maxAvailableHeight
    let finalWidth = min(frame.width, size.width)
    let initialHeight = height > 0 ? height : maxHeight
    let finalHeight = max(min(initialHeight, maxHeight), miniumHeight)
    setContentSize(NSSize(width: finalWidth, height: finalHeight))
    if let measureContentHeight, let contentView {
      // Load and lay out the history while hidden, before presenting the first frame.
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        let measuredHeight = measureContentHeight(contentView)
        let preferredHeight = AppState.shared.popup.preferredHeight(for: measuredHeight)
        setContentSize(NSSize(width: finalWidth, height: preferredHeight))
        contentView.layoutSubtreeIfNeeded()
      }
    } else {
      contentView?.layoutSubtreeIfNeeded()
    }
    setFrameOrigin(popupPosition.origin(size: frame.size, statusBarButton: statusBarButton))
    isPresented = true
    orderFrontRegardless()
    makeKey()
    AppState.shared.popup.needsResize = true
    ActionTiming.windowState("history", visible: isVisible)
    #if DEBUG
    UITestState.publish()
    #endif

    if popupPosition == .statusItem {
      DispatchQueue.main.async {
        self.statusBarButton?.isHighlighted = true
      }
    }
  }

  func verticallyResize(to newHeight: CGFloat) {
    var newSize = frame.size
    newSize.height = newHeight
    var newOrigin = frame.origin
    newOrigin.y += (frame.height - newSize.height)

    guard isPresented && isVisible else {
      setFrame(NSRect(origin: newOrigin, size: newSize), display: false)
      return
    }

    NSAnimationContext.runAnimationGroup { context in
      context.duration = FirrAnimation.defaultDuration
      context.timingFunction = FirrAnimation.customEaseOutMedia
      animator().setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
    }
  }

  func determinePreviewPlacement() {
    let preview = AppState.shared.preview
    guard !preview.state.isOpen else { return }
    let newSize = preview.computeSizeWithPreview(frame.size, state: .open)
    preview.placement = preview.computePlacement(window: self, for: newSize)
  }

  func saveWindowPosition() {
    if let screenFrame = screen?.visibleFrame {
      // Only store the size of the window without the preview
      let width = AppState.shared.preview.contentWidth

      let anchorX = frame.minX + width / 2 - screenFrame.minX
      let anchorY = frame.maxY - screenFrame.minY
      Preferences[.windowPosition] = NSPoint(x: anchorX / screenFrame.width, y: anchorY / screenFrame.height)
    }
  }

  func saveWindowFrame(frame: NSRect) {
    Preferences[.windowSize] = frame.size
    saveWindowPosition()
  }

  func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
    let preview = AppState.shared.preview

    if inLiveResize && preview.resizingMode == .none {
      let screenPoint = NSEvent.mouseLocation
      let windowPoint = convertPoint(fromScreen: screenPoint)
      let location: SlideoutPlacement = windowPoint.x <= frame.width / 2 ? .left : .right
      if (location == preview.placement) && preview.state == .open {
        preview.startResize(mode: .slideout)
      } else {
        preview.startResize(mode: .content)
      }
    }

    var finalFrameSize = frameSize
    var minContent = preview.minimumContentWidth
    var minPreview = 0.0

    if inLiveResize && preview.resizingMode != .none {
      if preview.resizingMode == .content && preview.state == .open {
        minPreview = preview.slideoutWidth
      }
      if preview.resizingMode == .slideout {
        minPreview = preview.minimumSlideoutWidth
        minContent = preview.contentWidth
      }
    }
    finalFrameSize.width = max(finalFrameSize.width, minContent + minPreview)

    let minimumHeight = AppState.shared.popup.minimumHeight
    finalFrameSize.height = max(finalFrameSize.height, minimumHeight)

    return finalFrameSize
  }

  func windowWillMove(_ notification: Notification) {
    determinePreviewPlacement()
  }

  func windowDidMove(_ notification: Notification) {
    determinePreviewPlacement()
  }

  func windowWillStartLiveResize(_ notification: Notification) {
    AppState.shared.preview.cancelAutoOpen()
  }

  func windowDidEndLiveResize(_ notification: Notification) {
    let preview = AppState.shared.preview
    preview.endResize()
    if !preview.state.isAnimating {
      var size = frame.size
      // Only store the size of the window without the preview
      size.width = preview.contentWidth
      saveWindowFrame(frame: NSRect(origin: frame.origin, size: size))
    }
    preview.startAutoOpen()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    // The key history window handles its own shortcut via the local monitor.
    HotKeys.disable(.popup)
    #if DEBUG
    UITestState.publish()
    #endif
    AppState.shared.preview.resetAutoOpenSuppression()
    AppState.shared.preview.enableAutoOpen()

    if !AppState.shared.isSearchFocused && AppState.shared.navigator.leadHistoryItem != nil {
      AppState.shared.preview.startAutoOpen()
    }
  }

  func windowDidResignKey(_ notification: Notification) {
    HotKeys.enable(.popup)
    #if DEBUG
    UITestState.publish()
    #endif
    AppState.shared.preview.disableAutoOpen()
  }

  // Close automatically when out of focus, e.g. outside click.
  override func resignKey() {
    super.resignKey()
    guard isPresented, !isClosing else { return }
    let generation = AppState.shared.popup.presentationGeneration
    // AppKit can resign and restore the same panel within a focus handoff.
    // Decide after that event, and never let an old handoff close a new popup.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.isPresented, !self.isKeyWindow,
            AppState.shared.popup.isCurrentPresentation(generation),
            NSApp.alertWindow == nil, !AppState.shared.suppressPopupAutoClose else { return }
      self.close()
    }
  }

  override func close() {
    guard !isClosing else { return }
    isClosing = true
    defer { isClosing = false }
    super.close()
    let appState = AppState.shared
    appState.preview.state = .closed
    appState.isEditingItem = false
    appState.navigator.isDragAndDropInProgress = false
    appState.navigator.isManualMultiSelect = false
    isPresented = false
    ActionTiming.windowState("history", visible: isVisible)
    statusBarButton?.isHighlighted = false
    onClose()
    #if DEBUG
    UITestState.publish()
    #endif
    contentView = nil
    hasHostedContent = false
    PreviewImageCache.shared.clear()
    IdleMemoryReclaimer.shared.scheduleAfterClose()
  }

  // Allow text inputs inside the panel can receive focus
  override var canBecomeKey: Bool {
    return true
  }
}

private struct FloatingPanelRootView<Content: View>: View {
  @State private var appState = AppState.shared

  let content: Content
  let onWindowDragEnded: () -> Void

  var body: some View {
    content
      .firrTheme()
      // The safe area is ignored because the title bar still interferes with the geometry
      .ignoresSafeArea()
      .gesture(
        DragGesture()
          .onEnded { _ in
            onWindowDragEnded()
          }
      )
  }
}
