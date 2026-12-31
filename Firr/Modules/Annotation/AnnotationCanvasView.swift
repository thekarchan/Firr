import AppKit
import Combine
import SwiftUI
import QuartzCore

/// A UI-only overlay keeps completion feedback out of image rendering and exports.
@MainActor final class PrivacyCompletionRipple: NSView {
  override var isFlipped: Bool { true }
  private(set) var feedbackID: UUID?
  private(set) var regions: [CGRect] = []
  private var waveCount = 0
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    setAccessibilityElement(false)
  }
  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func clear() {
    layer?.sublayers?.forEach { $0.removeAllAnimations(); $0.removeFromSuperlayer() }
    feedbackID = nil; regions = []
  }

  func show(id: UUID, regions: [CGRect], reduceMotion: Bool) {
    guard !regions.isEmpty else { clear(); return }
    let isNew = feedbackID != id
    if isNew {
      clear(); feedbackID = id
      waveCount = reduceMotion ? 1 : 2
      for _ in regions {
        for wave in 0..<waveCount {
          let ring = CAShapeLayer()
          ring.fillColor = nil
          ring.lineWidth = 2
          ring.opacity = 0
          layer?.addSublayer(ring)
          let fade = CABasicAnimation(keyPath: "opacity")
          fade.fromValue = 0.8; fade.toValue = 0
          var animations: [CAAnimation] = [fade]
          if !reduceMotion {
            let expansion = CABasicAnimation(keyPath: "transform.scale")
            expansion.fromValue = 0.95; expansion.toValue = 1.18
            animations.append(expansion)
          }
          let group = CAAnimationGroup()
          group.animations = animations
          group.duration = reduceMotion ? 0.15 : 0.18
          group.beginTime = CACurrentMediaTime() + Double(wave) * 0.06
          group.timingFunction = FirrAnimation.customEaseOutMedia
          ring.add(group, forKey: "privacy-completion")
        }
      }
    }
    self.regions = regions
    CATransaction.begin(); CATransaction.setDisableActions(true)
    for (index, region) in regions.enumerated() {
      for wave in 0..<waveCount {
        guard let ring = layer?.sublayers?[index * waveCount + wave] as? CAShapeLayer else { continue }
        ring.bounds = CGRect(origin: .zero, size: region.insetBy(dx: -6, dy: -6).size)
        ring.position = CGPoint(x: region.midX, y: region.midY)
        ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
        effectiveAppearance.performAsCurrentDrawingAppearance {
          ring.strokeColor = FirrTheme.nativeAccent.cgColor
        }
      }
    }
    CATransaction.commit()
  }
}

struct AnnotationCanvasView: NSViewRepresentable {
  let session: AnnotationSession
  let renderer: AnnotationRenderer
  func makeNSView(context: Context) -> AnnotationCanvas { AnnotationCanvas(session: session, renderer: renderer) }
  func updateNSView(_ view: AnnotationCanvas, context: Context) {
    _ = session.revision
    _ = session.tool
    _ = session.zoom; _ = session.pan
    _ = session.isSpaceHeld
    _ = session.selectedImageIDs; _ = session.selectedIDs
    _ = session.imageEffectIntensity; _ = session.selectionRegion
    _ = session.spotlightMagnification(for: session.spotlightMagnificationFeedbackID)
    _ = session.selectedID
    _ = session.privacyReview
    _ = session.privacyHighlightOpacity; _ = session.privacyHighlightRects; _ = session.privacyHighlightID
    view.synchronizePrivacyFeedback()
    view.window?.invalidateCursorRects(for: view)
    view.needsDisplay = true
  }
  static func dismantleNSView(_ view: AnnotationCanvas, coordinator: ()) {
    view.cancelDraft(); view.session.cancelImageRepair(); view.renderer.cancelRepairPreparation(); view.privacyRipple.clear(); view.privacyRipple.removeFromSuperview()
    view.session.cancelSpotlightMagnificationAdjustment()
  }
}

