import AppKit

nonisolated enum AnnotationTool: String, CaseIterable, Identifiable, Codable, Sendable {
  case select, arrow, text, rectangle, circle, step, line, highlighter, blur, pixelate, erase, crop, ocr, eyedropper, spotlight, freeDraw, ruler, capture
  static var availableTools: [Self] { allCases.filter { $0 != .line && $0 != .erase } }
  var id: Self { self }
  var isShape: Bool { self == .rectangle || self == .circle }
  var isShapeOrArrow: Bool { isShape || self == .arrow }
  var isShapeOrDrawnTool: Bool { isShape || self == .arrow || self == .freeDraw || self == .spotlight }
  var supportsStrokeDrag: Bool {
    switch self {
    case .rectangle, .circle, .arrow, .spotlight, .freeDraw, .line: true
    default: false
    }
  }
  var extendsCanvas: Bool {
    switch self {
    case .arrow, .text, .rectangle, .circle, .step, .line, .highlighter, .spotlight, .freeDraw, .ruler: true
    default: false
    }
  }
  var title: String {
    switch self {
    case .select: "Select annotation"
    case .arrow: "Arrow"
    case .text: "Text annotation"
    case .rectangle: "Rounded rectangle"
    case .circle: "Ellipse"
    case .step: "Step marker"
    case .freeDraw: "Free draw"
    case .line: "Line"
    case .highlighter: "Highlighter"
    case .blur: "Blur"
    case .pixelate: "Pixelate"
    case .erase: "Erase"
    case .crop: "Crop image"
    case .ruler: "Measure distance"
    case .ocr: "Copy text"
    case .spotlight: "Spotlight"
    case .eyedropper: "Pick color"
    case .capture: "Add screenshot"
    }
  }
  var symbol: String {
    switch self {
    case .select: "location"
    case .arrow: "arrow.up.right"
    case .text: "character.cursor.ibeam"
    case .rectangle: "rectangle"
    case .circle: "circle"
    case .step: "ellipsis.message"
    case .freeDraw: "pencil.tip"
    case .line: "line.diagonal"
    case .highlighter: "highlighter"
    case .blur: "drop.halffull"
    case .pixelate: "app.background.dotted"
    case .erase: "eraser"
    case .crop: "crop"
    case .ruler: "ruler"
    case .ocr: "text.viewfinder"
    case .spotlight: "wand.and.rays"
    case .eyedropper: "eyedropper"
    case .capture: "square.split.2x1"
    }
  }
  var shortcut: String {
    switch self {
    case .select: "V"
    case .arrow: "A"
    case .text: "T"
    case .rectangle: "R"
    case .circle: "C"
    case .step: "E"
    case .freeDraw: "D"
    case .line: ""
    case .highlighter: "H"
    case .blur: "B"
    case .pixelate: "M"
    case .erase: ""
    case .crop: "K"
    case .ruler: "L"
    case .ocr: "O"
    case .spotlight: "S"
    case .eyedropper: "I"
    case .capture: "N"
    }
  }
  var shortTitle: String {
    switch self {
    case .select: "Select"
    case .text: "Text"
    case .step: "Step"
    case .crop: "Crop"
    case .ruler: "Ruler"
    case .ocr: "OCR"
    case .eyedropper: "Eyedropper"
    default: title
    }
  }
  var tooltip: String {
    NSLocalizedString(shortTitle, comment: "") + (shortcut.isEmpty ? "" : "(\(shortcut))")
  }
}

nonisolated enum AnnotationSpotlightShape: String, Codable, CaseIterable, Identifiable, Sendable, PreferenceValue {
  case rectangle, circle
  var id: Self { self }
  var tool: AnnotationTool { self == .rectangle ? .rectangle : .circle }
  static func readPreference(_ object: Any) -> Self? { (object as? String).flatMap(Self.init(rawValue:)) }
  var preferenceObject: Any { rawValue }
}

nonisolated enum CaptureCornerStyle: String, Codable, CaseIterable, Identifiable, Sendable, PreferenceValue {
  case rounded, square
  static let pointRadius: CGFloat = 8
  var id: Self { self }
  var title: String {
    switch self {
    case .rounded: "Rounded corners"
    case .square: "Square corners"
    }
  }
  static func pixelRadius(for scale: CGFloat) -> CGFloat {
    let resolved = scale.isFinite && scale > 0 ? scale : 2
    return min(64, max(pointRadius, (pointRadius * resolved).rounded()))
  }
  static func readPreference(_ object: Any) -> Self? { (object as? String).flatMap(Self.init(rawValue:)) }
  var preferenceObject: Any { rawValue }
}

nonisolated enum AnnotationArrowStyle: String, Codable, CaseIterable, Identifiable, Sendable, PreferenceValue {
  case line, tapered
  var id: Self { self }
  var title: String {
    switch self {
    case .line: "Line arrow"
    case .tapered: "Tapered arrow"
    }
  }
  static func readPreference(_ object: Any) -> Self? { (object as? String).flatMap(Self.init(rawValue:)) }
  var preferenceObject: Any { rawValue }
}

/// Computes image-proportional default sizes and control ranges from pixel dimensions.
/// Baseline scale 1.0 corresponds to an effective extent of 1000 px (e.g. a 1200×800 image).
/// Extreme aspect ratios (such as scrolling captures or narrow banners) cap the long side
/// at 2× the short side so annotations remain proportional to the visible content.
nonisolated struct AnnotationScaleMetrics: Equatable, Sendable {
  static let baselineExtent: CGFloat = 1000
  static let minimumScale: CGFloat = 0.55
  static let maximumScale: CGFloat = 8.0

  static let baseStrokeWidth: CGFloat = 5
  static let baseRulerWidth: CGFloat = 3
  static let baseStepWidth: CGFloat = 6
  static let baseFontSize: CGFloat = 36
  static let baseMeasurementFontSize: CGFloat = 14

  static let baseMaxStrokeWidth: CGFloat = 40
  static let baseMinFontSize: CGFloat = 8
  static let baseMaxFontSize: CGFloat = 144

  let imageSize: CGSize
  let effectiveExtent: CGFloat
  let scale: CGFloat

  init(imageSize: CGSize) {
    let w = imageSize.width.isFinite && imageSize.width > 0 ? imageSize.width : Self.baselineExtent
    let h = imageSize.height.isFinite && imageSize.height > 0 ? imageSize.height : Self.baselineExtent
    let shortSide = min(w, h)
    let cappedLongSide = min(max(w, h), shortSide * 2)
    let extent = sqrt(shortSide * cappedLongSide)
    self.imageSize = CGSize(width: w, height: h)
    self.effectiveExtent = extent
    self.scale = min(Self.maximumScale, max(Self.minimumScale, extent / Self.baselineExtent))
  }

  static func baseStrokeWidth(for tool: AnnotationTool) -> CGFloat {
    switch tool {
    case .ruler: baseRulerWidth
    case .step: baseStepWidth
    default: baseStrokeWidth
    }
  }

  func strokeWidthRange(for tool: AnnotationTool) -> ClosedRange<CGFloat> {
    let lower: CGFloat = tool.isShape ? 0 : 1
    let upper = max(14, (Self.baseMaxStrokeWidth * scale).rounded())
    return lower...upper
  }

  var fontSizeRange: ClosedRange<CGFloat> {
    let upper = max(48, (Self.baseMaxFontSize * scale).rounded())
    return Self.baseMinFontSize...upper
  }

  func scaledStrokeWidth(from normalized: CGFloat, for tool: AnnotationTool) -> CGFloat {
    guard normalized.isFinite else { return defaultStrokeWidth(for: tool) }
    if tool.isShape && normalized <= 0 { return 0 }
    let upper = max(Self.baseMaxStrokeWidth, strokeWidthRange(for: tool).upperBound)
    return min(upper, max(1, (normalized * scale).rounded()))
  }

  func normalizedStrokeWidth(from pixelWidth: CGFloat, for tool: AnnotationTool) -> CGFloat {
    guard pixelWidth.isFinite else { return Self.baseStrokeWidth(for: tool) }
    if tool.isShape && pixelWidth <= 0 { return 0 }
    let minWidth: CGFloat = tool.isShape ? 0 : 1
    return min(Self.baseMaxStrokeWidth, max(minWidth, pixelWidth / scale))
  }

  func defaultStrokeWidth(for tool: AnnotationTool, normalizedOverride: CGFloat? = nil) -> CGFloat {
    scaledStrokeWidth(from: normalizedOverride ?? Self.baseStrokeWidth(for: tool), for: tool)
  }

  func scaledFontSize(from normalized: CGFloat) -> CGFloat {
    guard normalized.isFinite else { return defaultFontSize() }
    let upper = max(Self.baseMaxFontSize, fontSizeRange.upperBound)
    return min(upper, max(Self.baseMinFontSize, (normalized * scale).rounded()))
  }

  func normalizedFontSize(from pixelSize: CGFloat) -> CGFloat {
    guard pixelSize.isFinite else { return Self.baseFontSize }
    return min(Self.baseMaxFontSize, max(Self.baseMinFontSize, pixelSize / scale))
  }

  func defaultFontSize(normalizedOverride: CGFloat? = nil) -> CGFloat {
    scaledFontSize(from: normalizedOverride ?? Self.baseFontSize)
  }

  var defaultMeasurementFontSize: CGFloat {
    max(9, (Self.baseMeasurementFontSize * scale).rounded())
  }

  var fontSizePresets: [Int] {
    Self.scaledAscendingPresets([18, 24, 36, 48, 64], scale: scale,
      lower: Int(fontSizeRange.lowerBound), upper: Int(fontSizeRange.upperBound), minStep: 2)
  }

  var strokeWidthPresets: [(pixelWidth: Int, previewHeight: CGFloat)] {
    let base: [CGFloat] = [5, 9, 15, 24]
    let previewHeights: [CGFloat] = [3, 6, 12, 20]
    let upper = Int(strokeWidthRange(for: .arrow).upperBound)
    let scaled = Self.scaledAscendingPresets(base, scale: scale, lower: 1, upper: upper, minStep: 1)
    return zip(scaled, previewHeights).map { ($0, $1) }
  }

  var stepWidthPresets: [(pixelWidth: Int, previewDiameter: CGFloat)] {
    let base: [CGFloat] = [4, 6, 8, 12]
    let upper = Int(strokeWidthRange(for: .step).upperBound)
    let scaled = Self.scaledAscendingPresets(base, scale: scale, lower: 1, upper: upper, minStep: 1)
    return zip(scaled, base).map { ($0, min(18, $1 * 2)) }
  }

  private static func scaledAscendingPresets(_ base: [CGFloat], scale: CGFloat,
                                             lower: Int, upper: Int, minStep: Int) -> [Int] {
    var result: [Int] = []
    result.reserveCapacity(base.count)
    for value in base {
      let scaled = Int((value * scale).rounded())
      let minimum = result.last.map { $0 + minStep } ?? lower
      result.append(min(upper, max(minimum, scaled)))
    }
    return result
  }
}

