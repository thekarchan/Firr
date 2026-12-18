import AppKit
import QuartzCore

/// Owns the transient selection overlay and frozen frame presentation.
@MainActor final class RegionSelection {
  typealias Result = (region: CGRect, excludedWindows: Set<UInt32>, matchedCornerRadius: CGFloat?)
  private var windows: [SelectionPanel] = []
  private var observers: [NSObjectProtocol] = []
  private var completion: ((Result?) -> Void)?
  private var start: CGPoint?
  private var end: CGPoint?
  private var isDragging = false
  private(set) var hoveredWindow: CGRect?
  private var cornerRadiusCache: [(rect: CGRect, radius: CGFloat)] = []
  private var previousApplication: NSRunningApplication?
  private let displays: [CaptureDisplay]
  private let frozenImages: [UInt32: CGImage]
  private let windowFrames: [CGRect]
  private var detectedSubRegions: [CGRect]
  let cornerStyle: CaptureCornerStyle
  private var onFirstDraw: (() -> Void)?
  private var cursorPushed = false
  private static let dragThreshold: CGFloat = 4

  init(displays: [CaptureDisplay], frozenImages: [UInt32: CGImage] = [:],
       windowFrames: [CGRect] = [], detectedSubRegions: [CGRect] = [],
       cornerStyle: CaptureCornerStyle = .rounded, onFirstDraw: (() -> Void)? = nil) {
    self.displays = displays
    self.frozenImages = frozenImages
    self.windowFrames = windowFrames
    self.detectedSubRegions = detectedSubRegions
    self.cornerStyle = cornerStyle
    self.onFirstDraw = onFirstDraw
  }

  func setDetectedSubRegions(_ regions: [CGRect]) {
    detectedSubRegions = regions
    guard start == nil else { return }
    let matched = matchedWindow(at: NSEvent.mouseLocation)
    if matched != hoveredWindow {
      hoveredWindow = matched
      redraw()
    }
  }

  private func didDraw() {
    let callback = onFirstDraw
    onFirstDraw = nil
    callback?()
  }

