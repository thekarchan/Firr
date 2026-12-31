import AppKit
import Observation

@MainActor final class AnnotationEffectDefaults {
  enum Kind: CaseIterable { case blur, erase, blurText, eraseText, pixelate }
  private let persistent: Bool
  private var values: [Kind: CGFloat] = [:]
  init(persistent: Bool = !AppEnvironment.current.isRunningUnitTests) { self.persistent = persistent }
  static func kind(_ tool: AnnotationTool, textOnly: Bool = false) -> Kind {
    switch tool {
    case .erase: textOnly ? .eraseText : .erase
    case .pixelate: .pixelate
    default: textOnly ? .blurText : .blur
    }
  }
  static func key(_ kind: Kind) -> Preferences.Key<Double> {
    switch kind {
    case .blur: Preferences.Keys.annotationBlurIntensity
    case .erase: Preferences.Keys.annotationEraseIntensity
    case .blurText: Preferences.Keys.annotationBlurTextIntensity
    case .eraseText: Preferences.Keys.annotationEraseTextIntensity
    case .pixelate: Preferences.Keys.annotationPixelateIntensity
    }
  }
  func value(_ kind: Kind) -> CGFloat {
    let raw = persistent ? CGFloat(Preferences[Self.key(kind)]) : (values[kind] ?? 10)
    return raw.isFinite ? min(40, max(2, raw)) : 10
  }
  func set(_ value: CGFloat, for kind: Kind) {
    values[kind] = value
    if persistent { Preferences[Self.key(kind)] = Double(value) }
  }
}

/// Persists explicit per-tool drawing defaults across canvases and app restarts.
@MainActor final class AnnotationToolStyleDefaults {
  private let persistent: Bool
  private var colors: [AnnotationTool: AnnotationColor] = [:]
  private var shapeFills: [AnnotationTool: AnnotationColor] = [:]
  private var strokeWidths: [AnnotationTool: CGFloat] = [:]
  private var storedFontSize: CGFloat = AnnotationScaleMetrics.baseFontSize
  private var storedSpotlightShape: AnnotationSpotlightShape = .rectangle
  private var storedArrowStyle: AnnotationArrowStyle = .line
  private var storedImageCornerStyle: CaptureCornerStyle = .rounded
  private var storedShapeTool: AnnotationTool = .rectangle

  init(persistent: Bool = !AppEnvironment.current.isRunningUnitTests) { self.persistent = persistent }

  func toolColors() -> [AnnotationTool: AnnotationColor] {
    guard persistent else { return colors }
    return Self.decodeToolMap(Preferences[.annotationToolColors], allow: { $0 != .select }) {
      $0.isValid && $0.isRainbow != true ? $0 : nil
    }
  }

  func shapeFillColors() -> [AnnotationTool: AnnotationColor] {
    guard persistent else { return shapeFills }
    return Self.decodeToolMap(Preferences[.annotationShapeFillColors], allow: \.isShape) {
      $0.isValid ? $0 : nil
    }
  }

  func toolStrokeWidths() -> [AnnotationTool: CGFloat] {
    guard persistent else { return strokeWidths }
    return Self.decodeToolMap(Preferences[.annotationToolStrokeWidths], allow: { $0 != .select && ![.blur, .pixelate, .erase].contains($0) }) { rawValue -> CGFloat? in
      guard rawValue.isFinite else { return nil }
      return CGFloat(rawValue)
    }.reduce(into: [:]) { result, entry in
      let minWidth: CGFloat = entry.key.isShape ? 0 : 1
      result[entry.key] = min(40, max(minWidth, entry.value))
    }
  }

  var fontSize: CGFloat {
    guard persistent else { return storedFontSize }
    let raw = CGFloat(Preferences[.annotationFontSize])
    return raw.isFinite ? min(144, max(8, raw)) : AnnotationScaleMetrics.baseFontSize
  }

  var spotlightShape: AnnotationSpotlightShape {
    persistent ? Preferences[.annotationSpotlightShape] : storedSpotlightShape
  }

  var arrowStyle: AnnotationArrowStyle {
    persistent ? Preferences[.annotationArrowStyle] : storedArrowStyle
  }

  var imageCornerStyle: CaptureCornerStyle {
    persistent ? Preferences[.captureCornerStyle] : storedImageCornerStyle
  }

  var shapeTool: AnnotationTool {
    guard persistent else { return storedShapeTool }
    return AnnotationTool(rawValue: Preferences[.annotationShapeTool]).flatMap { $0.isShape ? $0 : nil } ?? .rectangle
  }

  private func updateToolPreference<Value: Preferences.Serializable>(
    _ key: Preferences.Key<[String: Value]>,
    tool: AnnotationTool,
    value: Value?
  ) {
    guard persistent else { return }
    var stored = Preferences[key]
    if let value { stored[tool.rawValue] = value }
    else { stored.removeValue(forKey: tool.rawValue) }
    Preferences[key] = stored
  }

  func setColor(_ color: AnnotationColor, for tool: AnnotationTool) {
    guard tool != .select, color.isValid, color.isRainbow != true else { return }
    colors[tool] = color
    updateToolPreference(.annotationToolColors, tool: tool, value: color)
  }

  func setShapeFill(_ color: AnnotationColor?, for tool: AnnotationTool) {
    guard tool.isShape, color?.isValid ?? true else { return }
    shapeFills[tool] = color
    updateToolPreference(.annotationShapeFillColors, tool: tool, value: color)
  }

  func setStrokeWidth(_ width: CGFloat, for tool: AnnotationTool) {
    guard tool != .select, ![.blur, .pixelate, .erase].contains(tool), width.isFinite else { return }
    let minWidth: CGFloat = tool.isShape ? 0 : 1
    let clamped = min(40, max(minWidth, width))
    strokeWidths[tool] = clamped
    updateToolPreference(.annotationToolStrokeWidths, tool: tool, value: Double(clamped))
  }

  func setFontSize(_ size: CGFloat) {
    guard size.isFinite else { return }
    let clamped = min(144, max(8, size))
    storedFontSize = clamped
    guard persistent else { return }
    Preferences[.annotationFontSize] = Double(clamped)
  }

  func setSpotlightShape(_ shape: AnnotationSpotlightShape) {
    storedSpotlightShape = shape
    guard persistent else { return }
    Preferences[.annotationSpotlightShape] = shape
  }

  func setArrowStyle(_ style: AnnotationArrowStyle) {
    storedArrowStyle = style
    guard persistent else { return }
    Preferences[.annotationArrowStyle] = style
  }

  func setImageCornerStyle(_ style: CaptureCornerStyle) {
    storedImageCornerStyle = style
    guard persistent else { return }
    Preferences[.captureCornerStyle] = style
  }

  func setShapeTool(_ tool: AnnotationTool) {
    guard tool.isShape else { return }
    storedShapeTool = tool
    guard persistent else { return }
    Preferences[.annotationShapeTool] = tool.rawValue
  }

  private static func decodeToolMap<Raw, Value>(
    _ stored: [String: Raw],
    allow: (AnnotationTool) -> Bool,
    transform: (Raw) -> Value?
  ) -> [AnnotationTool: Value] {
    var resolved: [AnnotationTool: Value] = [:]
    for (rawKey, rawValue) in stored {
      guard let tool = AnnotationTool(rawValue: rawKey), allow(tool),
            let value = transform(rawValue) else { continue }
      resolved[tool] = value
    }
    return resolved
  }
}

@MainActor @Observable final class AnnotationSession {
  @ObservationIgnored private let effectDefaults: AnnotationEffectDefaults
  @ObservationIgnored private let styleDefaults: AnnotationToolStyleDefaults
  @ObservationIgnored private var preferredImageCornerRadius: CGFloat
  @ObservationIgnored private var lastStepTailAngle: Double?
  @ObservationIgnored private var canvasEdgeColors: [CanvasEdge: AnnotationColor] = [:]
  private(set) var image: CGImage {
    didSet {
      sensitivePreviewSnapshot = nil
      canvasEdgeColors.removeAll()
    }
  }
  let initialPrimaryID: UUID
  var primaryID: UUID {
    if let primaryLayerID = document.primaryLayerID {
      return primaryLayerID
    }
    if document.layers.contains(where: { $0.id == initialPrimaryID }) {
      return initialPrimaryID
    }
    return document.layers.first?.id ?? initialPrimaryID
  }
  private(set) var resources: [UUID: Data] = [:]
  private(set) var sourceImages: [UUID: CGImage] = [:]
  private(set) var timeline: [AnnotationDocument] = [AnnotationDocument()]
  private(set) var timelineIndex = 0
  static let undoLimit = 100
  private var timelineOffset = 0
  let undoManager = UndoManager()
  private(set) var document = AnnotationDocument()
  var marks: [AnnotationMark] { document.marks }
  private(set) var revision = 0 {
    didSet { sensitivePreviewSnapshot = nil }
  }
  var selectedID: UUID?
  var selectedIDs: Set<UUID> = []
  var selectedImageIDs: Set<UUID> = []
  var selectionRegion: CGRect? {
    didSet {
      if selectionRegion == nil, tool == .erase { tool = .select }
    }
  }
  // nil preserves the initial annotation-color fallback; an empty sample is unavailable.
  var isSavingToPhotos = false
  @ObservationIgnored var hoveredHex: String?
  var colorHexToCopy: String? {
    let hex = hoveredHex ?? color.hexString
    return hex.isEmpty ? nil : hex
  }
  var colorHexLabel: String { colorHexToCopy ?? "—" }
  var selectionIntensity: CGFloat = 10
  private var imageEffectAdjustmentID: UUID?
  private var imageEffectIntensityPreview: CGFloat?
  private(set) var newSpotlightMagnification = 0
  private var spotlightMagnificationAdjustment: (id: UUID, percent: Int)?
  private(set) var spotlightMagnificationFeedbackID: UUID?
  @ObservationIgnored private var spotlightMagnificationFeedbackTask: Task<Void, Never>?
  static let zoomRange: ClosedRange<CGFloat> = 0.1...8
  @ObservationIgnored private(set) var viewportSize = CGSize.zero
  @ObservationIgnored private(set) var backingScaleFactor: CGFloat = 1
  private(set) var zoom: CGFloat = 0
  var pan = CGSize.zero
  var isSpaceHeld: Bool = false
  @ObservationIgnored var currentMouseCanvasPoint: CGPoint?
  var isEditingAnnotation = false
  @ObservationIgnored var dismissedStylePanelEscapeTimestamp: TimeInterval?
  @ObservationIgnored var dismissStylePanel: (() -> Bool)?
  @ObservationIgnored var cancelCurrentOperation: (() -> Bool)?
  @ObservationIgnored var onToolChange: (() -> Void)?
  @ObservationIgnored var onEscape: (() -> Void)?
  @ObservationIgnored var onCopy: (() -> Void)?
  @ObservationIgnored var onPaste: (() -> Void)?
  @ObservationIgnored var onCopyAndPaste: (() -> Void)?
  @ObservationIgnored var onRecognize: ((CGRect?) -> Void)?
  @ObservationIgnored var onCancelRecognition: (() -> Void)?
  @ObservationIgnored var onAppendScreenshot: (() -> Void)?
  @ObservationIgnored var onChange: (() -> Void)?
  @ObservationIgnored private(set) var imageRepairTask: Task<Void, Never>?
  @ObservationIgnored private var imageRepairID: UUID?
  @ObservationIgnored private(set) var lastCompletedImageRepair: UUID?
  var pendingImageRepairIdentifier: UUID? { imageRepairID }
  var isRepairingImage = false
  var spotlightShape: AnnotationSpotlightShape = .rectangle {
    didSet {
      styleDefaults.setSpotlightShape(spotlightShape)
      if tool == .spotlight || tool == .select {
        for mark in selectedMarks where mark.tool == .spotlight && mark.spotlightShape != spotlightShape {
          setSpotlightShape(spotlightShape, for: mark.id)
        }
      }
    }
  }
  var arrowStyle: AnnotationArrowStyle = .line
  var imageCornerStyle: CaptureCornerStyle { document.imageCornerStyle }
  private(set) var shapeTool: AnnotationTool = .rectangle
  var lastDrawnShapeID: UUID?
  var tool: AnnotationTool = .select {
    didSet {
      if tool.isShape {
        shapeTool = tool
        styleDefaults.setShapeTool(tool)
      }
      if oldValue == .eyedropper, tool != .eyedropper { hoveredHex = nil }
      if tool != .select && !tool.isShapeOrDrawnTool {
        lastDrawnShapeID = nil
      }
      if tool != oldValue {
        cancelSpotlightMagnificationAdjustment()
        onToolChange?(); refreshSensitiveCountdown()
      }
    }
  }
  var toolColors: [AnnotationTool: AnnotationColor] = [:]
  var toolStrokeWidths: [AnnotationTool: CGFloat] = [:]
  private var shapeFillColors: [AnnotationTool: AnnotationColor] = [:]
  var currentTargetTool: AnnotationTool {
    if tool == .select, let selected = selectedMarks.first { return selected.tool }
    return tool
  }
  func color(for tool: AnnotationTool) -> AnnotationColor {
    if tool == .select {
      if let selected = selectedMarks.first { return toolColors[selected.tool] ?? selected.color }
      return toolColors[.select] ?? .red
    }
    if let selected = selectedMarks.first(where: { $0.tool == tool }) {
      return toolColors[tool] ?? selected.color
    }
    return toolColors[tool] ?? .red
  }
  var scaleMetrics: AnnotationScaleMetrics {
    let referenceSize: CGSize
    if let crop = document.crop, crop.width >= 1, crop.height >= 1 {
      referenceSize = crop.size
    } else if let primary = imageLayers.first(where: { $0.id == primaryID }),
              primary.frame.width >= 1, primary.frame.height >= 1 {
      referenceSize = primary.frame.size
    } else {
      referenceSize = bounds.size
    }
    return AnnotationScaleMetrics(imageSize: referenceSize)
  }
  func defaultStrokeWidth(for tool: AnnotationTool) -> CGFloat {
    scaleMetrics.defaultStrokeWidth(for: tool)
  }
  func strokeWidthRange(for tool: AnnotationTool) -> ClosedRange<CGFloat> {
    scaleMetrics.strokeWidthRange(for: tool)
  }
  var fontSizeRange: ClosedRange<CGFloat> {
    scaleMetrics.fontSizeRange
  }
  func strokeWidth(for tool: AnnotationTool) -> CGFloat {
    if tool == .select {
      if let selected = selectedMarks.first, ![.blur, .pixelate, .erase].contains(selected.tool) {
        return toolStrokeWidths[selected.tool] ?? selected.width
      }
      return toolStrokeWidths[.select] ?? defaultStrokeWidth(for: .select)
    }
    if let selected = selectedMarks.first(where: { $0.tool == tool }), ![.blur, .pixelate, .erase].contains(selected.tool) {
      return toolStrokeWidths[tool] ?? selected.width
    }
    return toolStrokeWidths[tool] ?? defaultStrokeWidth(for: tool)
  }
  func preferredShapeFill(for tool: AnnotationTool) -> AnnotationColor? { shapeFillColors[tool] }