nonisolated struct AnnotationDocument: Codable, Equatable, Sendable {
  var marks: [AnnotationMark] = []
  var crop: CGRect?
  var padding = 0
  var border = false
  var shadow = false
  var transparentPadding = false
  var background: AnnotationColor?
  var layers: [CanvasImageLayer] = []
  var canvasSize: CGSize?
  var primaryLayerID: UUID? = nil
  // Older archives stored only the rectangles, which were filled white by default.
  var canvasWhiteRegions: [CGRect]?
  var canvasExtensionFills: [CanvasExtensionFill]?
  var extensionFills: [CanvasExtensionFill] {
    get { canvasExtensionFills ?? canvasWhiteRegions?.map { CanvasExtensionFill(rect: $0, color: .white) } ?? [] }
    set {
      canvasExtensionFills = newValue.isEmpty ? nil : newValue
      canvasWhiteRegions = nil
    }
  }
  // Missing in older archives: retain their original sharp image corners.
  var imageCornerRadius: CGFloat? = nil
  var imageCornerStyle: CaptureCornerStyle {
    (imageCornerRadius ?? 0) > 0 ? .rounded : .square
  }
  func resolvedImageCornerRadius(for size: CGSize) -> CGFloat {
    guard let radius = imageCornerRadius, radius.isFinite, radius > 0,
          size.width > 0, size.height > 0 else { return 0 }
    return min(radius, min(size.width, size.height) / 2)
  }
  static func extensionRegions(from original: CGRect, to expanded: CGRect) -> [(edge: CanvasEdge, rect: CGRect)] {
    [
      (edge: CanvasEdge.top, rect: CGRect(x: expanded.minX, y: expanded.minY, width: expanded.width, height: original.minY - expanded.minY)),
      (edge: .bottom, rect: CGRect(x: expanded.minX, y: original.maxY, width: expanded.width, height: expanded.maxY - original.maxY)),
      (edge: .left, rect: CGRect(x: expanded.minX, y: original.minY, width: original.minX - expanded.minX, height: original.height)),
      (edge: .right, rect: CGRect(x: original.maxX, y: original.minY, width: expanded.maxX - original.maxX, height: original.height))
    ].filter { !$0.rect.isEmpty }
  }
  var hasBackgroundImageShadow: Bool {
    if let background { return background.alpha > 0 }
    return padding > 0 && !transparentPadding
  }
  func geometry(for size: CGSize) -> AnnotationGeometry {
    let full = CGRect(origin: .zero, size: canvasSize ?? size)
    let region = (crop ?? full).integral.intersection(full)
    let inset = CGFloat(padding + (shadow ? 32 : 0))
    return AnnotationGeometry(crop: region, inset: inset,
      size: CGSize(width: region.width + inset * 2, height: region.height + inset * 2))
  }
}

nonisolated enum CanvasEdge: Hashable {
  case top, bottom, left, right
}

nonisolated struct CanvasExtensionFill: Codable, Equatable, Sendable {
  var rect: CGRect
  let color: AnnotationColor
}

nonisolated struct AnnotationGeometry: Sendable {
  let crop: CGRect
  let inset: CGFloat
  let size: CGSize
  var contentRect: CGRect { CGRect(x: inset, y: inset, width: crop.width, height: crop.height) }
}

nonisolated struct AnnotationColor: Codable, Equatable, Sendable, PreferenceValue {
  var red: Double
  var green: Double
  var blue: Double
  var alpha: Double = 1
  var isRainbow: Bool? = nil
  static let red = Self(red: 0.95, green: 0.15, blue: 0.18)
  static let white = Self(red: 1, green: 1, blue: 1)
  static let rainbow = Self(red: 0.95, green: 0.15, blue: 0.18, isRainbow: true)
  static let rainbowBands: [Self] = [
    .init(red: 0.95, green: 0.15, blue: 0.18),
    .init(red: 1.00, green: 0.55, blue: 0.00),
    .init(red: 1.00, green: 0.85, blue: 0.00),
    .init(red: 0.15, green: 0.70, blue: 0.25),
    .init(red: 0.00, green: 0.72, blue: 0.90),
    .init(red: 0.05, green: 0.40, blue: 0.95),
    .init(red: 0.55, green: 0.20, blue: 0.90)
  ]
  var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
  var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
  @MainActor var nsColor: NSColor { NSColor(cgColor: cgColor) ?? .systemRed }
  @MainActor var bubbleForegroundColor: NSColor { luminance > 0.65 ? .black : .white }
  @MainActor init(_ color: NSColor) {
    let color = color.usingColorSpace(.sRGB) ?? .systemRed
    self.init(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: color.alphaComponent)
  }
  init(red: Double, green: Double, blue: Double, alpha: Double = 1, isRainbow: Bool? = nil) {
    self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    self.isRainbow = isRainbow == true ? true : nil
  }
  var hexString: String {
    String(format: "#%02X%02X%02X",
           max(0, min(255, Int((red * 255).rounded()))),
           max(0, min(255, Int((green * 255).rounded()))),
           max(0, min(255, Int((blue * 255).rounded()))))
  }
  var isValid: Bool {
    [red, green, blue, alpha].allSatisfy { $0.isFinite && (0...1).contains($0) }
  }
}

/// Deleted polygons in an object's unrotated, normalized coordinates.
/// Keeping the mask on the object preserves editing, transforms and undo.
nonisolated struct CanvasContentMask: Codable, Equatable, Sendable {
  var polygons: [[CGPoint]] = []

  mutating func remove(_ region: CGRect, from frame: CGRect, rotation: Double, center: CGPoint) {
    guard frame.width > 0, frame.height > 0 else { return }
    let inverse = CGAffineTransform(translationX: center.x, y: center.y)
      .rotated(by: CGFloat(rotation * .pi / 180)).translatedBy(x: -center.x, y: -center.y).inverted()
    polygons.append([region.origin, CGPoint(x: region.maxX, y: region.minY),
      CGPoint(x: region.maxX, y: region.maxY), CGPoint(x: region.minX, y: region.maxY)].map {
      let point = $0.applying(inverse)
      return CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
    })
  }

  func contains(_ point: CGPoint, in frame: CGRect) -> Bool {
    guard frame.width > 0, frame.height > 0 else { return false }
    let normalized = CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
    return polygons.contains { vertices in
      guard let first = vertices.first else { return false }
      let path = CGMutablePath(); path.move(to: first)
      for vertex in vertices.dropFirst() { path.addLine(to: vertex) }
      path.closeSubpath()
      return path.contains(normalized)
    }
  }

  func clip(to frame: CGRect, in context: CGContext) {
    for polygon in polygons {
      guard let first = polygon.first else { continue }
      func point(_ p: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + p.x * frame.width, y: frame.minY + p.y * frame.height)
      }
      context.addRect(context.boundingBoxOfClipPath)
      context.move(to: point(first))
      for vertex in polygon.dropFirst() { context.addLine(to: point(vertex)) }
      context.closePath()
      context.clip(using: .evenOdd)
    }
  }

  var isValid: Bool {
    polygons.allSatisfy { $0.count == 4 && $0.allSatisfy { $0.x.isFinite && $0.y.isFinite } }
  }
}