  var selectedRegion: CGRect? {
    guard let start, let end else { return nil }
    return CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                  width: abs(end.x - start.x), height: abs(end.y - start.y))
  }

  var isHighlightingHoveredWindow: Bool {
    !isDragging && hoveredWindow != nil
  }

  var displayedRegion: CGRect? {
    isDragging ? selectedRegion : (hoveredWindow ?? selectedRegion)
  }

  var activeCornerRadius: CGFloat {
    if isHighlightingHoveredWindow, let hoveredWindow {
      return cornerRadius(for: hoveredWindow)
    }
    return cornerStyle == .rounded ? CaptureCornerStyle.pointRadius : 0
  }

  func show(completion: @escaping (Result?) -> Void) {
    self.completion = completion
    hoveredWindow = matchedWindow(at: NSEvent.mouseLocation)
    previousApplication = NSWorkspace.shared.frontmostApplication
    if !cursorPushed {
      NSCursor.crosshair.push()
      cursorPushed = true
    }
    for display in displays {
      let panel = SelectionPanel(contentRect: display.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.level = .screenSaver
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
      panel.isOpaque = frozenImages[display.id] != nil
      panel.backgroundColor = .clear
      panel.hasShadow = false
      panel.animationBehavior = .none
      panel.isReleasedWhenClosed = false
      panel.hidesOnDeactivate = false
      panel.sharingType = .none
      panel.acceptsMouseMovedEvents = true

      let container = SelectionContainerView(
        frame: CGRect(origin: .zero, size: display.frame.size),
        display: display,
        frozenImage: frozenImages[display.id],
        selection: self
      )
      panel.contentView = container
      panel.makeFirstResponder(container.overlayView)
      windows.append(panel)
    }

    // Prepare every display before ordering any overlay. Otherwise AppKit can
    // expose an empty backing store or a key-window change before the frozen
    // frame's layer transaction reaches the screen.
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0
      context.allowsImplicitAnimation = false
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for panel in windows {
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
      }
      let underPointer = windows.first { $0.frame.contains(NSEvent.mouseLocation) } ?? windows.first
      underPointer?.makeKey()
      CATransaction.commit()
    }
    CATransaction.flush()
    didDraw()
    observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.cancel() }
    })
  }

  /// Preserve each event's position even when queued events are processed after
  /// the physical pointer has already moved to the end of a drag.
  static func screenPoint(for event: NSEvent, in window: NSWindow) -> CGPoint {
    window.convertPoint(toScreen: event.locationInWindow)
  }

  func hover(at point: CGPoint) {
    guard start == nil else { return }
    let matched = matchedWindow(at: point)
    guard matched != hoveredWindow else { return }
    hoveredWindow = matched
    redraw()
  }

  func begin(at point: CGPoint) {
    start = point
    end = point
    isDragging = false
    hoveredWindow = matchedWindow(at: point)
    redraw()
  }

  func drag(to point: CGPoint) {
    end = point
    if !isDragging, let start, hypot(point.x - start.x, point.y - start.y) >= Self.dragThreshold {
      isDragging = true
    }
    redraw()
  }

  func accept(at point: CGPoint) {
    end = point
    let draggedBeyondThreshold: Bool
    if let start {
      draggedBeyondThreshold = isDragging || hypot(point.x - start.x, point.y - start.y) >= Self.dragThreshold
    } else {
      draggedBeyondThreshold = false
    }
    if !draggedBeyondThreshold, let hoveredWindow {
      finish(hoveredWindow, matchedCornerRadius: cornerRadius(for: hoveredWindow))
      return
    }
    guard let region = selectedRegion, region.width >= 1, region.height >= 1 else { cancel(); return }
    finish(region, matchedCornerRadius: nil)
  }
  func cancel() { finish(nil, matchedCornerRadius: nil) }

  private func cornerRadius(for rect: CGRect) -> CGFloat {
    if let cached = cornerRadiusCache.first(where: { $0.rect == rect }) { return cached.radius }
    let resolved: CGFloat
    if let estimated = ScreenCaptureService.estimateCornerRadius(for: rect, in: frozenImages, displays: displays) {
      resolved = estimated
    } else if displays.contains(where: { $0.frame.equalTo(rect) }) {
      resolved = 0
    } else if windowFrames.contains(rect) {
      if #available(macOS 26.0, *) {
        resolved = 16
      } else {
        resolved = 10
      }
    } else {
      resolved = CaptureCornerStyle.pointRadius
    }
    cornerRadiusCache.append((rect, resolved))
    return resolved
  }

  private func matchedWindow(at point: CGPoint) -> CGRect? {
    let topWindow = windowFrames.first { $0.contains(point) }
    let subCandidates = detectedSubRegions.filter { sub in
      guard sub.contains(point) else { return false }
      guard let topWindow else { return true }
      let topArea = topWindow.width * topWindow.height
      let subArea = sub.width * sub.height
      return subArea < topArea * 0.92 && topWindow.insetBy(dx: -4, dy: -4).contains(sub)
    }
    if let smallestSub = subCandidates.min(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
      return smallestSub
    }
    return topWindow
  }

  private func redraw() {
    windows.forEach { ($0.contentView as? SelectionContainerView)?.overlayView.needsDisplay = true }
  }

  private func finish(_ region: CGRect?, matchedCornerRadius: CGFloat?) {
    guard let completion else { return }
    self.completion = nil
    if cursorPushed {
      NSCursor.pop()
      cursorPushed = false
    }
    let identifiers = Set(windows.compactMap { $0.windowNumber > 0 ? UInt32($0.windowNumber) : nil })
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    windows.forEach { $0.orderOut(nil); $0.close(); $0.contentView = nil }
    windows.removeAll()
    start = nil; end = nil
    isDragging = false; hoveredWindow = nil
    cornerRadiusCache.removeAll()
    previousApplication?.activate(options: [])
    previousApplication = nil
    completion(region.map { ($0, identifiers, matchedCornerRadius) })
  }
}

private final class SelectionPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

private final class SelectionContainerView: NSView {
  let overlayView: SelectionOverlayView

  init(frame: CGRect, display: CaptureDisplay, frozenImage: CGImage?, selection: RegionSelection) {
    self.overlayView = SelectionOverlayView(
      frame: CGRect(origin: .zero, size: frame.size),
      displayOrigin: display.frame.origin,
      selection: selection,
      cornerStyle: selection.cornerStyle
    )
    super.init(frame: frame)
    wantsLayer = true
    if let frozenImage {
      let background = NSView(frame: bounds)
      background.autoresizingMask = [.width, .height]
      background.wantsLayer = true
      background.layer?.contentsGravity = .resize
      background.layer?.contentsScale = display.scale
      background.layer?.contents = frozenImage
      addSubview(background)
    }
    overlayView.autoresizingMask = [.width, .height]
    addSubview(overlayView)
  }

  required init?(coder: NSCoder) { nil }
}

final class SelectionOverlayView: NSView {
  weak var selection: RegionSelection?
  var displayOrigin: CGPoint = .zero
  let cornerStyle: CaptureCornerStyle
  private var trackingArea: NSTrackingArea?

  init(frame: CGRect, displayOrigin: CGPoint, selection: RegionSelection, cornerStyle: CaptureCornerStyle = .rounded) {
    self.displayOrigin = displayOrigin
    self.selection = selection
    self.cornerStyle = cornerStyle
    super.init(frame: frame)
    wantsLayer = true
  }