  func selectedShapeFillTargets(for tool: AnnotationTool) -> [AnnotationMark] {
    selectedMarks.filter { $0.supportsShapeFill && (tool == .select || $0.tool == tool) }
  }
  var color: AnnotationColor {
    get { color(for: currentTargetTool) }
    set { applyToolColor(newValue, for: currentTargetTool) }
  }
  var fontSize: CGFloat = AnnotationScaleMetrics.baseFontSize
  var strokeWidth: CGFloat {
    get { strokeWidth(for: currentTargetTool) }
    set { applyToolStrokeWidth(newValue, for: currentTargetTool) }
  }
  var message = "" {
    didSet {
      if !message.isEmpty { messageNotificationID = UUID() }
    }
  }
  var messageNotificationID = UUID()
  var isRecognizing = false
  @ObservationIgnored var commitPendingText: (() -> Void)?
  @ObservationIgnored var insertNewlineInPendingText: (() -> Bool)?
  @ObservationIgnored private var textDetectionTask: Task<Void, Never>?
  @ObservationIgnored private var textDetectionID: UUID?
  @ObservationIgnored private var ocrObservation: Preferences.Observation?
  private(set) var textDetectionEnabled = Preferences[.ocrModuleEnabled]
  var isDetectingText = false
  var privacyReview: PrivacyRedactionReview?
  var isDetectingPrivacy = false
  var privacyDetectionKind: PrivacyRedactionKind?
  @ObservationIgnored var privacyDetectionTask: Task<Void, Never>?
  @ObservationIgnored var privacyDetectionID: UUID?
  var privacyHighlightRects: [CGRect] = []
  var privacyHighlightOpacity: Double = 0
  var privacyHighlightID = UUID()
  var privacyNotificationID = UUID()
  @ObservationIgnored var privacyHighlightTask: Task<Void, Never>?
  var sensitiveState: SensitiveRedactionState = .idle
  var sensitiveSecondsRemaining: Int?
  var sensitiveWindowActive = false
  @ObservationIgnored var sensitiveCountdownTask: Task<Void, Never>?
  @ObservationIgnored var sensitiveDeadline: ContinuousClock.Instant?
  @ObservationIgnored var sensitiveInteractionHeld = false
  // Canvas-owned geometry only; edits, source replacement, disabling OCR and
  // releasing this session discard it. Never retains recognized text or pixels.
  @ObservationIgnored var sensitivePreviewSnapshot: (revision: Int, crop: CGRect, detection: SensitiveTextDetection)?
  private var exportedDocument = AnnotationDocument()
  var hasUnsavedChanges: Bool { document != exportedDocument }
  var nextStepNumber: Int { (marks.filter { $0.tool == .step }.map(\.number).max() ?? 0) + 1 }
  var bounds: CGRect { CGRect(x: 0, y: 0, width: image.width, height: image.height) }
  var outputPixelSizeText: String {
    let size = document.geometry(for: bounds.size).size
    return "\(Int(size.width))×\(Int(size.height))px"
  }
  @discardableResult func copyDisplayedColor() -> Bool {
    guard let hex = colorHexToCopy else { return false }
    do {
      try ColorSampling.copy(hex)
      message = String(format: NSLocalizedString("Copied %@", comment: ""), hex)
      return true
    } catch { message = error.localizedDescription; return false }
  }

  init(
    image: CGImage,
    primaryID: UUID = UUID(),
    initialCornerRadius: CGFloat? = nil,
    effectDefaults: AnnotationEffectDefaults = AnnotationEffectDefaults(),
    styleDefaults: AnnotationToolStyleDefaults = AnnotationToolStyleDefaults()
  ) {
    self.effectDefaults = effectDefaults
    self.styleDefaults = styleDefaults
    let normalizedRadius = initialCornerRadius.flatMap { $0.isFinite && $0 > 0 ? min(64, $0) : nil }
    self.preferredImageCornerRadius = normalizedRadius ?? CaptureCornerStyle.pixelRadius(for: NSScreen.main?.backingScaleFactor ?? 2)
    self.toolColors = styleDefaults.toolColors()
    self.shapeFillColors = styleDefaults.shapeFillColors()
    let initialMetrics = AnnotationScaleMetrics(imageSize: CGSize(width: image.width, height: image.height))
    self.toolStrokeWidths = styleDefaults.toolStrokeWidths().reduce(into: [:]) { result, entry in
      result[entry.key] = initialMetrics.scaledStrokeWidth(from: entry.value, for: entry.key)
    }
    self.fontSize = initialMetrics.scaledFontSize(from: styleDefaults.fontSize)
    self.spotlightShape = styleDefaults.spotlightShape
    self.arrowStyle = styleDefaults.arrowStyle
    self.shapeTool = styleDefaults.shapeTool
    selectionIntensity = effectDefaults.value(.blur)
    self.image = image
    self.initialPrimaryID = primaryID
    sourceImages[primaryID] = image
    if let normalizedRadius {
      var initial = AnnotationDocument()
      initial.imageCornerRadius = normalizedRadius
      self.timeline = [initial]
      self.document = initial
      self.exportedDocument = initial
    }
    undoManager.groupsByEvent = false
    undoManager.levelsOfUndo = Self.undoLimit
    ocrObservation = Preferences.observe(.ocrModuleEnabled) { [weak self] change in
      self?.setOCRAvailability(change.newValue)
    }
  }
  func clamped(_ point: CGPoint) -> CGPoint {
    CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
  }
  func constrainedDrawingPoint(_ point: CGPoint, from start: CGPoint, tool: AnnotationTool,
                               allowsCanvasExpansion: Bool = false) -> CGPoint {
    let dx = point.x - start.x, dy = point.y - start.y
    var vector: CGSize
    if tool == .rectangle || tool == .circle || tool == .spotlight || tool == .crop || tool == .select {
      let edge = max(abs(dx), abs(dy))
      vector = CGSize(width: dx < 0 ? -edge : edge, height: dy < 0 ? -edge : edge)
    } else if tool == .arrow || tool == .line || tool == .freeDraw || tool == .highlighter || tool == .ruler {
      let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
      vector = CGSize(width: hypot(dx, dy) * cos(angle), height: hypot(dx, dy) * sin(angle))
    } else { return point }
    if allowsCanvasExpansion { return CGPoint(x: start.x + vector.width, y: start.y + vector.height) }
    var fraction: CGFloat = 1
    if vector.width > 0 { fraction = min(fraction, (bounds.maxX - start.x) / vector.width) }
    if vector.width < 0 { fraction = min(fraction, -start.x / vector.width) }
    if vector.height > 0 { fraction = min(fraction, (bounds.maxY - start.y) / vector.height) }
    if vector.height < 0 { fraction = min(fraction, -start.y / vector.height) }
    return CGPoint(x: start.x + vector.width * max(0, fraction), y: start.y + vector.height * max(0, fraction))
  }
  func add(_ mark: AnnotationMark) {
    guard ![.crop, .select, .ocr, .eyedropper, .capture].contains(mark.tool) else { return }
    guard !mark.points.isEmpty else { return }
    if mark.tool == .ruler, mark.points.count != 2 { return }
    if [.arrow, .line, .freeDraw, .rectangle, .circle, .blur, .pixelate, .erase, .highlighter, .spotlight].contains(mark.tool),
       mark.rect.width < 1 && mark.rect.height < 1 { return }
    if [.rectangle, .circle, .blur, .pixelate, .erase, .spotlight].contains(mark.tool), mark.rect.width < 1 || mark.rect.height < 1 { return }
    if mark.tool == .text && mark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
    var mark = mark
    if let point = mark.points.first { mark.imageID = imageLayers.last(where: { $0.frame.contains(point) })?.id }
    var updated = document
    updated.marks.append(mark)
    guard commitDrawing(updated, containing: [mark], name: NSLocalizedString(mark.tool.title, comment: "")) else { return }
    selectedID = mark.id
    selectedIDs = [mark.id]
    selectedImageIDs = []
    if mark.tool.isShapeOrDrawnTool {
      lastDrawnShapeID = mark.id
    }
  }
  func expandedDrawingBounds(for marks: [AnnotationMark]) throws -> CGRect {
    let drawn = marks.reduce(CGRect.null) { $0.union($1.drawingHitBounds) }
    return try expandedDrawingBounds(containing: drawn)
  }
  private func expandedDrawingBounds(containing drawn: CGRect) throws -> CGRect {
    guard !drawn.isNull, !drawn.isInfinite, drawn.minX.isFinite, drawn.minY.isFinite,
          drawn.width.isFinite, drawn.height.isFinite else { throw AnnotationRenderer.Failure.cannotRender }
    if bounds.contains(drawn) { return bounds }
    let expanded = bounds.union(drawn).integral
    try AnnotationRenderer.validateSize(expanded.size)
    return expanded
  }

  func drawingExtensionFills(to expanded: CGRect) -> [CanvasExtensionFill] {
    AnnotationDocument.extensionRegions(from: bounds, to: expanded).map { edge, rect in
      let color = canvasEdgeColors[edge] ?? ColorSampling.edgeBackgroundColor(image: image, edge: edge) ?? .white
      canvasEdgeColors[edge] = color
      return CanvasExtensionFill(rect: rect, color: color)
    }
  }
  @discardableResult
  private func commitDrawing(_ proposed: AnnotationDocument, containing marks: [AnnotationMark], name: String) -> Bool {
    guard !marks.isEmpty, marks.allSatisfy({ $0.tool.extendsCanvas && $0.solidRedaction != true }) else {
      replaceDocument(proposed, name: name)
      return true
    }
    var updated = proposed
    var expandedImage: CGImage?
    let previousGeometry = document.geometry(for: bounds.size)
    let previousScale = displayScale
    do {
      let drawn = marks.reduce(CGRect.null) { $0.union($1.drawingHitBounds) }
      let expanded = try expandedDrawingBounds(containing: drawn)
      if let crop = updated.crop, !crop.contains(drawn) {
        let retained = crop.union(drawn).integral.intersection(expanded)
        updated.crop = retained == expanded ? nil : retained
      }
      if expanded != bounds {
        let dx = -expanded.minX, dy = -expanded.minY
        updated.layers = imageLayers
        updated.canvasSize = expanded.size
        updated.extensionFills = (updated.extensionFills + drawingExtensionFills(to: expanded)).map {
          CanvasExtensionFill(rect: $0.rect.offsetBy(dx: dx, dy: dy), color: $0.color)
        }
        updated.crop = updated.crop?.offsetBy(dx: dx, dy: dy)
        if dx != 0 || dy != 0 {
          for index in updated.layers.indices {
            updated.layers[index].frame = updated.layers[index].frame.offsetBy(dx: dx, dy: dy)
          }
          for index in updated.marks.indices {
            updated.marks[index].mapGeometry { CGPoint(x: $0.x + dx, y: $0.y + dy) }
          }
        }
        expandedImage = try AnnotationRenderer.compose(layers: updated.layers, images: sourceImages,
                                                        size: expanded.size, extensionFills: updated.extensionFills,
                                                        background: updated.background,
                                                        cornerRadius: updated.imageCornerRadius ?? 0)
      }
      replaceDocument(updated, name: name, expandedImage: expandedImage)
      if expandedImage != nil || updated.crop != proposed.crop {
        let geometry = updated.geometry(for: expanded.size)
        let previousFits = previousGeometry.size.width * previousScale <= viewportSize.width &&
          previousGeometry.size.height * previousScale <= viewportSize.height
        let newFits = geometry.size.width * previousScale <= viewportSize.width &&
          geometry.size.height * previousScale <= viewportSize.height
        if zoom == 0 || (pan == .zero && previousFits && !newFits) {
          zoom = 0
          pan = .zero
        } else {
          // Compare the same source point in both coordinate systems, including the visible crop.
          let dx = geometry.crop.midX - previousGeometry.crop.midX + expanded.minX
          let dy = geometry.crop.midY - previousGeometry.crop.midY + expanded.minY
          pan.width += dx * previousScale
          pan.height += dy * previousScale
        }
      }
      return true
    } catch {
      message = error.localizedDescription
      return false
    }
  }
  func deleteSelection() {
    guard !isEditingAnnotation else { return }
    if selectedRegionEffect != nil {
      deleteSelectedImageEffect()
      return
    }
    if tool == .select, selectionRegion != nil, selectedRegionEffect == nil {
      deleteRegionContents()
      return
    }
    guard hasEditableSelection else { return }
    var updated = document
    let ids = selectedIDs.union([selectedID].compactMap { $0 })
    updated.marks.removeAll { ids.contains($0.id) || $0.imageID.map { selectedImageIDs.contains($0) } == true }
    if !selectedImageIDs.isEmpty {
      updated.layers = imageLayers.filter { !selectedImageIDs.contains($0.id) }
      if let currentPrimary = updated.primaryLayerID, selectedImageIDs.contains(currentPrimary) {
        updated.primaryLayerID = updated.layers.first?.id
      } else if updated.layers.first(where: { $0.id == primaryID }) == nil {
        updated.primaryLayerID = updated.layers.first?.id
      }
      updated.canvasSize = bounds.size
    }
    replaceDocument(updated, name: NSLocalizedString("Delete selection", comment: ""))
    selectedID = nil; selectedIDs = []; selectedImageIDs = []; selectionRegion = nil
  }
  func cancelImageRepair() {
    imageRepairTask?.cancel(); imageRepairTask = nil; imageRepairID = nil; isRepairingImage = false
  }
  private struct RegionDeletionOutput {
    var images: [UUID: CGImage] = [:]
    var resources: [UUID: Data] = [:]
    var replacements: [UUID: UUID] = [:]
    var keptLayers: [CanvasImageLayer] = []

    static func shouldDrop(_ layer: CanvasImageLayer, area: CGRect, layers: [CanvasImageLayer]) -> Bool {
      layers.count > 1 && area.contains(layer.displayBounds)
        && layers.contains(where: { !area.contains($0.displayBounds) })
    }

    mutating func appendRepaired(_ repaired: CGImage?, for layer: CanvasImageLayer) throws {
      guard let repaired else {
        keptLayers.append(layer)
        return
      }
      let replacement = UUID()
      resources[replacement] = try AnnotationRenderer.pngData(for: repaired)
      images[replacement] = repaired
      replacements[layer.id] = replacement
      keptLayers.append(CanvasImageLayer(id: replacement, frame: layer.frame, rotation: layer.rotation, contentMask: layer.contentMask))
    }
  }