/// Interpolating arrow geometry shared by drawing, picking, and node insertion.
nonisolated struct ArrowGeometry {
  struct Segment {
    let start: CGPoint
    let control1: CGPoint
    let control2: CGPoint
    let end: CGPoint
    let insertionIndex: Int

    func flattened(tolerance: CGFloat) -> [CGPoint] {
      var result = [start]
      func split(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, depth: Int) {
        if depth == 12 || max(ArrowGeometry.distance(b, to: a, d), ArrowGeometry.distance(c, to: a, d)) <= tolerance {
          result.append(d); return
        }
        let ab = ArrowGeometry.midpoint(a, b), bc = ArrowGeometry.midpoint(b, c), cd = ArrowGeometry.midpoint(c, d)
        let abc = ArrowGeometry.midpoint(ab, bc), bcd = ArrowGeometry.midpoint(bc, cd)
        let center = ArrowGeometry.midpoint(abc, bcd)
        split(a, ab, abc, center, depth: depth + 1)
        split(center, bcd, cd, d, depth: depth + 1)
      }
      split(start, control1, control2, end, depth: 0)
      return result
    }
  }
  let segments: [Segment]
  let width: CGFloat
  let style: AnnotationArrowStyle

  var maxShaftRadius: CGFloat {
    let w = max(1, width)
    return style == .tapered ? max(0.8, w * 0.65) : w / 2
  }

  init(points: [CGPoint], width: CGFloat, style: AnnotationArrowStyle = .line) {
    self.width = width
    self.style = style
    // Ignore consecutive coincident knots for interpolation, retaining archive/node indices.
    var knots: [(index: Int, point: CGPoint)] = []
    for (index, point) in points.enumerated() {
      if let previous = knots.last, hypot(point.x - previous.point.x, point.y - previous.point.y) < 0.000001 { continue }
      knots.append((index, point))
    }
    var segments: [Segment] = []
    if knots.count > 1 {
      for i in 0..<(knots.count - 1) {
        let p1 = knots[i].point, p2 = knots[i + 1].point
        let p0 = i > 0 ? knots[i - 1].point : CGPoint(x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y)
        let p3 = i + 2 < knots.count ? knots[i + 2].point : CGPoint(x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y)
        // Centripetal Catmull–Rom (alpha = 1/2), converted to cubic Bézier tangents.
        let a = sqrt(hypot(p1.x - p0.x, p1.y - p0.y))
        let b = sqrt(hypot(p2.x - p1.x, p2.y - p1.y))
        let c = sqrt(hypot(p3.x - p2.x, p3.y - p2.y))
        func tangent1(_ x0: CGFloat, _ x1: CGFloat, _ x2: CGFloat) -> CGFloat {
          b * ((x1 - x0) / a - (x2 - x0) / (a + b) + (x2 - x1) / b)
        }
        func tangent2(_ x1: CGFloat, _ x2: CGFloat, _ x3: CGFloat) -> CGFloat {
          b * ((x2 - x1) / b - (x3 - x1) / (b + c) + (x3 - x2) / c)
        }
        segments.append(Segment(start: p1,
          control1: CGPoint(x: p1.x + tangent1(p0.x, p1.x, p2.x) / 3, y: p1.y + tangent1(p0.y, p1.y, p2.y) / 3),
          control2: CGPoint(x: p2.x - tangent2(p1.x, p2.x, p3.x) / 3, y: p2.y - tangent2(p1.y, p2.y, p3.y) / 3),
          end: p2, insertionIndex: knots[i + 1].index))
      }
    }
    self.segments = segments
  }
  var shaft: CGPath {
    let path = CGMutablePath()
    if let start = segments.first?.start { path.move(to: start) }
    for segment in segments { path.addCurve(to: segment.end, control1: segment.control1, control2: segment.control2) }
    return path
  }
  var path: CGPath {
    if style == .tapered { return taperedPath }
    let path = CGMutablePath(); path.addPath(shaft)
    guard let last = segments.last else { return path }
    let direction = CGPoint(x: last.end.x - last.control2.x, y: last.end.y - last.control2.y)
    let fallback = CGPoint(x: last.end.x - last.start.x, y: last.end.y - last.start.y)
    let vector = hypot(direction.x, direction.y) > 0.000001 ? direction : fallback
    let angle = atan2(vector.y, vector.x)
    let length = min(segments.reduce(CGFloat.zero) { $0 + hypot($1.end.x - $1.start.x, $1.end.y - $1.start.y) } * 0.6, max(6, width * 4))
    let spread = CGFloat.pi / 6, end = last.end
    path.move(to: CGPoint(x: end.x - length * cos(angle - spread), y: end.y - length * sin(angle - spread)))
    path.addLine(to: end)
    path.addLine(to: CGPoint(x: end.x - length * cos(angle + spread), y: end.y - length * sin(angle + spread)))
    return path
  }
  private var taperedPath: CGPath {
    let path = CGMutablePath()
    guard let last = segments.last else { return path }
    var samples: [CGPoint] = []
    for segment in segments {
      let flattened = segment.flattened(tolerance: 0.25)
      if samples.isEmpty {
        samples.append(contentsOf: flattened)
      } else {
        for pt in flattened.dropFirst() {
          if let prev = samples.last, hypot(pt.x - prev.x, pt.y - prev.y) < 0.0001 { continue }
          samples.append(pt)
        }
      }
    }
    guard samples.count >= 2 else { return path }
    var cumulative: [CGFloat] = [0]
    for i in 1..<samples.count {
      let step = hypot(samples[i].x - samples[i - 1].x, samples[i].y - samples[i - 1].y)
      cumulative.append((cumulative.last ?? 0) + step)
    }
    let totalLength = cumulative.last ?? 0
    guard totalLength > 0.001 else { return path }

    let w = max(1, width)
    let desiredHeadLength = max(6, w * 3.8)
    let headLength = min(totalLength * 0.55, desiredHeadLength)
    let headScale = desiredHeadLength > 0 ? (headLength / desiredHeadLength) : 1
    let neckRadius = max(0.8, w * 0.65) * headScale
    let tailRadius = min(neckRadius * 0.45, max(0.5, w * 0.12) * headScale)
    let wingRadius = neckRadius * 2.75

    let shaftTargetLength = max(0, totalLength - headLength)
    var shaftPoints: [CGPoint] = []
    var shaftDistances: [CGFloat] = []
    for i in 0..<samples.count {
      let dist = cumulative[i]
      if dist < shaftTargetLength {
        shaftPoints.append(samples[i])
        shaftDistances.append(dist)
      } else {
        if i > 0 {
          let prevDist = cumulative[i - 1]
          let span = max(0.0001, dist - prevDist)
          let t = min(1, max(0, (shaftTargetLength - prevDist) / span))
          let neckPt = CGPoint(
            x: samples[i - 1].x + (samples[i].x - samples[i - 1].x) * t,
            y: samples[i - 1].y + (samples[i].y - samples[i - 1].y) * t
          )
          if let prev = shaftPoints.last, hypot(neckPt.x - prev.x, neckPt.y - prev.y) < 0.0001 {
            shaftPoints[shaftPoints.count - 1] = neckPt
            shaftDistances[shaftDistances.count - 1] = shaftTargetLength
          } else {
            shaftPoints.append(neckPt)
            shaftDistances.append(shaftTargetLength)
          }
        } else {
          shaftPoints.append(samples[0])
          shaftDistances.append(0)
        }
        break
      }
    }
    let tip = last.end
    let neck = shaftPoints.last ?? samples[0]
    let direction = CGPoint(x: last.end.x - last.control2.x, y: last.end.y - last.control2.y)
    let fallback = CGPoint(x: last.end.x - last.start.x, y: last.end.y - last.start.y)
    let endTangent = hypot(direction.x, direction.y) > 0.000001 ? direction : fallback
    let headVector = hypot(tip.x - neck.x, tip.y - neck.y) > 0.0001
      ? CGPoint(x: tip.x - neck.x, y: tip.y - neck.y) : endTangent
    let headVecLen = max(0.000001, hypot(headVector.x, headVector.y))
    let hux = headVector.x / headVecLen, huy = headVector.y / headVecLen
    let hnx = -huy, hny = hux

    if shaftPoints.count < 2 || shaftTargetLength <= 0.001 {
      let start = samples[0]
      path.move(to: CGPoint(x: neck.x + hnx * wingRadius, y: neck.y + hny * wingRadius))
      path.addLine(to: tip)
      path.addLine(to: CGPoint(x: neck.x - hnx * wingRadius, y: neck.y - hny * wingRadius))
      path.addLine(to: start)
      path.closeSubpath()
      return path
    }

    var leftSide: [CGPoint] = []
    var rightSide: [CGPoint] = []
    leftSide.reserveCapacity(shaftPoints.count)
    rightSide.reserveCapacity(shaftPoints.count)

    for i in 0..<shaftPoints.count {
      let progress = min(1, max(0, shaftDistances[i] / shaftTargetLength))
      let radius = tailRadius + (neckRadius - tailRadius) * progress
      let nx: CGFloat
      let ny: CGFloat
      if i == shaftPoints.count - 1 {
        nx = hnx; ny = hny
      } else if i == 0 {
        let dx = shaftPoints[1].x - shaftPoints[0].x, dy = shaftPoints[1].y - shaftPoints[0].y
        let len = max(0.000001, hypot(dx, dy))
        nx = -dy / len; ny = dx / len
      } else {
        let dx1 = shaftPoints[i].x - shaftPoints[i - 1].x, dy1 = shaftPoints[i].y - shaftPoints[i - 1].y
        let l1 = max(0.000001, hypot(dx1, dy1))
        let dx2 = shaftPoints[i + 1].x - shaftPoints[i].x, dy2 = shaftPoints[i + 1].y - shaftPoints[i].y
        let l2 = max(0.000001, hypot(dx2, dy2))
        let tx = dx1 / l1 + dx2 / l2, ty = dy1 / l1 + dy2 / l2
        let tLen = hypot(tx, ty)
        if tLen > 0.000001 {
          nx = -ty / tLen; ny = tx / tLen
        } else {
          nx = -dy2 / l2; ny = dx2 / l2
        }
      }
      leftSide.append(CGPoint(x: shaftPoints[i].x + nx * radius, y: shaftPoints[i].y + ny * radius))
      rightSide.append(CGPoint(x: shaftPoints[i].x - nx * radius, y: shaftPoints[i].y - ny * radius))
    }

    path.move(to: leftSide[0])
    for pt in leftSide.dropFirst() { path.addLine(to: pt) }
    path.addLine(to: CGPoint(x: neck.x + hnx * wingRadius, y: neck.y + hny * wingRadius))
    path.addLine(to: tip)
    path.addLine(to: CGPoint(x: neck.x - hnx * wingRadius, y: neck.y - hny * wingRadius))
    for pt in rightSide.reversed() { path.addLine(to: pt) }

    let start = shaftPoints[0]
    let startAngle = atan2(shaftPoints[1].y - start.y, shaftPoints[1].x - start.x)
    for step in 1...3 {
      let angle = startAngle - .pi / 2 - CGFloat(step) * (.pi / 4)
      path.addLine(to: CGPoint(x: start.x + cos(angle) * tailRadius, y: start.y + sin(angle) * tailRadius))
    }
    path.closeSubpath()
    return path
  }
  func strokedPath(tolerance: CGFloat = 0) -> CGPath {
    if style == .tapered {
      let filled = path
      guard tolerance > 0 else { return filled }
      let border = filled.copy(strokingWithWidth: tolerance * 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
      return filled.union(border)
    }
    return path.copy(strokingWithWidth: max(1, width) + tolerance * 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
  }
  func nearestLocation(to point: CGPoint, tolerance: CGFloat) -> (point: CGPoint, insertionIndex: Int, distance: CGFloat)? {
    var nearest: (point: CGPoint, insertionIndex: Int, distance: CGFloat)?
    for segment in segments {
      let samples = segment.flattened(tolerance: max(0.01, tolerance))
      for (a, b) in zip(samples, samples.dropFirst()) {
        let projected = Self.project(point, onto: a, b)
        let distance = hypot(projected.x - point.x, projected.y - point.y)
        if nearest == nil || distance < nearest!.distance { nearest = (projected, segment.insertionIndex, distance) }
      }
    }
    return nearest
  }
  private static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
  private static func project(_ point: CGPoint, onto a: CGPoint, _ b: CGPoint) -> CGPoint {
    let dx = b.x - a.x, dy = b.y - a.y, squared = dx * dx + dy * dy
    let t = squared > 0 ? min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / squared)) : 0
    return CGPoint(x: a.x + t * dx, y: a.y + t * dy)
  }
  private static func distance(_ point: CGPoint, to a: CGPoint, _ b: CGPoint) -> CGFloat {
    let projected = project(point, onto: a, b)
    return hypot(point.x - projected.x, point.y - projected.y)
  }
}