  required init?(coder: NSCoder) { nil }

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func resetCursorRects() {
    discardCursorRects()
    addCursorRect(bounds, cursor: .crosshair)
  }

  override func updateTrackingAreas() {
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .cursorUpdate], owner: self)
    trackingArea = area
    addTrackingArea(area)
    super.updateTrackingAreas()
  }

  override func cursorUpdate(with event: NSEvent) {
    NSCursor.crosshair.set()
  }

  override func mouseMoved(with event: NSEvent) {
    NSCursor.crosshair.set()
    guard let eventWindow = event.window ?? window else { return }
    selection?.hover(at: RegionSelection.screenPoint(for: event, in: eventWindow))
  }

  override func mouseDown(with event: NSEvent) {
    NSCursor.crosshair.set()
    guard let eventWindow = event.window ?? window else { return }
    selection?.begin(at: RegionSelection.screenPoint(for: event, in: eventWindow))
  }

  override func mouseDragged(with event: NSEvent) {
    NSCursor.crosshair.set()
    guard let eventWindow = event.window ?? window else { return }
    selection?.drag(to: RegionSelection.screenPoint(for: event, in: eventWindow))
  }

  override func mouseUp(with event: NSEvent) {
    guard let eventWindow = event.window ?? window else { selection?.cancel(); return }
    selection?.accept(at: RegionSelection.screenPoint(for: event, in: eventWindow))
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 { selection?.cancel() } else { super.keyDown(with: event) }
  }

  override func cancelOperation(_ sender: Any?) { selection?.cancel() }

  override func draw(_ dirtyRect: NSRect) {
    guard let region = selection?.displayedRegion else {
      return
    }
    let local = region.offsetBy(dx: -displayOrigin.x, dy: -displayOrigin.y)
    let borderLineWidth: CGFloat = 2
    let casingLineWidth: CGFloat = borderLineWidth + 1
    let borderOutset = borderLineWidth / 2
    let edgeInset = casingLineWidth / 2
    guard bounds.intersects(local.insetBy(dx: -(borderOutset + casingLineWidth), dy: -(borderOutset + casingLineWidth))) else {
      return
    }
    let baseRadius = selection?.activeCornerRadius ?? (cornerStyle == .rounded ? CaptureCornerStyle.pointRadius : 0)
    let cornerRadius = min(baseRadius, min(local.width, local.height) / 2)
    NSColor.black.withAlphaComponent(0.10).setFill()
    if cornerRadius > 0 {
      NSBezierPath(roundedRect: local, xRadius: cornerRadius, yRadius: cornerRadius).fill()
    } else {
      NSBezierPath(rect: local).fill()
    }

    let strokeRect = local.insetBy(dx: -borderOutset, dy: -borderOutset)
      .intersection(bounds.insetBy(dx: edgeInset, dy: edgeInset))
    let strokeRadius = cornerRadius > 0 ? cornerRadius + borderOutset : 0
    let border = strokeRadius > 0
      ? NSBezierPath(roundedRect: strokeRect, xRadius: strokeRadius, yRadius: strokeRadius)
      : NSBezierPath(rect: strokeRect)
    border.lineCapStyle = .round
    border.lineJoinStyle = .round
    border.setLineDash([6, 6], count: 2, phase: 0)

    // Soft dark casing gives each rounded white dash crisp contrast on light backgrounds
    // without harsh alternating black/white stripes.
    border.lineWidth = casingLineWidth
    NSColor.black.withAlphaComponent(0.35).setStroke()
    border.stroke()

    border.lineWidth = borderLineWidth
    NSColor.white.withAlphaComponent(0.95).setStroke()
    border.stroke()

    let dims = "\(Int(round(region.width))) × \(Int(round(region.height)))"
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
      .foregroundColor: NSColor.white
    ]
    let size = (dims as NSString).size(withAttributes: attrs)
    let pillWidth = size.width + 12
    let clampedX = min(max(local.minX, 8), max(8, bounds.width - pillWidth - 8))
    var labelOrigin = CGPoint(x: clampedX, y: max(local.minY - size.height - 10, 8))
    if local.minY - size.height - 10 < 0 {
      labelOrigin.y = min(local.maxY + 6, bounds.height - size.height - 10)
    }
    let pillRect = CGRect(origin: labelOrigin, size: CGSize(width: pillWidth, height: size.height + 6))
    NSColor.black.withAlphaComponent(0.65).setFill()
    NSBezierPath(roundedRect: pillRect, xRadius: 4, yRadius: 4).fill()
    (dims as NSString).draw(at: CGPoint(x: pillRect.minX + 6, y: pillRect.minY + 3), withAttributes: attrs)
  }
}