  /// UI deletion prepares pixels without blocking AppKit; synchronous document
  /// operations remain available to importers and tests.
  func requestDeleteSelection() {
    guard !isEditingAnnotation else { return }
    guard tool == .select, let region = selectionRegion, selectedRegionEffect == nil else { deleteSelection(); return }
    cancelImageRepair()
    let area = region.standardized.integral.intersection(bounds)
    guard !area.isNull, area.width >= 1, area.height >= 1 else { return }
    var updated = document
    updated.layers = imageLayers; updated.canvasSize = bounds.size
    let sources = sourceImages, startingRevision = revision, id = UUID()
    imageRepairID = id; lastCompletedImageRepair = nil; isRepairingImage = true
    imageRepairTask = Task { [weak self] in
      do {
        let renderer = AnnotationRenderer()
        var output = RegionDeletionOutput()
        for layer in updated.layers {
          try Task.checkCancellation()
          if RegionDeletionOutput.shouldDrop(layer, area: area, layers: updated.layers) { continue }
          guard layer.displayBounds.intersects(area) else { output.keptLayers.append(layer); continue }
          guard let source = sources[layer.id] else { throw ImageAssetStore.Failure.invalidImage }
          let repaired = try await renderer.repairRegionAsync(area, in: source, layer: layer)
          try output.appendRepaired(repaired, for: layer)
        }
        updated.layers = output.keptLayers
        try Task.checkCancellation()
        guard let self, self.imageRepairID == id else { return }
        guard self.revision == startingRevision, self.selectionRegion == region, self.tool == .select else { self.cancelImageRepair(); return }
        self.commitRegionDeletion(area, updated: updated, images: output.images, resources: output.resources, replacements: output.replacements)
        self.lastCompletedImageRepair = id
        self.cancelImageRepair()
      } catch {
        guard let self, self.imageRepairID == id else { return }
        self.cancelImageRepair()
        if !(error is CancellationError), error as? ImageRepairEngine.Failure != .cancelled { self.message = error.localizedDescription }
      }
    }
  }
  private func deleteRegionContents() {
    guard let region = selectionRegion else { return }
    let area = region.standardized.integral.intersection(bounds)
    guard !area.isNull, area.width >= 1, area.height >= 1 else { return }
    var updated = document
    updated.layers = imageLayers
    updated.canvasSize = bounds.size
    let renderer = AnnotationRenderer()
    var output = RegionDeletionOutput()
    do {
      for layer in updated.layers {
        if RegionDeletionOutput.shouldDrop(layer, area: area, layers: updated.layers) { continue }
        guard layer.displayBounds.intersects(area) else { output.keptLayers.append(layer); continue }
        guard let source = sourceImages[layer.id] else { throw ImageAssetStore.Failure.invalidImage }
        let repaired = try renderer.repairRegion(area, in: source, layer: layer)
        try output.appendRepaired(repaired, for: layer)
      }
      updated.layers = output.keptLayers
    } catch { message = error.localizedDescription; return }
    commitRegionDeletion(area, updated: updated, images: output.images, resources: output.resources, replacements: output.replacements)
  }
  private func commitRegionDeletion(_ area: CGRect, updated input: AnnotationDocument, images newImages: [UUID: CGImage],
                                    resources newResources: [UUID: Data], replacements: [UUID: UUID]) {
    var updated = input
    let removedLayerIDs = Set(imageLayers.map(\.id)).subtracting(updated.layers.map(\.id))
    // Keep earlier resources for undo; publish nothing until every repair succeeds.
    for i in updated.marks.indices {
      if let old = updated.marks[i].imageID, let replacement = replacements[old] {
        updated.marks[i].imageID = replacement
      }
    }
    updated.marks.removeAll { mark in
      area.contains(mark.hitBounds) || (mark.imageID.map { removedLayerIDs.contains($0) } == true)
    }
    for i in updated.marks.indices where updated.marks[i].tool == .spotlight || updated.marks[i].hitBounds.intersects(area) {
      let mark = updated.marks[i]
      var mask = mark.contentMask ?? CanvasContentMask()
      mask.remove(area, from: mark.contentMaskFrame, rotation: mark.rotation, center: mark.rotationCenter)
      updated.marks[i].contentMask = mask
    }
    if let primaryReplacement = replacements[primaryID] {
      updated.primaryLayerID = primaryReplacement
    } else if !updated.layers.contains(where: { $0.id == primaryID }) {
      updated.primaryLayerID = updated.layers.first?.id
    } else if updated.primaryLayerID == nil {
      updated.primaryLayerID = primaryID
    }
    resources.merge(newResources) { _, new in new }
    sourceImages.merge(newImages) { _, new in new }
    replaceDocument(updated, name: NSLocalizedString("Delete selection", comment: ""))
    selectedID = nil; selectedIDs = []; selectedImageIDs = []; selectionRegion = nil
  }
  func move(_ id: UUID, by delta: CGSize) {
    selectedIDs = [id]; selectedImageIDs = []
    moveSelection(by: delta)
  }
  func moveSelection(by delta: CGSize) {
    guard delta != .zero else { return }
    let updated = movingSelectionDocument(by: delta)
    do { try AnnotationRenderer.validateSize(updated.canvasSize ?? bounds.size) }
    catch { message = error.localizedDescription; return }
    let moved = selectedImageIDs.isEmpty ? updated.marks.filter { selectedMarkIDs.contains($0.id) } : []
    commitDrawing(updated, containing: moved, name: NSLocalizedString("Move selection", comment: ""))
  }
  @discardableResult func nudgeSelection(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
    guard tool == .select, !isEditingAnnotation,
      modifiers.intersection([.command, .control, .option]).isEmpty,
      !selectedMarkIDs.isEmpty || !selectedImageIDs.isEmpty else { return false }
    let step: CGFloat = modifiers.contains(.shift) ? 10 : 1
    let delta: CGSize
    switch keyCode {
    case 123: delta = CGSize(width: -step, height: 0)
    case 124: delta = CGSize(width: step, height: 0)
    case 125: delta = CGSize(width: 0, height: step)
    case 126: delta = CGSize(width: 0, height: -step)
    default: return false
    }
    moveSelection(by: delta)
    return true
  }
  func movingSelectionDocument(by delta: CGSize) -> AnnotationDocument {
    var updated = document
    let imageDelta = constrainedImageMovement(by: delta)
    if !selectedImageIDs.isEmpty {
      updated.layers = imageLayers
      for index in updated.layers.indices where selectedImageIDs.contains(updated.layers[index].id) {
        updated.layers[index].frame = updated.layers[index].frame.offsetBy(dx: imageDelta.width, dy: imageDelta.height)
        for i in updated.marks.indices where updated.marks[i].imageID == updated.layers[index].id {
          updated.marks[i].mapGeometry { CGPoint(x: $0.x + imageDelta.width, y: $0.y + imageDelta.height) }
        }
      }
      updated.canvasSize = expandedSize(for: updated.layers)
    }
    var markDelta = selectedImageIDs.isEmpty ? delta : imageDelta
    if selectedImageIDs.isEmpty, selectedMarks.contains(where: { !$0.tool.extendsCanvas || $0.solidRedaction == true }) {
      let rects = selectedMarks.map(\.rect)
      if let rect = rects.reduce(nil as CGRect?, { $0?.union($1) ?? $1 }) {
        markDelta = CGSize(width: min(max(delta.width, -rect.minX), bounds.maxX - rect.maxX), height: min(max(delta.height, -rect.minY), bounds.maxY - rect.maxY))
      }
    }
    for index in updated.marks.indices where selectedMarkIDs.contains(updated.marks[index].id) &&
      !selectedImageIDs.contains(updated.marks[index].imageID ?? UUID()) {
      updated.marks[index].mapGeometry { CGPoint(x: $0.x + markDelta.width, y: $0.y + markDelta.height) }
    }
    return updated
  }
  private func constrainedImageMovement(by delta: CGSize) -> CGSize {
    let frames = imageLayers.filter { selectedImageIDs.contains($0.id) }.map(\.frame)
    guard let minX = frames.map(\.minX).min(), let minY = frames.map(\.minY).min() else { return delta }
    return CGSize(width: max(delta.width, -minX), height: max(delta.height, -minY))
  }
  func snappingImageMovement(by delta: CGSize, tolerance: CGFloat,
                            horizontal: Bool = true, vertical: Bool = true) -> (delta: CGSize, guides: [CanvasAlignmentGuide]) {
    let movement = constrainedImageMovement(by: delta)
    let moving = imageLayers.filter { selectedImageIDs.contains($0.id) }
    let stationary = imageLayers.filter { !selectedImageIDs.contains($0.id) }.map(\.displayBounds)
    guard tolerance > 0, !moving.isEmpty else { return (movement, []) }
    let minimumX = -(moving.map { $0.frame.minX }.min() ?? 0)
    let minimumY = -(moving.map { $0.frame.minY }.min() ?? 0)
    var xMatch: (distance: CGFloat, edge: CGFloat, moving: CGRect, target: CGRect)?
    var yMatch: (distance: CGFloat, edge: CGFloat, moving: CGRect, target: CGRect)?
    for layer in moving {
      let rect = layer.displayBounds.offsetBy(dx: movement.width, dy: movement.height)
      for target in stationary {
        if horizontal, rect.minY <= target.maxY + tolerance, rect.maxY >= target.minY - tolerance {
          for edge in [target.minX, target.maxX] {
            for current in [rect.minX, rect.maxX] {
              let distance = edge - current
              guard abs(distance) <= tolerance, xMatch.map({ abs(distance) < abs($0.distance) }) ?? true else { continue }
              guard movement.width + distance >= minimumX else { continue }
              xMatch = (distance, edge, rect, target)
            }
          }
        }
        if vertical, rect.minX <= target.maxX + tolerance, rect.maxX >= target.minX - tolerance {
          for edge in [target.minY, target.maxY] {
            for current in [rect.minY, rect.maxY] {
              let distance = edge - current
              guard abs(distance) <= tolerance, yMatch.map({ abs(distance) < abs($0.distance) }) ?? true else { continue }
              guard movement.height + distance >= minimumY else { continue }
              yMatch = (distance, edge, rect, target)
            }
          }
        }
      }
    }
    let dx = xMatch?.distance ?? 0, dy = yMatch?.distance ?? 0
    var guides: [CanvasAlignmentGuide] = []
    if let match = xMatch {
      guides.append(CanvasAlignmentGuide(start: CGPoint(x: match.edge, y: min(match.moving.minY + dy, match.target.minY)),
        end: CGPoint(x: match.edge, y: max(match.moving.maxY + dy, match.target.maxY))))
    }
    if let match = yMatch {
      guides.append(CanvasAlignmentGuide(start: CGPoint(x: min(match.moving.minX + dx, match.target.minX), y: match.edge),
        end: CGPoint(x: max(match.moving.maxX + dx, match.target.maxX), y: match.edge)))
    }
    return (CGSize(width: movement.width + dx, height: movement.height + dy), guides)
  }
  func markExported() { exportedDocument = document; message = "" }
  /// Trim actual image resources in canvas coordinates. The canvas itself stays the same size.
  func cropImages(to region: CGRect) {
    guard !region.isNull, region.minX.isFinite, region.minY.isFinite,
      region.width.isFinite, region.height.isFinite else { return }
    let area = region.standardized.integral.intersection(bounds)
    guard area.width >= 1, area.height >= 1 else { return }
    var updated = document
    updated.canvasSize = bounds.size
    updated.layers = []
    var newImages: [UUID: CGImage] = [:], newResources: [UUID: Data] = [:], replacements: [UUID: UUID] = [:]
    var removed = Set<UUID>()
    do {
      for layer in imageLayers {
        let retained = layer.displayBounds.integral.intersection(area)
        guard !retained.isNull, retained.width >= 1, retained.height >= 1 else { removed.insert(layer.id); continue }
        if area.contains(layer.displayBounds) { updated.layers.append(layer); continue }
        guard let source = sourceImages[layer.id] else { throw ImageAssetStore.Failure.invalidImage }
        let cropped: CGImage
        if layer.rotation.truncatingRemainder(dividingBy: 360) == 0 && layer.contentMask == nil {
          let sx = CGFloat(source.width) / layer.frame.width, sy = CGFloat(source.height) / layer.frame.height
          let pixels = CGRect(x: (retained.minX - layer.frame.minX) * sx, y: (retained.minY - layer.frame.minY) * sy,
            width: retained.width * sx, height: retained.height * sy)
          guard let image = source.cropping(to: pixels) else { throw AnnotationRenderer.Failure.cannotRender }
          cropped = image
        } else {
          // Bake the rotated image into the retained region, keeping its source pixel density.
          let density = max(1, CGFloat(source.width) / layer.frame.width, CGFloat(source.height) / layer.frame.height)
          var local = layer
          local.frame = CGRect(x: (layer.frame.minX - retained.minX) * density, y: (layer.frame.minY - retained.minY) * density,
            width: layer.frame.width * density, height: layer.frame.height * density)
          cropped = try AnnotationRenderer.compose(layers: [local], images: [layer.id: source],
            size: CGSize(width: retained.width * density, height: retained.height * density))
        }
        let id = UUID()
        newImages[id] = cropped; newResources[id] = try AnnotationRenderer.pngData(for: cropped)
        replacements[layer.id] = id
        updated.layers.append(CanvasImageLayer(id: id, frame: retained))
      }
      updated.marks.removeAll { mark in mark.imageID.map { removed.contains($0) } == true }
      for index in updated.marks.indices {
        if let old = updated.marks[index].imageID, let replacement = replacements[old] { updated.marks[index].imageID = replacement }
      }
      if let primaryReplacement = replacements[primaryID] {
        updated.primaryLayerID = primaryReplacement
      } else if updated.primaryLayerID == nil {
        updated.primaryLayerID = primaryID
      }
      resources.merge(newResources) { _, new in new }
      sourceImages.merge(newImages) { _, new in new }
      replaceDocument(updated, name: NSLocalizedString("Crop image", comment: ""))
      selectionRegion = nil
      if tool == .crop { tool = .select }
    } catch { message = error.localizedDescription }
  }