nonisolated struct TextBubbleTailAnchor: Codable, Equatable, Sendable {
  enum Edge: String, Codable, Sendable { case top, right, bottom, left }
  var edge: Edge
  var fraction: CGFloat
}

/// Top-left origin in original image pixels. Display zoom never changes stored geometry.
nonisolated struct AnnotationMark: Codable, Equatable, Identifiable, Sendable {
  let id: UUID
  let tool: AnnotationTool
  var points: [CGPoint]
  var color: AnnotationColor
  var fillColor: AnnotationColor?
  var width: CGFloat
  // Older archives stored effect strength in width; new edits keep it independent.
  var magnification: CGFloat?
  var resolvedMagnification: CGFloat? {
    guard tool.isShape, solidRedaction != true, let magnification, magnification.isFinite else { return nil }
    return min(4, max(1.5, magnification))
  }
  var supportsShapeFill: Bool { tool.isShape && solidRedaction != true && resolvedMagnification == nil }
  var effectIntensity: CGFloat?
  var resolvedEffectIntensity: CGFloat { effectIntensity ?? width }
  var text = ""
  var number = 1
  var imageID: UUID?
  var rotation: Double = 0
  var contentMask: CanvasContentMask?
  @MainActor var contentMaskFrame: CGRect {
    let frame = unrotatedHitBounds
    return CGRect(x: frame.minX, y: frame.minY, width: max(1, frame.width), height: max(1, frame.height))
  }
  // Optional storage keeps version-1 archives readable with their original text size.
  var textSize: CGFloat?
  // Missing in older archives: their rectangular marks keep the original sharp corners.
  var roundedCorners: Bool?
  var spotlightShape: AnnotationSpotlightShape?
  // The original points remain the sampling region. Only the opening scales.
  var spotlightMagnificationPercent: Int?
  static let spotlightMagnificationRange = 0...100
  var spotlightMagnificationScale: CGFloat {
    guard tool == .spotlight, let percent = spotlightMagnificationPercent else { return 1 }
    let range = Self.spotlightMagnificationRange
    return 1 + CGFloat(min(range.upperBound, max(range.lowerBound, percent))) / 100
  }
  var spotlightOpeningRect: CGRect {
    let source = rect
    let scale = spotlightMagnificationScale
    return source.insetBy(dx: source.width * (1 - scale) / 2, dy: source.height * (1 - scale) / 2)
  }
  var textBubble: Bool?
  var textWrapWidth: CGFloat?
  var textBubbleTailAnchor: TextBubbleTailAnchor?
  // Missing in older archives: retain the previous circular marker appearance.
  var stepRoundedRectangle: Bool?
  var stepCircularBody: Bool?
  // Optional for backward-compatible archives. Always rendered opaque, regardless of style edits.
  var solidRedaction: Bool?
  // nil means the geometric distance; an override belongs only to this measurement.
  var measurementOverride: Double?
  // Optional for older archives; custom units describe only the displayed override.
  var measurementUnit: String?
  // Text boxes are normalized to the effect region, so existing transforms remain valid.
  var textEffectRects: [CGRect]?
  var textEffectDetectionRevision: Int?
  static let currentTextEffectDetectionRevision = 2
  // Missing in older archives: keep their original polyline appearance.
  var strokeSmoothing: Bool?
  var arrowStyle: AnnotationArrowStyle?
  var resolvedArrowStyle: AnnotationArrowStyle { arrowStyle ?? .line }
  var arrowGeometry: ArrowGeometry { ArrowGeometry(points: points, width: width, style: resolvedArrowStyle) }
  var strokePath: CGPath {
    let path = CGMutablePath()
    if tool == .line, let first = points.first, let last = points.last {
      path.move(to: first)
      path.addLine(to: last)
      return path
    }
    var knots: [CGPoint] = []
    for point in points where knots.last != point { knots.append(point) }
    guard let first = knots.first else { return path }
    path.move(to: first)
    guard strokeSmoothing == true, knots.count > 2 else {
      for point in knots.dropFirst() { path.addLine(to: point) }
      return path
    }
    func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
      CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }
    // Midpoint quadratics round sample corners without overshoot or delayed input.
    path.addLine(to: midpoint(knots[0], knots[1]))
    for index in 1..<(knots.count - 1) {
      path.addQuadCurve(to: midpoint(knots[index], knots[index + 1]), control: knots[index])
    }
    path.addLine(to: knots[knots.count - 1])
    return path
  }
  @MainActor var arrowEditingMark: AnnotationMark {
    var mark = self
    guard tool == .arrow, rotation != 0 else { return mark }
    let center = rotationCenter, angle = CGFloat(rotation * .pi / 180)
    mark.points = points.map { point in
      let dx = point.x - center.x, dy = point.y - center.y
      return CGPoint(x: center.x + dx * cos(angle) - dy * sin(angle), y: center.y + dx * sin(angle) + dy * cos(angle))
    }
    mark.rotation = 0
    return mark
  }
  @MainActor func containsArrow(_ point: CGPoint, tolerance: CGFloat) -> Bool {
    arrowEditingMark.arrowGeometry.strokedPath(tolerance: tolerance).contains(point)
  }
  @MainActor func containsMovableStroke(_ point: CGPoint, tolerance: CGFloat) -> Bool {
    guard tool.supportsStrokeDrag, solidRedaction != true else { return false }
    let local = rotation == 0 ? point : point.applying(selectionRotation.inverted())
    let padding = max(1, width) / 2 + tolerance
    let bounds = tool == .spotlight ? spotlightOpeningRect : rect
    if tool != .arrow, !bounds.insetBy(dx: -padding, dy: -padding).contains(local) { return false }
    if contentMask?.contains(local, in: contentMaskFrame) == true { return false }
    if tool == .arrow { return arrowGeometry.strokedPath(tolerance: tolerance).contains(local) }
    let path = tool.isShape || tool == .spotlight ? closedShapePath : strokePath
    return path.copy(strokingWithWidth: 2 * padding, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(local)
  }
  mutating func mapGeometry(_ transform: (CGPoint) -> CGPoint) {
    points = points.map(transform)
  }
  init(tool: AnnotationTool, points: [CGPoint], color: AnnotationColor = .red,
       width: CGFloat? = nil, text: String = "", number: Int = 1, fontSize: CGFloat? = nil,
       roundedCorners: Bool? = nil, id: UUID = UUID(), intensity: CGFloat? = nil, fillColor: AnnotationColor? = nil,
       arrowStyle: AnnotationArrowStyle? = nil) {
    self.id = id; self.tool = tool; self.points = points; self.color = color
    self.fillColor = tool.isShape ? fillColor : nil
    self.width = width ?? (tool == .ruler ? 2 : 3)
    self.effectIntensity = [.blur, .pixelate, .erase].contains(tool) ? (intensity ?? width ?? 10) : nil
    self.text = text; self.number = number; self.textSize = fontSize
    self.roundedCorners = tool == .rectangle ? (roundedCorners ?? true) : nil
    self.stepCircularBody = tool == .step ? true : nil
    self.strokeSmoothing = [.freeDraw, .highlighter].contains(tool) ? true : nil
    self.spotlightShape = tool == .spotlight ? .rectangle : nil
    self.arrowStyle = tool == .arrow ? arrowStyle : nil
  }
  var rectangleCornerRadius: CGFloat {
    let cap = max(16, width * 4)
    if tool == .spotlight, spotlightShape != .circle {
      return min(cap, min(rect.width, rect.height) * 0.2) * spotlightMagnificationScale
    }
    guard tool == .rectangle, roundedCorners == true else { return 0 }
    return min(cap, min(rect.width, rect.height) * 0.2)
  }
  var rect: CGRect {
    guard let first = points.first else { return .zero }
    return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { rect, point in
      CGRect(x: min(rect.minX, point.x), y: min(rect.minY, point.y),
             width: max(rect.maxX, point.x) - min(rect.minX, point.x),
             height: max(rect.maxY, point.y) - min(rect.minY, point.y))
    }
  }
  var fontSize: CGFloat {
    get { textSize ?? max(18, width * 5) }
    set { textSize = max(1, newValue) }
  }
  var measuredDistance: Double {
    guard points.count == 2 else { return 0 }
    return Double(hypot(points[1].x - points[0].x, points[1].y - points[0].y))
  }
  static func formattedDistance(_ value: Double) -> String {
    let text = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    return text.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
  }
  var measurementValueText: String { Self.formattedDistance(measurementOverride ?? measuredDistance) }
  var resolvedMeasurementUnit: String { measurementUnit ?? "px" }
  var measurementText: String { "\(measurementValueText) \(resolvedMeasurementUnit)" }
  static func validMeasurementUnit(_ unit: String) -> Bool {
    !unit.isEmpty && unit.count <= 32 && unit == unit.trimmingCharacters(in: .whitespacesAndNewlines)
      && unit.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
  }
  static func parsedMeasurement(_ text: String, defaultUnit: String) -> (value: Double, unit: String)? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let separator = Locale.current.decimalSeparator ?? "."
    // A space separates a custom unit from the number, avoiding ambiguous malformed numbers.
    let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
    guard let rawNumber = parts.first else { return nil }
    let number = separator == "." ? String(rawNumber) : rawNumber.replacingOccurrences(of: separator, with: ".")
    guard number.range(of: #"^(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil,
          let value = Double(number), value.isFinite, value >= 0 else { return nil }
    let unit = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : defaultUnit
    guard validMeasurementUnit(unit) else { return nil }
    return (value, unit)
  }
  var measurementLength: CGFloat {
    guard points.count == 2 else { return 0 }
    return hypot(points[1].x - points[0].x, points[1].y - points[0].y)
  }
  var measurementTickLength: CGFloat { max(3, width * 2.5) }
  var measurementLabelPaddingX: CGFloat { max(4, (measurementFontSize * (5.0 / 12.0)).rounded()) }
  var measurementLabelPaddingY: CGFloat { max(2, (measurementFontSize * (3.0 / 12.0)).rounded()) }
  var measurementLabelCornerRadius: CGFloat { max(4, measurementFontSize * 0.5) }
  @MainActor var measurementLabelYOffset: CGFloat {
    guard points.count == 2 else { return 0 }
    let size = (measurementText as NSString).size(withAttributes: [.font: measurementFont])
    let padX = measurementLabelPaddingX, padY = measurementLabelPaddingY
    let labelWidth = size.width + padX * 2
    let labelHeight = size.height + padY * 2
    guard measurementLength < labelWidth + max(12, measurementFontSize * 1.3) else { return 0 }
    let tick = measurementTickLength
    let defaultDistance = labelHeight / 2 + tick + max(3, padY + 1)
    let baseTransform = CGAffineTransform(rotationAngle: measurementLabelAngle)
      .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY))
    let negativeCenter = CGPoint(x: 0, y: -defaultDistance).applying(baseTransform)
    if negativeCenter.y - labelHeight / 2 < 0 || negativeCenter.x - labelWidth / 2 < 0 {
      return defaultDistance
    }
    return -defaultDistance
  }
  var measurementFontSize: CGFloat { textSize ?? 12 }
  var measurementLabelAngle: CGFloat {
    guard points.count == 2 else { return 0 }
    var angle = atan2(points[1].y - points[0].y, points[1].x - points[0].x)
    if angle >= .pi / 2 { angle -= .pi }
    if angle < -.pi / 2 { angle += .pi }
    return angle
  }
  var measurementLabelTransform: CGAffineTransform {
    CGAffineTransform(rotationAngle: measurementLabelAngle)
      .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY))
  }
  @MainActor var measurementFont: NSFont { .monospacedDigitSystemFont(ofSize: measurementFontSize, weight: .regular) }
  @MainActor var measurementLocalLabelRect: CGRect {
    let size = (measurementText as NSString).size(withAttributes: [.font: measurementFont])
    let padX = measurementLabelPaddingX, padY = measurementLabelPaddingY
    let offsetY = measurementLabelYOffset
    return CGRect(x: -size.width / 2 - padX, y: -size.height / 2 - padY + offsetY,
                  width: size.width + padX * 2, height: size.height + padY * 2)
  }
  @MainActor var measurementLabelRect: CGRect { measurementLocalLabelRect.applying(measurementLabelTransform) }
  @MainActor var measurementEditorRect: CGRect {
    let size = (measurementText as NSString).size(withAttributes: [.font: measurementFont])
    let padX = measurementLabelPaddingX, padY = measurementLabelPaddingY
    let center = CGPoint(x: 0, y: measurementLabelYOffset).applying(measurementLabelTransform)
    return CGRect(x: center.x - size.width / 2 - padX, y: center.y - size.height / 2 - padY,
                  width: size.width + padX * 2, height: size.height + padY * 2)
  }
  @MainActor func containsMeasurementLabel(_ point: CGPoint, tolerance: CGFloat = 0) -> Bool {
    measurementLocalLabelRect.insetBy(dx: -tolerance, dy: -tolerance)
      .contains(point.applying(measurementLabelTransform.inverted()))
  }
  @MainActor func containsMeasurement(_ point: CGPoint, tolerance: CGFloat) -> Bool {
    guard points.count == 2 else { return false }
    if containsMeasurementLabel(point, tolerance: tolerance) { return true }
    let a = points[0], b = points[1], dx = b.x - a.x, dy = b.y - a.y
    let squared = dx * dx + dy * dy
    let t = squared > 0 ? min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / squared)) : 0
    return hypot(point.x - a.x - dx * t, point.y - a.y - dy * t) <= max(tolerance, width / 2 + 6)
  }
  var isTextBubble: Bool { tool == .text && textBubble == true }
  @MainActor var textContentRect: CGRect {
    guard let origin = points.first else { return .zero }
    let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
    let size: CGSize
    if let width = textWrapWidth {
      let measuredText = text.isEmpty ? " " : (text.hasSuffix("\n") ? text + " " : text)
      size = (measuredText as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).size
    } else { size = (text as NSString).size(withAttributes: [.font: font]) }
    return CGRect(origin: origin, size: CGSize(width: max(1, ceil(size.width)), height: max(1, ceil(size.height))))
  }
  @MainActor var textBubbleRect: CGRect { textContentRect.insetBy(dx: -fontSize * 0.4, dy: -fontSize * 0.3) }
  static func textBubbleEdgeDisplacement(from oldRect: CGRect, to newRect: CGRect, edge: TextBubbleTailAnchor.Edge) -> CGVector {
    switch edge {
    case .bottom: return CGVector(dx: 0, dy: newRect.maxY - oldRect.maxY)
    case .top: return CGVector(dx: 0, dy: newRect.minY - oldRect.minY)
    case .right: return CGVector(dx: newRect.maxX - oldRect.maxX, dy: 0)
    case .left: return CGVector(dx: newRect.minX - oldRect.minX, dy: 0)
    }
  }
  @MainActor func automaticTextBubbleTailAnchor(in bodyRect: CGRect? = nil) -> TextBubbleTailAnchor {
    let rect = bodyRect ?? textBubbleRect
    let tip = points.dropFirst().first ?? CGPoint(x: rect.midX, y: rect.maxY + max(8, fontSize * 0.8))
    let outLeft = max(0, rect.minX - tip.x)
    let outRight = max(0, tip.x - rect.maxX)
    let outTop = max(0, rect.minY - tip.y)
    let outBottom = max(0, tip.y - rect.maxY)
    let outX = max(outLeft, outRight)
    let outY = max(outTop, outBottom)
    let edge: TextBubbleTailAnchor.Edge
    if outX > outY {
      edge = outLeft > outRight ? .left : .right
    } else if outY > 0 {
      edge = outTop > outBottom ? .top : .bottom
    } else {
      let dx = tip.x - rect.midX, dy = tip.y - rect.midY
      if abs(dx) / max(1, rect.width) > abs(dy) / max(1, rect.height) {
        edge = dx < 0 ? .left : .right
      } else {
        edge = dy < 0 ? .top : .bottom
      }
    }
    switch edge {
    case .left, .right:
      let fraction = rect.height > 0 ? min(1, max(0, (tip.y - rect.minY) / rect.height)) : 0.5
      return TextBubbleTailAnchor(edge: edge, fraction: fraction)
    case .top, .bottom:
      let fraction = rect.width > 0 ? min(1, max(0, (tip.x - rect.minX) / rect.width)) : 0.5
      return TextBubbleTailAnchor(edge: edge, fraction: fraction)
    }
  }
  @MainActor var resolvedTextBubbleTailAnchor: TextBubbleTailAnchor {
    resolvedTextBubbleTailAnchor(in: textBubbleRect)
  }
  @MainActor func resolvedTextBubbleTailAnchor(in rect: CGRect) -> TextBubbleTailAnchor {
    textBubbleTailAnchor ?? automaticTextBubbleTailAnchor(in: rect)
  }
  @MainActor func textBubbleTailHalfWidth(for length: CGFloat, in rect: CGRect) -> CGFloat {
    let defaultHalf = min(fontSize * 0.375, min(rect.width, rect.height) * 0.225)
    let maxHalf = defaultHalf * 2.2
    let clampedLength = max(0, length)
    return maxHalf * clampedLength / (clampedLength + fontSize * 2.2)
  }
  @MainActor var textBubblePath: CGPath { textBubblePath(in: textBubbleRect) }
  @MainActor func textBubbleTailBase(in bodyRect: CGRect? = nil, anchor: TextBubbleTailAnchor? = nil, halfWidth: CGFloat? = nil) -> CGPoint {
    let rect = bodyRect ?? textBubbleRect, anchor = anchor ?? resolvedTextBubbleTailAnchor(in: rect)
    let radius = min(rect.height / 3, fontSize * 0.35)
    let half = halfWidth ?? min(fontSize * 0.375, min(rect.width, rect.height) * 0.225)
    switch anchor.edge {
    case .left, .right:
      let maxHalf = max(0, rect.height / 2 - radius)
      let margin = radius + min(half, maxHalf)
      return CGPoint(x: anchor.edge == .left ? rect.minX : rect.maxX,
        y: min(rect.maxY - margin, max(rect.minY + margin, rect.minY + rect.height * anchor.fraction)))
    case .top, .bottom:
      let maxHalf = max(0, rect.width / 2 - radius)
      let margin = radius + min(half, maxHalf)
      return CGPoint(x: min(rect.maxX - margin, max(rect.minX + margin, rect.minX + rect.width * anchor.fraction)),
        y: anchor.edge == .top ? rect.minY : rect.maxY)
    }
  }
  @MainActor func textBubblePath(in rect: CGRect) -> CGPath {
    let radius = min(rect.height / 3, fontSize * 0.35)
    let body = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    guard isTextBubble, points.count > 1, !rect.contains(points[1]) else { return body }
    let tip = points[1]
    let anchor = resolvedTextBubbleTailAnchor(in: rect)
    let verticalEdge = anchor.edge == .left || anchor.edge == .right
    let initialBase = textBubbleTailBase(in: rect, anchor: anchor)
    let initialDelta = CGVector(dx: tip.x - initialBase.x, dy: tip.y - initialBase.y)
    let initialLength = max(0.001, hypot(initialDelta.dx, initialDelta.dy))
    let initialNormalRatio = abs(verticalEdge ? initialDelta.dx : initialDelta.dy) / initialLength
    let initialDesiredHalf = textBubbleTailHalfWidth(for: initialLength, in: rect)
    let base: CGPoint
    if textBubbleTailAnchor == nil {
      base = textBubbleTailBase(in: rect, anchor: anchor, halfWidth: initialDesiredHalf / max(0.25, initialNormalRatio))
    } else {
      base = initialBase
    }
    let delta = CGVector(dx: tip.x - base.x, dy: tip.y - base.y)
    let length = max(0.001, hypot(delta.dx, delta.dy))
    let normalRatio = abs(verticalEdge ? delta.dx : delta.dy) / length
    let desiredHalf = textBubbleTailHalfWidth(for: length, in: rect)
    // Compensate for the apparent width lost when the tail runs along its attachment edge.
    // Reserve the body's rounded corners even as the root widens with tail length.
    let availableHalf = verticalEdge ? min(base.y - rect.minY, rect.maxY - base.y) - radius
      : min(base.x - rect.minX, rect.maxX - base.x) - radius
    let half = min(max(0, availableHalf), desiredHalf / max(0.25, normalRatio))
    let a: CGPoint, b: CGPoint
    switch anchor.edge {
    case .left, .right:
      a = CGPoint(x: base.x, y: base.y - half); b = CGPoint(x: base.x, y: base.y + half)
    case .top, .bottom:
      a = CGPoint(x: base.x - half, y: base.y); b = CGPoint(x: base.x + half, y: base.y)
    }
    // A narrow body limits root growth. Gently bow the sides in the tail's perpendicular
    // direction to retain visible width without moving the root or shortening the tip.
    var normal = CGVector(dx: -delta.dy / length, dy: delta.dx / length)
    if (a.x - base.x) * normal.dx + (a.y - base.y) * normal.dy < 0 {
      normal = CGVector(dx: -normal.dx, dy: -normal.dy)
    }
    let compensation = min(max(0, desiredHalf - half * normalRatio), length * 0.2)
    // Keep automatic tails outside their attachment edge as the tip approaches the body.
    let bow = textBubbleTailAnchor == nil ? min(compensation, length * normalRatio * 0.5) : compensation
    let tail = CGMutablePath(); tail.move(to: a)
    func sidePoint(from root: CGPoint, toward tip: CGPoint, at t: CGFloat, sign: CGFloat) -> CGPoint {
      let offset = 2 * t * (1 - t) * bow * sign
      return CGPoint(x: root.x + (tip.x - root.x) * t + normal.dx * offset,
        y: root.y + (tip.y - root.y) * t + normal.dy * offset)
    }
    // Flatten the gentle quadratic sides before union so the existing contour fillets
    // still preserve body corners and the single outline, including tails crossing the body.
    let segments = bow > 0.01 ? 16 : 1
    for i in 1...segments { tail.addLine(to: sidePoint(from: a, toward: tip, at: CGFloat(i) / CGFloat(segments), sign: 1)) }
    for i in stride(from: segments - 1, through: 0, by: -1) {
      tail.addLine(to: sidePoint(from: b, toward: tip, at: CGFloat(i) / CGFloat(segments), sign: -1))
    }
    tail.closeSubpath()
    let outline = CGPath(rect: rect, transform: nil).union(tail)
    let rounded = CGMutablePath()
    var vertices: [CGPoint] = []
    let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                   CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    func appendContour() {
      guard vertices.count >= 3 else { vertices = []; return }
      if vertices.last == vertices.first { vertices.removeLast() }
      var started = false
      for i in vertices.indices {
        let previous = vertices[(i + vertices.count - 1) % vertices.count]
        let vertex = vertices[i], next = vertices[(i + 1) % vertices.count]
        let p = CGVector(dx: previous.x - vertex.x, dy: previous.y - vertex.y)
        let n = CGVector(dx: next.x - vertex.x, dy: next.y - vertex.y)
        let pl = hypot(p.dx, p.dy), nl = hypot(n.dx, n.dy)
        guard pl > 0.001, nl > 0.001 else { continue }
        let cosine = min(1, max(-1, (p.dx * n.dx + p.dy * n.dy) / (pl * nl)))
        // Path boolean operations quantize coordinates; identify body corners with a small tolerance.
        let isBodyCorner = corners.contains { hypot($0.x - vertex.x, $0.y - vertex.y) < 0.01 }
        let requested = isBodyCorner ? radius : min(fontSize * 0.08, half * 0.3)
        // Reserve most of a short body-to-tail segment for the original body corner.
        let share: CGFloat = isBodyCorner ? 0.85 : 0.15
        let isTailTip = hypot(vertex.x - tip.x, vertex.y - tip.y) < 0.01
        // Bound both tangents to their own segments. Inferring the incoming direction
        // from the previous arc can send a nearly collinear join far outside the bubble.
        let limit = min(pl, nl) * share
        let tangentLength = isTailTip ? min(limit, fontSize * 0.1, half * 0.4) : limit
        let distance = min(tangentLength, requested / max(0.000001, tan(acos(cosine) / 2)))
        let entry = CGPoint(x: vertex.x + p.dx * distance / pl, y: vertex.y + p.dy * distance / pl)
        let exit = CGPoint(x: vertex.x + n.dx * distance / nl, y: vertex.y + n.dy * distance / nl)
        if started { rounded.addLine(to: entry) }
        else { rounded.move(to: entry); started = true }
        rounded.addQuadCurve(to: exit, control: vertex)
      }
      rounded.closeSubpath(); vertices = []
    }
    outline.applyWithBlock { element in
      switch element.pointee.type {
      case .moveToPoint: appendContour(); vertices.append(element.pointee.points[0])
      case .addLineToPoint: vertices.append(element.pointee.points[0])
      case .closeSubpath: appendContour()
      default: break // Both inputs contain only straight segments.
      }
    }
    appendContour()
    return rounded
  }
  @MainActor var editableTailTip: CGPoint? {
    guard tool == .step || isTextBubble, points.count > 1 else { return nil }
    return rotatedPoint(tool == .step ? stepLocalTailTip : points[1])
  }
  @MainActor func rotatedPoint(_ point: CGPoint, inverse: Bool = false) -> CGPoint {
    let center = rotationCenter, angle = CGFloat((inverse ? -rotation : rotation) * .pi / 180)
    return CGPoint(x: center.x + (point.x - center.x) * cos(angle) - (point.y - center.y) * sin(angle),
                   y: center.y + (point.x - center.x) * sin(angle) + (point.y - center.y) * cos(angle))
  }
  var stepRadius: CGFloat { max(7, width * 3) }
  var usesFixedStepTail: Bool { tool == .step && (stepRoundedRectangle == true || stepCircularBody == true) }
  var isCircularStep: Bool { tool == .step && stepCircularBody == true }
  @MainActor var stepTailLength: CGFloat { isCircularStep ? max(4, stepBodyRect.height * 0.22) : max(6, stepRadius * 0.85) }
  var stepCornerRadius: CGFloat { stepRadius * 0.4 }
  @MainActor var stepBodyRect: CGRect {
    let center = points.first ?? .zero, radius = stepRadius
    let textWidth = (String(number) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: radius * 1.15, weight: .regular)]).width
    if isCircularStep {
      let textHeight = (String(number) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: radius * 1.15, weight: .regular)]).height
      let r = max(radius, ceil(hypot(textWidth / 2 + 3, textHeight / 2 + 2)))
      return CGRect(x: center.x - r * 1.2, y: center.y - r, width: r * 2.4, height: r * 2)
    }
    let width = usesFixedStepTail ? max(radius * 2.5, ceil(textWidth + radius * 0.9)) : radius * 2
    return CGRect(x: center.x - width / 2, y: center.y - radius, width: width, height: radius * 2)
  }
  @MainActor func stepTailGeometry(toward point: CGPoint) -> (anchor: CGPoint, tip: CGPoint) {
    let center = points.first ?? .zero
    var dx = point.x - center.x, dy = point.y - center.y
    if hypot(dx, dy) < 0.001 {
      let previous = points.dropFirst().first ?? CGPoint(x: center.x + 1, y: center.y + 1)
      dx = previous.x - center.x; dy = previous.y - center.y
      if hypot(dx, dy) < 0.001 { dx = 1; dy = 1 }
    }
    let length = hypot(dx, dy), ux = dx / length, uy = dy / length
    let rect = stepBodyRect, halfWidth = rect.width / 2, halfHeight = rect.height / 2
    var distance = min(abs(ux) < 0.000001 ? .infinity : halfWidth / abs(ux),
                       abs(uy) < 0.000001 ? .infinity : halfHeight / abs(uy))
    let corner = stepCornerRadius
    if isCircularStep { distance = 1 / sqrt(ux * ux / (halfWidth * halfWidth) + uy * uy / (halfHeight * halfHeight)) }
    else if abs(ux * distance) > halfWidth - corner, abs(uy * distance) > halfHeight - corner {
      let cx = (halfWidth - corner) * (ux < 0 ? -1 : 1), cy = (halfHeight - corner) * (uy < 0 ? -1 : 1)
      let projection = ux * cx + uy * cy
      distance = projection + sqrt(max(0, projection * projection - cx * cx - cy * cy + corner * corner))
    }
    let anchor = CGPoint(x: center.x + ux * distance, y: center.y + uy * distance)
    return (anchor, CGPoint(x: anchor.x + ux * stepTailLength, y: anchor.y + uy * stepTailLength))
  }
  @MainActor func constrainedStepTail(to point: CGPoint) -> CGPoint {
    if usesFixedStepTail { return stepTailGeometry(toward: point).tip }
    // Legacy circles retain their existing tail length, while dragging changes only its direction.
    let center = points.first ?? .zero, previous = points.dropFirst().first ?? point
    let length = max(stepRadius, hypot(previous.x - center.x, previous.y - center.y))
    let dx = point.x - center.x, dy = point.y - center.y, distance = hypot(dx, dy)
    guard distance > 0.001 else { return previous }
    return CGPoint(x: center.x + dx / distance * length, y: center.y + dy / distance * length)
  }
  @MainActor var stepLocalTailTip: CGPoint {
    let tip = points.dropFirst().first ?? points.first ?? .zero
    return usesFixedStepTail ? stepTailGeometry(toward: tip).tip : tip
  }
  @MainActor var stepPath: CGPath {
    let body = isCircularStep ? CGPath(ellipseIn: stepBodyRect, transform: nil)
      : CGPath(roundedRect: stepBodyRect, cornerWidth: stepCornerRadius, cornerHeight: stepCornerRadius, transform: nil)
    guard points.count > 1 else { return body }
    let (anchor, tip) = stepTailGeometry(toward: stepLocalTailTip)
    let ux = (tip.x - anchor.x) / stepTailLength, uy = (tip.y - anchor.y) / stepTailLength
    if isCircularStep {
      let rect = stepBodyRect, a = rect.width / 2, b = rect.height / 2
      let angle = atan2(uy / b, ux / a), spread: CGFloat = 0.38
      func point(_ angle: CGFloat) -> CGPoint {
        CGPoint(x: rect.midX + a * cos(angle), y: rect.midY + b * sin(angle))
      }
      func tangent(_ angle: CGFloat) -> CGVector {
        CGVector(dx: -a * sin(angle), dy: b * cos(angle))
      }
      let path = CGMutablePath(), start = angle + spread, end = angle + 2 * .pi - spread
      path.move(to: point(start))
      let segments = Int(ceil((end - start) / (.pi / 2)))
      for index in 0..<segments {
        let from = start + (end - start) * CGFloat(index) / CGFloat(segments)
        let to = start + (end - start) * CGFloat(index + 1) / CGFloat(segments)
        let factor = 4 / 3 * tan((to - from) / 4)
        let p = point(from), q = point(to), u = tangent(from), v = tangent(to)
        path.addCurve(to: q, control1: CGPoint(x: p.x + u.dx * factor, y: p.y + u.dy * factor),
                      control2: CGPoint(x: q.x - v.dx * factor, y: q.y - v.dy * factor))
      }
      let radius = max(1.5, stepTailLength * 0.22)
      let cap = CGPoint(x: tip.x - ux * radius, y: tip.y - uy * radius)
      let upper = CGPoint(x: cap.x - uy * radius, y: cap.y + ux * radius)
      let lower = CGPoint(x: cap.x + uy * radius, y: cap.y - ux * radius)
      let before = point(end), after = point(start), beforeTangent = tangent(end), afterTangent = tangent(start)
      // Continue the ellipse tangents through the shoulders into a short round cap.
      let blend: CGFloat = 0.18
      path.addCurve(to: lower,
        control1: CGPoint(x: before.x + beforeTangent.dx * blend, y: before.y + beforeTangent.dy * blend),
        control2: CGPoint(x: lower.x - ux * radius, y: lower.y - uy * radius))
      let direction = atan2(uy, ux)
      path.addArc(center: cap, radius: radius, startAngle: direction - .pi / 2, endAngle: direction + .pi / 2, clockwise: false)
      path.addCurve(to: after,
        control1: CGPoint(x: upper.x - ux * radius, y: upper.y - uy * radius),
        control2: CGPoint(x: after.x - afterTangent.dx * blend, y: after.y - afterTangent.dy * blend))
      path.closeSubpath()
      return path
    }
    let half = isCircularStep ? min(7, stepRadius * 0.42) : min(5, stepRadius * 0.3)
    let base = CGPoint(x: anchor.x - ux * 4, y: anchor.y - uy * 4)
    let radius = min(1.5, half / 3)
    let center = CGPoint(x: tip.x - ux * radius, y: tip.y - uy * radius)
    let distance = stepTailLength + 4 - radius
    let tangentAngle = atan2(half, -distance) - acos(radius / hypot(distance, half))
    let direction = atan2(uy, ux), startAngle = direction + tangentAngle
    let tail = CGMutablePath()
    tail.move(to: CGPoint(x: base.x - uy * half, y: base.y + ux * half))
    tail.addLine(to: CGPoint(x: center.x + radius * cos(startAngle), y: center.y + radius * sin(startAngle)))
    // The cap's outermost point stays at the existing tail tip and editing node.
    tail.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: direction - tangentAngle, clockwise: true)
    tail.addLine(to: CGPoint(x: base.x + uy * half, y: base.y - ux * half))
    tail.closeSubpath()
    return body.union(tail)
  }
  @MainActor var rotationCenter: CGPoint {
    if tool == .arrow { return CGPoint(x: rect.midX, y: rect.midY) }
    if tool == .step, let point = points.first { return point }
    if isTextBubble { return CGPoint(x: textBubbleRect.midX, y: textBubbleRect.midY) }
    return CGPoint(x: unrotatedHitBounds.midX, y: unrotatedHitBounds.midY)
  }
  @MainActor var stepTailTip: CGPoint? { tool == .step ? editableTailTip : nil }
  var closedShapePath: CGPath {
    let rect = tool == .spotlight ? spotlightOpeningRect : self.rect
    if tool == .circle || (tool == .spotlight && spotlightShape == .circle) {
      return CGPath(ellipseIn: rect, transform: nil)
    }
    let radius = rectangleCornerRadius
    return radius > 0 ? CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
      : CGPath(rect: rect, transform: nil)
  }
  /// The painted perimeter, including stroke thickness, for a single closed shape.
  @MainActor var selectionOutline: CGPath? {
    guard tool.isShape || tool == .spotlight else { return nil }
    let path = closedShapePath
    let outline = path.union(path.copy(strokingWithWidth: max(1, width), lineCap: .round, lineJoin: .round, miterLimit: 10))
    var transform = selectionRotation
    return outline.copy(using: &transform)
  }
  @MainActor var selectionRotation: CGAffineTransform {
    let center = rotationCenter
    return CGAffineTransform(translationX: center.x, y: center.y)
      .rotated(by: CGFloat(rotation * .pi / 180)).translatedBy(x: -center.x, y: -center.y)
  }
  @MainActor func outlineHandlePosition(_ handle: CanvasResizeHandle) -> CGPoint {
    let rect = tool == .spotlight ? spotlightOpeningRect : self.rect
    let sx = handle.unit.x * 2 - 1, sy = handle.unit.y * 2 - 1
    let halfWidth = width > 0 ? max(0.5, width / 2) : 0
    var point = handle.position(in: rect.insetBy(dx: -halfWidth, dy: -halfWidth))
    if !handle.isEdge {
      let diagonal = sqrt(0.5)
      let isCircle = tool == .circle || (tool == .spotlight && spotlightShape == .circle)
      if isCircle, rect.width > 0, rect.height > 0 {
        let nx = sx / rect.width, ny = sy / rect.height, length = hypot(nx, ny)
        point = CGPoint(x: rect.midX + sx * rect.width / 2 * diagonal + halfWidth * nx / length,
                        y: rect.midY + sy * rect.height / 2 * diagonal + halfWidth * ny / length)
      } else if tool == .rectangle || tool == .spotlight {
        let radius = rectangleCornerRadius
        point = CGPoint(x: rect.midX + sx * (rect.width / 2 - radius + (radius + halfWidth) * diagonal),
                        y: rect.midY + sy * (rect.height / 2 - radius + (radius + halfWidth) * diagonal))
      }
    }
    return point.applying(selectionRotation)
  }
  @MainActor var hitBounds: CGRect {
    let rect = unrotatedHitBounds
    guard rotation != 0 else { return rect }
    let center = rotationCenter
    var transform = CGAffineTransform(translationX: center.x, y: center.y)
    transform = transform.rotated(by: CGFloat(rotation * .pi / 180)).translatedBy(x: -center.x, y: -center.y)
    return rect.applying(transform)
  }
  @MainActor var drawingHitBounds: CGRect {
    // A zoomed opening is clipped to the canvas, like the spotlight's shade.
    guard spotlightMagnificationScale > 1 else { return hitBounds }
    var source = self
    source.spotlightMagnificationPercent = nil
    return source.hitBounds
  }
  @MainActor private var unrotatedHitBounds: CGRect {
    if tool == .arrow, !arrowGeometry.segments.isEmpty { return arrowGeometry.strokedPath().boundingBoxOfPath }
    if tool == .ruler { return rect.insetBy(dx: -measurementTickLength, dy: -measurementTickLength).union(measurementLabelRect) }
    if tool == .text, let origin = points.first {
      if isTextBubble { return textBubblePath.boundingBoxOfPath }
      let size = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .regular)])
      return CGRect(origin: origin, size: size).insetBy(dx: -2, dy: -2)
    }
    if tool == .step, let point = points.first {
      if usesFixedStepTail { return stepPath.boundingBoxOfPath }
      let radius = stepRadius, tail = points.count > 1 ? points[1] : point
      return CGRect(x: min(point.x - radius, tail.x), y: min(point.y - radius, tail.y),
                    width: max(point.x + radius, tail.x) - min(point.x - radius, tail.x),
                    height: max(point.y + radius, tail.y) - min(point.y - radius, tail.y))
    }
    if [.blur, .pixelate, .erase].contains(tool) {
      return rect
    }
    if tool == .highlighter {
      let hw = max(4, width * 4) / 2
      return rect.insetBy(dx: -hw, dy: -hw)
    }
    let halfWidth = max(0.5, width / 2)
    let frame = tool == .spotlight ? spotlightOpeningRect : rect
    return frame.insetBy(dx: -halfWidth, dy: -halfWidth)
  }
}