/// AppKit handles event coordinates and inline text; the session owns committed values.
@MainActor final class AnnotationCanvas: NSView {
  let privacyRipple = PrivacyCompletionRipple(frame: .zero)
  static let cornerRotationCursor: NSCursor = {
    let size = NSSize(width: 24, height: 24)
    let symbol = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
    let foreground = symbol?.withSymbolConfiguration(.init(pointSize: 20, weight: .medium))?
      .withSymbolConfiguration(.init(paletteColors: [.black]))
    let outline = symbol?.withSymbolConfiguration(.init(pointSize: 20, weight: .medium))?
      .withSymbolConfiguration(.init(paletteColors: [.white]))
    let image = NSImage(size: size, flipped: false) { rect in
      let frame = rect.insetBy(dx: 2, dy: 2)
      for offset in [NSPoint(x: -1, y: 0), NSPoint(x: 1, y: 0), NSPoint(x: 0, y: -1), NSPoint(x: 0, y: 1)] {
        outline?.draw(in: frame.offsetBy(dx: offset.x, dy: offset.y))
      }
      foreground?.draw(in: frame)
      return true
    }
    return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
  }()
  static let shapeNodeCursor: NSCursor = {
    let size = NSSize(width: 24, height: 24)
    let image = NSImage(size: size, flipped: true) { _ in
      guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
      let path = CGMutablePath()
      path.move(to: CGPoint(x: 1.5, y: 1.5))
      path.addLine(to: CGPoint(x: 1.5, y: 17.5))
      path.addLine(to: CGPoint(x: 5.5, y: 14.0))
      path.addLine(to: CGPoint(x: 9.0, y: 20.5))
      path.addLine(to: CGPoint(x: 11.5, y: 19.5))
      path.addLine(to: CGPoint(x: 8.0, y: 13.0))
      path.addLine(to: CGPoint(x: 13.5, y: 13.0))
      path.closeSubpath()

      ctx.saveGState()
      ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: NSColor.black.withAlphaComponent(0.35).cgColor)
      ctx.addPath(path)
      ctx.setFillColor(NSColor.white.cgColor)
      ctx.fillPath()
      ctx.restoreGState()

      ctx.saveGState()
      ctx.addPath(path)
      ctx.setFillColor(NSColor.white.cgColor)
      ctx.fillPath()
      ctx.setStrokeColor(NSColor(white: 0.1, alpha: 0.95).cgColor)
      ctx.setLineWidth(1.2)
      ctx.setLineJoin(.round)
      ctx.addPath(path)
      ctx.strokePath()
      ctx.restoreGState()

      return true
    }
    return NSCursor(image: image, hotSpot: NSPoint(x: 1.5, y: 1.5))
  }()
  static let moveCursor: NSCursor = .moveCross
  static func cursor(for tool: AnnotationTool) -> NSCursor {
    switch tool {
    case .select, .erase, .step:
      return .arrow
    case .arrow, .crop, .ruler, .rectangle, .circle, .line, .blur, .pixelate, .ocr, .capture, .highlighter, .spotlight:
      return .crosshair
    case .text:
      return .iBeam
    case .eyedropper:
      return .eyedropper
    case .freeDraw:
      return .freeDraw
    }
  }
  let session: AnnotationSession
  let renderer: AnnotationRenderer
  private var draft: AnnotationMark?
  private(set) var rulerPreview: AnnotationMark?
  private var rulerEndpointDrag: (id: UUID, index: Int, point: CGPoint)?
  private var arrowNodeDrag: (id: UUID, index: Int, point: CGPoint, moved: Bool)?
  private var dragStart: CGPoint?
  private var movingID: UUID?
  private var markMovePress: (id: UUID, revision: Int)?
  private var lastDrawnShapeID: UUID?
  private var moveResignObservation: AnyCancellable?
  private var pointerDragged = false
  private var tailID: UUID?
  private var tailPoint: CGPoint?
  private var rotationCenter: CGPoint?
  private var rotationLastAngle: Double = 0
  private var rotationAccumulated: Double = 0
  private var rotationDelta: Double = 0
  private var rotationPointer: CGPoint?
  private var resizeHandle: CanvasResizeHandle?
  private var resizePointerOffset = CGSize.zero
  private var resizeBounds: CGRect?
  private var resizePoint: CGPoint?
  private var resizingRegion = false
  private var optionClickPoint: CGPoint?
  private var shiftToggleHit: AnnotationSession.Hit?
  private var duplicationIDs: [UUID: UUID]?
  private var isDuplicating = false
  private var moveDelta = CGSize.zero
  private(set) var alignmentGuides: [CanvasAlignmentGuide] = []
  var textField: NSTextField?
  var textOrigin: CGPoint?
  var editingTextID: UUID?
  var editorWrapWidth: CGFloat?
  var editingBubbleTemplate: AnnotationMark?
  var editingBubbleContentWidth: CGFloat?
  var editingStepID: UUID?
  var editingRulerID: UUID?
  private var spaceHeld = false
  private var panStart: CGPoint?
  private var initialPan = CGSize.zero
  private var selectionStart: CGPoint?
  private var pendingImageSelectionStart: CGPoint?
  private var movingRegionBounds: CGRect?
  private var pointer: CGPoint?
  private var tracking: NSTrackingArea?
  private var checkerboardRectsCache: (rect: CGRect, rects: [CGRect])?
  private struct DraftBaseCache {
    let document: AnnotationDocument
    let sourceID: ObjectIdentifier
    let pixelWidth: Int
    let pixelHeight: Int
    let hiddenLabelID: UUID?
    let image: CGImage
  }
  private var draftBaseCache: DraftBaseCache?
  private var canManipulateSelection: Bool {
    !session.isEditingAnnotation && (session.tool == .select ||
      (session.tool == .ruler && session.selectedMarks.count == 1 && session.selectedMarks.first?.tool == .ruler) ||
      (session.tool == .step && session.selectedMarks.count == 1 && session.selectedMarks.first?.tool == .step) ||
      (session.tool == .text && session.selectedMarks.count == 1 && session.selectedMarks.first?.tool == .text) || session.editableImageEffect != nil)
  }
  private var selectionRegionPreview: CGRect? {
    if let rect = movingRegionBounds { return session.boundedRegion(rect, by: moveDelta) }
    if resizingRegion, let handle = resizeHandle, let rect = resizeBounds, let point = resizePoint {
      return handle.resized(rect, to: point)
    }
    return nil
  }
  private func presentedSelectionBounds(in document: AnnotationDocument) -> CGRect? {
    if let region = session.selectionRegion { return (selectionRegionPreview ?? region).standardized }
    guard var rect = session.selectionWireframeBounds else { return nil }
    if !resizingRegion, session.selectedMarks.count == 1,
       let selected = session.selectedMarks.first, selected.isTextBubble,
       let mark = document.marks.first(where: { $0.id == selected.id }) {
      return mark.textBubbleRect.standardized
    }
    if !resizingRegion, let mark = session.selectedOutlineMark(in: document) { return mark.hitBounds }
    if let preview = selectionRegionPreview { rect = preview }
    if rotationCenter != nil, let preview = session.selectedObjectBounds(in: document) { rect = preview }
    if let id = tailID, let mark = document.marks.first(where: { $0.id == id }) { rect = mark.hitBounds }
    if let drag = arrowNodeDrag, let mark = document.marks.first(where: { $0.id == drag.id }) { rect = mark.hitBounds }
    if let drag = rulerEndpointDrag, let mark = document.marks.first(where: { $0.id == drag.id }) { rect = mark.hitBounds }
    if !resizingRegion, let handle = resizeHandle, let initial = resizeBounds, let point = resizePoint {
      let anchor = handle.opposite(in: initial), factor = handle.scale(in: initial, to: point)
      rect = CGRect(x: anchor.x + (initial.minX - anchor.x) * factor, y: anchor.y + (initial.minY - anchor.y) * factor,
                    width: initial.width * factor, height: initial.height * factor)
    } else if movingID != nil { rect = rect.offsetBy(dx: moveDelta.width, dy: moveDelta.height) }
    return rect.standardized
  }
  private var editableArrow: AnnotationMark? {
    guard session.tool == .select, !session.isEditingAnnotation, session.selectionRegion == nil,
          session.selectedImageIDs.isEmpty, session.selectedMarks.count == 1,
          let mark = session.selectedMarks.first, mark.tool == .arrow else { return nil }
    return mark.arrowEditingMark
  }
  private func arrowNode(at point: CGPoint, in mark: AnnotationMark) -> Int? {
    guard let index = mark.points.indices.min(by: {
      hypot(mark.points[$0].x - point.x, mark.points[$0].y - point.y) < hypot(mark.points[$1].x - point.x, mark.points[$1].y - point.y)
    }), hypot(mark.points[index].x - point.x, mark.points[index].y - point.y) * scale <= 7 else { return nil }
    return index
  }
  override var isFlipped: Bool { true }
  override var clipsToBounds: Bool {
    get { true }
    set { super.clipsToBounds = true }
  }
  override var acceptsFirstResponder: Bool { true }
  override var undoManager: UndoManager? { session.undoManager }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  var geometry: AnnotationGeometry {
    let document = session.document
    return document.geometry(for: session.bounds.size)
  }
  var imageRect: CGRect {
    let available = bounds
    let fit = max(0.001, min(available.width / geometry.size.width, available.height / geometry.size.height))
    let scale = session.zoom > 0 ? session.zoom / session.backingScaleFactor : fit
    var size = CGSize(width: geometry.size.width * scale, height: geometry.size.height * scale)
    if session.zoom == 0 && session.pan == .zero {
      if abs(size.width - bounds.width) < 2 { size.width = bounds.width }
      if abs(size.height - bounds.height) < 2 { size.height = bounds.height }
    }
    let originX = (session.zoom == 0 && session.pan == .zero && size.width == bounds.width) ? 0 : (bounds.midX - size.width / 2 + session.pan.width)
    let originY = (session.zoom == 0 && session.pan == .zero && size.height == bounds.height) ? 0 : (bounds.midY - size.height / 2 + session.pan.height)
    return CGRect(x: originX, y: originY, width: size.width, height: size.height)
  }
  var scale: CGFloat { imageRect.width / geometry.size.width }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    synchronizeViewport()
    synchronizePrivacyFeedback()
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow(); synchronizeViewport()
    if window == nil {
      privacyRipple.clear(); privacyRipple.removeFromSuperview()
    } else { synchronizePrivacyFeedback() }
    cancelMarkMovePress()
    moveResignObservation = NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: window)
      .merge(with: NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification))
      .sink { [weak self] _ in
        self?.cancelMarkMovePress(); self?.pointer = nil; self?.needsDisplay = true
      }
    window?.acceptsMouseMovedEvents = true
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties(); synchronizeViewport(); needsDisplay = true
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
  private func synchronizeViewport() {
    session.updateViewport(size: bounds.size, backingScale: window?.backingScaleFactor ?? 1)
  }

  private var surfaceStyleObservation: Preferences.Observation?

  init(session: AnnotationSession, renderer: AnnotationRenderer) {
    self.session = session; self.renderer = renderer
    super.init(frame: .zero)
    clipsToBounds = true
    surfaceStyleObservation = Preferences.observe(.translucentPanelBackground) { [weak self] _ in
      self?.needsDisplay = true
    }
    session.commitPendingText = { [weak self] in self?.commitText() }
    session.insertNewlineInPendingText = { [weak self] in self?.insertTextNewline() ?? false }
    session.cancelCurrentOperation = { [weak self] in self?.cancelActiveOperation() ?? false }
    session.onToolChange = { [weak self] in
      guard let self else { return }
      self.cancelMarkMovePress()
      if self.session.tool != .select, !self.session.tool.isShapeOrDrawnTool {
        self.lastDrawnShapeID = nil
        self.session.lastDrawnShapeID = nil
      }
      self.rulerPreview = nil; self.rulerEndpointDrag = nil; self.arrowNodeDrag = nil; self.alignmentGuides = []
      if self.session.tool == .eyedropper, let pointer = self.pointer {
        self.session.hoveredHex = self.sampledHex(at: pointer) ?? ""
      }
      self.needsDisplay = true
    }
    registerForDraggedTypes([.fileURL, .png, .tiff])
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(NSLocalizedString("Annotation canvas", comment: ""))
    setAccessibilityHelp(NSLocalizedString("Drag to draw. Select a mark to move or delete it. Escape cancels the current action.", comment: ""))
  }
  required init?(coder: NSCoder) { nil }

  func synchronizePrivacyFeedback() {
    privacyRipple.frame = bounds
    guard session.privacyHighlightOpacity > 0, !session.privacyHighlightRects.isEmpty,
          bounds.width > 0, bounds.height > 0 else {
      privacyRipple.clear(); privacyRipple.removeFromSuperview(); return
    }
    if privacyRipple.superview == nil { addSubview(privacyRipple) }
    let rects = session.privacyHighlightRects.map { rect in
      CGRect(origin: viewPoint(rect.origin), size: CGSize(width: rect.width * scale, height: rect.height * scale))
    }
    privacyRipple.show(id: session.privacyHighlightID, regions: rects,
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }
  func canvasPoint(_ local: CGPoint) -> CGPoint {
    CGPoint(x: (local.x - imageRect.minX) / scale + geometry.crop.minX - geometry.inset,
            y: (local.y - imageRect.minY) / scale + geometry.crop.minY - geometry.inset)
  }
  func viewPoint(_ point: CGPoint) -> CGPoint {
    CGPoint(x: imageRect.minX + (point.x - geometry.crop.minX + geometry.inset) * scale,
            y: imageRect.minY + (point.y - geometry.crop.minY + geometry.inset) * scale)
  }
  private func canvasPoint(for event: NSEvent) -> CGPoint {
    canvasPoint(convert(event.locationInWindow, from: nil))
  }
  private func imagePoint(_ event: NSEvent) -> CGPoint {
    session.clamped(canvasPoint(for: event))
  }
  func rotationHandlePoints(for rect: CGRect) -> [CGPoint] {
    let corners: [(CGPoint, CGFloat, CGFloat)] = [
      (CGPoint(x: rect.minX, y: rect.minY), -1, -1), (CGPoint(x: rect.maxX, y: rect.minY), 1, -1),
      (CGPoint(x: rect.minX, y: rect.maxY), -1, 1), (CGPoint(x: rect.maxX, y: rect.maxY), 1, 1)]
    return corners.map { corner, dx, dy in
      let p = viewPoint(corner)
      return canvasPoint(CGPoint(x: min(bounds.maxX - 10, max(bounds.minX + 10, p.x + dx * 18)),
                                 y: min(bounds.maxY - 10, max(bounds.minY + 10, p.y + dy * 18))))
    }
  }
  private var rotationCursorRects: [CGRect] {
    guard canManipulateSelection, editableArrow == nil, session.selectionRegion == nil, !spaceHeld, !session.isSpaceHeld,
          !(session.imageLayers.count == 1 && session.selectedImageIDs.contains(session.primaryID)),
          !(session.selectedMarks.count == 1 && session.selectedMarks.first.map { [.ruler, .step].contains($0.tool) } == true),
          let rect = session.selectedBounds else { return [] }
    return rotationHandlePoints(for: rect).map {
      let point = viewPoint($0)
      return CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18).intersection(bounds)
    }
  }
  func rotationCursor(at point: CGPoint) -> NSCursor? {
    rotationCursorRects.contains(where: { $0.contains(point) }) ? Self.cornerRotationCursor : nil
  }
  var isManipulatingShapeNode: Bool {
    resizeHandle != nil || arrowNodeDrag != nil || rulerEndpointDrag != nil || tailID != nil
  }
  var shapeNodeCursorRects: [CGRect] {
    guard !spaceHeld, !session.isSpaceHeld else { return [] }
    var rects: [CGRect] = []
    func append(_ point: CGPoint) {
      let vp = viewPoint(point)
      let rect = CGRect(x: vp.x - 7, y: vp.y - 7, width: 14, height: 14).intersection(bounds)
      if !rect.isEmpty { rects.append(rect) }
    }
    if session.isEditingAnnotation {
      if let bubble = currentEditingBubble(includePlaceholder: true) {
        editingBubbleSideNodes(in: editingBubbleBodyRect(for: bubble)).forEach(append)
        if let tip = bubble.points.dropFirst().first { append(tip) }
      } else if let tip = editingStepTailTip { append(tip) }
      return rects
    }
    if let mark = editableArrow {
      for point in mark.points {
        append(point)
      }
      return rects
    }
    guard canManipulateSelection else { return [] }
    if session.selectedImageIDs.isEmpty, session.selectedMarks.count == 1,
       let mark = session.selectedMarks.first, mark.tool == .ruler {
      for point in mark.points {
        append(point)
      }
      return rects
    }
    if session.selectedImageIDs.isEmpty, session.selectedMarks.count == 1,
       let mark = session.selectedMarks.first, let tip = mark.editableTailTip {
      append(tip)
    }
    if let rect = session.selectionWireframeBounds {
      let handles = session.activeResizeHandles(for: rect)
      for handle in handles {
        let hp = session.selectionHandlePosition(handle, in: rect)
        append(hp)
      }
    }
    return rects
  }
  func shapeNodeCursor(at point: CGPoint) -> NSCursor? {
    shapeNodeCursorRects.contains(where: { $0.contains(point) }) ? Self.shapeNodeCursor : nil
  }
  private func editingBubbleBodyRect(for bubble: AnnotationMark) -> CGRect {
    editingBubbleContentRect(for: bubble).insetBy(dx: -bubble.fontSize * 0.4, dy: -bubble.fontSize * 0.3)
  }
  private func editingBubbleSideNodes(in body: CGRect) -> [CGPoint] {
    [CanvasResizeHandle.left.position(in: body), CanvasResizeHandle.right.position(in: body)]
  }
  private var editingStepTailTip: CGPoint? {
    guard let editingStepID else { return nil }
    return session.marks.first(where: { $0.id == editingStepID })?.editableTailTip
  }
  private func updateRotation(with event: NSEvent) {
    guard let center = rotationCenter else { return }
    let local = convert(event.locationInWindow, from: nil), point = canvasPoint(local)
    let angle = atan2(Double(point.y - center.y), Double(point.x - center.x))
    rotationAccumulated += atan2(sin(angle - rotationLastAngle), cos(angle - rotationLastAngle)) * 180 / .pi
    rotationLastAngle = angle
    rotationDelta = event.modifierFlags.contains(.shift) ? (rotationAccumulated / 15).rounded() * 15 : rotationAccumulated
    rotationPointer = local
    Self.cornerRotationCursor.set()
  }
  private func sampledHex(at local: CGPoint) -> String? {
    guard bounds.contains(local) else { return nil }
    guard let (source, pixel) = session.samplingSource(at: canvasPoint(local)) else { return nil }
    return ColorSampling.hex(image: source, point: pixel)
  }
  private func drawingPoint(_ event: NSEvent) -> CGPoint {
    let raw = canvasPoint(for: event)
    let point = draft?.tool.extendsCanvas == true || rulerPreview != nil ? raw : session.clamped(raw)
    guard let draft, let start = draft.points.first, event.modifierFlags.contains(.shift) else { return point }
    return session.constrainedDrawingPoint(point, from: start, tool: draft.tool, allowsCanvasExpansion: draft.tool.extendsCanvas)
  }
  private func rulerDrawingPoint(_ raw: CGPoint, from start: CGPoint, modifiers: NSEvent.ModifierFlags) -> CGPoint {
    let shift = modifiers.contains(.shift)
    let point = shift ? session.constrainedDrawingPoint(raw, from: start, tool: .ruler, allowsCanvasExpansion: true) : raw
    if modifiers.contains(.option) {
      alignmentGuides = []
      return point
    }
    let snap = session.snapRulerPoint(point, scale: scale, shiftConstrainedFrom: shift ? start : nil)
    alignmentGuides = snap.guides
    return snap.point
  }
  private func constrainedArrowNodePoint(for event: NSEvent, drag: (id: UUID, index: Int, point: CGPoint, moved: Bool)) -> CGPoint {
    let raw = imagePoint(event)
    guard event.modifierFlags.contains(.shift),
          let mark = session.marks.first(where: { $0.id == drag.id })?.arrowEditingMark,
          mark.points.count > 1, mark.points.indices.contains(drag.index) else { return raw }
    let anchorIndex = drag.index == 0 ? 1 : drag.index - 1
    return session.constrainedDrawingPoint(raw, from: mark.points[anchorIndex], tool: .arrow)
  }
  private func constrainedRulerEndpointPoint(for event: NSEvent, drag: (id: UUID, index: Int, point: CGPoint)) -> CGPoint {
    let raw = imagePoint(event)
    let mark = session.marks.first(where: { $0.id == drag.id && $0.tool == .ruler })
    let otherPoint = mark?.points.indices.contains(1 - drag.index) == true ? mark?.points[1 - drag.index] : nil
    if event.modifierFlags.contains(.option) {
      alignmentGuides = []
      guard event.modifierFlags.contains(.shift), let otherPoint else { return raw }
      return session.constrainedDrawingPoint(raw, from: otherPoint, tool: .ruler)
    }
    if event.modifierFlags.contains(.shift), let otherPoint {
      let constrained = session.constrainedDrawingPoint(raw, from: otherPoint, tool: .ruler)
      let snap = session.snapRulerPoint(constrained, scale: scale, shiftConstrainedFrom: otherPoint)
      alignmentGuides = snap.guides
      return snap.point
    }
    let snap = session.snapRulerPoint(raw, scale: scale)
    alignmentGuides = snap.guides
    return snap.point
  }
  private func constrainedResizePoint(for event: NSEvent, handle: CanvasResizeHandle, rect: CGRect) -> CGPoint {
    let pointer = imagePoint(event)
    let raw = session.selectionResizeTarget(CGPoint(x: pointer.x - resizePointerOffset.width,
      y: pointer.y - resizePointerOffset.height), handle: handle, in: rect)
    guard resizingRegion, !handle.isEdge, event.modifierFlags.contains(.shift) else { return raw }
    return session.constrainedDrawingPoint(raw, from: handle.opposite(in: rect), tool: .select)
  }
  private func dragDelta(to point: CGPoint, modifiers: NSEvent.ModifierFlags) -> CGSize {
    guard let start = dragStart else { return .zero }
    var delta = CGSize(width: point.x - start.x, height: point.y - start.y)
    if modifiers.contains(.shift) {
      if abs(delta.width) >= abs(delta.height) { delta.height = 0 } else { delta.width = 0 }
    }
    return delta
  }
  private func movementDelta(with event: NSEvent) -> CGSize {
    guard !session.selectedImageIDs.isEmpty else {
      alignmentGuides = []
      return dragDelta(to: canvasPoint(for: event), modifiers: event.modifierFlags)
    }
    let point = canvasPoint(for: event)
    let delta = dragDelta(to: point, modifiers: event.modifierFlags)
    guard hypot(delta.width, delta.height) * scale > 3 else { alignmentGuides = []; return .zero }
    let locked = event.modifierFlags.contains(.shift)
    let result = session.snappingImageMovement(by: delta, tolerance: 6 / scale,
      horizontal: !locked || delta.width != 0, vertical: !locked || delta.height != 0)
    alignmentGuides = result.guides
    return result.delta
  }
  private func strokeMoveHit(at local: CGPoint, modifiers: NSEvent.ModifierFlags) -> AnnotationSession.Hit? {
    let tool = session.tool
    guard tool == .select || tool.supportsStrokeDrag, !session.isEditingAnnotation,
          draft == nil, session.privacyReview == nil,
          modifiers.intersection([.command, .option, .control]).isEmpty,
          tool != .select || !modifiers.contains(.shift) else { return nil }
    let point = canvasPoint(local)
    guard bounds.contains(local), geometry.crop.contains(point),
          session.selectionRegion?.contains(point) != true else { return nil }
    if let hit = session.hits(at: point, strokeTolerance: 7 / scale).first {
      return hit
    }
    if tool == .select, session.selectedImageIDs.isEmpty, session.selectedMarks.count == 1,
       let mark = session.selectedMarks.first, editableArrow == nil,
       let rect = session.selectionWireframeBounds {
      let tolerance = 7 / scale
      let outer = rect.insetBy(dx: -tolerance, dy: -tolerance)
      let inner = rect.insetBy(dx: tolerance, dy: tolerance)
      if outer.contains(point) && !inner.contains(point) {
        return .mark(mark.id)
      }
    }
    return nil
  }

  private func idleCursor(at local: CGPoint, modifiers: NSEvent.ModifierFlags) -> NSCursor {
    rotationCursor(at: local) ?? shapeNodeCursor(at: local)
      ?? (strokeMoveHit(at: local, modifiers: modifiers) == nil ? Self.cursor(for: session.tool) : Self.moveCursor)
  }

  override func mouseDown(with event: NSEvent) {
    cancelMarkMovePress()
    pointerDragged = false
    pendingImageSelectionStart = nil
    session.sensitiveInteraction(began: true)
    commitText(); session.endImageEffectAdjustment()
    if editingRulerID != nil { return }
    window?.makeFirstResponder(self)
    let local = convert(event.locationInWindow, from: nil)
    pointer = local
    session.currentMouseCanvasPoint = canvasPoint(local)
    if spaceHeld || session.isSpaceHeld {
      let canvasPt = session.currentMouseCanvasPoint ?? canvasPoint(local)
      if let hitLayer = session.imageLayer(at: canvasPt), (session.imageLayers.count > 1 || hitLayer.id != session.primaryID) {
        if !session.selectedImageIDs.contains(hitLayer.id) {
          session.selectedImageIDs = [hitLayer.id]
          session.selectedIDs = []
          session.selectedID = nil
        }
        session.selectionRegion = nil
        dragStart = canvasPt
        movingID = hitLayer.id
        moveDelta = .zero
        panStart = nil
        if event.modifierFlags.contains(.option) {
          optionClickPoint = canvasPt
          duplicationIDs = session.duplicationIdentifiers()
        }
        NSCursor.closedHand.set()
        needsDisplay = true
        return
      }
      panStart = local
      initialPan = session.pan
      NSCursor.closedHand.set()
      needsDisplay = true
      return
    }
    if session.tool == .eyedropper {
      pointer = local
      session.hoveredHex = sampledHex(at: local) ?? ""
      if session.copyDisplayedColor() {
        session.tool = .select
      }
      needsDisplay = true
      return
    }
    // Selection hit testing must not project surrounding-canvas clicks onto edge objects.
    let allowsCanvasExpansion = session.tool.extendsCanvas || rulerPreview != nil
    let point = session.tool == .select || session.editableImageEffect != nil || allowsCanvasExpansion
      ? canvasPoint(local) : imagePoint(event)
    if session.tool == .ruler, var preview = rulerPreview {
      preview.points[1] = rulerDrawingPoint(point, from: preview.points[0], modifiers: event.modifierFlags)
      rulerPreview = nil
      alignmentGuides = []
      session.add(preview)
      needsDisplay = true; return
    }
    if session.isSensitivePreview, session.tool == .select {
      if let candidate = session.privacyReview?.candidates.reversed().first(where: { $0.rect.contains(point) }) {
        session.togglePrivacyCandidate(candidate.id)
      }
      needsDisplay = true; return
    }
    if let mark = editableArrow, event.modifierFlags.intersection([.command, .option]).isEmpty {
      if let index = arrowNode(at: point, in: mark) {
        arrowNodeDrag = (mark.id, index, mark.points[index], false)
        Self.shapeNodeCursor.set()
        needsDisplay = true; return
      }
      if event.modifierFlags.intersection([.shift]).isEmpty,
         event.clickCount >= 2, event.clickCount.isMultiple(of: 2),
         let location = mark.arrowGeometry.nearestLocation(to: point, tolerance: 0.25 / scale),
         location.distance <= 7 / scale + mark.arrowGeometry.maxShaftRadius {
        session.insertArrowNode(id: mark.id, at: point, tolerance: 7 / scale)
        needsDisplay = true; return
      }
    }
    if [.select, .ruler].contains(session.tool), event.modifierFlags.intersection([.command, .option]).isEmpty {
      if event.modifierFlags.intersection([.shift]).isEmpty,
         event.clickCount >= 2, event.clickCount.isMultiple(of: 2),
         case .mark(let id) = session.annotationHits(at: point, rulerTolerance: 7 / scale, arrowTolerance: 7 / scale).first,
         let mark = session.marks.first(where: { $0.id == id && $0.tool == .ruler }),
         mark.containsMeasurementLabel(point) {
        session.select(id); beginMeasurementEditing(mark); return
      }
      if session.selectedImageIDs.isEmpty, session.selectedMarks.count == 1,
         let mark = session.selectedMarks.first, mark.tool == .ruler,
         let index = mark.points.indices.min(by: {
           hypot(mark.points[$0].x - point.x, mark.points[$0].y - point.y) < hypot(mark.points[$1].x - point.x, mark.points[$1].y - point.y)
         }), hypot(mark.points[index].x - point.x, mark.points[index].y - point.y) * scale <= 7 {
        rulerEndpointDrag = (mark.id, index, point)
        Self.shapeNodeCursor.set()
        needsDisplay = true; return
      }
    }
    if canManipulateSelection, event.modifierFlags.intersection([.command, .option, .shift]).isEmpty,
       session.selectedImageIDs.isEmpty, session.selectedMarks.count == 1,
       let mark = session.selectedMarks.first, let tip = mark.editableTailTip {
      let tipDistance = hypot(point.x - tip.x, point.y - tip.y)
      if tipDistance * scale <= 7 {
        tailID = mark.id; tailPoint = tip
        Self.shapeNodeCursor.set()
        needsDisplay = true; return
      }
    }
    if event.modifierFlags.intersection([.command, .option]).isEmpty,
       let rect = session.selectedBounds, rotationCursor(at: local) != nil {
      let point = canvasPoint(local), center = CGPoint(x: rect.midX, y: rect.midY)
      rotationCenter = center; rotationPointer = local
      rotationLastAngle = atan2(Double(point.y - center.y), Double(point.x - center.x))
      rotationAccumulated = 0; rotationDelta = 0
      Self.cornerRotationCursor.set()
      needsDisplay = true; return
    }
    if canManipulateSelection, !event.modifierFlags.contains(.command), let rect = session.selectionWireframeBounds {
      let handles = session.activeResizeHandles(for: rect)
      if let handle = handles.first(where: { handle in
        let hp = session.selectionHandlePosition(handle, in: rect)
        let viewPoint = CGPoint(x: imageRect.minX + (hp.x - geometry.crop.minX + geometry.inset) * scale,
                                y: imageRect.minY + (hp.y - geometry.crop.minY + geometry.inset) * scale)
        return abs(viewPoint.x - local.x) <= 7 && abs(viewPoint.y - local.y) <= 7
      }) {
        resizeHandle = handle; resizeBounds = rect
        let start = session.selectionHandlePosition(handle, in: rect)
        resizePointerOffset = CGSize(width: point.x - start.x, height: point.y - start.y)
        let isBubbleMark = session.selectionRegion == nil && session.selectedMarks.count == 1 && session.selectedMarks.first?.isTextBubble == true
        let isImageLayer = session.selectionRegion == nil && !session.selectedImageIDs.isEmpty
        resizingRegion = !isBubbleMark && !isImageLayer && (session.selectionRegion != nil || (session.selectedOutlineMark() == nil && handle.isEdge))
        resizePoint = constrainedResizePoint(for: event, handle: handle, rect: resizeBounds ?? rect)
        Self.shapeNodeCursor.set()
        return
      }
    }
    if canManipulateSelection, let rect = session.selectionRegion, rect.contains(point),
       event.modifierFlags.intersection([.command, .option]).isEmpty {
      movingRegionBounds = rect; dragStart = point; moveDelta = .zero
      NSCursor.closedHand.set(); return
    }
    let contentRect = CGRect(x: imageRect.minX + geometry.inset * scale, y: imageRect.minY + geometry.inset * scale,
                             width: geometry.crop.width * scale, height: geometry.crop.height * scale)
    guard contentRect.contains(local) || allowsCanvasExpansion || (session.tool.isShapeOrDrawnTool && (lastDrawnShapeID != nil || session.lastDrawnShapeID != nil || !session.selectedMarks.isEmpty)) else {
      if session.tool == .select || session.editableImageEffect != nil,
         !event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command) {
        session.select(nil)
        needsDisplay = true
      }
      return
    }
    if let review = session.privacyReview, review.kind != .sensitiveText {
      if let candidate = review.candidates.reversed().first(where: { $0.rect.contains(point) }) {
        session.focusPrivacyCandidate(candidate.id)
        movingRegionBounds = candidate.rect; dragStart = point; moveDelta = .zero
      } else {
        session.select(nil); session.privacyReview?.activeID = nil
        selectionStart = point; dragStart = point; movingID = nil
      }
      needsDisplay = true; return
    }
    let strokeHit = strokeMoveHit(at: local, modifiers: event.modifierFlags)
    if session.tool != .select, case .mark(let id) = strokeHit {
      session.select(id)
      startMarkMovePress(id: id, at: point)
      return
    }
    dragStart = point
    let textHit = session.tool == .text && session.annotationHits(at: point, arrowTolerance: 7 / scale).first.map { hit in
      if case .mark(let id) = hit { return session.marks.first(where: { $0.id == id })?.tool == .text }
      return false
    } == true
    let effectHit = [.blur, .pixelate].contains(session.tool) && session.annotationHits(at: point, arrowTolerance: 7 / scale).first.map { hit in
      if case .mark(let id) = hit { return session.marks.first(where: { $0.id == id })?.tool == session.tool }
      return false
    } == true
    let rulerHit = session.tool == .ruler && session.annotationHits(at: point, rulerTolerance: 7 / scale, arrowTolerance: 7 / scale).first.map { hit in
      if case .mark(let id) = hit { return session.marks.first(where: { $0.id == id })?.tool == .ruler }
      return false
    } == true
    let stepHit = session.tool == .step && session.annotationHits(at: point, arrowTolerance: 7 / scale).first.map { hit in
      if case .mark(let id) = hit { return session.marks.first(where: { $0.id == id })?.tool == .step }
      return false
    } == true
    if session.tool == .select || textHit || effectHit || rulerHit || stepHit {
      let additive = event.modifierFlags.contains(.shift)
      shiftToggleHit = nil
      let candidateHits = session.selectableHits(at: point, rulerTolerance: 7 / scale, arrowTolerance: 7 / scale)
      if event.modifierFlags.contains(.command) {
        session.select(nil); selectionStart = point; movingID = nil
      } else if let hit = event.modifierFlags.contains(.option)
        ? (candidateHits.first(where: { session.isSelected($0) }) ?? candidateHits.first)
        : (strokeHit ?? candidateHits.first) {
        if case .mark(let id) = hit, event.clickCount == 2, !event.modifierFlags.contains(.option),
           let mark = session.marks.first(where: { $0.id == id }), [.text, .step].contains(mark.tool),
           !mark.isTextBubble || mark.textBubbleRect.contains(mark.rotatedPoint(point, inverse: true)) {
          session.select(id); beginText(at: mark.points.first ?? point, mark: mark); return
        }
        if case .mark(let id) = hit, event.modifierFlags.intersection([.command, .option, .shift]).isEmpty,
           let mark = session.marks.first(where: { $0.id == id }), mark.isTextBubble || mark.tool == .step {
          session.select(id)
          startMarkMovePress(id: id, at: point)
          needsDisplay = true; return
        }
        let wasSelected = session.isSelected(hit)
        // Keep an existing selection intact when starting a move; toggle on mouseUp if Shift-clicked without dragging.
        if additive && wasSelected {
          shiftToggleHit = hit
        } else if additive || !wasSelected {
          session.select(hit, additive: additive)
        }
        if case .mark = hit {
          session.selectedImageIDs = []
          movingID = session.selectedMarkIDs.first
          if strokeHit != nil { NSCursor.closedHand.set() }
          if event.modifierFlags.contains(.option) {
            optionClickPoint = point
            duplicationIDs = movingID == nil ? nil : session.duplicationIdentifiers()
          }
        } else {
          movingID = nil
          pendingImageSelectionStart = session.tool == .select ? point : nil
        }
      } else {
        if !additive { session.select(nil) }
        selectionStart = point; movingID = nil
      }
      session.selectionRegion = nil; moveDelta = .zero
    } else if session.tool == .erase {
      session.select(nil)
      selectionStart = point; movingID = nil
    } else if session.tool == .ruler {
      dragStart = point; session.select(nil)
      let startPoint = event.modifierFlags.contains(.option) ? point : session.snapRulerPoint(point, scale: scale).point
      rulerPreview = AnnotationMark(tool: .ruler, points: [startPoint, startPoint], color: session.color(for: .ruler), width: session.strokeWidth(for: .ruler), fontSize: session.scaleMetrics.defaultMeasurementFontSize)
      alignmentGuides = []
    } else if session.tool == .text {
      beginText(at: point)
    } else if session.tool == .step {
      session.add(session.makeStep(at: point))
      session.tool = .step
    } else {
      let effectIntensity = session.imageEffectIntensity
      if !(session.tool.isShapeOrDrawnTool && (lastDrawnShapeID != nil || session.lastDrawnShapeID != nil || !session.selectedMarks.isEmpty)) {
        session.select(nil)
      }
      let points = [.freeDraw, .highlighter].contains(session.tool) ? [point] : [point, point]
      draft = AnnotationMark(tool: session.tool, points: points, color: session.color(for: session.tool),
        width: session.strokeWidth(for: session.tool), intensity: [.blur, .pixelate].contains(session.tool) ? effectIntensity : nil,
        fillColor: session.preferredShapeFill(for: session.tool),
        arrowStyle: session.tool == .arrow && session.arrowStyle != .line ? session.arrowStyle : nil)
      if session.tool == .spotlight { draft?.spotlightShape = session.spotlightShape }
    }
    needsDisplay = true
  }
  override func mouseDragged(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    pointer = local
    session.currentMouseCanvasPoint = canvasPoint(local)
    session.sensitiveInteraction()
    if let start = dragStart, hypot(drawingPoint(event).x - start.x, drawingPoint(event).y - start.y) * scale > 3 {
      pointerDragged = true
    }
    if let press = markMovePress {
      if session.revision != press.revision { cancelMarkMovePress(); return }
      moveDelta = dragDelta(to: canvasPoint(local), modifiers: event.modifierFlags)
      needsDisplay = true; return
    }
    if let start = panStart {
      let p = convert(event.locationInWindow, from: nil)
      session.pan = CGSize(width: initialPan.width + p.x - start.x, height: initialPan.height + p.y - start.y)
      NSCursor.closedHand.set()
      needsDisplay = true; return
    }
    if rotationCenter != nil { updateRotation(with: event); needsDisplay = true; return }
    let point = drawingPoint(event)
    if let drag = arrowNodeDrag {
      arrowNodeDrag?.point = constrainedArrowNodePoint(for: event, drag: drag)
      arrowNodeDrag?.moved = true
      Self.shapeNodeCursor.set()
      needsDisplay = true; return
    }
    if let drag = rulerEndpointDrag {
      rulerEndpointDrag?.point = constrainedRulerEndpointPoint(for: event, drag: drag)
      Self.shapeNodeCursor.set()
      needsDisplay = true; return
    }
    if let start = rulerPreview?.points.first {
      rulerPreview?.points[1] = rulerDrawingPoint(point, from: start, modifiers: event.modifierFlags)
      needsDisplay = true; return
    }
    if movingRegionBounds != nil {
      moveDelta = dragDelta(to: point, modifiers: event.modifierFlags); needsDisplay = true; return
    }
    if tailID != nil {
      tailPoint = canvasPoint(local)
      Self.shapeNodeCursor.set()
      needsDisplay = true; return
    }
    if let handle = resizeHandle, let rect = resizeBounds {
      resizePoint = constrainedResizePoint(for: event, handle: handle, rect: rect)
      Self.shapeNodeCursor.set()
      needsDisplay = true; return
    }
    if let start = dragStart, hypot(point.x - start.x, point.y - start.y) * scale > 3 {
      if duplicationIDs != nil { isDuplicating = true }
      optionClickPoint = nil
      shiftToggleHit = nil
      if let imageStart = pendingImageSelectionStart {
        selectionStart = imageStart
        pendingImageSelectionStart = nil
      }
    }
    if let start = selectionStart {
      let target = event.modifierFlags.contains(.shift)
        ? session.constrainedDrawingPoint(point, from: start, tool: .select) : point
      session.selectRegion(CGRect(x: min(start.x, target.x), y: min(start.y, target.y), width: abs(target.x - start.x), height: abs(target.y - start.y)),
                           fullyContained: event.modifierFlags.contains(.command))
    }
    else if dragStart != nil, movingID != nil {
      moveDelta = movementDelta(with: event)
      if moveDelta != .zero { shiftToggleHit = nil }
    } else if (draft?.tool == .freeDraw || draft?.tool == .highlighter), let start = draft?.points.first {
      if event.modifierFlags.contains(.shift) { draft?.points = [start, point] }
      else if let last = draft?.points.last, hypot(point.x - last.x, point.y - last.y) * scale >= 0.75 {
        draft?.points.append(point)
      }
    }
    else if draft != nil { draft?.points[1] = point }
    needsDisplay = true
  }
  override func mouseUp(with event: NSEvent) {
    session.sensitiveInteraction(began: false)
    if let press = markMovePress {
      let delta = dragDelta(to: canvasPoint(for: event), modifiers: event.modifierFlags)
      let shouldMove = session.revision == press.revision && session.selectedMarkIDs == [press.id]
      let didDrag = hypot(delta.width, delta.height) * scale > 3
      cancelMarkMovePress()
      if shouldMove && didDrag {
        session.moveSelection(by: delta)
      } else if !didDrag, session.tool.isShapeOrDrawnTool {
        session.tool = .select
        session.select(press.id)
        lastDrawnShapeID = nil
        session.lastDrawnShapeID = nil
      }
      idleCursor(at: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags).set()
      window?.invalidateCursorRects(for: self)
      needsDisplay = true
      return
    }
    if panStart != nil {
      panStart = nil
      if spaceHeld || session.isSpaceHeld { NSCursor.openHand.set() } else { Self.cursor(for: session.tool).set() }
      return
    }
    if let drag = arrowNodeDrag {
      session.moveArrowNode(id: drag.id, index: drag.index, to: drag.moved ? constrainedArrowNodePoint(for: event, drag: drag) : drag.point)
      arrowNodeDrag = nil
      Self.cursor(for: session.tool).set(); window?.invalidateCursorRects(for: self)
      needsDisplay = true; return
    }
    if let drag = rulerEndpointDrag {
      session.moveMeasurementEndpoint(id: drag.id, index: drag.index, to: constrainedRulerEndpointPoint(for: event, drag: drag))
      rulerEndpointDrag = nil
      alignmentGuides = []
      Self.cursor(for: session.tool).set(); window?.invalidateCursorRects(for: self)
      needsDisplay = true; return
    }
    if session.tool == .ruler, var preview = rulerPreview, let start = preview.points.first {
      let current = drawingPoint(event)
      let dragDist = dragStart.map { hypot(current.x - $0.x, current.y - $0.y) * scale }
        ?? (hypot(current.x - start.x, current.y - start.y) * scale)
      if pointerDragged || dragDist >= 3 {
        let finalPoint = rulerDrawingPoint(current, from: start, modifiers: event.modifierFlags)
        preview.points[1] = finalPoint
        rulerPreview = nil
        alignmentGuides = []
        dragStart = nil
        pointerDragged = false
        if hypot(preview.points[1].x - preview.points[0].x, preview.points[1].y - preview.points[0].y) >= 1 {
          session.add(preview)
        }
        idleCursor(at: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags).set()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        return
      }
      return
    }
    if rulerPreview != nil { return }
    if let rect = movingRegionBounds {
      if isEffectEditClick(event) { session.editSelectedImageEffectRegion() }
      else { session.moveSelectionRegion(to: session.boundedRegion(rect, by: dragDelta(to: imagePoint(event), modifiers: event.modifierFlags))) }
      movingRegionBounds = nil; dragStart = nil; moveDelta = .zero
      Self.cursor(for: session.tool).set(); needsDisplay = true; return
    }
    if rotationCenter != nil {
      updateRotation(with: event)
      session.transformSelection(rotation: rotationDelta)
      rotationCenter = nil; rotationPointer = nil; rotationDelta = 0; rotationAccumulated = 0
      Self.cursor(for: session.tool).set(); window?.invalidateCursorRects(for: self)
      needsDisplay = true; return
    }
    if let id = tailID {
      session.moveStepTail(id, to: canvasPoint(for: event))
      tailID = nil; tailPoint = nil
      Self.cursor(for: session.tool).set(); window?.invalidateCursorRects(for: self)
      needsDisplay = true; return
    }
    if let handle = resizeHandle, let rect = resizeBounds {
      let target = constrainedResizePoint(for: event, handle: handle, rect: rect)
      if resizingRegion { session.moveSelectionRegion(to: handle.resized(rect, to: target), actionName: "Resize selection") }
      else { session.resizeSelection(from: rect, handle: handle, to: target) }
      resizeHandle = nil; resizeBounds = nil; resizePoint = nil; resizingRegion = false; resizePointerOffset = .zero
      Self.cursor(for: session.tool).set(); window?.invalidateCursorRects(for: self)
      needsDisplay = true; return
    }
    if let point = optionClickPoint {
      session.selectNext(at: point)
      optionClickPoint = nil; shiftToggleHit = nil; duplicationIDs = nil; isDuplicating = false; dragStart = nil; movingID = nil; moveDelta = .zero
      needsDisplay = true; return
    }
    if let start = selectionStart {
      let raw = imagePoint(event)
      let point = event.modifierFlags.contains(.shift)
        ? session.constrainedDrawingPoint(raw, from: start, tool: .select) : raw
      let rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
      if rect.width < 3 && rect.height < 3 {
        if let toggleHit = shiftToggleHit { session.select(toggleHit, additive: true) }
        session.selectionRegion = nil
      } else {
        session.selectRegion(rect, fullyContained: event.modifierFlags.contains(.command))
      }
      selectionStart = nil; pendingImageSelectionStart = nil; shiftToggleHit = nil; dragStart = nil; movingID = nil
      needsDisplay = true; return
    }
    if movingID != nil, dragStart != nil {
      if let toggleHit = shiftToggleHit,
         let start = dragStart,
         hypot(imagePoint(event).x - start.x, imagePoint(event).y - start.y) * scale <= 3 {
        session.select(toggleHit, additive: true)
      } else if isEffectEditClick(event), session.editableImageEffect != nil {
        session.editSelectedImageEffectRegion()
      } else {
        let delta = movementDelta(with: event)
        if isDuplicating { session.duplicateSelection(by: delta) }
        else { session.moveSelection(by: delta) }
      }
    } else if var mark = presentedDraft {
      let point = drawingPoint(event)
      if (mark.tool == .freeDraw || mark.tool == .highlighter), let start = mark.points.first {
        if event.modifierFlags.contains(.shift) { mark.points = [start, point] }
        else if mark.points.last != point { mark.points.append(point) }
      } else { mark.points[1] = point }
      if mark.tool == .ocr { session.selectionRegion = mark.rect; session.requestRecognition() }
      else if mark.tool == .crop { session.cropImages(to: mark.rect) }
      else {
        let dragDist = dragStart.map { hypot(point.x - $0.x, point.y - $0.y) * scale } ?? 0
        let isSpotlightDrag = mark.tool == .spotlight && dragDist >= 5
        let isRealDrawing = isRealDrawnMark(mark, dragDist: dragDist)

        let candidateID = lastDrawnShapeID ?? session.lastDrawnShapeID ?? (session.tool.isShapeOrDrawnTool ? session.selectedMarkIDs.first : nil)
        if !isRealDrawing, !isSpotlightDrag, let previous = session.marks.first(where: { $0.id == candidateID }),
           mark.tool != .spotlight || previous.tool == .spotlight {
          draft = nil
          dragStart = nil
          movingID = nil
          moveDelta = .zero
          session.tool = .select
          session.select(previous.id)
          lastDrawnShapeID = nil
          session.lastDrawnShapeID = nil
          idleCursor(at: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags).set()
          window?.invalidateCursorRects(for: self)
          needsDisplay = true
          return
        }
        if isRealDrawing || (!mark.tool.isShapeOrDrawnTool && (abs(mark.rect.width) >= 1 || abs(mark.rect.height) >= 1)) {
          session.add(mark)
          if mark.tool.isShapeOrDrawnTool, session.document.marks.contains(where: { $0.id == mark.id }) {
            lastDrawnShapeID = mark.id
            session.lastDrawnShapeID = mark.id
          }
          if [.blur, .pixelate, .erase].contains(mark.tool), session.selectedID == mark.id {
            session.selectionRegion = mark.rect
            session.selectionIntensity = mark.width
          }
        }
      }
    }
    draft = nil; dragStart = nil; movingID = nil; moveDelta = .zero; alignmentGuides = []; shiftToggleHit = nil; duplicationIDs = nil; isDuplicating = false; pendingImageSelectionStart = nil
    draftBaseCache = nil
    if spaceHeld || session.isSpaceHeld { NSCursor.openHand.set() }
    else { idleCursor(at: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags).set() }
    needsDisplay = true
  }
  private func isRealDrawnMark(_ mark: AnnotationMark, dragDist: CGFloat) -> Bool {
    let isRealShape = mark.tool.isShape && abs(mark.rect.width) >= 5 && abs(mark.rect.height) >= 5 && dragDist >= 5
    let isRealArrow = mark.tool == .arrow && mark.measuredDistance >= 6 && dragDist >= 6
    let isRealFreeDraw = mark.tool == .freeDraw && (mark.points.count >= 4 || dragDist >= 6) && (abs(mark.rect.width) >= 5 || abs(mark.rect.height) >= 5)
    let isRealSpotlight = mark.tool == .spotlight && dragDist >= 5 && mark.rect.width >= 1 && mark.rect.height >= 1
    return isRealShape || isRealArrow || isRealFreeDraw || isRealSpotlight
  }
  private func commitPendingDrawnDraft() {
    guard let mark = presentedDraft,
          ![.blur, .pixelate, .erase, .crop, .ocr, .capture].contains(mark.tool),
          let end = mark.points.last else { return }
    let dragDist = dragStart.map { hypot(end.x - $0.x, end.y - $0.y) * scale } ?? 0
    let isRealDrawing = isRealDrawnMark(mark, dragDist: dragDist)
    if isRealDrawing || (!mark.tool.isShapeOrDrawnTool && (abs(mark.rect.width) >= 1 || abs(mark.rect.height) >= 1)) {
      session.add(mark)
    }
  }
  private func isEffectEditClick(_ event: NSEvent) -> Bool {
    guard !pointerDragged, let start = dragStart, event.modifierFlags.intersection([.command, .option, .shift]).isEmpty else { return false }
    return hypot(imagePoint(event).x - start.x, imagePoint(event).y - start.y) * scale <= 3
  }
  private func startMarkMovePress(id: UUID, at point: CGPoint) {
    dragStart = point; movingID = id; moveDelta = .zero
    markMovePress = (id, session.revision)
    NSCursor.closedHand.set(); needsDisplay = true
  }
  private func cancelMarkMovePress() {
    guard markMovePress != nil else { return }
    markMovePress = nil; movingID = nil; dragStart = nil; moveDelta = .zero
    Self.cursor(for: session.tool).set(); needsDisplay = true
  }
  override func keyDown(with event: NSEvent) {
    if textField != nil { super.keyDown(with: event); return }
    if session.tool == .select, [123, 124, 125, 126].contains(event.keyCode) {
      session.selectedImageIDs = []
    }
    if session.nudgeSelection(keyCode: event.keyCode, modifiers: event.modifierFlags) { needsDisplay = true; return }
    switch event.keyCode {
    case 53: handleEscape()
    case 48 where event.modifierFlags.intersection([.command, .control, .option]).isEmpty:
      if session.tool == .eyedropper { session.copyDisplayedColor() }
      else if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(nil) }
      else { window?.selectNextKeyView(nil) }
    case 49: spaceHeld = true; session.isSpaceHeld = true; NSCursor.openHand.set()
    case 51, 117: session.requestDeleteSelection(); needsDisplay = true
    default:
      if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
         let char = event.charactersIgnoringModifiers?.lowercased().first,
         session.handleToolShortcut(char) {
        needsDisplay = true
        return
      }
      super.keyDown(with: event)
    }
  }
  override func keyUp(with event: NSEvent) {
    if event.keyCode == 49 { spaceHeld = false; session.isSpaceHeld = false; panStart = nil; Self.cursor(for: session.tool).set() } else { super.keyUp(with: event) }
  }
  override func flagsChanged(with event: NSEvent) {
    super.flagsChanged(with: event)
    if session.tool == .ruler, let pointer {
      let raw = canvasPoint(pointer)
      if let start = rulerPreview?.points.first {
        rulerPreview?.points[1] = rulerDrawingPoint(raw, from: start, modifiers: event.modifierFlags)
        needsDisplay = true
      } else if rulerPreview == nil {
        if event.modifierFlags.contains(.option) {
          if !alignmentGuides.isEmpty { alignmentGuides = []; needsDisplay = true }
        } else {
          let snap = session.snapRulerPoint(raw, scale: scale)
          if alignmentGuides != snap.guides {
            alignmentGuides = snap.guides
            needsDisplay = true
          }
        }
      }
    }
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if textField != nil {
      if (event.keyCode == 36 || event.keyCode == 76),
         event.modifierFlags.intersection([.command, .control, .option]) == .command,
         insertTextNewline() {
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
    if event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command {
      let lowered = event.charactersIgnoringModifiers?.lowercased()
      if lowered == "v" { session.onPaste?(); return true }
      if lowered == "c" { session.onCopy?(); return true }
      if lowered == "d" { session.onCopyAndPaste?(); return true }
      if lowered == "a" { session.selectAllMarks(); needsDisplay = true; return true }
    }
    return super.performKeyEquivalent(with: event)
  }
  override func cancelOperation(_ sender: Any?) { handleEscape() }
  private func cancelActiveOperation() -> Bool {
    if session.isRepairingImage { session.cancelImageRepair(); needsDisplay = true; return true }
    if session.hasPendingPrivacyRedaction { session.cancelPrivacyRedaction(); cancelDraft(); needsDisplay = true; return true }
    if session.isAdjustingImageEffect { session.cancelImageEffectAdjustment(); needsDisplay = true; return true }
    if session.cancelSpotlightMagnificationAdjustment() { needsDisplay = true; return true }
    if textField != nil {
      if editingRulerID != nil { cancelMeasurementEditing(); return true }
      commitText(); session.select(nil); session.tool = .select
      return true
    }
    let hasSelection = session.selectionRegion != nil || session.selectedID != nil ||
      !session.selectedIDs.isEmpty || !session.selectedImageIDs.isEmpty
    guard hasSelection || draft != nil || movingID != nil || isManipulatingShapeNode || rotationCenter != nil || session.tool != .select else { return false }
    commitPendingDrawnDraft()
    cancelDraft(); session.select(nil); session.tool = .select
    return true
  }
  private func handleEscape() {
    if !cancelActiveOperation() { session.onEscape?() }
  }
  override func scrollWheel(with event: NSEvent) {
    if event.modifierFlags.contains(.command) {
      let scrollUp = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
      let factor = exp((Preferences[.invertZoomScrollDirection] ? -1.0 : 1.0) * scrollUp * 0.01)
      session.setExplicitZoom(session.currentZoom * factor, anchor: convert(event.locationInWindow, from: nil))
    } else {
      let deltaY = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 20
      let deltaX = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 20
      session.pan = CGSize(width: session.pan.width + deltaX, height: session.pan.height + deltaY)
    }
    needsDisplay = true
  }
  override func magnify(with event: NSEvent) {
    session.setExplicitZoom(session.currentZoom * (1 + event.magnification), anchor: convert(event.locationInWindow, from: nil)); needsDisplay = true
  }
  override func updateTrackingAreas() {
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited], owner: self)
    tracking = area; addTrackingArea(area); super.updateTrackingAreas()
  }
  override func resetCursorRects() {
    super.resetCursorRects()
    if spaceHeld || session.isSpaceHeld {
      addCursorRect(bounds, cursor: panStart != nil ? .closedHand : .openHand)
      return
    }
    if isManipulatingShapeNode {
      addCursorRect(bounds, cursor: Self.shapeNodeCursor)
      return
    }
    if movingID != nil {
      addCursorRect(bounds, cursor: .closedHand)
      return
    }
    addCursorRect(bounds, cursor: Self.cursor(for: session.tool))
    for rect in shapeNodeCursorRects {
      addCursorRect(rect, cursor: Self.shapeNodeCursor)
    }
    for rect in rotationCursorRects {
      addCursorRect(rect, cursor: Self.cornerRotationCursor)
    }
  }
  override func mouseMoved(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    guard bounds.contains(local) else {
      let hadOverlay = session.tool == .eyedropper && pointer != nil
      if pointer != nil || session.hoveredHex?.isEmpty == false {
        pointer = nil
        session.hoveredHex = ""
        session.currentMouseCanvasPoint = nil
        if hadOverlay { needsDisplay = true }
      }
      return
    }
    pointer = local
    session.currentMouseCanvasPoint = canvasPoint(local)
    var requiresRedraw = false
    if session.tool == .ruler, let start = rulerPreview?.points.first, !spaceHeld, !session.isSpaceHeld {
      rulerPreview?.points[1] = rulerDrawingPoint(canvasPoint(local), from: start, modifiers: event.modifierFlags)
      requiresRedraw = true
    } else if session.tool == .ruler, rulerPreview == nil, !spaceHeld, !session.isSpaceHeld {
      let raw = canvasPoint(local)
      if event.modifierFlags.contains(.option) {
        if !alignmentGuides.isEmpty { alignmentGuides = []; requiresRedraw = true }
      } else {
        let snap = session.snapRulerPoint(raw, scale: scale)
        if alignmentGuides != snap.guides {
          alignmentGuides = snap.guides
          requiresRedraw = true
        }
      }
    }
    if session.tool == .eyedropper {
      session.hoveredHex = sampledHex(at: local) ?? ""
      requiresRedraw = true
    }
    if spaceHeld || session.isSpaceHeld {
      (panStart != nil ? NSCursor.closedHand : NSCursor.openHand).set()
    } else if isManipulatingShapeNode {
      Self.shapeNodeCursor.set()
    } else if movingID != nil {
      NSCursor.closedHand.set()
    } else {
      idleCursor(at: local, modifiers: event.modifierFlags).set()
    }
    if requiresRedraw {
      needsDisplay = true
    }
  }
  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseExited(with event: NSEvent) {
    let hadOverlay = (session.tool == .eyedropper && pointer != nil) || !alignmentGuides.isEmpty
    pointer = nil
    session.hoveredHex = ""
    session.currentMouseCanvasPoint = nil
    alignmentGuides = []
    if hadOverlay { needsDisplay = true }
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    commitText()
    let point = imagePoint(event)
    if let mark = editableArrow, let index = arrowNode(at: point, in: mark) {
      let menu = NSMenu()
      menu.autoenablesItems = false
      let item = NSMenuItem(title: NSLocalizedString("Delete node", comment: ""), action: #selector(handleDeleteArrowNode(_:)), keyEquivalent: "")
      item.target = self; item.representedObject = index
      item.isEnabled = index > 0 && index < mark.points.count - 1
      menu.addItem(item)
      return menu
    }
    if let layer = session.imageLayers.last(where: { (session.imageLayers.count > 1 || $0.id != session.primaryID) && $0.displayBounds.contains(point) }) {
      session.selectedImageIDs = [layer.id]
      session.selectedIDs = []
      session.selectedID = nil
      needsDisplay = true
    }

    let menu = NSMenu()
    if !session.selectedImageIDs.isEmpty {
      let deleteItem = NSMenuItem(title: NSLocalizedString("Delete", comment: ""), action: #selector(handleDeleteSelection), keyEquivalent: "\u{08}")
      deleteItem.target = self
      menu.addItem(deleteItem)
      menu.addItem(NSMenuItem.separator())
    }

    let fillItem = NSMenuItem(title: NSLocalizedString("Fill canvas", comment: ""), action: #selector(handleFillCanvas), keyEquivalent: "")
    fillItem.target = self
    menu.addItem(fillItem)

    let fitItem = NSMenuItem(title: NSLocalizedString("Fit canvas to image", comment: ""), action: #selector(handleFitCanvasToImage), keyEquivalent: "")
    fitItem.target = self
    menu.addItem(fitItem)

    return menu
  }

  @objc private func handleDeleteSelection() {
    session.requestDeleteSelection()
    needsDisplay = true
  }

  @objc private func handleDeleteArrowNode(_ sender: NSMenuItem) {
    guard let mark = editableArrow, let index = sender.representedObject as? Int else { return }
    session.deleteArrowNode(id: mark.id, index: index)
    needsDisplay = true
  }

  @objc private func handleFillCanvas() {
    session.fillCanvas(aspectFill: true)
    needsDisplay = true
  }

  @objc private func handleFitCanvasToImage() {
    session.fitCanvasToImage()
    needsDisplay = true
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let board = sender.draggingPasteboard
    do {
      let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
      if urls.count > 1 { session.message = NSLocalizedString("Add one image at a time.", comment: ""); return false }
      let data: Data
      if let url = urls.first {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        data = try Data(contentsOf: url)
      } else if let imageData = board.data(forType: .png) ?? board.data(forType: .tiff) { data = imageData }
      else { return false }
      try session.append(AnnotationEditorCoordinator.decode(data)); return true
    } catch { session.message = error.localizedDescription; return false }
  }
  func cancelDraft() {
    let restoreCursor = isManipulatingShapeNode || rotationCenter != nil
    cancelMarkMovePress()
    lastDrawnShapeID = nil
    session.lastDrawnShapeID = nil
    session.cancelImageEffectAdjustment(); movingRegionBounds = nil
    alignmentGuides = []
    rulerPreview = nil; rulerEndpointDrag = nil
    arrowNodeDrag = nil
    draft = nil; dragStart = nil; movingID = nil; tailID = nil; tailPoint = nil; moveDelta = .zero; selectionStart = nil; pendingImageSelectionStart = nil; panStart = nil
    draftBaseCache = nil
    if restoreCursor { Self.cursor(for: session.tool).set(); window?.invalidateCursorRects(for: self) }
    rotationCenter = nil; rotationPointer = nil; rotationDelta = 0; rotationAccumulated = 0
    resizeHandle = nil; resizeBounds = nil; resizePoint = nil; resizingRegion = false; resizePointerOffset = .zero
    optionClickPoint = nil; shiftToggleHit = nil; duplicationIDs = nil; isDuplicating = false
    if session.tool == .crop { session.tool = .select }
    let field = textField
    editorWrapWidth = nil; editingBubbleTemplate = nil; editingBubbleContentWidth = nil
    textField = nil; textOrigin = nil; editingTextID = nil; editingStepID = nil; editingRulerID = nil; session.isEditingAnnotation = false
    // Removing an active field synchronously ends editing. Detach its commit callback first.
    field?.delegate = nil
    field?.removeFromSuperview()
    needsDisplay = true
  }

  private func drawResizeNodes(at points: [CGPoint], in context: CGContext) {
    guard !points.isEmpty else { return }
    let half = 4.25 / scale, cornerRadius = 2.5 / scale
    let path = CGMutablePath()
    for point in points {
      let rect = CGRect(x: point.x - half, y: point.y - half, width: half * 2, height: half * 2)
      path.addRoundedRect(in: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius)
    }
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -1 / scale), blur: 2.5 / scale,
                      color: NSColor.black.withAlphaComponent(0.22).cgColor)
    context.setFillColor(NSColor.white.cgColor)
    context.addPath(path)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.setStrokeColor(NSColor(white: 0.8, alpha: 1).cgColor)
    context.setLineWidth(1 / scale)
    context.addPath(path)
    context.strokePath()
    context.restoreGState()
  }

  private func drawTailNode(at point: CGPoint, in context: CGContext) {
    let radius = 5 / scale
    context.saveGState()
    context.setFillColor(NSColor.white.cgColor)
    context.setStrokeColor(NSColor(white: 0.8, alpha: 1).cgColor)
    context.setLineWidth(1.5 / scale)
    context.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
    context.drawPath(using: .fillStroke)
    context.restoreGState()
  }

  private var presentedDraft: AnnotationMark? {
    guard var draft, draft.tool == .spotlight else { return draft }
    let percent = session.newSpotlightMagnification
    draft.spotlightMagnificationPercent = percent == 0 ? nil : percent
    return draft
  }

  private func drawSpotlightMagnification(for mark: AnnotationMark) {
    let text = Double(mark.spotlightMagnificationPercent ?? 0).formatted(.percent.scale(1)) as NSString
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
      .foregroundColor: NSColor.labelColor
    ]
    let size = text.size(withAttributes: attributes)
    let opening = mark.selectionOutline?.boundingBoxOfPath ?? mark.hitBounds
    let frame = CGRect(origin: viewPoint(opening.origin),
                       size: CGSize(width: opening.width * scale, height: opening.height * scale))
    let visible = frame.intersection(bounds)
    guard !visible.isEmpty else { return }
    let width = size.width + 14, height = size.height + 8
    let x = max(bounds.minX + 4, min(visible.midX - width / 2, bounds.maxX - width - 4))
    let above = frame.minY - height - 8
    let y = above >= bounds.minY + 4 ? above : max(bounds.minY + 4, min(frame.maxY + 8, bounds.maxY - height - 4))
    let badge = CGRect(x: x, y: y, width: width, height: height)
    NSColor.windowBackgroundColor.setFill()
    NSColor.separatorColor.setStroke()
    let background = NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6)
    background.lineWidth = 1
    background.fill()
    background.stroke()
    text.draw(at: CGPoint(x: x + 7, y: y + 4), withAttributes: attributes)
  }

  private func checkerboardRects(for visibleCanvas: CGRect, checkerSize: CGFloat) -> [CGRect] {
    if let cached = checkerboardRectsCache, cached.rect == visibleCanvas {
      return cached.rects
    }
    let rows = Int(floor(visibleCanvas.minY / checkerSize))..<Int(ceil(visibleCanvas.maxY / checkerSize))
    let columns = Int(floor(visibleCanvas.minX / checkerSize))..<Int(ceil(visibleCanvas.maxX / checkerSize))
    var rects: [CGRect] = []
    rects.reserveCapacity((rows.count * columns.count + 1) / 2)
    for row in rows {
      let y = CGFloat(row) * checkerSize
      let startCol = columns.lowerBound + ((columns.lowerBound + row).isMultiple(of: 2) ? 0 : 1)
      for column in stride(from: startCol, to: columns.upperBound, by: 2) {
        rects.append(CGRect(x: CGFloat(column) * checkerSize, y: y, width: checkerSize, height: checkerSize))
      }
    }
    if visibleCanvas == bounds {
      checkerboardRectsCache = (visibleCanvas, rects)
    }
    return rects
  }

  private func cachedDraftBaseImage(for document: AnnotationDocument, images: [UUID: CGImage]) -> CGImage? {
    let backingScale = window?.backingScaleFactor ?? session.backingScaleFactor
    let pixelWidth = Int(ceil(imageRect.width * backingScale))
    let pixelHeight = Int(ceil(imageRect.height * backingScale))
    guard pixelWidth >= 1, pixelHeight >= 1, pixelWidth <= 4096, pixelHeight <= 4096 else { return nil }
    let sourceID = ObjectIdentifier(session.image)
    if let cache = draftBaseCache,
       cache.document == document,
       cache.sourceID == sourceID,
       cache.pixelWidth == pixelWidth,
       cache.pixelHeight == pixelHeight,
       cache.hiddenLabelID == editingRulerID {
      return cache.image
    }
    guard let bitmap = CGContext.makeSRGB(width: pixelWidth, height: pixelHeight) else { return nil }
    bitmap.translateBy(x: 0, y: CGFloat(pixelHeight))
    bitmap.scaleBy(x: CGFloat(pixelWidth) / geometry.size.width, y: -CGFloat(pixelHeight) / geometry.size.height)
    do {
      try renderer.drawOutput(image: session.image, document: document, in: bitmap, images: images,
                              hiddenMeasurementLabelID: editingRulerID)
    } catch {
      return nil
    }
    guard let rendered = bitmap.makeImage() else { return nil }
    draftBaseCache = DraftBaseCache(
      document: document,
      sourceID: sourceID,
      pixelWidth: pixelWidth,
      pixelHeight: pixelHeight,
      hiddenLabelID: editingRulerID,
      image: rendered
    )
    return rendered
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    context.saveGState()
    defer { context.restoreGState() }
    let visibleCanvas = bounds.intersection(dirtyRect)
    context.clip(to: visibleCanvas)
    if !visibleCanvas.isEmpty {
      let checkerSize: CGFloat = 12 * 0.7
      if Preferences[.translucentPanelBackground] {
        // Keep the area around the image transparent so the panel's glass background shines through;
        // only draw the transparency checkerboard behind the image bounds itself.
        let imageBackground = imageRect.intersection(visibleCanvas)
        if !imageBackground.isEmpty {
          context.saveGState()
          let cornerRadius = session.document.resolvedImageCornerRadius(for: session.document.geometry(for: session.bounds.size).contentRect.size) * scale
          if cornerRadius > 0 && session.document.padding == 0 && !session.document.shadow {
            context.addPath(CGPath(roundedRect: imageRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            context.clip()
          } else {
            context.clip(to: imageBackground)
          }
          NSColor.textBackgroundColor.withAlphaComponent(0.35).setFill()
          context.fill(imageBackground)
          NSColor.labelColor.withAlphaComponent(0.10).setFill()
          context.fill(checkerboardRects(for: imageBackground, checkerSize: checkerSize))
          context.restoreGState()
        }
      } else {
        context.saveGState()
        context.clip(to: visibleCanvas)
        NSColor.textBackgroundColor.setFill()
        context.fill(visibleCanvas)
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        context.fill(checkerboardRects(for: visibleCanvas, checkerSize: checkerSize))
        context.restoreGState()
      }
    }
    context.saveGState()
    context.translateBy(x: imageRect.minX, y: imageRect.minY)
    context.scaleBy(x: scale, y: scale)
    var document = session.renderingDocument
    var images = session.sourceImages
    if isDuplicating, let ids = duplicationIDs {
      document = session.duplicatedSelectionDocument(by: moveDelta, identifiers: ids)
      images = session.duplicatedImageSources(identifiers: ids)
    } else if movingID != nil { document = session.movingSelectionDocument(by: moveDelta) }
    if let handle = resizeHandle, let rect = resizeBounds, let point = resizePoint, !resizingRegion {
      document = session.resizedSelectionDocument(from: rect, handle: handle, to: point)
    }
    if rotationCenter != nil { document = session.transformedSelectionDocument(rotation: rotationDelta) }
    if let id = tailID, let point = tailPoint { document = session.tailDocument(for: id, to: point) }
    if let drag = rulerEndpointDrag { document = session.measurementEndpointDocument(id: drag.id, index: drag.index, to: drag.point) }
    if let drag = arrowNodeDrag { document = session.arrowNodeDocument(id: drag.id, index: drag.index, to: drag.point) }
    if let region = selectionRegionPreview { document = session.regionPreviewDocument(for: region) }
    if var review = session.privacyReview, review.kind != .sensitiveText {
      if let region = selectionRegionPreview, let index = review.candidates.firstIndex(where: { $0.id == review.activeID }) {
        review.candidates[index].rect = region
      }
      document.marks += session.privacyMarks(for: review)
    }
    if let id = editingTextID { document.marks.removeAll { $0.id == id } }
    if session.tool == .ruler, let rulerPreview { document.marks.append(rulerPreview) }
    let draft = presentedDraft
    let canUseDraftBaseCache: Bool
    if let draft,
       ![.blur, .pixelate, .erase, .crop, .ocr, .capture, .spotlight].contains(draft.tool),
       draft.resolvedMagnification == nil,
       !document.border,
       !document.marks.contains(where: { $0.solidRedaction == true || $0.resolvedMagnification != nil }) {
      canUseDraftBaseCache = true
    } else {
      canUseDraftBaseCache = false
      if draft == nil { draftBaseCache = nil }
    }
    if canUseDraftBaseCache, let draft {
      let baseDocument = renderer.prepareRepairPreview(image: session.image, document: document, revision: session.revision) { [weak self] in
        self?.needsDisplay = true
      }
      if let cachedBase = cachedDraftBaseImage(for: baseDocument, images: images) {
        renderer.drawCachedOutput(cachedBase, size: geometry.size, in: context)
        do { try renderer.drawDraftMark(draft, image: session.image, document: baseDocument, images: images, in: context) }
        catch { session.message = error.localizedDescription }
      } else {
        var fullDocument = baseDocument
        fullDocument.marks.append(draft)
        do { try renderer.drawOutput(image: session.image, document: fullDocument, in: context, images: images, hiddenMeasurementLabelID: editingRulerID) }
        catch { session.message = error.localizedDescription }
      }
    } else {
      if let draft, ![.blur, .pixelate, .erase, .crop, .ocr, .capture].contains(draft.tool) { document.marks.append(draft) }
      document = renderer.prepareRepairPreview(image: session.image, document: document, revision: session.revision) { [weak self] in
        self?.needsDisplay = true
      }
      do { try renderer.drawOutput(image: session.image, document: document, in: context, images: images, hiddenMeasurementLabelID: editingRulerID) }
      catch { session.message = error.localizedDescription }
    }
    context.translateBy(x: geometry.inset - geometry.crop.minX, y: geometry.inset - geometry.crop.minY)
    let overflow: [AnnotationMark]
    if let mark = draft ?? rulerPreview { overflow = [mark] }
    else if let tailID { overflow = document.marks.filter { $0.id == tailID && $0.isTextBubble } }
    else if movingID != nil, session.selectedImageIDs.isEmpty {
      let ids = isDuplicating ? Set(duplicationIDs?.values ?? [:].values) : session.selectedMarkIDs
      overflow = document.marks.filter { ids.contains($0.id) }
    } else { overflow = [] }
    if !overflow.isEmpty, overflow.allSatisfy({ $0.tool.extendsCanvas && $0.solidRedaction != true }),
       let expanded = try? session.expandedDrawingBounds(for: overflow), expanded != session.bounds {
      try? renderer.drawCanvasOverflow(overflow, image: session.image, expanded: expanded, fills: session.drawingExtensionFills(to: expanded),
                                       background: document.background, in: context)
    }
    if !alignmentGuides.isEmpty {
      context.saveGState()
      context.setStrokeColor(FirrTheme.nativeAccent.cgColor)
      context.setLineWidth(1 / scale)
      for guide in alignmentGuides {
        context.move(to: guide.start); context.addLine(to: guide.end)
      }
      context.strokePath()
      context.restoreGState()
    }
    if let review = session.privacyReview, review.kind != .sensitiveText || session.tool == .select {
      context.saveGState()
      context.clip(to: geometry.crop)
      for (index, candidate) in review.candidates.enumerated() {
        let rect = candidate.id == review.activeID ? (selectionRegionPreview ?? candidate.rect) : candidate.rect
        if review.kind == .sensitiveText {
          context.setFillColor(NSColor.systemOrange.withAlphaComponent(candidate.isIncluded ? 0.3 : 0).cgColor)
          context.fill(rect)
          context.setStrokeColor(NSColor.systemOrange.withAlphaComponent(candidate.isIncluded ? 1 : 0.45).cgColor)
          context.setLineWidth(1 / scale)
          context.setLineDash(phase: 0, lengths: candidate.isIncluded ? [] : [3 / scale, 3 / scale])
          context.stroke(rect)
          continue
        }
        let color: NSColor = candidate.isIncluded ? .systemBlue : .systemOrange
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(2 / scale)
        context.setLineDash(phase: 0, lengths: candidate.isIncluded ? [] : [5 / scale, 3 / scale])
        context.stroke(rect)
        let label = "\(index + 1)"
        (label as NSString).draw(at: rect.origin, withAttributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 13 / scale, weight: .bold),
          .foregroundColor: color, .backgroundColor: NSColor.windowBackgroundColor
        ])
      }
      context.restoreGState()
    }
    if let bubble = currentEditingBubble(includePlaceholder: true) {
      if let expanded = try? session.expandedDrawingBounds(for: [bubble]), expanded != session.bounds {
        AnnotationRenderer.drawCanvasExtensionFills(session.drawingExtensionFills(to: expanded), background: document.background, in: context)
      }
      let body = editingBubbleBodyRect(for: bubble)
      renderer.drawTextBubble(bubble, in: context, bodyRect: body)
      let text = (textField?.currentEditor() as? NSTextView)?.string ?? textField?.stringValue ?? ""
      if text.isEmpty { renderer.drawBubbleText(bubble, in: context, color: bubblePlaceholderColor(for: bubble)) }
      drawResizeNodes(at: editingBubbleSideNodes(in: body), in: context)
      if let tip = bubble.points.dropFirst().first { drawTailNode(at: tip, in: context) }
    } else if let tip = editingStepTailTip {
      drawTailNode(at: tip, in: context)
    }
    let selectionBounds = presentedSelectionBounds(in: document)
    if session.tool == .select, session.selectionRegion != nil,
       canManipulateSelection, session.privacyReview == nil,
       let selectionBounds, !selectionBounds.isEmpty {
      context.saveGState()
      let canvasBounds = CGRect(origin: canvasPoint(bounds.origin),
        size: CGSize(width: bounds.width / scale, height: bounds.height / scale))
      let shade = CGMutablePath()
      shade.addRect(canvasBounds)
      let clearRegion = selectionBounds.intersection(canvasBounds)
      if !clearRegion.isEmpty { shade.addRect(clearRegion) }
      context.addPath(shade)
      context.setFillColor(NSColor.black.withAlphaComponent(0.10).cgColor)
      context.fillPath(using: .evenOdd)
      context.restoreGState()
    }
    if let draft, [.blur, .pixelate, .erase, .crop, .ocr, .capture].contains(draft.tool) {
      context.saveGState()
      context.setStrokeColor(NSColor.labelColor.cgColor)
      context.setLineWidth(1 / scale); context.setLineDash(phase: 0, lengths: [5 / scale, 3 / scale])
      context.stroke(draft.rect)
      context.restoreGState()
    }
    if canManipulateSelection, editableArrow == nil, let rect = selectionBounds {
      if session.selectionRegion != nil || session.editableImageEffect != nil
         || resizingRegion
         || !session.selectedImageIDs.isEmpty
         || session.selectedMarks.contains(where: { $0.solidRedaction == true }) {
        context.saveGState()
        context.setStrokeColor(FirrTheme.nativeAccent.withAlphaComponent(0.5).cgColor)
        context.setLineWidth(1.0 / scale)
        context.setLineDash(phase: 0, lengths: [5 / scale, 3 / scale])
        if !session.selectedImageIDs.isEmpty, session.selectedMarks.isEmpty,
           let layer = (document.layers.isEmpty ? session.imageLayers : document.layers).first(where: { session.selectedImageIDs.contains($0.id) }) {
          let center = CGPoint(x: layer.frame.midX, y: layer.frame.midY)
          context.translateBy(x: center.x, y: center.y)
          context.rotate(by: CGFloat(layer.rotation * .pi / 180))
          context.stroke(CGRect(x: -layer.frame.width / 2, y: -layer.frame.height / 2,
                                width: layer.frame.width, height: layer.frame.height))
        } else {
          context.stroke(rect)
        }
        context.restoreGState()
      }

      let handles = session.activeResizeHandles(for: rect)
      let handlePoints: [CGPoint]
      if session.selectionRegion == nil, session.selectedImageIDs.isEmpty, session.selectedMarks.count == 1,
         let selected = session.selectedMarks.first, selected.tool == .ruler,
         let mark = document.marks.first(where: { $0.id == selected.id }) {
        handlePoints = mark.points
      } else {
        handlePoints = handles.map {
          resizingRegion ? $0.position(in: rect) : session.selectionHandlePosition($0, in: rect, document: document)
        }
      }

      drawResizeNodes(at: handlePoints, in: context)
    }
    if let selected = editableArrow, let mark = document.marks.first(where: { $0.id == selected.id }) {
      context.saveGState()
      context.setLineDash(phase: 0, lengths: [])
      context.setFillColor(NSColor.white.cgColor)
      context.setStrokeColor(NSColor(white: 0.8, alpha: 1).cgColor)
      context.setLineWidth(1.5 / scale)
      for point in mark.arrowEditingMark.points {
        context.addEllipse(in: CGRect(x: point.x - 5 / scale, y: point.y - 5 / scale, width: 10 / scale, height: 10 / scale))
        context.drawPath(using: .fillStroke)
      }
      context.restoreGState()
    }
    if canManipulateSelection, session.selectedImageIDs.isEmpty, session.selectedMarks.count == 1,
       let selected = session.selectedMarks.first,
       let mark = document.marks.first(where: { $0.id == selected.id }) {
      if let tip = mark.editableTailTip { drawTailNode(at: tip, in: context) }
    }
    context.restoreGState()
    if let id = session.spotlightMagnificationFeedbackID,
       session.editableSpotlight(for: session.tool)?.id == id,
       let mark = document.marks.first(where: { $0.id == id }) {
      drawSpotlightMagnification(for: mark)
    }
    if let pointer = rotationPointer {
      (String(format: "%+.0f°", rotationDelta) as NSString).draw(at: CGPoint(x: min(bounds.maxX - 54, pointer.x + 14), y: max(0, pointer.y - 24)),
        withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                         .foregroundColor: NSColor.labelColor, .backgroundColor: NSColor.windowBackgroundColor])
    }
    if session.tool == .eyedropper, let pointer {
      let point = canvasPoint(pointer)
      if let (source, pixel) = session.samplingSource(at: point) {
        let sampledText = session.hoveredHex.map { $0.isEmpty ? "—" : $0 }
        ColorSampling.drawLoupe(image: source, point: pixel,
          at: CGPoint(x: max(0, min(bounds.maxX - 144, pointer.x + 20)), y: max(0, min(bounds.maxY - 180, pointer.y + 20))),
          context: context, sampledText: sampledText)
      }
    }
  }
}