  func setCrop(_ region: CGRect?) {
    var updated = document
    if let region {
      guard !region.isNull, region.minX.isFinite, region.minY.isFinite,
            region.width.isFinite, region.height.isFinite else { return }
      let crop = region.standardized.integral.intersection(bounds)
      guard crop.width >= 1, crop.height >= 1 else { return }
      updated.crop = crop == bounds ? nil : crop
    } else { updated.crop = nil }
    replaceDocument(updated, name: NSLocalizedString("Crop image", comment: ""))
  }
  func setFrame(padding: Int? = nil, border: Bool? = nil, shadow: Bool? = nil) {
    var updated = document
    if let padding { updated.padding = min(max(padding, 0), 128) }
    if let border { updated.border = border }
    if let shadow { updated.shadow = shadow }
    replaceDocument(updated, name: NSLocalizedString("Change image frame", comment: ""))
  }
  func updateViewport(size: CGSize, backingScale: CGFloat) {
    viewportSize = size
    backingScaleFactor = max(1, backingScale)
  }
  var currentZoom: CGFloat {
    if zoom > 0 { return zoom }
    guard viewportSize.width > 0, viewportSize.height > 0 else { return 1 }
    let geometry = document.geometry(for: bounds.size)
    return max(0.001, min(viewportSize.width / geometry.size.width, viewportSize.height / geometry.size.height)) * backingScaleFactor
  }
  var displayScale: CGFloat { currentZoom / backingScaleFactor }
  func zoomIn() { setExplicitZoom(currentZoom * 1.25) }
  func zoomOut() { setExplicitZoom(currentZoom / 1.25) }
  func zoomToFit() {
    zoom = 0; pan = .zero
    message = NSLocalizedString("Zoom: Fit", comment: "")
  }
  func zoomToActual() {
    zoom = 1; pan = .zero
    message = NSLocalizedString("Zoom: 100%", comment: "")
  }
  func applyInitialZoom(_ value: CGFloat) {
    guard value.isFinite else { return }
    zoom = max(0, value)
    pan = .zero
  }
  func setExplicitZoom(_ value: CGFloat, anchor: CGPoint? = nil) {
    guard value.isFinite else { return }
    let oldScale = displayScale
    let clamped = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, value))
    let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
    let anchor = anchor ?? center, factor = (clamped / backingScaleFactor) / oldScale
    pan = CGSize(width: anchor.x - center.x - (anchor.x - center.x - pan.width) * factor,
                 height: anchor.y - center.y - (anchor.y - center.y - pan.height) * factor)
    zoom = clamped
    message = String(format: NSLocalizedString("Zoom: %d%%", comment: ""), Int(round(zoom * 100)))
  }
  var copyActionTitle: String {
    if selectionRegion != nil { return "Copy region as PNG" }
    return selectedBounds == nil ? "Copy canvas as PNG" : "Copy objects as PNG"
  }
  func select(_ id: UUID?) {
    selectedID = id
    selectedIDs = Set([id].compactMap { $0 }); selectedImageIDs = []; selectionRegion = nil
    guard let mark = marks.first(where: { $0.id == id }) else { return }
    syncDisplayedStyle(from: mark)
  }
  func syncDisplayedStyle(from mark: AnnotationMark) {
    toolColors[mark.tool] = mark.color
    if ![.blur, .pixelate, .erase].contains(mark.tool) { toolStrokeWidths[mark.tool] = mark.width }
    if mark.tool == .arrow { arrowStyle = mark.resolvedArrowStyle }
    fontSize = mark.fontSize
  }
  var selectedMarkIDs: Set<UUID> { selectedIDs.union([selectedID].compactMap { $0 }) }
  var hasEditableSelection: Bool { !selectedMarkIDs.isEmpty || !selectedImageIDs.isEmpty }
  var selectedMarks: [AnnotationMark] { marks.filter { selectedMarkIDs.contains($0.id) } }
  var hasMixedColors: Bool { selectedMarks.first.map { first in selectedMarks.contains { $0.color != first.color } } ?? false }
  var hasMixedWidths: Bool { selectedMarks.first.map { first in selectedMarks.contains { $0.width != first.width } } ?? false }
  var hasMixedFontSizes: Bool {
    let texts = selectedMarks.filter { $0.tool == .text }
    return texts.first.map { first in texts.contains { $0.fontSize != first.fontSize } } ?? false
  }
  private func applyToolColor(_ value: AnnotationColor, for target: AnnotationTool) {
    toolColors[target] = value
    styleDefaults.setColor(value, for: target)
    if target == .select || tool == .select {
      for mark in selectedMarks {
        toolColors[mark.tool] = value
        styleDefaults.setColor(value, for: mark.tool)
      }
    } else if let selected = selectedMarks.first, selected.tool == target {
      toolColors[selected.tool] = value
      styleDefaults.setColor(value, for: selected.tool)
    }
  }
  private func applyToolStrokeWidth(_ value: CGFloat, for target: AnnotationTool) {
    let metrics = scaleMetrics
    toolStrokeWidths[target] = value
    styleDefaults.setStrokeWidth(metrics.normalizedStrokeWidth(from: value, for: target), for: target)
    if target == .select || tool == .select {
      for mark in selectedMarks where ![.blur, .pixelate, .erase].contains(mark.tool) {
        toolStrokeWidths[mark.tool] = value
        styleDefaults.setStrokeWidth(metrics.normalizedStrokeWidth(from: value, for: mark.tool), for: mark.tool)
      }
    } else if let selected = selectedMarks.first, selected.tool == target {
      toolStrokeWidths[selected.tool] = value
      styleDefaults.setStrokeWidth(metrics.normalizedStrokeWidth(from: value, for: selected.tool), for: selected.tool)
    }
  }
  func setColor(_ value: AnnotationColor, for targetTool: AnnotationTool? = nil) {
    commitPendingText?()
    let target = targetTool ?? currentTargetTool
    applyToolColor(value, for: target)
    updateSelectedStyle(color: value, targetTool: target)
  }
  func setStrokeWidth(_ value: CGFloat, for targetTool: AnnotationTool? = nil) {
    commitPendingText?()
    let target = targetTool ?? currentTargetTool
    applyToolStrokeWidth(value, for: target)
    updateSelectedStyle(width: value, targetTool: target)
  }
  func setFontSize(_ value: CGFloat) {
    commitPendingText?()
    fontSize = value
    styleDefaults.setFontSize(scaleMetrics.normalizedFontSize(from: value))
    updateSelectedStyle(fontSize: value, targetTool: .text)
  }
  func setShapeFill(_ value: AnnotationColor?, for tool: AnnotationTool) {
    guard tool.isShape || tool == .select, value?.isValid ?? true else { return }
    if tool.isShape {
      shapeFillColors[tool] = value
      styleDefaults.setShapeFill(value, for: tool)
    }
    let targets = selectedShapeFillTargets(for: tool)
    let targetIDs = Set(targets.map(\.id))
    for mark in targets {
      shapeFillColors[mark.tool] = value
      styleDefaults.setShapeFill(value, for: mark.tool)
    }
    guard targets.contains(where: { $0.fillColor != value }) else { return }
    var updated = document
    for index in updated.marks.indices where targetIDs.contains(updated.marks[index].id) {
      updated.marks[index].fillColor = value
    }
    replaceDocument(updated, name: NSLocalizedString("Change annotation style", comment: ""))
  }
  func setArrowStyle(_ style: AnnotationArrowStyle) {
    commitPendingText?()
    arrowStyle = style
    styleDefaults.setArrowStyle(style)
    guard tool == .arrow || tool == .select else { return }
    let targets = selectedMarks.filter { $0.tool == .arrow }
    let targetIDs = Set(targets.map(\.id))
    guard targets.contains(where: { $0.resolvedArrowStyle != style }) else { return }
    var updated = document
    for index in updated.marks.indices where targetIDs.contains(updated.marks[index].id) {
      updated.marks[index].arrowStyle = style == .line ? nil : style
    }
    replaceDocument(updated, name: NSLocalizedString("Change annotation style", comment: ""))
  }
  func toggleImageCornerStyle() {
    setImageCornerStyle(imageCornerStyle == .rounded ? .square : .rounded)
  }
  func setImageCornerStyle(_ style: CaptureCornerStyle) {
    commitPendingText?()
    styleDefaults.setImageCornerStyle(style)
    let targetRadius: CGFloat? = style == .rounded
      ? (document.imageCornerRadius.flatMap { $0 > 0 ? $0 : nil }
          ?? max(preferredImageCornerRadius, CaptureCornerStyle.pixelRadius(for: backingScaleFactor)))
      : nil
    guard document.imageCornerStyle != style else { return }
    if let targetRadius { preferredImageCornerRadius = targetRadius }
    var updated = document
    updated.imageCornerRadius = targetRadius
    replaceDocument(updated, name: NSLocalizedString("Image corners", comment: ""))
  }
  // Only explicit control actions write styles; selecting or opening a panel is read-only.
  func updateSelectedStyle(color: AnnotationColor? = nil, width: CGFloat? = nil, fontSize: CGFloat? = nil, targetTool: AnnotationTool? = nil) {
    let activeTarget = (tool == .select) ? nil : (targetTool ?? tool)
    let affectsSelection = tool == .select
      || (tool == .text && selectedMarks.count == 1 && selectedMarks.first?.tool == .text)
      || (activeTarget != nil && selectedMarks.contains(where: { $0.tool == activeTarget }))
    guard affectsSelection else { return }
    var updated = marks
    var hasChanges = false
    for index in updated.indices where selectedMarkIDs.contains(updated[index].id) {
      if let activeTarget, updated[index].tool != activeTarget { continue }
      if let color {
        updated[index].color = color
        hasChanges = true
      }
      if let width, ![.blur, .pixelate, .erase].contains(updated[index].tool) {
        if updated[index].tool == .text { let size = updated[index].fontSize; updated[index].fontSize = size }
        updated[index].width = width
        hasChanges = true
      }
      if let fontSize, updated[index].tool == .text {
        updated[index].fontSize = fontSize
        hasChanges = true
      }
    }
    if hasChanges {
      replace(with: updated, name: NSLocalizedString("Change annotation style", comment: ""))
    }
  }
  func editStep(id: UUID, number: Int) {
    guard number > 0, number < Int.max, let index = marks.firstIndex(where: { $0.id == id && $0.tool == .step }) else { return }
    var updated = marks; updated[index].number = number
    replace(with: updated, name: NSLocalizedString("Step marker", comment: ""))
  }
  func editMeasurement(id: UUID, value: Double, unit: String? = nil) {
    guard value.isFinite, value >= 0, let index = marks.firstIndex(where: { $0.id == id && $0.tool == .ruler }) else { return }
    let unit = unit ?? marks[index].resolvedMeasurementUnit
    guard AnnotationMark.validMeasurementUnit(unit) else { return }
    var updated = marks; updated[index].measurementOverride = value
    updated[index].measurementUnit = unit == "px" ? nil : unit
    replace(with: updated, name: NSLocalizedString("Measure distance", comment: ""))
  }
  func measurementEndpointDocument(id: UUID, index: Int, to point: CGPoint) -> AnnotationDocument {
    var updated = document
    guard (0..<2).contains(index), let i = updated.marks.firstIndex(where: { $0.id == id && $0.tool == .ruler }),
          updated.marks[i].points.count == 2 else { return updated }
    let point = clamped(point)
    if updated.marks[i].points[index] != point {
      updated.marks[i].points[index] = point
      updated.marks[i].measurementOverride = nil
      updated.marks[i].measurementUnit = nil
    }
    return updated
  }
  func moveMeasurementEndpoint(id: UUID, index: Int, to point: CGPoint) {
    replaceDocument(measurementEndpointDocument(id: id, index: index, to: point), name: NSLocalizedString("Measure distance", comment: ""))
  }
  enum Hit: Equatable { case mark(UUID), image(UUID) }
  func hits(at point: CGPoint, rulerTolerance: CGFloat = 4, arrowTolerance: CGFloat = 4,
            strokeTolerance: CGFloat? = nil) -> [Hit] {
    let layers = imageLayers, ids = Set(layers.map(\.id))
    func contains(_ mark: AnnotationMark) -> Bool {
      if let strokeTolerance { return mark.containsMovableStroke(point, tolerance: strokeTolerance) }
      if let mask = mark.contentMask {
        let local = point.applying(mark.selectionRotation.inverted())
        if mask.contains(local, in: mark.contentMaskFrame) { return false }
      }
      if mark.tool == .arrow { return mark.containsArrow(point, tolerance: arrowTolerance) }
      return mark.tool == .ruler ? mark.containsMeasurement(point, tolerance: rulerTolerance) : mark.hitBounds.insetBy(dx: -4, dy: -4).contains(point)
    }
    var result = marks.reversed().filter { $0.resolvedMagnification != nil && contains($0) }.map { Hit.mark($0.id) }
    result += marks.reversed().filter { $0.resolvedMagnification == nil && ($0.imageID.map { !ids.contains($0) } ?? true) && contains($0) }.map { Hit.mark($0.id) }
    for layer in layers.reversed() {
      result += marks.reversed().filter { $0.resolvedMagnification == nil && $0.imageID == layer.id && contains($0) }.map { .mark($0.id) }
      guard strokeTolerance == nil else { continue }
      let angle = CGFloat(-layer.rotation * .pi / 180)
      let dx = point.x - layer.frame.midX, dy = point.y - layer.frame.midY
      let unrotated = CGPoint(x: layer.frame.midX + dx * cos(angle) - dy * sin(angle), y: layer.frame.midY + dx * sin(angle) + dy * cos(angle))
      if layer.frame.contains(unrotated), layer.contentMask?.contains(unrotated, in: layer.frame) != true {
        result.append(.image(layer.id))
      }
    }
    return result
  }
  func isSelected(_ hit: Hit) -> Bool {
    switch hit { case .mark(let id): selectedMarkIDs.contains(id); case .image(let id): selectedImageIDs.contains(id) }
  }
  func imageLayer(at point: CGPoint) -> CanvasImageLayer? {
    let layers = imageLayers
    for layer in layers.reversed() {
      let angle = CGFloat(-layer.rotation * .pi / 180)
      let dx = point.x - layer.frame.midX, dy = point.y - layer.frame.midY
      let unrotated = CGPoint(x: layer.frame.midX + dx * cos(angle) - dy * sin(angle),
                              y: layer.frame.midY + dx * sin(angle) + dy * cos(angle))
      if layer.frame.contains(unrotated), layer.contentMask?.contains(unrotated, in: layer.frame) != true {
        return layer
      }
    }
    return nil
  }
  func annotationHits(at point: CGPoint, rulerTolerance: CGFloat = 4, arrowTolerance: CGFloat = 4) -> [Hit] {
    hits(at: point, rulerTolerance: rulerTolerance, arrowTolerance: arrowTolerance).filter {
      if case .mark = $0 { return true }
      return false
    }
  }
  func selectableHits(at point: CGPoint, rulerTolerance: CGFloat = 4, arrowTolerance: CGFloat = 4) -> [Hit] {
    hits(at: point, rulerTolerance: rulerTolerance, arrowTolerance: arrowTolerance).filter { hit in
      switch hit {
      case .mark: return true
      case .image(let id): return imageLayers.count > 1 || id != primaryID
      }
    }
  }
  func select(_ hit: Hit, additive: Bool = false) {
    selectionRegion = nil
    switch hit {
    case .mark(let id):
      if additive {
        if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) }
        selectedID = selectedIDs.count == 1 ? selectedIDs.first : nil
      } else { select(id) }
    case .image(let id):
      if !additive { select(nil) }
      if additive && selectedImageIDs.contains(id) { selectedImageIDs.remove(id) } else { selectedImageIDs.insert(id) }
    }
  }
  func selectNext(at point: CGPoint) {
    let stack = selectableHits(at: point)
    guard !stack.isEmpty else { return }
    let index = stack.firstIndex(where: isSelected) ?? 0
    select(stack[(index + 1) % stack.count])
  }
  func resizedSelectionDocument(from rect: CGRect, handle: CanvasResizeHandle, to point: CGPoint) -> AnnotationDocument {
    if selectionRegion == nil, selectedImageIDs.isEmpty, selectedMarks.count == 1,
       let mark = selectedMarks.first, mark.isTextBubble,
       handle == .left || handle == .right {
      let center = mark.rotationCenter, angle = CGFloat(mark.rotation * .pi / 180)
      let dx = point.x - center.x, dy = point.y - center.y
      let localPoint = CGPoint(x: center.x + dx * cos(-angle) - dy * sin(-angle),
                               y: center.y + dx * sin(-angle) + dy * cos(-angle))

      let isBubble = mark.isTextBubble
      let paddingX = isBubble ? mark.fontSize * 0.4 : 0
      let bodyRect = isBubble ? mark.textBubbleRect : mark.textContentRect
      let minContentWidth = max(mark.fontSize * 1.5, 12)
      let minBodyWidth = minContentWidth + paddingX * 2

      var newOrigin = mark.points[0]
      let newWrapWidth: CGFloat

      if handle == .right {
        let newBodyWidth = max(minBodyWidth, localPoint.x - bodyRect.minX)
        newWrapWidth = max(minContentWidth, newBodyWidth - paddingX * 2)
      } else {
        let newBodyWidth = max(minBodyWidth, bodyRect.maxX - localPoint.x)
        newWrapWidth = max(minContentWidth, newBodyWidth - paddingX * 2)
        let font = NSFont.systemFont(ofSize: mark.fontSize, weight: .regular)
        let measured = ((mark.text.isEmpty ? " " : mark.text) as NSString).boundingRect(
          with: CGSize(width: newWrapWidth, height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading],
          attributes: [.font: font]
        ).size
        let actualContentWidth = max(1, ceil(measured.width))
        newOrigin.x = bodyRect.maxX - paddingX - actualContentWidth
      }

      var updated = document
      if let index = updated.marks.firstIndex(where: { $0.id == mark.id }) {
        let oldBody = updated.marks[index].textBubbleRect
        let oldEdge = updated.marks[index].resolvedTextBubbleTailAnchor.edge
        let fixedHandle = selectionHandlePosition(handle.oppositeHandle, in: bodyRect)
        updated.marks[index].textWrapWidth = newWrapWidth
        updated.marks[index].points[0] = newOrigin
        let newBody = updated.marks[index].isTextBubble ? updated.marks[index].textBubbleRect : updated.marks[index].textContentRect
        let currentHandle = selectionHandlePosition(handle.oppositeHandle, in: newBody, document: updated)
        let offset = CGPoint(x: fixedHandle.x - currentHandle.x, y: fixedHandle.y - currentHandle.y)
        if abs(offset.x) > 0.001 || abs(offset.y) > 0.001 {
          updated.marks[index].points[0].x += offset.x
          updated.marks[index].points[0].y += offset.y
        }
        if updated.marks[index].isTextBubble, updated.marks[index].points.count > 1 {
          let finalBody = updated.marks[index].textBubbleRect
          let delta = AnnotationMark.textBubbleEdgeDisplacement(from: oldBody, to: finalBody, edge: oldEdge)
          updated.marks[index].points[1].x += delta.dx
          updated.marks[index].points[1].y += delta.dy
        }
      }
      return updated
    }
    if let mark = selectedOutlineMark(), handle.isEdge {
      let center = mark.rotationCenter, angle = CGFloat(mark.rotation * .pi / 180)
      let dx = point.x - center.x, dy = point.y - center.y
      let localPoint = CGPoint(x: center.x + dx * cos(-angle) - dy * sin(-angle),
                               y: center.y + dx * sin(-angle) + dy * cos(-angle))
      let halfWidth = mark.width > 0 ? max(0.5, mark.width / 2) : 0
      let rect = mark.tool == .spotlight ? mark.spotlightOpeningRect : mark.rect
      let minimumEdge = mark.spotlightMagnificationScale
      var newRect = rect
      switch handle {
      case .left:
        let minX = min(rect.maxX - minimumEdge, localPoint.x + halfWidth)
        newRect = CGRect(x: minX, y: rect.minY, width: rect.maxX - minX, height: rect.height)
      case .right:
        let maxX = max(rect.minX + minimumEdge, localPoint.x - halfWidth)
        newRect = CGRect(x: rect.minX, y: rect.minY, width: maxX - rect.minX, height: rect.height)
      case .top:
        let minY = min(rect.maxY - minimumEdge, localPoint.y + halfWidth)
        newRect = CGRect(x: rect.minX, y: minY, width: rect.width, height: rect.maxY - minY)
      case .bottom:
        let maxY = max(rect.minY + minimumEdge, localPoint.y - halfWidth)
        newRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: maxY - rect.minY)
      default: break
      }
      let inset = (1 - 1 / minimumEdge) / 2
      newRect = newRect.insetBy(dx: newRect.width * inset, dy: newRect.height * inset)
      var updated = document
      if let index = updated.marks.firstIndex(where: { $0.id == mark.id }) {
        updated.marks[index].points = [newRect.origin, CGPoint(x: newRect.maxX, y: newRect.maxY)]
        let fixed = mark.outlineHandlePosition(handle.oppositeHandle)
        let moved = updated.marks[index].outlineHandlePosition(handle.oppositeHandle)
        updated.marks[index].points = updated.marks[index].points.map {
          CGPoint(x: $0.x + fixed.x - moved.x, y: $0.y + fixed.y - moved.y)
        }
      }
      return updated
    }
    let factor: CGFloat
    if selectionRegion == nil, selectedMarks.isEmpty, selectedImageIDs.count == 1 {
      let start = selectionHandlePosition(handle, in: rect)
      let anchorPt = selectionHandlePosition(handle.oppositeHandle, in: rect)
      let dx = start.x - anchorPt.x, dy = start.y - anchorPt.y
      let length = dx * dx + dy * dy
      factor = length > 0 ? max(0.01, ((point.x - anchorPt.x) * dx + (point.y - anchorPt.y) * dy) / length) : 1
    } else {
      factor = handle.scale(in: rect, to: point)
    }
    guard abs(factor - 1) > 0.0000001 else { return document }
    var anchor = handle.opposite(in: rect)
    if let mark = selectedOutlineMark() { anchor = mark.outlineHandlePosition(handle.oppositeHandle) }
    if selectionRegion == nil, selectedImageIDs.isEmpty, selectedMarks.count == 1,
      let mark = selectedMarks.first, mark.isTextBubble {
      let center = mark.rotationCenter, angle = CGFloat(mark.rotation * .pi / 180)
      anchor = CGPoint(x: center.x + (anchor.x - center.x) * cos(angle) - (anchor.y - center.y) * sin(angle),
                       y: center.y + (anchor.x - center.x) * sin(angle) + (anchor.y - center.y) * cos(angle))
    }
    if selectionRegion == nil, selectedMarks.isEmpty, selectedImageIDs.count == 1,
       let layer = imageLayers.first(where: { selectedImageIDs.contains($0.id) }) {
      let p = handle.oppositeHandle.position(in: layer.frame)
      if layer.rotation != 0 {
        let center = CGPoint(x: layer.frame.midX, y: layer.frame.midY)
        let angle = CGFloat(layer.rotation * .pi / 180)
        let dx = p.x - center.x, dy = p.y - center.y
        anchor = CGPoint(x: center.x + dx * cos(angle) - dy * sin(angle),
                         y: center.y + dx * sin(angle) + dy * cos(angle))
      } else {
        anchor = p
      }
    }
    func scaled(_ p: CGPoint) -> CGPoint { CGPoint(x: anchor.x + (p.x - anchor.x) * factor, y: anchor.y + (p.y - anchor.y) * factor) }
    var updated = document
    if !selectedImageIDs.isEmpty {
      updated.layers = imageLayers
      for i in updated.layers.indices where selectedImageIDs.contains(updated.layers[i].id) {
        let f = updated.layers[i].frame, center = scaled(CGPoint(x: f.midX, y: f.midY))
        let newWidth = max(1, f.width * factor)
        let newHeight = max(1, f.height * factor)
        updated.layers[i].frame = CGRect(x: center.x - newWidth / 2, y: center.y - newHeight / 2, width: newWidth, height: newHeight)
      }
      updated.canvasSize = expandedSize(for: updated.layers)
    }
    for i in updated.marks.indices where selectedMarkIDs.contains(updated.marks[i].id) || updated.marks[i].imageID.map({ selectedImageIDs.contains($0) }) == true {
      updated.marks[i].mapGeometry(scaled)
      if updated.marks[i].tool == .ruler, factor != 1 {
        updated.marks[i].measurementOverride = nil; updated.marks[i].measurementUnit = nil
        if let size = updated.marks[i].textSize { updated.marks[i].textSize = max(1, size * factor) }
      }
      if updated.marks[i].tool == .text { updated.marks[i].fontSize *= factor; if let width = updated.marks[i].textWrapWidth { updated.marks[i].textWrapWidth = width * factor } }
      updated.marks[i].width *= factor
    }
    if let mark = selectedOutlineMark(), let index = updated.marks.firstIndex(where: { $0.id == mark.id }) {
      // Rounded rectangles cap their radius. Keep the opposite visible node fixed
      // even when scaling crosses that cap rather than assuming an affine outline.
      let fixed = mark.outlineHandlePosition(handle.oppositeHandle)
      let moved = updated.marks[index].outlineHandlePosition(handle.oppositeHandle)
      updated.marks[index].points = updated.marks[index].points.map {
        CGPoint(x: $0.x + fixed.x - moved.x, y: $0.y + fixed.y - moved.y)
      }
    }
    return updated
  }
  func resizeSelection(from rect: CGRect, handle: CanvasResizeHandle, to point: CGPoint) {
    let updated = resizedSelectionDocument(from: rect, handle: handle, to: point)
    do { try AnnotationRenderer.validateSize(updated.canvasSize ?? bounds.size) }
    catch { message = error.localizedDescription; return }
    replaceDocument(updated, name: NSLocalizedString("Transform selection", comment: ""))
  }
  private func replace(with newMarks: [AnnotationMark], name: String) {
    var updated = document
    updated.marks = newMarks
    replaceDocument(updated, name: name)
  }
  func replaceDocument(_ updated: AnnotationDocument, name: String, expandedImage: CGImage? = nil) {
    guard updated != document else { return }
    timeline = Array(timeline.prefix(timelineIndex + 1))
    timeline.append(updated)
    applyTimeline(timelineIndex + 1, name: name, expandedImage: expandedImage)
    let overflow = max(0, timeline.count - Self.undoLimit - 1)
    if overflow > 0 {
      timeline.removeFirst(overflow); timelineIndex -= overflow; timelineOffset += overflow
    }
    let retained = CanvasArchive.resourceIDs(primaryID: initialPrimaryID, timeline: timeline)
    resources = resources.filter { retained.contains($0.key) }
    sourceImages = sourceImages.filter { retained.contains($0.key) }
  }
  private func applyTimeline(_ index: Int, name: String, expandedImage: CGImage? = nil) {
    cancelImageRepair()
    cancelPrivacyRedaction()
    let previous = timelineIndex + timelineOffset
    let grouping = undoManager.groupingLevel == 0
    if grouping { undoManager.beginUndoGrouping() }
    undoManager.registerUndo(withTarget: self) { $0.applyTimeline(previous - $0.timelineOffset, name: name) }
    undoManager.setActionName(name)
    if grouping { undoManager.endUndoGrouping() }
    let previousDocument = document
    let regionEffectID = selectedRegionEffect?.id
    cancelImageEffectAdjustment()
    cancelSpotlightMagnificationAdjustment()
    timelineIndex = index; document = timeline[index]
    if let regionEffectID { selectionRegion = document.marks.first(where: { $0.id == regionEffectID })?.rect }
    if let expandedImage { image = expandedImage }
    else if previousDocument.layers != document.layers || previousDocument.canvasSize != document.canvasSize ||
      previousDocument.extensionFills != document.extensionFills ||
      (!document.extensionFills.isEmpty && previousDocument.background != document.background) ||
      (document.canvasSize != nil && previousDocument.imageCornerRadius != document.imageCornerRadius) { rebuildImage() }
    if !marks.contains(where: { $0.id == selectedID }) { selectedID = nil }
    selectedIDs.formIntersection(marks.map(\.id))
    selectedImageIDs.formIntersection(imageLayers.map(\.id))
    if tool == .select, let mark = marks.first(where: { $0.id == selectedID }) {
      syncDisplayedStyle(from: mark)
    }
    revision += 1
    onChange?()
  }

  var imageLayers: [CanvasImageLayer] {
    if document.layers.isEmpty && document.canvasSize == nil {
      guard let source = sourceImages[primaryID] else { return [] }
      return [CanvasImageLayer(id: primaryID, frame: CGRect(x: 0, y: 0, width: source.width, height: source.height))]
    }
    return document.layers
  }
  func expandedSize(for layers: [CanvasImageLayer]) -> CGSize {
    let base = !document.extensionFills.isEmpty ? bounds.size
      : sourceImages[primaryID].map { CGSize(width: $0.width, height: $0.height) } ?? bounds.size
    return layers.reduce(base) { CGSize(width: max($0.width, $1.displayBounds.maxX), height: max($0.height, $1.displayBounds.maxY)) }
  }
  var imagePasteOrigin: CGPoint {
    let selected = imageLayers.filter { selectedImageIDs.contains($0.id) }.map(\.displayBounds)
    let anchor = selected.reduce(nil as CGRect?) { $0?.union($1) ?? $1 }
      ?? imageLayers.max(by: { $0.displayBounds.maxX < $1.displayBounds.maxX })?.displayBounds
    return anchor.map { CGPoint(x: $0.maxX, y: max(0, $0.minY)) } ?? .zero
  }
  func append(_ image: CGImage, at origin: CGPoint? = nil) throws {
    let id = UUID()
    var updated = document
    updated.layers = imageLayers
    let targetOrigin = origin ?? imagePasteOrigin
    updated.layers.append(CanvasImageLayer(id: id, frame: CGRect(origin: targetOrigin,
      size: CGSize(width: image.width, height: image.height))))
    updated.canvasSize = expandedSize(for: updated.layers)
    try AnnotationRenderer.validateSize(updated.canvasSize!)
    resources[id] = try AnnotationRenderer.pngData(for: image); sourceImages[id] = image
    updated.crop = nil
    replaceDocument(updated, name: NSLocalizedString("Add image", comment: ""))
    selectedImageIDs = [id]; selectedIDs = []; selectedID = nil; selectionRegion = nil
  }
  func rebuildImage() {
    guard let size = document.canvasSize else { image = sourceImages[primaryID] ?? image; return }
    do {
      image = try AnnotationRenderer.compose(layers: document.layers, images: sourceImages, size: size,
                                             extensionFills: document.extensionFills,
                                             background: document.background,
                                             cornerRadius: document.imageCornerRadius ?? 0)
    }
    catch { message = error.localizedDescription }
  }
  func setBackground(_ color: AnnotationColor?) {
    var updated = document; updated.background = color; updated.transparentPadding = color == nil
    replaceDocument(updated, name: NSLocalizedString("Canvas background", comment: ""))
  }
  func selectRegion(_ rect: CGRect, fullyContained: Bool = false) {
    if privacyReview != nil {
      privacyReview?.activeID = nil
      selectionRegion = rect.standardized.intersection(bounds)
      selectedIDs = []; selectedImageIDs = []; selectedID = nil
      return
    }
    selectionRegion = rect.standardized.intersection(bounds)
    selectedIDs = Set(marks.filter { mark in
      if fullyContained {
        if mark.tool == .arrow {
          let nodes = mark.arrowEditingMark.points
          return !nodes.isEmpty && nodes.allSatisfy {
            $0.x >= rect.minX && $0.x <= rect.maxX && $0.y >= rect.minY && $0.y <= rect.maxY
          }
        }
        return rect.contains(mark.hitBounds)
      }
      return mark.hitBounds.intersects(rect)
    }.map(\.id))
    selectedImageIDs = []
    selectedID = selectedIDs.first
  }
  var selectedBounds: CGRect? {
    if let selectionRegion { return selectionRegion }
    return selectedObjectBounds(in: document)
  }
  func selectedObjectBounds(in document: AnnotationDocument) -> CGRect? {
    let layers = document.layers.isEmpty ? imageLayers : document.layers
    let rects = document.marks.filter { selectedMarkIDs.contains($0.id) }.map(\.hitBounds)
      + layers.filter { selectedImageIDs.contains($0.id) }.map(\.displayBounds)
    return rects.reduce(nil as CGRect?) { $0?.union($1) ?? $1 }
  }
  var selectionWireframeBounds: CGRect? {
    if let selectionRegion { return selectionRegion }
    if selectedImageIDs.isEmpty, selectedMarks.count == 1, let mark = selectedMarks.first, mark.isTextBubble {
      return mark.textBubbleRect
    }
    let rects = marks.filter { selectedMarkIDs.contains($0.id) }.map(\.hitBounds)
      + imageLayers.filter { selectedImageIDs.contains($0.id) }.map(\.displayBounds)
    return rects.reduce(nil as CGRect?) { $0?.union($1) ?? $1 }
  }
  func selectedOutlineMark(in document: AnnotationDocument? = nil) -> AnnotationMark? {
    guard selectionRegion == nil, selectedImageIDs.isEmpty, selectedMarks.count == 1,
          let id = selectedMarks.first?.id,
          let mark = (document ?? self.document).marks.first(where: { $0.id == id }),
          mark.tool == .circle || mark.tool == .rectangle || mark.tool == .spotlight else { return nil }
    return mark
  }
  func selectionHandlePosition(_ handle: CanvasResizeHandle, in rect: CGRect,
                               document: AnnotationDocument? = nil) -> CGPoint {
    if selectionRegion == nil, selectedImageIDs.isEmpty, selectedMarks.count == 1,
       let mark = (document ?? self.document).marks.first(where: { selectedMarkIDs.contains($0.id) }),
       mark.isTextBubble {
      let body = mark.textBubbleRect
      let p = handle.position(in: body)
      guard mark.rotation != 0 else { return p }
      let center = mark.rotationCenter, angle = CGFloat(mark.rotation * .pi / 180)
      let dx = p.x - center.x, dy = p.y - center.y
      return CGPoint(x: center.x + dx * cos(angle) - dy * sin(angle),
                     y: center.y + dx * sin(angle) + dy * cos(angle))
    }
    if selectionRegion == nil, selectedMarks.isEmpty, selectedImageIDs.count == 1,
       let layer = (document?.layers.isEmpty == false ? document?.layers : imageLayers)?.first(where: { selectedImageIDs.contains($0.id) }) {
      let p = handle.position(in: layer.frame)
      guard layer.rotation != 0 else { return p }
      let center = CGPoint(x: layer.frame.midX, y: layer.frame.midY)
      let angle = CGFloat(layer.rotation * .pi / 180)
      let dx = p.x - center.x, dy = p.y - center.y
      return CGPoint(x: center.x + dx * cos(angle) - dy * sin(angle),
                     y: center.y + dx * sin(angle) + dy * cos(angle))
    }
    return selectedOutlineMark(in: document)?.outlineHandlePosition(handle) ?? handle.position(in: rect)
  }
  /// Map perimeter dragging onto the existing rectangular resize contract.
  func selectionResizeTarget(_ point: CGPoint, handle: CanvasResizeHandle, in rect: CGRect) -> CGPoint {
    guard let mark = selectedOutlineMark() else { return point }
    if handle.isEdge { return point }
    let start = mark.outlineHandlePosition(handle)
    let canonical = handle.position(in: rect)
    let anchor = mark.outlineHandlePosition(handle.oppositeHandle)
    let dx = start.x - anchor.x, dy = start.y - anchor.y, length = dx * dx + dy * dy
    guard length > 0 else { return canonical }
    let factor = max(0.01, ((point.x - anchor.x) * dx + (point.y - anchor.y) * dy) / length)
    let opposite = handle.opposite(in: rect)
    return CGPoint(x: opposite.x + (canonical.x - opposite.x) * factor,
                   y: opposite.y + (canonical.y - opposite.y) * factor)
  }
  func activeResizeHandles(for rect: CGRect) -> [CanvasResizeHandle] {
    if selectionRegion == nil, selectedImageIDs.isEmpty, selectedMarks.count == 1,
       let mark = selectedMarks.first, [.arrow, .ruler, .step].contains(mark.tool) { return [] }
    if selectionRegion == nil, selectedMarkIDs.count == 1,
       let mark = marks.first(where: { selectedMarkIDs.contains($0.id) }),
       mark.tool == .text {
      return [.left, .right]
    }
    if rect.width < 24 || rect.height < 24 {
      return [.topLeft, .topRight, .bottomLeft, .bottomRight]
    }
    return CanvasResizeHandle.allCases
  }
  func transformedSelectionDocument(scale: CGFloat = 1, rotation: Double = 0) -> AnnotationDocument {
    guard let rect = selectedBounds else { return document }
    var updated = document
    let center = CGPoint(x: rect.midX, y: rect.midY)
    let angle = CGFloat(rotation * .pi / 180)
    func point(_ p: CGPoint) -> CGPoint {
      let x = (p.x - center.x) * scale, y = (p.y - center.y) * scale
      return CGPoint(x: center.x + x * cos(angle) - y * sin(angle), y: center.y + x * sin(angle) + y * cos(angle))
    }
    if !selectedImageIDs.isEmpty {
      updated.layers = imageLayers
      for i in updated.layers.indices where selectedImageIDs.contains(updated.layers[i].id) {
        let f = updated.layers[i].frame
        let c = point(CGPoint(x: f.midX, y: f.midY))
        updated.layers[i].frame = CGRect(x: max(0, c.x - f.width * scale / 2), y: max(0, c.y - f.height * scale / 2), width: f.width * scale, height: f.height * scale)
        updated.layers[i].rotation += rotation
      }
      updated.canvasSize = expandedSize(for: updated.layers)
    }
    for i in updated.marks.indices where selectedIDs.contains(updated.marks[i].id) ||
      updated.marks[i].imageID.map({ selectedImageIDs.contains($0) }) == true {
      if [.text, .step, .rectangle, .circle, .spotlight, .erase, .blur, .pixelate].contains(updated.marks[i].tool) {
        let oldCenter = updated.marks[i].rotationCenter
        let newCenter = point(oldCenter)
        updated.marks[i].points = updated.marks[i].points.map { CGPoint(x: newCenter.x + ($0.x - oldCenter.x) * scale, y: newCenter.y + ($0.y - oldCenter.y) * scale) }
        updated.marks[i].rotation += rotation
      } else { updated.marks[i].points = updated.marks[i].points.map(point) }
      if updated.marks[i].tool == .ruler, scale != 1 {
        updated.marks[i].measurementOverride = nil; updated.marks[i].measurementUnit = nil
        if let size = updated.marks[i].textSize { updated.marks[i].textSize = max(1, size * scale) }
      }
      if updated.marks[i].tool == .text { updated.marks[i].fontSize *= scale; if let width = updated.marks[i].textWrapWidth { updated.marks[i].textWrapWidth = width * scale } }
      updated.marks[i].width *= scale
    }
    return updated
  }
  func transformSelection(scale: CGFloat = 1, rotation: Double = 0) {
    let updated = transformedSelectionDocument(scale: scale, rotation: rotation)
    do { try AnnotationRenderer.validateSize(updated.canvasSize ?? bounds.size) }
    catch { message = error.localizedDescription; return }
    replaceDocument(updated, name: NSLocalizedString("Transform selection", comment: ""))
  }
  func duplicationIdentifiers() -> [UUID: UUID] {
    let markIDs = marks.filter { selectedMarkIDs.contains($0.id) || $0.imageID.map { selectedImageIDs.contains($0) } == true }.map(\.id)
    return Dictionary(uniqueKeysWithValues: (markIDs + selectedImageIDs).map { ($0, UUID()) })
  }
  func duplicatedSelectionDocument(by offset: CGSize, identifiers: [UUID: UUID]) -> AnnotationDocument {
    var updated = document
    let layers = imageLayers
    let moved = movingSelectionDocument(by: offset)
    if !selectedImageIDs.isEmpty {
      updated.layers = layers + moved.layers.compactMap { layer in
        guard selectedImageIDs.contains(layer.id), let id = identifiers[layer.id] else { return nil }
        return CanvasImageLayer(id: id, frame: layer.frame, rotation: layer.rotation)
      }
      updated.canvasSize = expandedSize(for: updated.layers)
    }
    updated.marks += moved.marks.compactMap { mark -> AnnotationMark? in
      guard let id = identifiers[mark.id] else { return nil }
      var copy = AnnotationMark(tool: mark.tool, points: mark.points,
        color: mark.color, width: mark.width, text: mark.text, number: mark.number, fontSize: mark.textSize, id: id,
        fillColor: mark.fillColor)
      copy.rotation = mark.rotation
      copy.roundedCorners = mark.roundedCorners
      copy.spotlightShape = mark.spotlightShape
      copy.spotlightMagnificationPercent = mark.spotlightMagnificationPercent
      copy.arrowStyle = mark.arrowStyle
      copy.textBubble = mark.textBubble; copy.textWrapWidth = mark.textWrapWidth
      copy.textBubbleTailAnchor = mark.textBubbleTailAnchor
      copy.stepRoundedRectangle = mark.stepRoundedRectangle
      copy.stepCircularBody = mark.stepCircularBody
      copy.solidRedaction = mark.solidRedaction
      copy.measurementOverride = mark.measurementOverride
      copy.measurementUnit = mark.measurementUnit
      copy.textEffectRects = mark.textEffectRects
      copy.textEffectDetectionRevision = mark.textEffectDetectionRevision
      copy.magnification = mark.magnification
      copy.effectIntensity = mark.effectIntensity
      copy.imageID = mark.imageID.map { identifiers[$0] ?? $0 }
      return copy
    }
    return updated
  }
  func duplicatedImageSources(identifiers: [UUID: UUID]) -> [UUID: CGImage] {
    var images = sourceImages
    for id in selectedImageIDs { if let newID = identifiers[id], let source = sourceImages[id] { images[newID] = source } }
    return images
  }
  func duplicateSelection(by offset: CGSize = CGSize(width: 24, height: 24)) {
    commitPendingText?()
    let ids = duplicationIdentifiers()
    guard !ids.isEmpty else { return }
    let updated = duplicatedSelectionDocument(by: offset, identifiers: ids)
    do {
      try AnnotationRenderer.validateSize(updated.canvasSize ?? bounds.size)
      var copies: [UUID: Data] = [:]
      for id in selectedImageIDs {
        guard let newID = ids[id], let source = sourceImages[id] else { continue }
        copies[newID] = try resources[id] ?? AnnotationRenderer.pngData(for: source)
      }
      resources.merge(copies) { _, new in new }
    } catch { message = error.localizedDescription; return }
    let imageIDs = Set(selectedImageIDs.compactMap { ids[$0] })
    let markIDs = Set(marks.compactMap { ids[$0.id] })
    sourceImages = duplicatedImageSources(identifiers: ids)
    let copies = imageIDs.isEmpty ? updated.marks.filter { markIDs.contains($0.id) } : []
    guard commitDrawing(updated, containing: copies, name: NSLocalizedString("Duplicate editable objects", comment: "")) else { return }
    selectedImageIDs = imageIDs; selectedIDs = markIDs; selectedID = markIDs.count == 1 ? markIDs.first : nil
    selectionRegion = nil
  }
  func pasteEditableObjects(from archive: CanvasArchive) throws {
    let source = try AnnotationSession(archive: archive)
    source.selectedIDs = Set(source.marks.map(\.id))
    source.selectedImageIDs = Set(source.imageLayers.map(\.id))
    let identifiers = source.duplicationIdentifiers()
    guard !identifiers.isEmpty else { throw CanvasDocumentStore.Failure.invalidArchive }
    commitPendingText?()
    let copiedIDs = Set(identifiers.values)
    let hasImages = !source.imageLayers.isEmpty
    let duplicated = source.duplicatedSelectionDocument(by: hasImages ? .zero : CGSize(width: 24, height: 24), identifiers: identifiers)
    var layers = duplicated.layers.filter { copiedIDs.contains($0.id) }
    let imageBounds = layers.map(\.displayBounds).reduce(nil as CGRect?) { $0?.union($1) ?? $1 }
    let origin = imagePasteOrigin
    let offset = imageBounds.map { CGSize(width: origin.x - $0.minX, height: origin.y - $0.minY) } ?? .zero
    for index in layers.indices { layers[index].frame = layers[index].frame.offsetBy(dx: offset.width, dy: offset.height) }
    let layerIDs = Set(layers.map(\.id))
    let marks = duplicated.marks.filter { copiedIDs.contains($0.id) }.map { mark in
      var copy = mark
      copy.mapGeometry { CGPoint(x: $0.x + offset.width, y: $0.y + offset.height) }
      if copy.imageID.map({ !layerIDs.contains($0) }) == true { copy.imageID = nil }
      return copy
    }
    var images: [UUID: CGImage] = [:], data: [UUID: Data] = [:]
    for layer in source.imageLayers {
      guard let id = identifiers[layer.id], let image = source.sourceImages[layer.id], let bytes = source.resources[layer.id] else {
        throw ImageAssetStore.Failure.invalidImage
      }
      images[id] = image; data[id] = bytes
    }
    var updated = document
    updated.layers = imageLayers + layers
    updated.marks += marks
    let size = expandedSize(for: updated.layers)
    updated.canvasSize = marks.reduce(size) {
      CGSize(width: max($0.width, ceil($1.hitBounds.maxX)), height: max($0.height, ceil($1.hitBounds.maxY)))
    }
    try AnnotationRenderer.validateSize(updated.canvasSize!)
    // Commit resources only after the whole incoming document and output size pass validation.
    resources.merge(data) { _, new in new }; sourceImages.merge(images) { _, new in new }
    replaceDocument(updated, name: NSLocalizedString("Duplicate editable objects", comment: ""))
    selectedImageIDs = layerIDs; selectedIDs = Set(marks.map(\.id)); selectedID = marks.count == 1 ? marks.first?.id : nil
    selectionRegion = nil
  }
  func reorderSelection(front: Bool) {
    var updated = document
    let selected = updated.marks.filter { selectedIDs.contains($0.id) }
    let others = updated.marks.filter { !selectedIDs.contains($0.id) }
    updated.marks = front ? others + selected : selected + others
    if !selectedImageIDs.isEmpty {
      let layers = imageLayers, selected = layers.filter { selectedImageIDs.contains($0.id) }, others = layers.filter { !selectedImageIDs.contains($0.id) }
      updated.layers = front ? others + selected : selected + others; updated.canvasSize = bounds.size
    }
    replaceDocument(updated, name: NSLocalizedString("Reorder selection", comment: ""))
  }
  func fillCanvas(aspectFill: Bool = true) {
    var updated = document
    var layers = imageLayers
    guard !layers.isEmpty else { return }

    let targetIndex: Int
    if let selectedID = selectedImageIDs.first, let idx = layers.firstIndex(where: { $0.id == selectedID }) {
      targetIndex = idx
    } else if let primaryIdx = layers.firstIndex(where: { $0.id == primaryID }) {
      targetIndex = primaryIdx
    } else {
      targetIndex = layers.count - 1
    }

    let targetLayer = layers[targetIndex]
    guard targetLayer.frame.width > 0, targetLayer.frame.height > 0 else { return }

    let canvas = document.canvasSize ?? bounds.size
    guard canvas.width > 0, canvas.height > 0 else { return }

    let scaleX = canvas.width / targetLayer.frame.width
    let scaleY = canvas.height / targetLayer.frame.height
    let scale = aspectFill ? max(scaleX, scaleY) : scaleX
    let newWidth = aspectFill ? (targetLayer.frame.width * scale) : canvas.width
    let newHeight = aspectFill ? (targetLayer.frame.height * scale) : canvas.height
    let newX = aspectFill ? ((canvas.width - newWidth) / 2) : 0
    let newY = aspectFill ? ((canvas.height - newHeight) / 2) : 0

    let widthScale = newWidth / targetLayer.frame.width
    let heightScale = newHeight / targetLayer.frame.height

    for i in updated.marks.indices where updated.marks[i].imageID == targetLayer.id {
      updated.marks[i].mapGeometry { pt in
        let normalizedX = (pt.x - targetLayer.frame.minX) / targetLayer.frame.width
        let normalizedY = (pt.y - targetLayer.frame.minY) / targetLayer.frame.height
        return CGPoint(x: newX + normalizedX * newWidth, y: newY + normalizedY * newHeight)
      }
      if updated.marks[i].tool == .text { updated.marks[i].fontSize *= (widthScale + heightScale) / 2; if let width = updated.marks[i].textWrapWidth { updated.marks[i].textWrapWidth = width * (widthScale + heightScale) / 2 } }
      if updated.marks[i].tool == .ruler, let size = updated.marks[i].textSize { updated.marks[i].textSize = max(1, size * (widthScale + heightScale) / 2) }
      updated.marks[i].width *= (widthScale + heightScale) / 2
    }

    layers[targetIndex].frame = CGRect(x: newX, y: newY, width: newWidth, height: newHeight)
    updated.layers = layers
    updated.canvasSize = canvas
    updated.crop = nil
    updated.padding = 0

    do { try AnnotationRenderer.validateSize(canvas) }
    catch { message = error.localizedDescription; return }

    replaceDocument(updated, name: NSLocalizedString("Fill canvas", comment: ""))
    selectedImageIDs = [targetLayer.id]
    selectedIDs = []
    selectedID = nil
  }
  func fitCanvasToImage() {
    var updated = document
    let layers = imageLayers
    guard !layers.isEmpty else { return }

    let targetLayer: CanvasImageLayer
    if let selectedID = selectedImageIDs.first, let layer = layers.first(where: { $0.id == selectedID }) {
      targetLayer = layer
    } else {
      let union = layers.reduce(CGRect.null) { $0.union($1.displayBounds) }
      guard !union.isNull, union.width > 0, union.height > 0 else { return }
      targetLayer = CanvasImageLayer(id: UUID(), frame: union)
    }

    let targetFrame = targetLayer.frame
    guard targetFrame.width > 0, targetFrame.height > 0 else { return }

    let newSize = CGSize(width: ceil(targetFrame.width), height: ceil(targetFrame.height))
    let shiftX = -targetFrame.minX
    let shiftY = -targetFrame.minY

    var newLayers = layers
    for i in newLayers.indices {
      newLayers[i].frame = newLayers[i].frame.offsetBy(dx: shiftX, dy: shiftY)
    }
    for i in updated.marks.indices {
      updated.marks[i].mapGeometry { CGPoint(x: $0.x + shiftX, y: $0.y + shiftY) }
    }

    updated.layers = newLayers
    updated.canvasSize = newSize
    updated.crop = nil
    if !updated.extensionFills.isEmpty {
      let newBounds = CGRect(origin: .zero, size: newSize)
      updated.extensionFills = updated.extensionFills.compactMap { fill in
        let rect = fill.rect.offsetBy(dx: shiftX, dy: shiftY).intersection(newBounds)
        return rect.isEmpty ? nil : CanvasExtensionFill(rect: rect, color: fill.color)
      }
    }

    do { try AnnotationRenderer.validateSize(newSize) }
    catch { message = error.localizedDescription; return }

    replaceDocument(updated, name: NSLocalizedString("Fit canvas to image", comment: ""))
  }
  func tailDocument(for id: UUID, to point: CGPoint) -> AnnotationDocument {
    var updated = document
    guard let index = updated.marks.firstIndex(where: { $0.id == id && ($0.tool == .step || $0.isTextBubble) }) else { return updated }
    if updated.marks[index].isTextBubble {
      updated.marks[index].textBubbleTailAnchor = nil
    }
    var tip = updated.marks[index].rotatedPoint(updated.marks[index].isTextBubble ? point : clamped(point), inverse: true)
    if updated.marks[index].tool == .step { tip = updated.marks[index].constrainedStepTail(to: tip) }
    if updated.marks[index].points.count == 1 { updated.marks[index].points.append(tip) }
    else { updated.marks[index].points[1] = tip }
    return updated
  }
  func stepTailDocument(for id: UUID, to point: CGPoint) -> AnnotationDocument { tailDocument(for: id, to: point) }
  func makeStep(at point: CGPoint) -> AnnotationMark {
    let stepWidth = strokeWidth(for: .step)
    let length = max(7, stepWidth * 3) * 1.45
    let tip: CGPoint
    if let angle = lastStepTailAngle, angle.isFinite {
      tip = CGPoint(x: point.x + cos(angle) * length, y: point.y + sin(angle) * length)
    } else {
      let defaultTip = CGPoint(x: point.x + (point.x - length >= 0 ? -length : length),
                               y: point.y + (point.y + length <= bounds.maxY ? length : -length))
      tip = bounds.contains(point) ? clamped(defaultTip) : defaultTip
    }
    var mark = AnnotationMark(tool: .step, points: [point, tip], color: color(for: .step), width: stepWidth, number: nextStepNumber)
    mark.points[1] = mark.constrainedStepTail(to: tip)
    return mark
  }
  func moveStepTail(_ id: UUID, to point: CGPoint) {
    guard point.x.isFinite, point.y.isFinite else { return }
    let updated = tailDocument(for: id, to: point)
    guard updated != document else { return }
    let bubble = updated.marks.filter { $0.id == id && $0.isTextBubble }
    guard commitDrawing(updated, containing: bubble, name: NSLocalizedString("Move selection", comment: "")) else { return }
    if let mark = marks.first(where: { $0.id == id && $0.tool == .step }), let tip = mark.stepTailTip {
      let center = mark.rotationCenter
      let angle = atan2(Double(tip.y - center.y), Double(tip.x - center.x))
      lastStepTailAngle = angle
    }
  }
  func arrowNodeDocument(id: UUID, index: Int, to point: CGPoint) -> AnnotationDocument {
    var updated = document
    guard point.x.isFinite, point.y.isFinite,
          let i = updated.marks.firstIndex(where: { $0.id == id && $0.tool == .arrow }),
          updated.marks[i].points.indices.contains(index) else { return updated }
    var mark = updated.marks[i].arrowEditingMark
    let point = clamped(point)
    guard mark.points[index] != point else { return updated }
    mark.points[index] = point
    updated.marks[i] = mark
    return updated
  }
  func moveArrowNode(id: UUID, index: Int, to point: CGPoint) {
    replaceDocument(arrowNodeDocument(id: id, index: index, to: point), name: NSLocalizedString("Edit arrow", comment: ""))
  }
  func insertArrowNode(id: UUID, at point: CGPoint, tolerance: CGFloat) {
    guard let i = marks.firstIndex(where: { $0.id == id && $0.tool == .arrow }) else { return }
    var mark = marks[i].arrowEditingMark
    guard let location = mark.arrowGeometry.nearestLocation(to: point, tolerance: tolerance / 28),
          location.distance <= tolerance + mark.arrowGeometry.maxShaftRadius,
          !mark.points.contains(where: { hypot($0.x - location.point.x, $0.y - location.point.y) <= tolerance }) else { return }
    mark.points.insert(clamped(location.point), at: location.insertionIndex)
    var updated = document; updated.marks[i] = mark
    replaceDocument(updated, name: NSLocalizedString("Edit arrow", comment: ""))
  }
  func deleteArrowNode(id: UUID, index: Int) {
    guard let i = marks.firstIndex(where: { $0.id == id && $0.tool == .arrow }),
          index > 0, index < marks[i].points.count - 1 else { return }
    var updated = document
    var mark = marks[i].arrowEditingMark
    mark.points.remove(at: index); updated.marks[i] = mark
    replaceDocument(updated, name: NSLocalizedString("Edit arrow", comment: ""))
  }
  func makeTextBubble(text: String, at point: CGPoint, wrapWidth: CGFloat? = nil) -> AnnotationMark {
    var mark = AnnotationMark(tool: .text, points: [point], color: color(for: .text), width: strokeWidth(for: .text), text: text, fontSize: fontSize)
    mark.textBubble = true
    let minWrap = max(48, (fontSize * 4).rounded())
    let preferredWrap = max(minWrap, min(bounds.width * 0.75, (fontSize * 8.67).rounded()))
    let available = bounds.maxX - point.x - fontSize * 0.4
    let fallbackWidth = available > minWrap ? available : preferredWrap
    mark.textWrapWidth = max(1, wrapWidth ?? max(minWrap, fallbackWidth))
    let rect = mark.textBubbleRect
    let tailOffset = max(8, (fontSize * 0.8).rounded())
    let tailShiftX = max(4, (fontSize * 0.4).rounded())
    let y = rect.maxY + tailOffset <= bounds.maxY ? rect.maxY + tailOffset : rect.minY - tailOffset
    let tailTip = CGPoint(x: rect.midX + min(tailShiftX, rect.width * 0.15), y: y)
    mark.points.append(bounds.contains(point) ? clamped(tailTip) : tailTip)
    return mark
  }

  func setMagnification(_ value: CGFloat?, for id: UUID) {
    var updated = document
    guard let index = updated.marks.firstIndex(where: { $0.id == id && $0.tool.isShape && $0.solidRedaction != true }),
          value == nil || value?.isFinite == true else { return }
    updated.marks[index].magnification = value.map { min(4, max(1.5, $0)) }
    replaceDocument(updated, name: NSLocalizedString("Magnifier", comment: ""))
  }

  func setSpotlightShape(_ shape: AnnotationSpotlightShape, for id: UUID) {
    var updated = document
    guard let index = updated.marks.firstIndex(where: { $0.id == id && $0.tool == .spotlight }) else { return }
    updated.marks[index].spotlightShape = shape
    replaceDocument(updated, name: NSLocalizedString("Spotlight", comment: ""))
  }

  func editableSpotlight(for scope: AnnotationTool) -> AnnotationMark? {
    guard scope == .spotlight || scope == .select, selectionRegion == nil, selectedImageIDs.isEmpty,
          selectedMarks.count == 1, let mark = selectedMarks.first, mark.tool == .spotlight else { return nil }
    return mark
  }

  func spotlightMagnification(for id: UUID?) -> Int {
    guard let id else { return newSpotlightMagnification }
    if let adjustment = spotlightMagnificationAdjustment, adjustment.id == id { return adjustment.percent }
    return marks.first(where: { $0.id == id })?.spotlightMagnificationPercent ?? 0
  }

  func beginSpotlightMagnificationAdjustment(for id: UUID?) {
    cancelSpotlightMagnificationAdjustment()
    if let id { spotlightMagnificationAdjustment = (id, spotlightMagnification(for: id)) }
  }

  func endSpotlightMagnificationAdjustment() {
    guard let adjustment = spotlightMagnificationAdjustment else { return }
    cancelSpotlightMagnificationAdjustment()
    setSpotlightMagnification(adjustment.percent, for: adjustment.id, showsFeedback: false)
  }

  @discardableResult func cancelSpotlightMagnificationAdjustment() -> Bool {
    let wasAdjusting = spotlightMagnificationAdjustment != nil
    spotlightMagnificationAdjustment = nil
    spotlightMagnificationFeedbackTask?.cancel()
    spotlightMagnificationFeedbackTask = nil
    spotlightMagnificationFeedbackID = nil
    return wasAdjusting
  }

  func setSpotlightMagnification(_ requestedPercent: Int, for id: UUID?, showsFeedback: Bool = true) {
    let range = AnnotationMark.spotlightMagnificationRange
    let percent = min(range.upperBound, max(range.lowerBound, requestedPercent))
    guard percent != spotlightMagnification(for: id) else { return }
    guard let id else { newSpotlightMagnification = percent; return }
    if spotlightMagnificationAdjustment?.id == id {
      spotlightMagnificationAdjustment = (id, percent)
      showSpotlightMagnificationFeedback(for: id)
      return
    }
    var updated = document
    guard let index = updated.marks.firstIndex(where: { $0.id == id && $0.tool == .spotlight }) else { return }
    updated.marks[index].spotlightMagnificationPercent = percent == 0 ? nil : percent
    replaceDocument(updated, name: NSLocalizedString("Magnification", comment: ""))
    if showsFeedback { showSpotlightMagnificationFeedback(for: id) }
  }

  private func showSpotlightMagnificationFeedback(for id: UUID) {
    spotlightMagnificationFeedbackTask?.cancel()
    spotlightMagnificationFeedbackID = id
    spotlightMagnificationFeedbackTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
      self?.spotlightMagnificationFeedbackID = nil
      self?.spotlightMagnificationFeedbackTask = nil
    }
  }

  func editText(id: UUID, text: String) {
    var updated = document
    guard let i = updated.marks.firstIndex(where: { $0.id == id && $0.tool == .text }) else { return }
    let oldRect = updated.marks[i].isTextBubble ? updated.marks[i].textBubbleRect : nil
    let oldEdge = updated.marks[i].isTextBubble ? updated.marks[i].resolvedTextBubbleTailAnchor.edge : nil
    updated.marks[i].text = text
    if let oldRect, let oldEdge, updated.marks[i].points.count > 1 {
      let newRect = updated.marks[i].textBubbleRect
      let delta = AnnotationMark.textBubbleEdgeDisplacement(from: oldRect, to: newRect, edge: oldEdge)
      updated.marks[i].points[1].x += delta.dx
      updated.marks[i].points[1].y += delta.dy
    }
    commitDrawing(updated, containing: [updated.marks[i]], name: NSLocalizedString("Edit text", comment: ""))
  }
  private func transformImage(
    width: Int,
    height: Int,
    actionName: String,
    draw: (CGContext) -> Void,
    mapPoint: (CGPoint) -> CGPoint
  ) {
    guard let context = CGContext.makeSRGB(width: width, height: height) else { return }
    context.saveGState()
    draw(context)
    context.restoreGState()
    guard let transformed = context.makeImage() else { return }

    var updated = document
    for i in updated.marks.indices {
      updated.marks[i].mapGeometry(mapPoint)
    }
    let grouping = undoManager.groupingLevel == 0
    if grouping { undoManager.beginUndoGrouping() }
    let oldImage = image
    let currentPrimaryID = primaryID
    undoManager.registerUndo(withTarget: self) { target in
      target.sourceImages[currentPrimaryID] = oldImage
      target.image = oldImage
    }
    undoManager.setActionName(actionName)
    if grouping { undoManager.endUndoGrouping() }
    sourceImages[currentPrimaryID] = transformed
    image = transformed
    replaceDocument(updated, name: actionName)
  }

  func flipImage(horizontal: Bool = true) {
    let w = image.width, h = image.height
    transformImage(
      width: w,
      height: h,
      actionName: NSLocalizedString("Flip image", comment: ""),
      draw: { context in
        if horizontal {
          context.translateBy(x: CGFloat(w), y: 0)
          context.scaleBy(x: -1, y: 1)
        } else {
          context.translateBy(x: 0, y: CGFloat(h))
          context.scaleBy(x: 1, y: -1)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      },
      mapPoint: horizontal
        ? { CGPoint(x: CGFloat(w) - $0.x, y: $0.y) }
        : { CGPoint(x: $0.x, y: CGFloat(h) - $0.y) }
    )
  }

  func rotateImage(clockwise: Bool = true) {
    cancelPrivacyRedaction()
    let w = image.width, h = image.height
    transformImage(
      width: h,
      height: w,
      actionName: NSLocalizedString("Rotate image", comment: ""),
      draw: { context in
        if clockwise {
          context.translateBy(x: CGFloat(h), y: 0)
          context.rotate(by: .pi / 2)
        } else {
          context.translateBy(x: 0, y: CGFloat(w))
          context.rotate(by: -.pi / 2)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      },
      mapPoint: clockwise
        ? { CGPoint(x: CGFloat(h) - $0.y, y: $0.x) }
        : { CGPoint(x: $0.y, y: CGFloat(w) - $0.x) }
    )
  }

  var editableImageEffect: AnnotationMark? {
    guard selectedImageIDs.isEmpty, selectedMarks.count == 1, let mark = selectedMarks.first,
      [.blur, .pixelate, .erase].contains(mark.tool),
      tool == .select || tool == mark.tool || selectionRegion != nil,
      selectionRegion == nil || selectionRegion.map({ region in
        abs(region.minX - mark.rect.minX) < 0.001 && abs(region.minY - mark.rect.minY) < 0.001 &&
        abs(region.width - mark.rect.width) < 0.001 && abs(region.height - mark.rect.height) < 0.001
      }) == true else { return nil }
    return mark
  }
  var selectedRegionEffect: AnnotationMark? { selectionRegion == nil ? nil : editableImageEffect }
  func editSelectedImageEffectRegion() {
    guard privacyReview == nil, let mark = editableImageEffect, mark.solidRedaction != true else { return }
    selectionRegion = mark.rect
  }
  var imageEffectIntensity: CGFloat {
    if imageEffectAdjustmentID == editableImageEffect?.id, let value = imageEffectIntensityPreview { return value }
    return editableImageEffect?.resolvedEffectIntensity ?? ([.blur, .pixelate, .erase].contains(tool)
      ? preferredEffectIntensity(tool) : selectionIntensity)
  }
  func preferredEffectIntensity(_ tool: AnnotationTool, textOnly: Bool = false) -> CGFloat {
    effectDefaults.value(AnnotationEffectDefaults.kind(tool, textOnly: textOnly))
  }
  var isAdjustingImageEffect: Bool { imageEffectAdjustmentID != nil }
  var renderingDocument: AnnotationDocument {
    var preview = document
    if let id = imageEffectAdjustmentID, let value = imageEffectIntensityPreview,
       let index = preview.marks.firstIndex(where: { $0.id == id }) { preview.marks[index].effectIntensity = value }
    if let adjustment = spotlightMagnificationAdjustment,
       let index = preview.marks.firstIndex(where: { $0.id == adjustment.id }) {
      preview.marks[index].spotlightMagnificationPercent = adjustment.percent == 0 ? nil : adjustment.percent
    }
    return preview
  }
  func beginImageEffectAdjustment() {
    endImageEffectAdjustment()
    imageEffectAdjustmentID = editableImageEffect?.id
    imageEffectIntensityPreview = editableImageEffect?.resolvedEffectIntensity
  }
  func cancelImageEffectAdjustment() { imageEffectAdjustmentID = nil; imageEffectIntensityPreview = nil }
  func endImageEffectAdjustment() {
    let id = imageEffectAdjustmentID, value = imageEffectIntensityPreview
    cancelImageEffectAdjustment()
    if let id, let value, editableImageEffect?.id == id { setImageEffectIntensity(value) }
  }
  func setImageEffectIntensity(_ value: CGFloat) {
    guard value.isFinite else { return }
    let value = min(40, max(2, value))
    if let id = imageEffectAdjustmentID, editableImageEffect?.id == id { imageEffectIntensityPreview = value; return }
    selectionIntensity = value
    let current = editableImageEffect
    effectDefaults.set(value, for: AnnotationEffectDefaults.kind(current?.tool ?? tool, textOnly: current?.textEffectRects != nil))
    guard let mark = editableImageEffect, mark.resolvedEffectIntensity != value,
      let index = marks.firstIndex(where: { $0.id == mark.id }) else { return }
    var updated = document; updated.marks[index].effectIntensity = value
    replaceDocument(updated, name: NSLocalizedString("Change annotation style", comment: ""))
  }
  func selectAllMarks() {
    select(nil)
    selectedIDs = Set(marks.map(\.id))
  }

  @discardableResult func handleToolShortcut(_ char: Character) -> Bool {
    if let digit = char.wholeNumberValue, (0...9).contains(digit), !isEditingAnnotation,
       privacyReview == nil, selectionRegion == nil {
      let selected = editableSpotlight(for: tool)
      if selected != nil || tool == .spotlight {
        setSpotlightMagnification(digit * 10, for: selected?.id)
        return true
      }
    }
    switch char {
    case "v": commitPendingText?(); tool = .select; return true
    case "a": commitPendingText?(); tool = .arrow; return true
    case "s": commitPendingText?(); tool = .spotlight; return true
    case "r": commitPendingText?(); tool = .rectangle; return true
    case "c": commitPendingText?(); tool = .circle; return true
    case "d": commitPendingText?(); tool = .freeDraw; return true
    case "t": commitPendingText?(); tool = .text; return true
    case "h": commitPendingText?(); tool = .highlighter; return true
    case "b": activateTool(.blur); return true
    case "m": activateTool(.pixelate); return true
    case "e": commitPendingText?(); tool = .step; return true
    case "l": commitPendingText?(); tool = .ruler; return true
    case "k": commitPendingText?(); tool = .crop; return true
    case "o": requestRecognition(); return true
    case "i": commitPendingText?(); tool = .eyedropper; return true
    case "n": requestAppendScreenshot(); return true
    default: return false
    }
  }

  func activateTool(_ next: AnnotationTool) {
    commitPendingText?(); endImageEffectAdjustment()
    cancelTextDetection()
    if [.blur, .pixelate, .erase].contains(next), selectionRegion == nil, let mark = editableImageEffect {
      selectionRegion = mark.rect
    }
    if next == .erase, selectionRegion == nil {
      return
    } else if [.blur, .pixelate, .erase].contains(next), selectionRegion != nil {
      let current = selectedRegionEffect
      let intensity = current?.tool == next && current?.textEffectRects == nil
        ? imageEffectIntensity : preferredEffectIntensity(next)
      applyImageEffectToSelection(next, intensity: intensity)
    } else { tool = next }
  }
  private func applyImageEffectToSelection(_ effect: AnnotationTool, intensity: CGFloat) {
    endImageEffectAdjustment(); cancelTextDetection()
    guard let region = selectionRegion else { return }
    let rect = region.integral.intersection(bounds)
    guard rect.width >= 1, rect.height >= 1 else { return }
    let existing = selectedRegionEffect
    var mark = AnnotationMark(tool: effect, points: [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)],
      id: existing?.id ?? UUID(), intensity: min(40, max(2, intensity)))
    mark.imageID = existing?.imageID ?? imageLayers.last(where: { $0.frame.contains(rect.origin) })?.id
    mark.rotation = existing?.rotation ?? 0
    if let index = marks.firstIndex(where: { $0.id == mark.id }) {
      var updated = document; updated.marks[index] = mark
      replaceDocument(updated, name: NSLocalizedString(effect.title, comment: ""))
    } else { add(mark) }
    selectedID = mark.id; selectedIDs = [mark.id]; selectedImageIDs = []
    effectDefaults.set(mark.resolvedEffectIntensity, for: AnnotationEffectDefaults.kind(effect))
    selectionRegion = rect; selectionIntensity = mark.resolvedEffectIntensity; tool = effect
  }
  func applyBlurToSelection(intensity: CGFloat) { applyImageEffectToSelection(.blur, intensity: intensity) }
  func applyPixelateToSelection(intensity: CGFloat) { applyImageEffectToSelection(.pixelate, intensity: intensity) }

  func boundedRegion(_ rect: CGRect, by delta: CGSize) -> CGRect {
    rect.offsetBy(dx: min(max(delta.width, -rect.minX), bounds.maxX - rect.maxX),
                  dy: min(max(delta.height, -rect.minY), bounds.maxY - rect.maxY))
  }
  func regionPreviewDocument(for rect: CGRect) -> AnnotationDocument {
    var updated = renderingDocument
    guard let mark = selectedRegionEffect, let index = updated.marks.firstIndex(where: { $0.id == mark.id }) else { return updated }
    updated.marks[index].points = [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)]
    return updated
  }
  func moveSelectionRegion(to rect: CGRect, actionName: String = "Move selection") {
    let rect = rect.standardized.intersection(bounds)
    guard rect.width >= 1, rect.height >= 1 else { return }
    if let id = privacyReview?.activeID,
       let index = privacyReview?.candidates.firstIndex(where: { $0.id == id }) {
      privacyReview?.candidates[index].rect = rect
      selectionRegion = rect
      refreshSensitiveCountdown()
      return
    }
    if let effect = selectedRegionEffect {
      replaceDocument(regionPreviewDocument(for: rect), name: NSLocalizedString(actionName, comment: ""))
      selectedID = effect.id; selectedIDs = [effect.id]; selectedImageIDs = []
      selectionRegion = marks.first(where: { $0.id == effect.id })?.rect
    } else { selectRegion(rect) }
  }

  func applyBlurTextToSelection(intensity: CGFloat) { startTextEffect(.blur, intensity: intensity) }

  func applyEraseToSelection(intensity: CGFloat) { applyImageEffectToSelection(.erase, intensity: intensity) }

  func deleteSelectedImageEffect() {
    endImageEffectAdjustment()
    guard let effect = selectedRegionEffect else { return }
    var updated = document
    updated.marks.removeAll { $0.id == effect.id }
    replaceDocument(updated, name: NSLocalizedString("Remove effect", comment: ""))
    selectedID = nil; selectedIDs = []; selectedImageIDs = []; selectionRegion = nil
  }

  func applyEraseTextToSelection(intensity: CGFloat) { startTextEffect(.erase, intensity: intensity) }
  func requestAppendScreenshot() {
    guard !ModuleCoordinator.shared.isCapturing else { return }
    commitPendingText?()
    onAppendScreenshot?()
  }
  func requestRecognition() {
    guard textDetectionEnabled, Preferences[.ocrModuleEnabled], !isRecognizing, let onRecognize else { return }
    commitPendingText?(); endImageEffectAdjustment()
    let region = selectionRegion
    tool = .select; isRecognizing = true
    onRecognize(region)
  }
  func cancelRecognition() {
    onCancelRecognition?()
    isRecognizing = false
  }
  func setOCRAvailability(_ enabled: Bool) {
    textDetectionEnabled = enabled
    if !enabled {
      sensitivePreviewSnapshot = nil
      cancelRecognition()
      cancelTextDetection()
      if privacyReview?.kind == .sensitiveText || sensitiveState == .scanning { cancelPrivacyRedaction() }
      if tool == .ocr { tool = .select }
    }
  }
  func cancelTextDetection() {
    textDetectionTask?.cancel(); textDetectionTask = nil
    textDetectionID = nil; isDetectingText = false
  }
  func startTextEffect(_ tool: AnnotationTool, intensity: CGFloat,
                       detect: (@MainActor (CGImage) async throws -> [CGRect])? = nil) {
    guard textDetectionEnabled, Preferences[.ocrModuleEnabled] else { return }
    endImageEffectAdjustment(); cancelTextDetection()
    if let effect = selectedRegionEffect, effect.textEffectRects != nil,
       effect.textEffectDetectionRevision == AnnotationMark.currentTextEffectDetectionRevision,
       let index = marks.firstIndex(where: { $0.id == effect.id }) {
      var mark = AnnotationMark(tool: tool, points: effect.points, color: effect.color, width: effect.width,
                                id: effect.id, intensity: min(40, max(2, intensity)))
      mark.imageID = effect.imageID; mark.rotation = effect.rotation; mark.textEffectRects = effect.textEffectRects
      mark.textEffectDetectionRevision = effect.textEffectDetectionRevision
      var updated = document
      updated.marks[index] = mark
      replaceDocument(updated, name: NSLocalizedString(tool == .blur ? "Blur Text" : "Erase Text", comment: ""))
      effectDefaults.set(mark.resolvedEffectIntensity, for: AnnotationEffectDefaults.kind(tool, textOnly: true))
      self.tool = tool
      return
    }
    textDetectionTask = Task { [weak self] in
      await self?.applyTextEffect(tool, intensity: intensity, detect: detect ?? AnnotationSession.detectTextBoxes)
    }
  }
  func applyTextEffect(_ tool: AnnotationTool, intensity: CGFloat,
                       detect: @MainActor (CGImage) async throws -> [CGRect]) async {
    guard textDetectionEnabled, Preferences[.ocrModuleEnabled], !Task.isCancelled, let region = selectionRegion else { return }
    endImageEffectAdjustment()
    let existing = selectedRegionEffect
    let clamped = region.integral.intersection(bounds), startingRevision = revision
    guard clamped.width >= 1, clamped.height >= 1, let cropped = image.cropping(to: clamped) else { return }
    let operationID = UUID()
    textDetectionID = operationID; isDetectingText = true
    defer {
      if textDetectionID == operationID { textDetectionID = nil; isDetectingText = false }
    }
    do {
      let boxes = try await detect(cropped)
      try Task.checkCancellation()
      guard textDetectionEnabled, Preferences[.ocrModuleEnabled], textDetectionID == operationID, revision == startingRevision, selectionRegion == region else { return }
      let rects = boxes.compactMap { box -> CGRect? in
        let rect = CGRect(x: clamped.minX + box.minX - 2, y: clamped.minY + box.minY - 2,
                          width: box.width + 4, height: box.height + 4).intersection(clamped)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        return CGRect(x: (rect.minX - clamped.minX) / clamped.width, y: (rect.minY - clamped.minY) / clamped.height,
                      width: rect.width / clamped.width, height: rect.height / clamped.height)
      }
      guard !rects.isEmpty else { message = NSLocalizedString("No text found in this region.", comment: ""); return }
      var mark = AnnotationMark(tool: tool, points: [clamped.origin, CGPoint(x: clamped.maxX, y: clamped.maxY)],
                                id: existing?.id ?? UUID(), intensity: min(40, max(2, intensity)))
      mark.imageID = existing?.imageID ?? imageLayers.last(where: { $0.frame.contains(clamped.origin) })?.id
      mark.rotation = existing?.rotation ?? 0
      mark.textEffectRects = rects
      mark.textEffectDetectionRevision = AnnotationMark.currentTextEffectDetectionRevision
      var updated = document
      if let index = updated.marks.firstIndex(where: { $0.id == mark.id }) { updated.marks[index] = mark }
      else { updated.marks.append(mark) }
      replaceDocument(updated, name: NSLocalizedString(tool == .blur ? "Blur Text" : "Erase Text", comment: ""))
      selectedIDs = [mark.id]; selectedID = mark.id; selectedImageIDs = []
      effectDefaults.set(mark.resolvedEffectIntensity, for: AnnotationEffectDefaults.kind(tool, textOnly: true))
      selectionRegion = clamped; selectionIntensity = mark.resolvedEffectIntensity; self.tool = tool
    } catch is CancellationError {
      // Cancellation preserves the selection and all existing pixels.
    } catch {
      if textDetectionEnabled, textDetectionID == operationID { message = error.localizedDescription }
    }
  }
  private static func detectTextBoxes(for cropped: CGImage) async throws -> [CGRect] {
    let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("firr-ocr-boxes-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: tempURL) }
    try await OCRService.prepare(image: cropped, at: tempURL)
    let boxes = try await OCRWorkerClient.detectBoxes(url: tempURL)
    let w = CGFloat(cropped.width), h = CGFloat(cropped.height)
    let raw = boxes.map { CGRect(x: CGFloat($0.x) * w, y: CGFloat($0.y) * h, width: CGFloat($0.width) * w, height: CGFloat($0.height) * h) }
    return expandInlineGlyphs(in: cropped, boxes: raw)
  }
  private static func expandInlineGlyphs(in image: CGImage, boxes: [CGRect]) -> [CGRect] {
    guard !boxes.isEmpty else { return [] }
    let w = image.width, h = image.height
    guard w > 0, h > 0,
          let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
          let data = context.data else { return boxes }
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    func pixelColor(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
      let cx = max(0, min(w - 1, x)), cy = max(0, min(h - 1, y))
      let idx = (cy * w + cx) * 4
      return (Int(pixels[idx]), Int(pixels[idx + 1]), Int(pixels[idx + 2]))
    }
    func colorDiff(_ c1: (r: Int, g: Int, b: Int), _ c2: (r: Int, g: Int, b: Int)) -> Int {
      abs(c1.r - c2.r) + abs(c1.g - c2.g) + abs(c1.b - c2.b)
    }

    var expanded = boxes
    for i in expanded.indices {
      let b = expanded[i]
      let bx1 = Int(b.minX), bx2 = Int(b.maxX)
      let by1 = Int(b.minY), by2 = Int(b.maxY)
      guard bx2 > bx1, by2 > by1 else { continue }

      var bgSamples: [(r: Int, g: Int, b: Int)] = []
      for x in stride(from: max(0, bx1 - 8), to: min(w, bx2 + 8), by: max(1, (bx2 - bx1) / 12)) {
        if by1 >= 2 { bgSamples.append(pixelColor(x, by1 - 2)) }
        if by2 + 1 < h { bgSamples.append(pixelColor(x, by2 + 1)) }
      }
      guard !bgSamples.isEmpty else { continue }
      let bg = (
        r: bgSamples.map(\.r).reduce(0, +) / bgSamples.count,
        g: bgSamples.map(\.g).reduce(0, +) / bgSamples.count,
        b: bgSamples.map(\.b).reduce(0, +) / bgSamples.count
      )

      var newMaxX = bx2
      let maxRight = min(w, bx2 + max(60, Int(b.height * 3)))
      for x in bx2..<maxRight {
        var hasFg = false
        for y in by1...by2 {
          if colorDiff(pixelColor(x, y), bg) > 25 {
            hasFg = true; break
          }
        }
        if hasFg {
          newMaxX = x + 1
        } else if x - newMaxX > 16 {
          break
        }
      }

      var newMinX = bx1
      let maxLeft = max(0, bx1 - max(60, Int(b.height * 3)))
      for x in stride(from: bx1 - 1, through: maxLeft, by: -1) {
        var hasFg = false
        for y in by1...by2 {
          if colorDiff(pixelColor(x, y), bg) > 25 {
            hasFg = true; break
          }
        }
        if hasFg {
          newMinX = x
        } else if newMinX - x > 16 {
          break
        }
      }

      if newMinX < bx1 || newMaxX > bx2 {
        expanded[i] = CGRect(x: CGFloat(newMinX), y: b.minY, width: CGFloat(newMaxX - newMinX), height: b.height)
      }
    }

    var merged: [CGRect] = []
    for box in expanded.sorted(by: { $0.minX < $1.minX }) {
      if let last = merged.last,
         abs(last.midY - box.midY) < max(last.height, box.height) * 0.5,
         box.minX <= last.maxX + 8 {
        merged[merged.count - 1] = last.union(box)
      } else {
        merged.append(box)
      }
    }
    return merged
  }
  nonisolated struct DraftSnapshot: @unchecked Sendable {
    let primaryID: UUID
    let resources: [UUID: Data]
    let missingImages: [(UUID, CGImage)]
    let timeline: [AnnotationDocument]
    let index: Int
  }

  func prepareDraftSnapshot() -> DraftSnapshot {
    endImageEffectAdjustment()
    var missing: [(UUID, CGImage)] = []
    var seen = Set<UUID>()
    func enqueue(_ id: UUID) {
      guard resources[id] == nil, seen.insert(id).inserted, let img = sourceImages[id] else { return }
      missing.append((id, img))
    }
    enqueue(initialPrimaryID)
    enqueue(primaryID)
    for doc in timeline {
      if let pid = doc.primaryLayerID { enqueue(pid) }
    }
    return DraftSnapshot(
      primaryID: initialPrimaryID,
      resources: resources,
      missingImages: missing,
      timeline: timeline,
      index: timelineIndex
    )
  }

  func cacheEncodedResources(_ encoded: [UUID: Data]) {
    for (id, data) in encoded where resources[id] == nil && sourceImages[id] != nil {
      resources[id] = data
    }
  }

  func cacheEncodedResource(_ data: Data, ifMatching image: CGImage) {
    for (id, source) in sourceImages where source === image && resources[id] == nil {
      resources[id] = data
    }
  }

  func cachedResource(for image: CGImage) -> Data? {
    for (id, source) in sourceImages where source === image {
      if let data = resources[id] { return data }
    }
    return nil
  }

  func archive() throws -> CanvasArchive {
    endImageEffectAdjustment()
    if resources[initialPrimaryID] == nil, let original = sourceImages[initialPrimaryID] {
      resources[initialPrimaryID] = try AnnotationRenderer.pngData(for: original)
    }
    if resources[primaryID] == nil, let current = sourceImages[primaryID] {
      resources[primaryID] = try AnnotationRenderer.pngData(for: current)
    }
    for doc in timeline {
      if let pid = doc.primaryLayerID, resources[pid] == nil, let img = sourceImages[pid] {
        resources[pid] = try AnnotationRenderer.pngData(for: img)
      }
    }
    return CanvasArchive(primaryID: initialPrimaryID, resources: resources, timeline: timeline, index: timelineIndex)
  }
  convenience init(archive: CanvasArchive) throws {
    let archive = try archive.validated()
    guard let data = archive.resources[archive.primaryID] else { throw ImageAssetStore.Failure.invalidImage }
    try self.init(image: AnnotationEditorCoordinator.decode(data), primaryID: archive.primaryID)
    resources = archive.resources
    for (id, data) in resources { sourceImages[id] = try AnnotationEditorCoordinator.decode(data) }
    timeline = archive.timeline
    document = timeline[0]; rebuildImage()
    for index in timeline.indices.dropFirst() { applyTimeline(index, name: NSLocalizedString("Edit canvas", comment: "")) }
    for _ in archive.index..<(timeline.count - 1) { undoManager.undo() }
    if let r = document.imageCornerRadius, r > 0 { preferredImageCornerRadius = r }
    exportedDocument = document
  }
}