nonisolated struct CanvasAlignmentGuide: Equatable, Sendable {
  let start: CGPoint
  let end: CGPoint
}

nonisolated struct CanvasImageLayer: Codable, Equatable, Identifiable, Sendable {
  let id: UUID
  var frame: CGRect
  var rotation: Double = 0
  var contentMask: CanvasContentMask?
  var displayBounds: CGRect {
    let angle = CGFloat(rotation * .pi / 180)
    let w = abs(frame.width * cos(angle)) + abs(frame.height * sin(angle))
    let h = abs(frame.width * sin(angle)) + abs(frame.height * cos(angle))
    return CGRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
  }
}
nonisolated struct CanvasArchive: Codable, Sendable {
  static let currentVersion = 1
  var version = 1
  let primaryID: UUID
  let resources: [UUID: Data]
  let timeline: [AnnotationDocument]
  let index: Int
  static func resourceIDs(primaryID: UUID, timeline: [AnnotationDocument]) -> Set<UUID> {
    var ids = Set(timeline.flatMap { $0.layers.map(\.id) }).union([primaryID])
    for document in timeline {
      if let primary = document.primaryLayerID {
        ids.insert(primary)
      }
    }
    return ids
  }
  @MainActor func validated() throws -> CanvasArchive {
    guard version == Self.currentVersion else {
      if version > Self.currentVersion { throw CanvasDocumentStore.Failure.unsupportedVersion(version) }
      throw CanvasDocumentStore.Failure.invalidArchive
    }
    guard !timeline.isEmpty, timeline.indices.contains(index) else { throw CanvasDocumentStore.Failure.invalidArchive }
    let start = max(0, index - AnnotationSession.undoLimit)
    let end = min(timeline.count, start + AnnotationSession.undoLimit + 1)
    let retainedTimeline = Array(timeline[start..<end])
    func finite(_ rect: CGRect) -> Bool {
      rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite
        && rect.width >= 0 && rect.height >= 0
    }
    for document in retainedTimeline {
      guard (0...128).contains(document.padding), document.crop.map(finite) ?? true,
        (document.imageCornerRadius.map { $0.isFinite && (0...64).contains($0) } ?? true),
        document.canvasWhiteRegions?.allSatisfy(finite) ?? true,
        document.canvasExtensionFills?.allSatisfy({ finite($0.rect) && $0.color.isValid }) ?? true,
        document.layers.allSatisfy({ finite($0.frame) && $0.rotation.isFinite && ($0.contentMask?.isValid ?? true) }),
        document.marks.allSatisfy({ mark in
          mark.points.allSatisfy { $0.x.isFinite && $0.y.isFinite } && mark.width.isFinite && mark.width >= 0
            && mark.rotation.isFinite && (mark.contentMask?.isValid ?? true) && (mark.textSize.map { $0.isFinite && $0 > 0 } ?? true)
            && (mark.textWrapWidth.map { $0.isFinite && $0 > 0 } ?? true)
            && (mark.textBubbleTailAnchor.map { $0.fraction.isFinite && (0...1).contains($0.fraction) } ?? true)
            && (mark.magnification.map { $0.isFinite && (1.5...4).contains($0) && mark.tool.isShape && mark.solidRedaction != true } ?? true)
            && (mark.spotlightMagnificationPercent.map {
              AnnotationMark.spotlightMagnificationRange.contains($0) && mark.tool == .spotlight && mark.solidRedaction != true
            } ?? true)
            && (mark.effectIntensity.map { $0.isFinite && (2...40).contains($0) } ?? true)
            && (mark.textEffectRects.map { rects in
              [.blur, .erase].contains(mark.tool) && !rects.isEmpty && rects.allSatisfy {
                $0.minX.isFinite && $0.minY.isFinite && $0.width.isFinite && $0.height.isFinite
                  && $0.minX >= 0 && $0.minY >= 0 && $0.width > 0 && $0.height > 0
                  && $0.maxX <= 1.000001 && $0.maxY <= 1.000001
              }
            } ?? true)
            && (mark.measurementOverride.map { $0.isFinite && $0 >= 0 } ?? true)
            && (mark.measurementUnit.map { AnnotationMark.validMeasurementUnit($0) && mark.measurementOverride != nil } ?? true)
            && (mark.tool != .ruler || mark.points.count == 2)
            && mark.color.isValid && mark.color.isRainbow != true
            && (mark.fillColor.map { $0.isValid && mark.tool.isShape && mark.solidRedaction != true } ?? true)
            && (mark.arrowStyle.map { _ in mark.tool == .arrow } ?? true)
        }) else { throw CanvasDocumentStore.Failure.invalidArchive }
      if let size = document.canvasSize { try AnnotationRenderer.validateSize(size) }
    }
    let ids = Self.resourceIDs(primaryID: primaryID, timeline: retainedTimeline)
    guard ids.allSatisfy({ resources[$0] != nil }) else { throw CanvasDocumentStore.Failure.invalidArchive }
    return CanvasArchive(primaryID: primaryID, resources: resources.filter { ids.contains($0.key) },
      timeline: retainedTimeline, index: index - start)
  }
}

/// Region handles change the rectangle; object handles use the existing uniform scale rule.
nonisolated enum CanvasResizeHandle: Int, CaseIterable {
  case topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight
  var oppositeHandle: Self {
    switch self {
    case .topLeft: .bottomRight
    case .top: .bottom
    case .topRight: .bottomLeft
    case .left: .right
    case .right: .left
    case .bottomLeft: .topRight
    case .bottom: .top
    case .bottomRight: .topLeft
    }
  }
  var isEdge: Bool { unit.x == 0.5 || unit.y == 0.5 }
  var unit: CGPoint {
    switch self {
    case .topLeft: CGPoint(x: 0, y: 0)
    case .top: CGPoint(x: 0.5, y: 0)
    case .topRight: CGPoint(x: 1, y: 0)
    case .left: CGPoint(x: 0, y: 0.5)
    case .right: CGPoint(x: 1, y: 0.5)
    case .bottomLeft: CGPoint(x: 0, y: 1)
    case .bottom: CGPoint(x: 0.5, y: 1)
    case .bottomRight: CGPoint(x: 1, y: 1)
    }
  }
  func position(in rect: CGRect) -> CGPoint { CGPoint(x: rect.minX + unit.x * rect.width, y: rect.minY + unit.y * rect.height) }
  func opposite(in rect: CGRect) -> CGPoint { CGPoint(x: rect.minX + (1 - unit.x) * rect.width, y: rect.minY + (1 - unit.y) * rect.height) }
  func resized(_ rect: CGRect, to point: CGPoint) -> CGRect {
    let anchor = opposite(in: rect)
    let x = unit.x == 0.5 ? rect.minX : min(anchor.x, point.x)
    let y = unit.y == 0.5 ? rect.minY : min(anchor.y, point.y)
    return CGRect(x: x, y: y, width: unit.x == 0.5 ? rect.width : max(1, abs(point.x - anchor.x)),
                  height: unit.y == 0.5 ? rect.height : max(1, abs(point.y - anchor.y)))
  }
  func scale(in rect: CGRect, to point: CGPoint) -> CGFloat {
    let anchor = opposite(in: rect), start = position(in: rect)
    let dx = start.x - anchor.x, dy = start.y - anchor.y
    let length = dx * dx + dy * dy
    guard length > 0 else { return 1 }
    return max(0.01, ((point.x - anchor.x) * dx + (point.y - anchor.y) * dy) / length)
  }
}
