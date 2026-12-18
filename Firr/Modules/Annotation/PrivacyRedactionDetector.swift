import CoreGraphics
import Vision

nonisolated extension CGContext {
  private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

  static func makeSRGB(
    width: Int,
    height: Int,
    bytesPerRow: Int = 0,
    bigEndian: Bool = false
  ) -> CGContext? {
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
      | (bigEndian ? CGBitmapInfo.byteOrder32Big.rawValue : 0)
    return CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: bytesPerRow,
      space: sRGBColorSpace,
      bitmapInfo: bitmapInfo
    )
  }
}

nonisolated enum PrivacyRedactionKind: String, CaseIterable, Sendable {
  case faces, avatars, sensitiveText
  var emptyResultMessage: String {
    switch self {
    case .faces: "No faces found."
    case .avatars: "No chat avatars found."
    case .sensitiveText: "No sensitive information found."
    }
  }
  var title: String {
    switch self {
    case .faces: "Redact faces"
    case .avatars: "Redact chat avatars"
    case .sensitiveText: "Redact sensitive information"
    }
  }
  var symbol: String {
    switch self {
    case .faces: "face.dashed"
    case .avatars: "person.crop.square"
    case .sensitiveText: "lock.app.dashed"
    }
  }
}

/// Rectangles always use original image pixels, with a top-left origin.
nonisolated struct PrivacyRedactionCandidate: Identifiable, Sendable {
  let id: UUID
  var rect: CGRect
  let confidence: Float
  var isIncluded: Bool
  init(rect: CGRect, confidence: Float, isIncluded: Bool? = nil) {
    id = UUID(); self.rect = rect; self.confidence = confidence
    self.isIncluded = isIncluded ?? (confidence >= 0.8)
  }
}

/// Serializes CPU-heavy Vision work across editors, away from the main actor.
/// Cancellation is checked between requests; an in-flight Vision request may finish,
/// but its cancelled result can never enter a session.
actor PrivacyRedactionDetector {
  static let shared = PrivacyRedactionDetector()

  /// Only visit text/bubble boxes on the candidate's rows. Exact geometry
  /// predicates still decide matches, so indexing cannot remove a valid box.
  nonisolated private struct RowIndex {
    private(set) var rects: [CGRect] = []
    private var rows: [Int: [Int]] = [:]
    private static let rowHeight: CGFloat = 128

    init(_ rects: [CGRect] = []) {
      self.rects.reserveCapacity(rects.count)
      for rect in rects { insert(rect) }
    }

    mutating func insert(_ rect: CGRect) {
      let index = rects.count
      rects.append(rect)
      guard !rect.isNull && !rect.isEmpty else { return }
      for row in Self.row(rect.minY)...Self.row(rect.maxY) { rows[row, default: []].append(index) }
    }

    private static func row(_ y: CGFloat) -> Int { Int(floor(y / rowHeight)) }

    func near(_ rect: CGRect) -> [CGRect] {
      let minRow = Self.row(rect.minY), maxRow = Self.row(rect.maxY)
      if minRow == maxRow {
        return (rows[minRow] ?? []).map { rects[$0] }
      }
      var visited = Set<Int>()
      var result: [CGRect] = []
      for row in minRow...maxRow {
        for index in rows[row] ?? [] where visited.insert(index).inserted { result.append(rects[index]) }
      }
      return result
    }

    func containsNear(_ rect: CGRect, where predicate: (CGRect) -> Bool) -> Bool {
      let minRow = Self.row(rect.minY), maxRow = Self.row(rect.maxY)
      if minRow == maxRow {
        for index in rows[minRow] ?? [] where predicate(rects[index]) { return true }
        return false
      }
      var visited = Set<Int>()
      for row in minRow...maxRow {
        for index in rows[row] ?? [] where visited.insert(index).inserted {
          if predicate(rects[index]) { return true }
        }
      }
      return false
    }
  }

  func detect(image: CGImage, kind: PrivacyRedactionKind, seed: CGRect? = nil) throws -> [PrivacyRedactionCandidate] {
    let startedAt = ContinuousClock.now
    defer { ActionTiming.record(kind == .faces ? "privacy.faces" : "privacy.avatars", from: startedAt) }
    try Task.checkCancellation()
    SensitiveTextDetector.prepareMetalArchiveCacheIfNeeded()
    let size = CGSize(width: image.width, height: image.height)
    if kind == .faces {
      var faces: [(rect: CGRect, confidence: Float)] = []
      func detectFaces(in input: CGImage, origin: CGPoint) throws {
        try autoreleasepool {
          try Task.checkCancellation()
          let request = VNDetectFaceRectanglesRequest()
          try VNImageRequestHandler(cgImage: input, orientation: .up).perform([request])
          faces += (request.results ?? []).map {
            (Self.pixelRect($0.boundingBox, size: CGSize(width: input.width, height: input.height))
              .offsetBy(dx: origin.x, dy: origin.y), $0.confidence)
          }
        }
      }
      try detectFaces(in: image, origin: .zero)
      // Wide screenshots shrink small faces in Vision's full-frame pass. Overlap
      // tiles so a face on a tile boundary is still visible in an adjacent tile.
      for rect in Self.faceTiles(width: image.width, height: image.height) {
        try Task.checkCancellation()
        try autoreleasepool {
          if let tile = image.cropping(to: rect) { try detectFaces(in: tile, origin: rect.origin) }
        }
      }
      try Task.checkCancellation()
      return Self.faceCandidates(faces, size: size)
    }

    let text = VNRecognizeTextRequest()
    // Fast recognition misses CJK names and messages: glyphs then look like
    // square avatars, while real avatars lose their neighboring text context.
    text.recognitionLevel = .accurate
    text.usesLanguageCorrection = false
    text.automaticallyDetectsLanguage = true
    text.recognitionLanguages = OCRLanguagePreferences.resolved([], supported: try text.supportedRecognitionLanguages())
    var contours: [CGRect] = [], textLines: [RecognizedTextLine] = []
    // Keep small avatars and messages legible in tall scrolling screenshots.
    // Tile evidence is collected in source coordinates before matching columns.
    let stripHeight = 2048, overlap = 384
    let needsStrips = image.height > stripHeight && image.height / 2 >= image.width
    let step = stripHeight - overlap
    let starts = needsStrips ? Array(stride(from: 0, to: image.height - overlap, by: step)) : [0]
    for (index, y) in starts.enumerated() {
      try autoreleasepool {
        try Task.checkCancellation()
        let height = needsStrips ? min(stripHeight, image.height - y) : image.height
        let area = CGRect(x: 0, y: y, width: image.width, height: height)
        guard let input = needsStrips ? image.cropping(to: area) : image else { return }
        let first = index == 0, last = index == starts.count - 1
        let stripSize = area.size
        // RGB components retain equally bright color boundaries. Edge and
        // contour components fill in low-contrast and card/wallpaper outlines.
        let components = try Self.colorComponents(input) + Self.dualEdgeComponents(input) +
          Self.contourComponents(input)
        // A uniform strip has no message or avatar boundaries for OCR to support.
        guard !needsStrips || !components.isEmpty else { return }
        contours += components.compactMap { rect in
          // Ignore fragments cut by an internal strip edge. The overlap
          // provides an intact observation for any avatar at the join.
          guard (first || rect.minY > 1), (last || rect.maxY < stripSize.height - 1) else { return nil }
          return rect.offsetBy(dx: 0, dy: area.minY)
        }
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage: input, orientation: .up).perform([text])
        textLines += (text.results ?? []).compactMap { observation in
          let rect = Self.pixelRect(observation.boundingBox, size: stripSize)
          // Assign overlap to one strip to avoid counting the same OCR line twice.
          guard (first || rect.midY >= CGFloat(overlap / 2)),
                (last || rect.midY < stripSize.height - CGFloat(overlap / 2)) else { return nil }
          let fullRect = rect.offsetBy(dx: 0, dy: area.minY)
          let candidate = observation.topCandidates(1).first
          let content = candidate?.string ?? ""
          guard let candidate else { return RecognizedTextLine(rect: fullRect, nicknameRect: fullRect, text: content) }
          // Vision often returns the whole-line box for CJK substrings. Fall back
          // to a glyph-width estimate so a prefix never covers the message body.
          func subRect(_ range: Range<String.Index>) -> CGRect {
            if let box = try? candidate.boundingBox(for: range)?.boundingBox, box.width > 0, box.height > 0 {
              let mapped = Self.pixelRect(box, size: stripSize).offsetBy(dx: 0, dy: area.minY)
              if mapped.width < fullRect.width * 0.94 { return mapped }
            }
            return Self.proportionalRect(text: content, range: range, in: fullRect)
          }
          let nicknameRect = Self.nicknamePrefixRange(in: content).map(subRect) ?? fullRect
          return RecognizedTextLine(rect: fullRect, nicknameRect: nicknameRect, text: content,
            senderRect: Self.senderPrefixRange(in: content).map(subRect),
            mentionRects: Self.mentionRanges(in: content).map(subRect))
        }
      }
    }
    try Task.checkCancellation()
    let textBoxes = textLines.map(\.rect)
    let chatMatches = Self.avatarCandidates(contours: contours, text: textBoxes, size: size, seed: seed)
    let humanDetections = try Self.detectAvatarHumans(in: image)
    try Task.checkCancellation()
    let universalMatches = try Self.universalAvatarCandidates(
      image: image, contours: contours, text: textBoxes, humans: humanDetections, size: size
    )
    var avatars = Self.mergeAvatarCandidates(chatMatches + universalMatches, size: size)
    // Conversation lists: a row with the same title/preview layout as confirmed
    // rows also has an avatar, even when its image (e.g. a group grid) was missed.
    let listRows = Self.listRowAvatars(avatars: avatars.map(\.rect), textLines: textLines,
                                       contours: contours, size: size)
    if !listRows.isEmpty {
      avatars = Self.mergeAvatarCandidates(avatars + listRows.map { .init(rect: $0, confidence: 0.82) }, size: size)
    }
    let nicknames = Self.nicknameCandidates(
      avatars: avatars.map(\.rect), textLines: textLines, contours: contours, size: size
    )
    let compactRows = Self.compactListRowCandidates(
      avatars: avatars.map(\.rect), textLines: textLines, contours: contours, size: size
    )
    let edgeClipped = Self.edgeClippedColumnCandidates(
      avatars: avatars.map(\.rect), nicknames: nicknames.map(\.rect), contours: contours, size: size
    )
    return Self.mergeAvatarCandidates(avatars + nicknames + compactRows + edgeClipped, size: size)
  }

  nonisolated static func pixelRect(_ normalized: CGRect, size: CGSize) -> CGRect {
    CGRect(x: normalized.minX * size.width, y: (1 - normalized.maxY) * size.height,
           width: normalized.width * size.width, height: normalized.height * size.height)
  }

  nonisolated static func faceTiles(width: Int, height: Int) -> [CGRect] {
    let tile = 768
    guard width > 0, height > 0, max(width, height) > 1024 else { return [] }
    func starts(_ length: Int) -> [Int] {
      let last = max(0, length - tile)
      return Array(stride(from: 0, to: last, by: tile * 3 / 4)) + [last]
    }
    return starts(height).flatMap { y in
      starts(width).map { x in
        CGRect(x: x, y: y, width: min(tile, width - x), height: min(tile, height - y))
      }
    }
  }

  nonisolated static func faceCandidates(_ detections: [(rect: CGRect, confidence: Float)],
                                         size: CGSize) -> [PrivacyRedactionCandidate] {
    let bounds = CGRect(origin: .zero, size: size)
    let ordered = detections.compactMap { detection -> (rect: CGRect, confidence: Float)? in
      guard let rect = visibleRect(detection.rect, in: bounds),
            (0...1).contains(detection.confidence) else { return nil }
      return (rect, detection.confidence)
    }.sorted { $0.rect.width * $0.rect.height > $1.rect.width * $1.rect.height }
    var faces: [(rect: CGRect, confidence: Float)] = []
    for detection in ordered {
      let rect = detection.rect
      if let index = faces.firstIndex(where: { face in
        let overlap = face.rect.intersection(rect)
        return !overlap.isNull && overlap.width * overlap.height >= rect.width * rect.height * 0.65 &&
          abs(face.rect.midX - rect.midX) <= face.rect.width * 0.35 &&
          abs(face.rect.midY - rect.midY) <= face.rect.height * 0.35
      }) {
        faces[index].rect = faces[index].rect.union(rect)
        faces[index].confidence = max(faces[index].confidence, detection.confidence)
      } else {
        faces.append(detection)
      }
    }
    return faces.map { face in
      // Expand only after deduplication so neighboring faces stay distinct.
      let padded = face.rect.insetBy(dx: -face.rect.width * 0.18, dy: -face.rect.height * 0.25)
      return .init(rect: padded.integral.intersection(bounds), confidence: face.confidence)
    }
  }

  nonisolated private static func visibleRect(_ rect: CGRect, in bounds: CGRect) -> CGRect? {
    guard [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite), !rect.isEmpty else { return nil }
    let visible = rect.intersection(bounds)
    return visible.isEmpty ? nil : visible
  }

  nonisolated private static func colorComponents(_ image: CGImage) throws -> [CGRect] {
    let factor = min(1, 1600 / CGFloat(max(image.width, image.height)))
    let width = max(1, Int(CGFloat(image.width) * factor)), height = max(1, Int(CGFloat(image.height) * factor))
    guard let context = CGContext.makeSRGB(width: width, height: height, bytesPerRow: width * 4, bigEndian: true),
      let data = context.data else { return [] }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    var histogram = [Int](repeating: 0, count: 32768)
    for pixel in stride(from: 0, to: width * height, by: 4) where bytes[pixel * 4 + 3] > 200 {
      let key = (Int(bytes[pixel * 4]) >> 3) << 10 | (Int(bytes[pixel * 4 + 1]) >> 3) << 5 | (Int(bytes[pixel * 4 + 2]) >> 3)
      histogram[key] += 1
    }
    let background = histogram.indices.max(by: { histogram[$0] < histogram[$1] }) ?? 0
    let red = ((background >> 10) & 31) * 8 + 4, green = ((background >> 5) & 31) * 8 + 4, blue = (background & 31) * 8 + 4
    var foreground = [Bool](repeating: false, count: width * height)
    for pixel in foreground.indices {
      if pixel % 16384 == 0 { try Task.checkCancellation() }
      foreground[pixel] = bytes[pixel * 4 + 3] > 200 && max(abs(Int(bytes[pixel * 4]) - red),
        abs(Int(bytes[pixel * 4 + 1]) - green), abs(Int(bytes[pixel * 4 + 2]) - blue)) > 10
    }
    var rects: [CGRect] = [], stack: [Int32] = []
    for start in foreground.indices where foreground[start] {
      try Task.checkCancellation()
      foreground[start] = false; stack.append(Int32(start))
      var minX = width, minY = height, maxX = 0, maxY = 0, count = 0
      while let index = stack.popLast() {
        let index = Int(index), x = index % width, y = index / width
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y); count += 1
        if count % 16384 == 0 { try Task.checkCancellation() }
        // Avoid allocating a four-element Array for every foreground pixel.
        if x > 0 && foreground[index - 1] { foreground[index - 1] = false; stack.append(Int32(index - 1)) }
        if x + 1 < width && foreground[index + 1] { foreground[index + 1] = false; stack.append(Int32(index + 1)) }
        if y > 0 && foreground[index - width] { foreground[index - width] = false; stack.append(Int32(index - width)) }
        if y + 1 < height && foreground[index + width] { foreground[index + width] = false; stack.append(Int32(index + width)) }
      }
      if maxX - minX >= 5, maxY - minY >= 5, count > 24 {
        rects.append(CGRect(x: CGFloat(minX) / factor, y: CGFloat(minY) / factor,
                            width: CGFloat(maxX - minX + 1) / factor, height: CGFloat(maxY - minY + 1) / factor))
      }
    }
    return rects
  }

  nonisolated private static func dualEdgeComponents(_ image: CGImage) throws -> [CGRect] {
    let factor = min(1, 2048 / CGFloat(max(image.width, image.height)))
    let width = max(1, Int(CGFloat(image.width) * factor)), height = max(1, Int(CGFloat(image.height) * factor))
    guard width > 1, height > 1,
      let context = CGContext.makeSRGB(width: width, height: height, bytesPerRow: width * 4, bigEndian: true),
      let data = context.data else { return [] }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    var lowEdges = [Bool](repeating: false, count: width * height)
    var highEdges = [Bool](repeating: false, count: width * height)
    let rowStride = width * 4
    for y in 1..<height {
      try Task.checkCancellation()
      let rowOffset = y * width
      for x in 1..<width {
        let index = rowOffset + x, pixel = index * 4
        guard bytes[pixel + 3] > 200 else { continue }
        let left = pixel - 4, above = pixel - rowStride
        let gradient = max(abs(Int(bytes[pixel]) - Int(bytes[left])), abs(Int(bytes[pixel + 1]) - Int(bytes[left + 1])),
          abs(Int(bytes[pixel + 2]) - Int(bytes[left + 2])), abs(Int(bytes[pixel]) - Int(bytes[above])),
          abs(Int(bytes[pixel + 1]) - Int(bytes[above + 1])), abs(Int(bytes[pixel + 2]) - Int(bytes[above + 2])))
        if gradient >= 2 {
          lowEdges[index] = true
          if gradient >= 18 { highEdges[index] = true }
        }
      }
    }
    return try extractEdgeRects(&lowEdges, width: width, height: height, factor: factor) +
      extractEdgeRects(&highEdges, width: width, height: height, factor: factor)
  }

  nonisolated private static func extractEdgeRects(
    _ edges: inout [Bool],
    width: Int,
    height: Int,
    factor: CGFloat
  ) throws -> [CGRect] {
    var rects: [CGRect] = [], stack: [Int32] = []
    for start in edges.indices where edges[start] {
      try Task.checkCancellation()
      edges[start] = false; stack.append(Int32(start))
      var minX = width, minY = height, maxX = 0, maxY = 0, count = 0
      while let item = stack.popLast() {
        let index = Int(item), x = index % width, y = index / width
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y); count += 1
        if count % 16384 == 0 { try Task.checkCancellation() }
        // Eight-connected outlines include diagonal and antialiased boundaries.
        for dy in -1...1 {
          let row = y + dy
          guard row >= 0 && row < height else { continue }
          for dx in -1...1 {
            let column = x + dx
            guard column >= 0 && column < width else { continue }
            let next = row * width + column
            if edges[next] { edges[next] = false; stack.append(Int32(next)) }
          }
        }
      }
      // Adjacent-pixel gradients place the far boundary one pixel beyond the fill.
      if maxX - minX >= 2, maxY - minY >= 2, count > 4 {
        rects.append(CGRect(x: CGFloat(minX) / factor, y: CGFloat(minY) / factor,
          width: CGFloat(maxX - minX) / factor, height: CGFloat(maxY - minY) / factor))
      }
    }
    return rects
  }

  nonisolated private static func contourComponents(_ image: CGImage) throws -> [CGRect] {
    try autoreleasepool {
      try Task.checkCancellation()
      let size = CGSize(width: image.width, height: image.height)
      let shortest = min(size.width, size.height)
      let minimum = max(12, shortest * 0.012)
      let maximum = min(320, shortest * 0.25)
      let request = VNDetectContoursRequest()
      request.contrastAdjustment = 1.5
      request.detectsDarkOnLight = true
      request.maximumImageDimension = 1024
      try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
      guard let observation = request.results?.first else { return [] }
      let limit = min(observation.contourCount, 800)
      var rects: [CGRect] = []
      for index in 0..<limit {
        if index % 64 == 0 { try Task.checkCancellation() }
        guard let contour = try? observation.contour(at: index) else { continue }
        let normalized = contour.normalizedPath.boundingBoxOfPath
        guard !normalized.isNull, !normalized.isEmpty else { continue }
        let rect = pixelRect(normalized, size: size)
        guard rect.width >= minimum, rect.height >= minimum,
              rect.width <= maximum, rect.height <= maximum,
              (0.72...1.38).contains(rect.width / rect.height) else { continue }
        rects.append(rect)
      }
      return rects
    }
  }

  /// A layout heuristic, not an avatar classifier. Image contents are never compared.
  nonisolated static func avatarCandidates(contours: [CGRect], text: [CGRect], size: CGSize,
                                          seed: CGRect?) -> [PrivacyRedactionCandidate] {
    let bounds = CGRect(origin: .zero, size: size)
    let contours = contours.compactMap { visibleRect($0, in: bounds) }
    let seed = seed.flatMap { visibleRect($0, in: bounds) }
    let shortest = min(size.width, size.height)
    let minimum = max(10, shortest * 0.012)
    let maximum = min(320, shortest * 0.23)
    let textIndex = RowIndex(text.compactMap { visibleRect($0, in: bounds) })
    func isShortened(_ rect: CGRect) -> Bool {
      (0.25..<0.78).contains(rect.height / rect.width)
    }
    func isVerticallyClipped(_ rect: CGRect) -> Bool {
      (rect.minY <= 1 || rect.maxY >= bounds.maxY - 1) && isShortened(rect)
    }
    let avatarShapes = contours.filter { rect in
      guard rect.width >= minimum, rect.width <= maximum, rect.height <= maximum,
            (rect.height >= minimum && (0.78...1.28).contains(rect.width / rect.height)) ||
              isShortened(rect) else { return false }
      // Reject text before deduplication and peer-column matching. Otherwise
      // glyphs can suppress real outlines or supply false evidence of a column.
      return !textIndex.near(rect).contains { box in
        // OCR boxes can stop just inside the antialiased contour of a glyph.
        let margin = max(1, box.height * 0.08)
        let overlap = box.insetBy(dx: -margin, dy: -margin).intersection(rect)
        return !overlap.isNull && overlap.width * overlap.height / (rect.width * rect.height) > 0.7
      }
    }.sorted { first, second in
      let firstFragment = isShortened(first) && !isVerticallyClipped(first)
      let secondFragment = isShortened(second) && !isVerticallyClipped(second)
      if firstFragment != secondFragment { return !firstFragment }
      return first.width * first.height > second.width * second.height
    }
    var shapeIndex = RowIndex()
    for rect in avatarShapes {
      if Task.isCancelled { return [] }
      // Suppress inner decoration and duplicate opposite-polarity outlines,
      // without letting a merged multi-element container swallow an avatar inside it.
      if shapeIndex.containsNear(rect, where: { existing in
        guard existing.width <= rect.width * 2.5, existing.height <= rect.height * 2.5 else { return false }
        let overlap = existing.intersection(rect)
        return !overlap.isNull && overlap.width * overlap.height / (rect.width * rect.height) > 0.72
      }) { continue }
      shapeIndex.insert(rect)
      if shapeIndex.rects.count == 1500 { break }
    }
    var shapes = shapeIndex.rects
    if let seed {
      shapes.removeAll { $0.intersects(seed) && abs($0.midX - seed.midX) < seed.width * 0.5 }
      shapes.append(seed)
    }
    let bubbles = contours.filter { $0.width >= minimum * 0.7 && $0.height >= minimum * 0.35 }
    let bubbleIndex = RowIndex(bubbles)
    var evidence: [AvatarRow] = []
    for (index, rect) in shapes.enumerated() {
      if Task.isCancelled { return [] }
      let side = max(rect.width, rect.height)
      let context = CGRect(x: rect.minX, y: rect.minY - side * 0.2,
        width: rect.width, height: rect.height + side * 0.65)
      let nearbyText = textIndex.near(context)
      let nearbyBubbles = bubbleIndex.near(context)
      let shortened = isShortened(rect)
      for direction in [AvatarRow.Direction.left, .right] {
        func gap(to message: CGRect) -> CGFloat {
          direction == .right ? message.minX - rect.maxX : rect.minX - message.maxX
        }
        func isNeighbor(_ message: CGRect) -> Bool {
          (0...(side * 1.8)).contains(gap(to: message)) && message.width >= side * 0.7 &&
            message.maxY >= rect.minY - side * 0.2 && message.minY <= rect.maxY + side * 0.45 &&
            message.height < side * 7
        }
        let neighboringBubbles = nearbyBubbles.filter {
          $0.width > $0.height * 1.5 && $0.width > minimum * 1.5 &&
            $0.height >= side * 0.65 && isNeighbor($0)
        }
        let hasBubble = !neighboringBubbles.isEmpty
        let hasText = nearbyText.contains(where: isNeighbor) || neighboringBubbles.contains { bubble in
          textIndex.near(bubble).contains { bubble.contains($0.insetBy(dx: -side * 0.08, dy: -side * 0.08)) }
        }
        // Bubble tops align with avatars even when the body is unusually short,
        // tall, clipped by an internal header bar, or an image/sticker attachment.
        let hasAlignedBubble = nearbyBubbles.contains { bubble in
          guard (0...(side * 0.65)).contains(gap(to: bubble)), bubble.width >= side * 0.7,
                abs(bubble.minY - rect.minY) <= side * 0.3,
                bubble.height >= rect.height * 0.65 else { return false }
          if bubble.height <= side * 1.35 {
            return bubble.width >= bubble.height &&
              (bubble.width <= side * 2 || (shortened && abs(bubble.maxY - rect.maxY) <= side * 0.35 && bubble.width <= side * 8))
          }
          let top = CGRect(x: bubble.minX, y: bubble.minY, width: bubble.width, height: side * 1.35)
          if bubble.width > bubble.height * 0.65 && textIndex.near(top).contains(where: { top.contains($0) }) {
            return true
          }
          return !shortened && (side * 1.25...side * 6.5).contains(bubble.width) &&
            bubble.height <= side * 6.5 && (0.5...2.2).contains(bubble.width / bubble.height)
        }
        let clipped = isVerticallyClipped(rect)
        let standardShape = !shortened || clipped || rect == seed
        if hasAlignedBubble || (standardShape && (hasText || hasBubble)) {
          evidence.append(.init(index: index, rect: rect, direction: direction,
                                hasBubble: standardShape && hasBubble, hasText: standardShape && hasText,
                                clipped: clipped, hasAlignedBubble: hasAlignedBubble))
        }
      }
    }
    var confidences = Array(repeating: Float.zero, count: shapes.count)
    if seed != nil { confidences[shapes.count - 1] = 1 }
    for row in evidence {
      if Task.isCancelled { return [] }
      guard row.hasBubble || row.hasText else { continue }
      let rect = row.rect
      let side = max(rect.width, rect.height)
      let hasPeer = evidence.contains { other in
        let otherStandardAligned = !other.clipped && !isShortened(other.rect) && other.hasAlignedBubble
        return other.direction == row.direction &&
          (other.hasBubble || other.hasText || (row.hasBubble && row.hasText && otherStandardAligned)) &&
          (row.hasBubble || other.hasBubble || otherStandardAligned) &&
          (!other.clipped || (!row.clipped && row.hasBubble && row.hasText && other.hasBubble && other.hasText)) &&
          abs(other.rect.midX - rect.midX) < side * 0.35 &&
          abs(other.rect.midY - rect.midY) > side * 0.8 &&
          (0.72...1.38).contains(other.rect.width / rect.width) &&
          (row.clipped || other.clipped || (0.72...1.38).contains(other.rect.height / rect.height))
      }
      let seedMatch = seed.map { sample in
        (0.78...1.28).contains(rect.width / sample.width) &&
          (row.clipped || (0.78...1.28).contains(rect.height / sample.height))
      } ?? false
      // Aligned icons with only adjacent labels are common in settings and lists.
      guard hasPeer || seedMatch else { continue }
      let confidence: Float = hasPeer && row.hasText && row.hasBubble ? 0.88 : 0.58
      confidences[row.index] = max(confidences[row.index], confidence)
    }
    let initialConfirmedRows = evidence.filter {
      !$0.clipped && $0.hasText && $0.hasBubble && confidences[$0.index] >= 0.88
    }
    var confirmedRows = initialConfirmedRows
    // A confirmed chat column on one side also validates opposite-side chat rows in two-sided conversations.
    for row in evidence where !row.clipped && !isShortened(row.rect) &&
      ((row.hasBubble && row.hasText) || row.hasAlignedBubble) && confidences[row.index] == 0 {
      if Task.isCancelled { return [] }
      if initialConfirmedRows.contains(where: { peer in
        peer.direction != row.direction &&
          (row.direction == .left ? row.rect.minX - peer.rect.maxX : peer.rect.minX - row.rect.maxX) >= peer.rect.width * 3 &&
          (0.78...1.28).contains(row.rect.width / peer.rect.width) &&
          (0.78...1.28).contains(row.rect.height / peer.rect.height)
      }) {
        confidences[row.index] = 0.58
        confirmedRows.append(row)
      }
    }
    for row in evidence where row.hasAlignedBubble && confidences[row.index] == 0 {
      if Task.isCancelled { return [] }
      if confirmedRows.contains(where: { peer in
        peer.direction == row.direction && abs(peer.rect.midX - row.rect.midX) < peer.rect.width * 0.25 &&
          abs(peer.rect.midY - row.rect.midY) > peer.rect.width * 0.8 &&
          (0.78...1.28).contains(row.rect.width / peer.rect.width) &&
          row.rect.height <= peer.rect.height * 1.28
      }) {
        confidences[row.index] = 0.58
      }
    }
    for index in textMessageAvatars(rows: evidence, text: textIndex) {
      confidences[index] = max(confidences[index], 0.58)
    }
    if let incoming = confirmedRows.filter({ $0.direction == .right }).map(\.rect).min(by: { $0.minX < $1.minX }) {
      for rect in conversationListAvatars(shapes: shapes, text: textIndex, incoming: incoming) {
        if let index = shapes.firstIndex(of: rect) {
          confidences[index] = max(confidences[index], 0.58)
        } else {
          shapes.append(rect)
          confidences.append(0.58)
        }
      }
    }
    return zip(shapes, confidences).compactMap { rect, confidence -> PrivacyRedactionCandidate? in
      guard confidence > 0 else { return nil }
      let padding = max(rect.width, rect.height) * 0.06
      return PrivacyRedactionCandidate(rect: rect.insetBy(dx: -padding, dy: -padding).integral.intersection(bounds),
                                       confidence: confidence)
    }.sorted { $0.rect.minY == $1.rect.minY ? $0.rect.minX < $1.rect.minX : $0.rect.minY < $1.rect.minY }
  }

  nonisolated private static func textMessageAvatars(rows: [AvatarRow], text: RowIndex) -> Set<Int> {
    let messages = rows.compactMap { row -> TextMessageRow? in
      guard row.hasText, !row.clipped, !row.hasBubble, !row.hasAlignedBubble else { return nil }
      let rect = row.rect
      let side = rect.width
      func leadingEdge(_ line: CGRect) -> CGFloat {
        row.direction == .right ? line.minX - rect.maxX : rect.minX - line.maxX
      }
      let search = CGRect(x: 0, y: rect.minY - side * 0.2, width: 1, height: side * 3)
      let lines = text.near(search).filter {
        (0...side * 1.65).contains(leadingEdge($0)) &&
          (side * 0.15...side * 0.6).contains($0.height) && $0.width >= side * 0.3 &&
          $0.minY >= search.minY && $0.maxY <= search.maxY
      }.sorted { $0.minY < $1.minY }
      for name in lines where name.minY <= rect.minY + side * 0.3 {
        guard let body = lines.first(where: {
          $0.width >= max(name.width * 1.25, side * 1.5) &&
            abs(leadingEdge($0) - leadingEdge(name)) <= side * 0.2 &&
            (-side * 0.06...side * 0.35).contains($0.minY - name.maxY) &&
            $0.midY - name.midY >= side * 0.28 && $0.minY < rect.maxY
        }) else { continue }
        var end = body
        for line in lines where line.minY > body.minY {
          if (-side * 0.06...side * 0.3).contains(line.minY - end.maxY),
             (0.7...1.35).contains(line.height / body.height),
             abs(leadingEdge(line) - leadingEdge(body)) <= side * 0.2 {
            end = line
          }
        }
        return TextMessageRow(avatar: row, body: body, end: end, leadingInset: leadingEdge(body))
      }
      return nil
    }.sorted { $0.avatar.rect.minY < $1.avatar.rect.minY }

    var matched = Set<Int>()
    for anchor in messages {
      if Task.isCancelled { return [] }
      guard !matched.contains(anchor.avatar.index) else { continue }
      let side = anchor.avatar.rect.width
      let column = messages.filter {
        $0.avatar.direction == anchor.avatar.direction &&
          abs($0.avatar.rect.midX - anchor.avatar.rect.midX) <= side * 0.2 &&
          (0.8...1.25).contains($0.avatar.rect.width / side) &&
          abs($0.leadingInset - anchor.leadingInset) <= side * 0.25
      }
      guard column.count >= 3 else { continue }

      func spacing(from row: TextMessageRow, to next: TextMessageRow) -> (gap: CGFloat, extra: CGFloat)? {
        let gap = next.avatar.rect.minY - row.avatar.rect.minY
        guard (side * 0.95...side * 3).contains(gap), next.avatar.rect.minY >= row.body.maxY else { return nil }
        // A line at the next avatar's top could be its sender name, even
        // when its text happens to touch the previous message's last line.
        let extensionHeight = row.end.maxY < next.avatar.rect.minY ? row.end.maxY - row.body.maxY : 0
        return (gap, extensionHeight)
      }
      guard let anchorIndex = column.firstIndex(where: { $0.avatar.index == anchor.avatar.index }) else { continue }
      var start = anchorIndex, end = anchorIndex
      while start > 0, spacing(from: column[start - 1], to: column[start]) != nil { start -= 1 }
      while end + 1 < column.count, spacing(from: column[end], to: column[end + 1]) != nil { end += 1 }
      let segment = column[start...end]
      let gaps = zip(segment, segment.dropFirst()).compactMap { spacing(from: $0, to: $1) }
      // A wrapped message should move the next avatar down by roughly the
      // added line height. Fixed-height title/subtitle lists lack this signal.
      let standardGaps = gaps.filter { $0.extra == 0 }.map(\.gap)
      guard gaps.contains(where: { gap, extra in
        extra >= side * 0.25 && standardGaps.contains { abs(gap - extra - $0) <= side * 0.12 && gap - $0 >= side * 0.22 }
      }) else { continue }
      matched.formUnion(segment.map(\.avatar.index))
    }
    return matched
  }

  nonisolated private static func conversationListAvatars(shapes: [CGRect], text: RowIndex,
                                                          incoming: CGRect) -> [CGRect] {
    let rows = shapes.filter {
      incoming.minX - $0.maxX >= incoming.width * 3 && (0.72...1.38).contains($0.width / incoming.width)
    }.sorted { $0.minY < $1.minY }
    func labels(beside rect: CGRect) -> [CGRect] {
      text.near(rect).filter {
        (0...(rect.width * 0.8)).contains($0.minX - rect.maxX) &&
          (rect.minY - rect.width * 0.2...rect.maxY).contains($0.minY) &&
          $0.width >= rect.width * 0.45 && $0.height <= rect.width * 0.7
      }
    }
    let labeled = rows.filter { row in
      guard (0.78...1.28).contains(row.height / row.width) else { return false }
      let words = labels(beside: row)
      return words.contains { title in
        abs(title.minY - row.minY) <= row.width * 0.35 && words.contains { preview in
          abs(title.minX - preview.minX) <= row.width * 0.25 &&
            (row.width * 0.35...row.width * 0.85).contains(preview.minY - title.minY)
        }
      }
    }
    func sameColumn(_ row: CGRect, as anchor: CGRect) -> Bool {
      abs(row.midX - anchor.midX) <= anchor.width * 0.2 && (0.8...1.2).contains(row.width / anchor.width)
    }
    func isOnGrid(_ y: CGFloat, origin: CGFloat, spacing: CGFloat, tolerance: CGFloat) -> Bool {
      let offset = y - origin
      return abs(offset - (offset / spacing).rounded() * spacing) <= tolerance
    }

    // Repeated title/preview pairs establish the list. Once established, a row
    // can still have an avatar when its preview is blank or OCR misses it.
    var best: (rows: [CGRect], spacing: CGFloat)?
    for anchor in labeled {
      if Task.isCancelled { return [] }
      guard let next = labeled.first(where: {
        (anchor.width * 1.35...anchor.width * 2.5).contains($0.minY - anchor.minY) && sameColumn($0, as: anchor)
      }) else { continue }
      let spacing = next.minY - anchor.minY
      let aligned = labeled.filter {
        sameColumn($0, as: anchor) &&
          isOnGrid($0.minY, origin: anchor.minY, spacing: spacing, tolerance: anchor.width * 0.17)
      }
      if aligned.count >= 3 && aligned.count > (best?.rows.count ?? 0) {
        best = (aligned, spacing)
      }
    }
    guard let best, let first = best.rows.first, let last = best.rows.last else { return [] }
    let tolerance = first.width * 0.17
    let previousTop = first.minY - best.spacing
    var avatars = rows.filter { row in
      guard sameColumn(row, as: first), row.minY >= previousTop - tolerance,
            row.minY <= last.minY + best.spacing + tolerance else { return false }
      let inside = row.minY >= first.minY - tolerance && row.minY <= last.minY + tolerance
      return (inside || !labels(beside: row).isEmpty) &&
        (isOnGrid(row.minY, origin: first.minY, spacing: best.spacing, tolerance: tolerance) ||
          (row.minY < first.minY - tolerance && row.height < first.height * 0.78 &&
            abs(row.maxY - (previousTop + first.height)) <= tolerance))
    }

    // The account portrait is the similarly sized tile in the narrow rail
    // beside the first visible conversation row.
    let firstVisibleTop = avatars.first?.minY ?? first.minY
    if let account = rows.first(where: { row in
      row.minX <= first.width * 0.4 &&
        (first.width * 0.25...first.width * 1.15).contains(first.minX - row.maxX) &&
        (0.8...1.2).contains(row.width / first.width) && (0.8...1.2).contains(row.height / first.height) &&
        ((previousTop - tolerance)...(firstVisibleTop + tolerance)).contains(row.minY)
    }) {
      avatars.append(account)
      // A header can cut through the first tile and join its contour to the
      // panel edge. The account tile and the remaining label locate its visible part.
      let visibleTop = account.minY
      let visibleBottom = previousTop + first.height
      if visibleTop > previousTop + tolerance, visibleBottom - visibleTop >= first.width * 0.35,
         !avatars.contains(where: { sameColumn($0, as: first) && $0.minY < first.minY - tolerance }) {
        let clipped = CGRect(x: first.minX, y: visibleTop, width: first.width, height: visibleBottom - visibleTop)
        if !labels(beside: clipped).isEmpty { avatars.append(clipped) }
      }
    }
    return avatars
  }

  nonisolated private struct HumanDetection: Sendable {
    let rect: CGRect
    let confidence: Float
    let isFace: Bool
  }

  nonisolated private struct AvatarVisualProfile: Sendable {
    let circularMaskScore: CGFloat
    let visualRichness: CGFloat
    let borderConsistency: CGFloat
    let colorfulness: CGFloat

    var isLikelyAvatar: Bool {
      (visualRichness >= 0.40 && borderConsistency >= 0.35) ||
        (circularMaskScore >= 0.55 && (visualRichness >= 0.25 || colorfulness >= 0.28) && borderConsistency >= 0.40)
    }

    var isStrongStandaloneAvatar: Bool {
      (circularMaskScore >= 0.62 && (visualRichness >= 0.32 || colorfulness >= 0.30) && borderConsistency >= 0.45) ||
        (visualRichness >= 0.52 && borderConsistency >= 0.50)
    }
  }

  nonisolated private struct AvatarBitmapSampler {
    let image: CGImage
    let width: Int
    let height: Int
    let factor: CGFloat
    let bytes: [UInt8]

    init?(image: CGImage) {
      let isTallStrip = image.height > 2048 && image.height / 2 >= image.width
      let factor: CGFloat = isTallStrip ? 0 : min(1, 1600 / CGFloat(max(image.width, image.height)))
      self.image = image
      self.factor = factor
      if factor > 0 {
        let w = max(1, Int(CGFloat(image.width) * factor))
        let h = max(1, Int(CGFloat(image.height) * factor))
        guard let context = CGContext.makeSRGB(width: w, height: h, bytesPerRow: w * 4, bigEndian: true),
          let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        self.width = w
        self.height = h
        self.bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
      } else {
        self.width = 0
        self.height = 0
        self.bytes = []
      }
    }

    func profile(for rect: CGRect) -> AvatarVisualProfile {
      if factor > 0, rect.width * factor >= 6, rect.height * factor >= 6 {
        return sample(bytes: bytes, imgWidth: width, imgHeight: height,
          rect: CGRect(x: rect.minX * factor, y: rect.minY * factor,
                       width: rect.width * factor, height: rect.height * factor))
      }
      let pad: CGFloat = 4
      let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
      let crop = rect.insetBy(dx: -pad, dy: -pad).integral.intersection(bounds)
      guard crop.width >= 6, crop.height >= 6, let sub = image.cropping(to: crop) else {
        return AvatarVisualProfile(circularMaskScore: 0, visualRichness: 0, borderConsistency: 0, colorfulness: 0)
      }
      let w = min(64, Int(crop.width)), h = min(64, Int(crop.height))
      guard let context = CGContext.makeSRGB(width: w, height: h, bytesPerRow: w * 4, bigEndian: true),
        let data = context.data else {
        return AvatarVisualProfile(circularMaskScore: 0, visualRichness: 0, borderConsistency: 0, colorfulness: 0)
      }
      context.draw(sub, in: CGRect(x: 0, y: 0, width: w, height: h))
      let buf = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
      let sx = CGFloat(w) / crop.width, sy = CGFloat(h) / crop.height
      let local = CGRect(x: (rect.minX - crop.minX) * sx, y: (rect.minY - crop.minY) * sy,
                         width: rect.width * sx, height: rect.height * sy)
      return sample(bytes: buf, imgWidth: w, imgHeight: h, rect: local)
    }

    private func sample(bytes: [UInt8], imgWidth: Int, imgHeight: Int, rect: CGRect) -> AvatarVisualProfile {
      func rgb(_ x: Int, _ y: Int) -> (CGFloat, CGFloat, CGFloat)? {
        guard x >= 0, x < imgWidth, y >= 0, y < imgHeight else { return nil }
        let idx = (y * imgWidth + x) * 4
        guard idx + 3 < bytes.count, bytes[idx + 3] > 100 else { return nil }
        return (CGFloat(bytes[idx]), CGFloat(bytes[idx + 1]), CGFloat(bytes[idx + 2]))
      }
      func diff(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
        (abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)) / (3.0 * 255.0)
      }

      // Sample outer 2px ring to estimate local background and cleanliness.
      var ring: [(CGFloat, CGFloat, CGFloat)] = []
      let stepCount = 12
      let out = max(2, min(4, rect.width * 0.08))
      for i in 0..<stepCount {
        let t = (CGFloat(i) + 0.5) / CGFloat(stepCount)
        let topX = Int((rect.minX + rect.width * t).rounded())
        let leftY = Int((rect.minY + rect.height * t).rounded())
        if let p = rgb(topX, Int((rect.minY - out).rounded())) { ring.append(p) }
        if let p = rgb(topX, Int((rect.maxY + out).rounded())) { ring.append(p) }
        if let p = rgb(Int((rect.minX - out).rounded()), leftY) { ring.append(p) }
        if let p = rgb(Int((rect.maxX + out).rounded()), leftY) { ring.append(p) }
      }
      let bg: (CGFloat, CGFloat, CGFloat)
      let borderConsistency: CGFloat
      if !ring.isEmpty {
        let count = CGFloat(ring.count)
        bg = (ring.reduce(0) { $0 + $1.0 } / count,
              ring.reduce(0) { $0 + $1.1 } / count,
              ring.reduce(0) { $0 + $1.2 } / count)
        let meanDev = ring.reduce(CGFloat(0)) { $0 + diff($1, bg) } / count
        borderConsistency = max(0, min(1, 1 - meanDev * 4.5))
      } else {
        bg = (255, 255, 255)
        borderConsistency = 0.5
      }

      // Sample 16x16 grid inside candidate rect.
      let grid = 16
      var innerColors: [(CGFloat, CGFloat, CGFloat)] = []
      var cornerDiffSum: CGFloat = 0, cornerCount = 0
      var innerBgDiffSum: CGFloat = 0
      var buckets = Set<Int>()
      var lumaSum: CGFloat = 0, lumaSqSum: CGFloat = 0
      var satSum: CGFloat = 0
      var gradSum: CGFloat = 0, gradCount = 0
      var gridRGB = Array(repeating: (CGFloat(0), CGFloat(0), CGFloat(0)), count: grid * grid)
      var gridValid = Array(repeating: false, count: grid * grid)

      for gy in 0..<grid {
        let ny = ((CGFloat(gy) + 0.5) / CGFloat(grid)) * 2 - 1
        let py = Int((rect.minY + (CGFloat(gy) + 0.5) / CGFloat(grid) * rect.height).rounded())
        for gx in 0..<grid {
          let nx = ((CGFloat(gx) + 0.5) / CGFloat(grid)) * 2 - 1
          let px = Int((rect.minX + (CGFloat(gx) + 0.5) / CGFloat(grid) * rect.width).rounded())
          guard let c = rgb(px, py) else { continue }
          gridRGB[gy * grid + gx] = c
          gridValid[gy * grid + gx] = true
          let r2 = nx * nx + ny * ny
          if r2 > 1.05 {
            cornerDiffSum += diff(c, bg)
            cornerCount += 1
          } else if r2 <= 0.78 {
            innerColors.append(c)
            innerBgDiffSum += diff(c, bg)
            let bucket = (Int(c.0) >> 5) << 6 | (Int(c.1) >> 5) << 3 | (Int(c.2) >> 5)
            buckets.insert(bucket)
            let luma = (0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2) / 255.0
            lumaSum += luma; lumaSqSum += luma * luma
            let maxC = max(c.0, max(c.1, c.2)), minC = min(c.0, min(c.1, c.2))
            satSum += (maxC - minC) / 255.0
            if gx > 0, gridValid[gy * grid + gx - 1] {
              gradSum += diff(c, gridRGB[gy * grid + gx - 1]); gradCount += 1
            }
            if gy > 0, gridValid[(gy - 1) * grid + gx] {
              gradSum += diff(c, gridRGB[(gy - 1) * grid + gx]); gradCount += 1
            }
          }
        }
      }

      guard !innerColors.isEmpty else {
        return AvatarVisualProfile(circularMaskScore: 0, visualRichness: 0, borderConsistency: borderConsistency, colorfulness: 0)
      }
      let innerCount = CGFloat(innerColors.count)
      let innerBgDiff = innerBgDiffSum / innerCount
      let cornerBgDiff = cornerCount > 0 ? cornerDiffSum / CGFloat(cornerCount) : 1
      let circularMaskScore: CGFloat
      if innerBgDiff > 0.06 {
        let cornerMatch = max(0, min(1, 1 - cornerBgDiff * 5.0))
        let separation = max(0, min(1, (innerBgDiff - cornerBgDiff) * 3.5))
        circularMaskScore = cornerMatch * 0.55 + separation * 0.45
      } else {
        circularMaskScore = 0
      }

      let bucketScore = min(1, CGFloat(max(0, buckets.count - 2)) / 14.0)
      let meanLuma = lumaSum / innerCount
      let lumaStd = sqrt(max(0, lumaSqSum / innerCount - meanLuma * meanLuma))
      let stdScore = min(1, lumaStd / 0.22)
      let gradScore = gradCount > 0 ? min(1, (gradSum / CGFloat(gradCount)) / 0.12) : 0
      let visualRichness = bucketScore * 0.5 + stdScore * 0.3 + gradScore * 0.2
      let colorfulness = min(1, (satSum / innerCount) * 1.8)

      return AvatarVisualProfile(
        circularMaskScore: circularMaskScore,
        visualRichness: visualRichness,
        borderConsistency: borderConsistency,
        colorfulness: colorfulness
      )
    }
  }

  nonisolated private static func detectAvatarHumans(in image: CGImage) throws -> [HumanDetection] {
    var detections: [HumanDetection] = []
    func scan(input: CGImage, origin: CGPoint, includeUpperBody: Bool) throws {
      try autoreleasepool {
        try Task.checkCancellation()
        let inputSize = CGSize(width: input.width, height: input.height)
        let faceRequest = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: input, orientation: .up).perform([faceRequest])
        detections += (faceRequest.results ?? []).map {
          HumanDetection(
            rect: pixelRect($0.boundingBox, size: inputSize).offsetBy(dx: origin.x, dy: origin.y),
            confidence: $0.confidence,
            isFace: true
          )
        }
        if includeUpperBody {
          try Task.checkCancellation()
          let humanRequest = VNDetectHumanRectanglesRequest()
          humanRequest.upperBodyOnly = true
          try? VNImageRequestHandler(cgImage: input, orientation: .up).perform([humanRequest])
          detections += (humanRequest.results ?? []).map {
            HumanDetection(
              rect: pixelRect($0.boundingBox, size: inputSize).offsetBy(dx: origin.x, dy: origin.y),
              confidence: $0.confidence,
              isFace: false
            )
          }
        }
      }
    }
    try scan(input: image, origin: .zero, includeUpperBody: true)
    for tileRect in faceTiles(width: image.width, height: image.height) {
      try Task.checkCancellation()
      if let tile = image.cropping(to: tileRect) {
        try scan(input: tile, origin: tileRect.origin, includeUpperBody: false)
      }
    }
    return detections
  }

  nonisolated private static func universalAvatarCandidates(
    image: CGImage,
    contours: [CGRect],
    text: [CGRect],
    humans: [HumanDetection],
    size: CGSize
  ) throws -> [PrivacyRedactionCandidate] {
    let bounds = CGRect(origin: .zero, size: size)
    let shortest = min(size.width, size.height)
    let minimum = max(14, shortest * 0.015)
    let maximum = min(260, shortest * 0.24)
    let maxArea = size.width * size.height * 0.08
    let textRects = text.compactMap { visibleRect($0, in: bounds) }
    let textIndex = RowIndex(textRects)
    guard let sampler = AvatarBitmapSampler(image: image) else { return [] }

    // Filter candidate square/circular contours that are not OCR text glyphs.
    let rawSquares = contours.compactMap { visibleRect($0, in: bounds) }.filter { rect in
      guard rect.width >= minimum, rect.height >= minimum,
            rect.width <= maximum, rect.height <= maximum,
            rect.width * rect.height <= maxArea,
            (0.75...1.33).contains(rect.width / rect.height) else { return false }
      return !textIndex.near(rect).contains { box in
        let margin = max(1, box.height * 0.08)
        let overlap = box.insetBy(dx: -margin, dy: -margin).intersection(rect)
        return !overlap.isNull && overlap.width * overlap.height / (rect.width * rect.height) > 0.7
      }
    }.sorted { $0.width * $0.height > $1.width * $1.height }

    var squareIndex = RowIndex()
    for rect in rawSquares {
      if Task.isCancelled { return [] }
      if squareIndex.containsNear(rect, where: { existing in
        guard existing.width <= rect.width * 2.2, existing.height <= rect.height * 2.2 else { return false }
        let overlap = existing.intersection(rect)
        return !overlap.isNull && overlap.width * overlap.height / (rect.width * rect.height) > 0.72
      }) { continue }
      squareIndex.insert(rect)
      if squareIndex.rects.count == 600 { break }
    }
    let squares = squareIndex.rects

    var results: [PrivacyRedactionCandidate] = []
    var profiles: [AvatarVisualProfile] = []
    profiles.reserveCapacity(squares.count)
    for rect in squares {
      try Task.checkCancellation()
      profiles.append(sampler.profile(for: rect))
    }

    func nearbyTexts(beside rect: CGRect) -> [CGRect] {
      let side = max(rect.width, rect.height)
      let search = CGRect(x: 0, y: rect.minY - side * 0.35, width: size.width, height: rect.height + side * 0.7)
      return textIndex.near(search).filter { box in
        let rightGap = box.minX - rect.maxX
        let leftGap = rect.minX - box.maxX
        let adjacent = (0...(side * 1.65)).contains(rightGap) || (0...(side * 1.65)).contains(leftGap)
        return adjacent && box.maxY >= rect.minY - side * 0.25 && box.minY <= rect.maxY + side * 0.45 &&
          box.height <= side * 0.9 && box.width >= side * 0.35
      }
    }

    // Signal 1: Human/face detections constrained to avatar sizes & snapped to avatar containers.
    var matchedSquareIndices = Set<Int>()
    for human in humans {
      try Task.checkCancellation()
      guard let rect = visibleRect(human.rect, in: bounds) else { continue }
      let maxSide = max(rect.width, rect.height)
      guard maxSide <= maximum, rect.width * rect.height <= maxArea else { continue }

      // Prefer snapping to an enclosing square/circular avatar contour.
      var bestContainerIndex: Int?
      var bestContainerArea = CGFloat.infinity
      for (index, square) in squares.enumerated() {
        let overlap = square.intersection(rect)
        guard !overlap.isNull else { continue }
        let coverage = (overlap.width * overlap.height) / (rect.width * rect.height)
        guard coverage >= 0.55,
              max(square.width, square.height) <= maxSide * (human.isFace ? 2.8 : 1.9),
              square.width * square.height < bestContainerArea else { continue }
        bestContainerArea = square.width * square.height
        bestContainerIndex = index
      }

      if let containerIndex = bestContainerIndex {
        matchedSquareIndices.insert(containerIndex)
        let container = squares[containerIndex]
        let padding = max(container.width, container.height) * 0.06
        results.append(.init(
          rect: container.insetBy(dx: -padding, dy: -padding).integral.intersection(bounds),
          confidence: max(0.86, human.confidence)
        ))
      } else if human.isFace && maxSide <= min(130, shortest * 0.16) {
        // Without a detected container, only accept small faces that clearly sit
        // inside a circular avatar or next to username/message text (excluding large article photos).
        let avatarSide = min(maximum, maxSide * 1.55)
        let expanded = CGRect(
          x: rect.midX - avatarSide / 2, y: rect.midY - avatarSide / 2,
          width: avatarSide, height: avatarSide
        ).intersection(bounds)
        let profile = sampler.profile(for: expanded)
        let hasAdjacentText = !nearbyTexts(beside: expanded).isEmpty
        let inEdgeRail = expanded.minY <= size.height * 0.18 ||
          expanded.minX <= size.width * 0.18 || expanded.maxX >= size.width * 0.82
        if profile.circularMaskScore >= 0.45 || hasAdjacentText || inEdgeRail {
          results.append(.init(rect: expanded.integral, confidence: max(0.82, human.confidence)))
        }
      }
    }

    // Signal 2: Generalized visual + layout matching across arbitrary screenshots.
    let textNeighbors = squares.map { nearbyTexts(beside: $0) }

    // 2a. Standalone vertical lists (contacts, feed, comments, conversation lists without chat pane).
    var verticalMatched = Set<Int>()
    for anchorIdx in squares.indices where !textNeighbors[anchorIdx].isEmpty {
      try Task.checkCancellation()
      guard !verticalMatched.contains(anchorIdx) else { continue }
      let anchor = squares[anchorIdx]
      let side = max(anchor.width, anchor.height)
      let column = squares.indices.filter { idx in
        guard !textNeighbors[idx].isEmpty else { return false }
        let other = squares[idx]
        return abs(other.midX - anchor.midX) <= side * 0.28 &&
          (0.76...1.32).contains(other.width / anchor.width) &&
          (0.76...1.32).contains(other.height / anchor.height)
      }.sorted { squares[$0].minY < squares[$1].minY }
      guard column.count >= 2 else { continue }
      // Ensure rows are vertically distinct.
      var distinct: [Int] = []
      for idx in column {
        if let last = distinct.last, abs(squares[idx].midY - squares[last].midY) <= side * 0.85 { continue }
        distinct.append(idx)
      }
      guard distinct.count >= 2 else { continue }
      let avatarLikeCount = distinct.filter { idx in
        let p = profiles[idx]
        let hasMultiLine = textNeighbors[idx].count >= 2
        return matchedSquareIndices.contains(idx) || p.isLikelyAvatar ||
          (hasMultiLine && p.circularMaskScore >= 0.50 && p.borderConsistency >= 0.40)
      }.count
      guard avatarLikeCount * 2 >= distinct.count else { continue }
      verticalMatched.formUnion(distinct)
    }

    // 2b. Horizontal avatar strips / member grids (group members, reaction rows, presence bars).
    var horizontalMatched = Set<Int>()
    for anchorIdx in squares.indices {
      try Task.checkCancellation()
      guard !horizontalMatched.contains(anchorIdx) else { continue }
      let anchor = squares[anchorIdx]
      let side = max(anchor.width, anchor.height)
      let row = squares.indices.filter { idx in
        let other = squares[idx]
        return abs(other.midY - anchor.midY) <= side * 0.25 &&
          (0.80...1.25).contains(other.width / anchor.width) &&
          (0.80...1.25).contains(other.height / anchor.height)
      }.sorted { squares[$0].minX < squares[$1].minX }
      guard row.count >= 2 else { continue }
      var cluster: [Int] = [row[0]]
      var validClusters: [[Int]] = []
      for idx in row.dropFirst() {
        let prev = squares[cluster.last!]
        let curr = squares[idx]
        let gap = curr.minX - prev.maxX
        if gap >= -side * 0.35 && gap <= side * 2.2 {
          cluster.append(idx)
        } else {
          if cluster.count >= 2 { validClusters.append(cluster) }
          cluster = [idx]
        }
      }
      if cluster.count >= 2 { validClusters.append(cluster) }
      for group in validClusters {
        let richCount = group.filter { idx in
          let p = profiles[idx]
          return matchedSquareIndices.contains(idx) ||
            (p.visualRichness >= 0.42 && p.borderConsistency >= 0.35) ||
            (p.circularMaskScore >= 0.60 && p.visualRichness >= 0.26 && p.borderConsistency >= 0.40)
        }.count
        if richCount * 2 >= group.count && richCount >= 2 {
          horizontalMatched.formUnion(group)
        }
      }
    }

    // 2c. Single message / profile card / comment card / corner navbar avatar.
    var singleMatched = Set<Int>()
    for idx in squares.indices {
      let rect = squares[idx]
      let profile = profiles[idx]
      let texts = textNeighbors[idx]
      if !texts.isEmpty {
        let hasMultiLine = texts.count >= 2
        if (profile.circularMaskScore >= 0.60 && (profile.visualRichness >= 0.32 || profile.colorfulness >= 0.32) &&
            profile.borderConsistency >= 0.45) ||
           (hasMultiLine && profile.visualRichness >= 0.50 && profile.borderConsistency >= 0.50) {
          singleMatched.insert(idx)
        }
      } else {
        // Isolated top-bar or side-rail circular user avatar.
        let side = max(rect.width, rect.height)
        let inHeaderOrCorner = rect.minY <= size.height * 0.18 ||
          rect.minX <= size.width * 0.14 || rect.maxX >= size.width * 0.86
        if inHeaderOrCorner && side >= 20 && side <= min(140, shortest * 0.16) &&
            profile.circularMaskScore >= 0.68 && profile.visualRichness >= 0.40 && profile.borderConsistency >= 0.55 {
          singleMatched.insert(idx)
        }
      }
    }

    let combinedIndices = verticalMatched.union(horizontalMatched).union(singleMatched)
    for idx in combinedIndices where !matchedSquareIndices.contains(idx) {
      let rect = squares[idx]
      let padding = max(rect.width, rect.height) * 0.06
      let confidence: Float = verticalMatched.contains(idx) || horizontalMatched.contains(idx) ? 0.85 : 0.78
      results.append(.init(
        rect: rect.insetBy(dx: -padding, dy: -padding).integral.intersection(bounds),
        confidence: confidence
      ))
    }

    return results
  }

  nonisolated static func mergeAvatarCandidates(_ candidates: [PrivacyRedactionCandidate],
                                                size: CGSize) -> [PrivacyRedactionCandidate] {
    let bounds = CGRect(origin: .zero, size: size)
    let ordered = candidates.compactMap { candidate -> PrivacyRedactionCandidate? in
      guard let rect = visibleRect(candidate.rect, in: bounds) else { return nil }
      return PrivacyRedactionCandidate(rect: rect, confidence: candidate.confidence, isIncluded: candidate.isIncluded)
    }.sorted {
      if $0.confidence != $1.confidence { return $0.confidence > $1.confidence }
      return $0.rect.width * $0.rect.height > $1.rect.width * $1.rect.height
    }

    var merged: [PrivacyRedactionCandidate] = []
    for candidate in ordered {
      let rect = candidate.rect
      let area = rect.width * rect.height
      if let index = merged.firstIndex(where: { existing in
        let overlap = existing.rect.intersection(rect)
        guard !overlap.isNull else { return false }
        let overlapArea = overlap.width * overlap.height
        let existingArea = existing.rect.width * existing.rect.height
        let unionArea = area + existingArea - overlapArea
        let iou = unionArea > 0 ? overlapArea / unionArea : 0
        let containment = overlapArea / min(area, existingArea)
        return iou >= 0.45 || containment >= 0.70
      }) {
        // Keep the better-covering box when two signals identify the same avatar.
        if area > merged[index].rect.width * merged[index].rect.height &&
            rect.width <= merged[index].rect.width * 1.6 &&
            rect.height <= merged[index].rect.height * 1.6 {
          merged[index].rect = rect
        }
      } else {
        merged.append(candidate)
      }
    }
    return merged.sorted {
      $0.rect.minY == $1.rect.minY ? $0.rect.minX < $1.rect.minX : $0.rect.minY < $1.rect.minY
    }
  }

  nonisolated struct RecognizedTextLine: Sendable {
    let rect: CGRect
    let nicknameRect: CGRect
    let text: String
    /// Sender name before the colon in a list preview, e.g. "[9]林：…".
    var senderRect: CGRect? = nil
    /// `@name` mentions inside the line.
    var mentionRects: [CGRect] = []
  }

  /// Estimates a substring's box from relative glyph widths when Vision cannot
  /// isolate it. CJK and full-width glyphs are about twice as wide as Latin ones.
  nonisolated static func proportionalRect(text: String, range: Range<String.Index>, in rect: CGRect) -> CGRect {
    func weight(_ character: Character) -> CGFloat {
      if character.isWhitespace { return 0.3 }
      guard let scalar = character.unicodeScalars.first else { return 1 }
      if scalar.value >= 0x2E80 { return 1 }
      return character.isLetter || character.isNumber ? 0.56 : 0.36
    }
    let total = text.reduce(CGFloat(0)) { $0 + weight($1) }
    guard total > 0 else { return rect }
    let before = text[text.startIndex..<range.lowerBound].reduce(CGFloat(0)) { $0 + weight($1) }
    let inside = text[range].reduce(CGFloat(0)) { $0 + weight($1) }
    // Estimates are imprecise; a little slack keeps the last glyph covered.
    let slack = rect.height * 0.25
    let minX = max(rect.minX, rect.minX + rect.width * before / total - slack)
    let maxX = min(rect.maxX, rect.minX + rect.width * (before + inside) / total + slack)
    return CGRect(x: minX, y: rect.minY, width: max(1, maxX - minX), height: rect.height)
  }

  private static let senderPrefixExpression = try? NSRegularExpression(
    pattern: #"^\s*((?:[\[【［(（]?\s*\d{1,4}\s*条?\s*[\]】］)）]\s*)?[^\s:：@＠][^:：]{0,29}?)\s*[:：](?!//)(?=\s*\S)"#)
  private static let unreadCountExpression = try? NSRegularExpression(
    pattern: #"^[\[【［(（]?\s*\d{1,4}\s*条?\s*[\]】］)）]\s*"#)
  private static let mentionExpression = try? NSRegularExpression(
    pattern: #"(?<![A-Za-z0-9._%+-])[@＠][^\s@＠:：,，。!！?？;；、)）\]】]{1,24}"#)
  private static let clockTimeExpression = try? NSRegularExpression(pattern: #"^(?:[01]?\d|2[0-3])[:：][0-5]\d$"#)
  private static let nonSenderLabels: Set<String> = [
    "时间", "日期", "地址", "地点", "电话", "手机", "备注", "注意", "提示", "链接", "价格", "金额",
    "原因", "结论", "答案", "问题", "主题", "标题", "说明", "状态", "结果", "网址", "邮箱",
    "note", "tip", "time", "date", "re", "fw", "fwd", "http", "https", "price", "address",
    "phone", "email", "subject", "status", "todo", "warning", "error"
  ]

  /// Range of a conversation-list sender, e.g. "[20]雪莉-客服-售后" in
  /// "[20]雪莉-客服-售后：请稍等". The unread count prefix is included.
  nonisolated static func senderPrefixRange(in text: String) -> Range<String.Index>? {
    let ns = text as NSString
    guard let match = senderPrefixExpression?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
          let range = Range(match.range(at: 1), in: text) else { return nil }
    let value = String(text[range])
    let valueNS = value as NSString
    let name = (unreadCountExpression?.stringByReplacingMatches(in: value, range: NSRange(location: 0, length: valueNS.length),
      withTemplate: "") ?? value).trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty, name.count <= 24,
          name.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }),
          !nonSenderLabels.contains(name.lowercased()) else { return nil }
    return range
  }

  nonisolated static func mentionRanges(in text: String) -> [Range<String.Index>] {
    let ns = text as NSString
    return (mentionExpression?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [])
      .compactMap { Range($0.range, in: text) }
  }

  /// Completes a conversation list column. Confirmed rows (avatar, title, and an
  /// aligned preview line) establish the avatar column and text inset. Any other
  /// title/preview pair at that inset gets the matching avatar region.
  nonisolated static func listRowAvatars(avatars: [CGRect], textLines: [RecognizedTextLine],
                                         contours: [CGRect], size: CGSize) -> [CGRect] {
    let bounds = CGRect(origin: .zero, size: size)
    func median(_ values: [CGFloat]) -> CGFloat {
      let sorted = values.sorted()
      return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }
    func isTextLine(_ rect: CGRect, side: CGFloat) -> Bool {
      (side * 0.15...side * 0.62).contains(rect.height)
    }
    func preview(below title: CGRect, side: CGFloat, in lines: [RecognizedTextLine]) -> RecognizedTextLine? {
      lines.first { line in
        line.rect != title && isTextLine(line.rect, side: side) &&
          abs(line.rect.minX - title.minX) <= side * 0.3 &&
          (-side * 0.1...side * 0.45).contains(line.rect.minY - title.maxY)
      }
    }
    struct Anchor { let avatar: CGRect; let title: CGRect }
    var anchors: [Anchor] = []
    for avatar in avatars {
      let side = max(avatar.width, avatar.height)
      guard side >= 16 else { continue }
      let titles = textLines.filter { line in
        isTextLine(line.rect, side: side) && line.senderRect == nil &&
          (0...side * 1.0).contains(line.rect.minX - avatar.maxX) &&
          abs(line.rect.minY - avatar.minY) <= side * 0.35
      }.sorted { $0.rect.minY < $1.rect.minY }
      if let title = titles.first(where: { preview(below: $0.rect, side: side, in: textLines) != nil }) {
        anchors.append(.init(avatar: avatar, title: title.rect))
      }
    }
    var added: [CGRect] = []
    var used = Set<Int>()
    for (index, anchor) in anchors.enumerated() where !used.contains(index) {
      let side = max(anchor.avatar.width, anchor.avatar.height)
      let memberIndices = anchors.indices.filter { other in
        let candidate = anchors[other]
        return abs(candidate.avatar.midX - anchor.avatar.midX) <= side * 0.25 &&
          (0.8...1.25).contains(max(candidate.avatar.width, candidate.avatar.height) / side) &&
          abs(candidate.title.minX - anchor.title.minX) <= side * 0.3
      }
      used.formUnion(memberIndices)
      let members = memberIndices.map { anchors[$0] }
      guard members.count >= 2 else { continue }
      let columnSide = median(members.map { max($0.avatar.width, $0.avatar.height) })
      let columnMidX = median(members.map(\.avatar.midX))
      let textX = median(members.map(\.title.minX))
      let offsetY = median(members.map { $0.avatar.minY - $0.title.minY })
      let tops = members.map(\.avatar.minY).sorted()
      let gaps = zip(tops, tops.dropFirst()).map { $1 - $0 }.filter { $0 >= columnSide * 1.1 }
      let pitch = gaps.isEmpty ? columnSide * 1.55 : (gaps.min() ?? columnSide * 1.55)
      let reach = (tops[0] - pitch * 2.2)...(tops[tops.count - 1] + pitch * 2.2)
      // Every avatar already in this column, including ones without an anchor row.
      var rows = avatars.filter {
        abs($0.midX - columnMidX) <= columnSide * 0.3 &&
          (0.7...1.35).contains(max($0.width, $0.height) / columnSide)
      }
      func isCovered(_ line: CGRect) -> Bool {
        rows.contains { line.minY >= $0.minY - columnSide * 0.35 && line.minY <= $0.maxY + columnSide * 0.25 }
      }
      let lines = textLines.filter {
        abs($0.rect.minX - textX) <= columnSide * 0.35 && isTextLine($0.rect, side: columnSide)
      }.sorted { $0.rect.minY < $1.rect.minY }
      for title in lines where title.senderRect == nil && !isCovered(title.rect) && looksLikeNickname(title.text) {
        guard preview(below: title.rect, side: columnSide, in: lines) != nil else { continue }
        let expected = CGRect(x: columnMidX - columnSide / 2, y: title.rect.minY + offsetY,
                              width: columnSide, height: columnSide)
        let contour = contours.filter { rect in
          abs(rect.midX - columnMidX) <= columnSide * 0.3 &&
            (0.72...1.35).contains(rect.width / columnSide) && (0.72...1.35).contains(rect.height / columnSide) &&
            abs(rect.minY - expected.minY) <= columnSide * 0.4
        }.min { abs($0.minY - expected.minY) < abs($1.minY - expected.minY) }
        let rect: CGRect
        if let contour {
          rect = contour
        } else if reach.contains(expected.minY) {
          rect = expected
        } else { continue }
        let visible = rect.intersection(bounds)
        guard !visible.isNull, visible.width >= columnSide * 0.35, visible.height >= columnSide * 0.35 else { continue }
        rows.append(visible)
        added.append(visible)
      }
    }
    return added
  }

  /// A title-only row can have a short group thumbnail that never forms a square contour.
  /// Established avatar and timestamp columns locate the thumbnail even when OCR merges it with the title.
  nonisolated static func compactListRowCandidates(avatars: [CGRect], textLines: [RecognizedTextLine],
                                                    contours: [CGRect], size: CGSize) -> [PrivacyRedactionCandidate] {
    struct Anchor {
      let avatar: CGRect
      let timeIndex: Int
      var side: CGFloat { max(avatar.width, avatar.height) }
    }
    let times = textLines.compactMap { line -> CGRect? in
      let text = line.text.trimmingCharacters(in: .whitespaces)
      let range = NSRange(text.startIndex..<text.endIndex, in: text)
      return clockTimeExpression?.firstMatch(in: text, range: range) != nil ? line.rect : nil
    }
    guard times.count >= 4 else { return [] }

    let anchors = avatars.compactMap { avatar -> Anchor? in
      let side = max(avatar.width, avatar.height)
      guard side >= 16, (0.8...1.25).contains(avatar.width / avatar.height) else { return nil }
      return times.indices.first { index in
        let time = times[index]
        return (side * 2.5...side * 9).contains(time.minX - avatar.maxX) &&
          (side * 0.12...side * 0.42).contains(time.height) &&
          (-side * 0.15...side * 0.4).contains(time.midY - avatar.minY)
      }.map { Anchor(avatar: avatar, timeIndex: $0) }
    }
    let bounds = CGRect(origin: .zero, size: size)
    let contourIndex = RowIndex(contours.compactMap { visibleRect($0, in: bounds) })
    var groupedAnchors = Set<Int>()
    var recoveredTimes = Set<Int>()
    var results: [PrivacyRedactionCandidate] = []
    for (index, anchor) in anchors.enumerated() where !groupedAnchors.contains(index) {
      let side = anchor.side
      let timeX = times[anchor.timeIndex].midX
      func sameTimeColumn(_ time: CGRect) -> Bool { abs(time.midX - timeX) <= side * 0.2 }
      let peerIndices = anchors.indices.filter { index in
        let peer = anchors[index]
        return abs(peer.avatar.midX - anchor.avatar.midX) <= side * 0.2 &&
          (0.8...1.25).contains(peer.side / side) && sameTimeColumn(times[peer.timeIndex])
      }
      let peers = peerIndices.map { anchors[$0] }
      let rows = Set(peers.map(\.timeIndex)).map { times[$0] }.sorted { $0.midY < $1.midY }
      guard rows.count >= 3 else { continue }
      let gaps = zip(rows, rows.dropFirst()).map { $1.midY - $0.midY }
        .filter { (side * 1.15...side * 2.4).contains($0) }.sorted()
      guard gaps.count >= 2 else { continue }
      let pitch = gaps[gaps.count / 2]
      let rowTolerance = side * 0.15
      guard gaps.filter({ abs($0 - pitch) <= rowTolerance }).count >= 2 else { continue }
      groupedAnchors.formUnion(peerIndices)
      let offsets = peers.map { times[$0.timeIndex].midY - $0.avatar.minY }.sorted()

      for (timeIndex, time) in times.enumerated() where sameTimeColumn(time) && !recoveredTimes.contains(timeIndex) {
        guard let adjacent = rows.min(by: { abs($0.midY - time.midY) < abs($1.midY - time.midY) }),
              abs(abs(adjacent.midY - time.midY) - pitch) <= rowTolerance else { continue }
        let slot = CGRect(x: anchor.avatar.midX - side / 2, y: time.midY - offsets[offsets.count / 2],
                          width: side, height: side).intersection(bounds)
        let evidenceArea = slot.insetBy(dx: -side * 0.1, dy: -side * 0.1)
        let thumbnail = contourIndex.near(slot).reduce(CGRect.null) { union, rect in
          guard evidenceArea.contains(rect), rect.width >= side * 0.12, rect.height >= side * 0.13,
                rect.height <= side * 0.78, rect.minY <= time.midY, rect.maxY >= time.minY else { return union }
          return union.union(rect)
        }
        guard thumbnail.width >= side * 0.48 else { continue }

        let title = textLines.first { line in
          let rect = line.rect
          return line.senderRect == nil && (side * 0.13...side * 0.62).contains(rect.height) &&
            abs(rect.midY - time.midY) <= side * 0.2 &&
            (slot.minX...slot.maxX + side * 0.55).contains(rect.minX) &&
            rect.maxX >= slot.maxX + side * 0.15 && rect.maxX < time.minX && looksLikeNickname(line.text)
        }
        guard let title else { continue }
        let name = title.nicknameRect.insetBy(dx: -3, dy: -2).integral.intersection(
          CGRect(x: slot.maxX - 2, y: 0, width: time.minX - slot.maxX, height: size.height))
        guard !name.isEmpty else { continue }
        recoveredTimes.insert(timeIndex)
        results.append(.init(rect: thumbnail.insetBy(dx: -2, dy: -2).integral.intersection(bounds), confidence: 0.82))
        results.append(.init(rect: name, confidence: 0.86))
      }
    }
    return results
  }

  /// Recovers top/bottom edge-clipped avatars (and their clipped side-name slivers
  /// when OCR cannot read a 2-5 px glyph fragment) continuing a confirmed vertical column.
  nonisolated static func edgeClippedColumnCandidates(
    avatars: [CGRect],
    nicknames: [CGRect],
    contours: [CGRect],
    size: CGSize
  ) -> [PrivacyRedactionCandidate] {
    guard avatars.count >= 2 else { return [] }
    let bounds = CGRect(origin: .zero, size: size)
    let visibleContours = contours.compactMap { visibleRect($0, in: bounds) }
    func median(_ values: [CGFloat]) -> CGFloat {
      let sorted = values.sorted()
      return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    var used = Set<Int>()
    var results: [PrivacyRedactionCandidate] = []
    for (index, anchor) in avatars.enumerated() where !used.contains(index) {
      let side = max(anchor.width, anchor.height)
      guard side >= 14 else { continue }
      let memberIndices = avatars.indices.filter { other in
        let peer = avatars[other]
        let peerSide = max(peer.width, peer.height)
        return abs(peer.midX - anchor.midX) <= side * 0.28 &&
          (0.78...1.28).contains(peerSide / side)
      }
      used.formUnion(memberIndices)
      let members = memberIndices.map { avatars[$0] }.sorted { $0.minY < $1.minY }
      guard members.count >= 2, let first = members.first, let last = members.last else { continue }

      let columnSide = median(members.map { max($0.width, $0.height) })
      let columnMidX = median(members.map(\.midX))
      let gaps = zip(members, members.dropFirst())
        .map { $1.minY - $0.minY }
        .filter { $0 >= columnSide * 1.1 }
      let regularPitch: CGFloat?
      if gaps.count >= 2 {
        let candidatePitch = median(gaps)
        let pitchTol = max(columnSide * 0.35, candidatePitch * 0.15)
        regularPitch = gaps.filter { abs($0 - candidatePitch) <= pitchTol }.count >= 2 ? candidatePitch : nil
      } else {
        regularPitch = nil
      }

      // Measure side nicknames belonging to this column to cover clipped name slivers.
      var sideGaps: [CGFloat] = []
      var sideWidths: [CGFloat] = []
      for avatar in members {
        if let name = nicknames.first(where: { name in
          let gap = name.minX - avatar.maxX
          return (-2...(columnSide * 1.45)).contains(gap) &&
            name.maxY >= avatar.minY - columnSide * 0.35 &&
            name.minY <= avatar.maxY + columnSide * 0.35
        }) {
          sideGaps.append(max(0, name.minX - avatar.maxX))
          sideWidths.append(name.width)
        }
      }

      let clippedCandidates = visibleContours.filter { rect in
        guard abs(rect.midX - columnMidX) <= columnSide * 0.32,
              (0.72...1.35).contains(rect.width / columnSide),
              rect.height >= max(5, columnSide * 0.22),
              rect.height < columnSide * 0.85 else { return false }
        // Must not overlap an already-detected avatar in this column.
        guard !members.contains(where: { $0.intersects(rect) }) else { return false }
        let atBottom = rect.minY > last.minY + columnSide * 1.0 &&
          bounds.maxY - rect.minY <= columnSide * 1.85
        let atTop = rect.maxY < first.maxY - columnSide * 1.0 &&
          rect.maxY <= columnSide * 1.85
        guard atBottom || atTop else { return false }
        if let pitch = regularPitch {
          let pitchTol = max(columnSide * 0.45, pitch * 0.16)
          let step = atBottom ? (rect.minY - last.minY) : (first.minY - rect.minY)
          guard abs(step - pitch) <= pitchTol else { return false }
        }
        return true
      }

      // Pick at most one top and one bottom clipped avatar per column.
      let bottomMatch = clippedCandidates
        .filter { $0.minY > last.minY }
        .max { $0.width * $0.height < $1.width * $1.height }
      let topMatch = clippedCandidates
        .filter { $0.maxY < first.maxY }
        .max { $0.width * $0.height < $1.width * $1.height }

      for clipped in [topMatch, bottomMatch].compactMap({ $0 }) {
        let avatarRect = clipped.insetBy(dx: -2, dy: -2).integral.intersection(bounds)
        guard !avatarRect.isEmpty else { continue }
        results.append(.init(rect: avatarRect, confidence: 0.82))
        if sideGaps.count >= 2 {
          let nameX = clipped.maxX + median(sideGaps)
          let nameWidth = min(median(sideWidths), bounds.maxX - nameX)
          if nameWidth >= columnSide * 0.5 {
            let nameRect = CGRect(x: nameX, y: clipped.minY - 2, width: nameWidth, height: clipped.height + 4)
              .integral.intersection(bounds)
            if !nameRect.isEmpty {
              results.append(.init(rect: nameRect, confidence: 0.82))
            }
          }
        }
      }
    }
    return results
  }

  nonisolated private static let nicknamePrefixRegex = try? NSRegularExpression(
    pattern: #"(?:\s*[·•|｜]\s*|\s+)(?:(?:上午|下午|晚上|凌晨|早上|昨天|前天|今天|星期[一二三四五六日天]|周[一二三四五六日天]|Yesterday|Today|Just\s+now)\b.*|\d{1,2}:\d{2}(?:\s*[AP]M)?|\d{4}[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}[-/.]\d{1,2}|\d+\s*(?:分钟前|小时前|天前|秒前|min|mins|hr|hrs|sec|m|h|d)\b.*)$"#,
    options: [.caseInsensitive]
  )

  nonisolated private static let nicknameTimeRegex = try? NSRegularExpression(
    pattern: #"^(?:\d{1,2}:\d{2}(?:\s*[AP]M)?|\d{4}[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}月\d{1,2}日|\d+\s*(?:分钟前|小时前|天前|秒前|m|h|d|min|hr))$"#,
    options: [.caseInsensitive]
  )

  nonisolated private static let nonNicknameSet: Set<String> = [
    "刚刚", "昨天", "前天", "今天", "在线", "离线", "已读", "未读", "发送", "回复", "转发",
    "撤回了一条消息", "消息已发出", "正在输入", "置顶", "免打扰",
    "just now", "yesterday", "today", "online", "offline", "typing", "typing...",
    "delivered", "read", "sent", "reply", "forward", "pinned"
  ]

  /// Strips trailing inline timestamps/badges (e.g. "Robin 10:30", "Alex · 2h") so only
  /// the nickname portion is redacted when OCR merges them into a single line.
  nonisolated static func nicknamePrefixRange(in text: String) -> Range<String.Index>? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let regex = nicknamePrefixRegex else { return nil }
    let ns = text as NSString
    guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
          match.range.location > 0,
          let cut = Range(NSRange(location: 0, length: match.range.location), in: text) else { return nil }
    let prefix = text[cut].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prefix.isEmpty, let exact = text.range(of: prefix, range: cut) else { return nil }
    return exact
  }

  nonisolated static func looksLikeNickname(_ raw: String) -> Bool {
    let text: String
    if let prefixRange = nicknamePrefixRange(in: raw) {
      text = String(raw[prefixRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
      text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard !text.isEmpty, text.count <= 30 else { return false }
    // Must contain at least one letter or CJK character.
    guard text.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return false }
    if nonNicknameSet.contains(text.lowercased()) { return false }
    // Exclude standalone timestamps/dates/relative times.
    if let regex = nicknameTimeRegex,
       regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
      return false
    }
    // Exclude long sentences / message bodies.
    let words = text.split(whereSeparator: \.isWhitespace)
    if words.count >= 5 { return false }
    let hasSentencePunctuation = text.contains(where: { "。！？!?,，;；".contains($0) })
    if hasSentencePunctuation && text.count > 10 { return false }
    return true
  }

  nonisolated static func nicknameCandidates(
    avatars: [CGRect],
    textLines: [RecognizedTextLine],
    contours: [CGRect],
    size: CGSize
  ) -> [PrivacyRedactionCandidate] {
    guard !avatars.isEmpty, !textLines.isEmpty else { return [] }
    let bounds = CGRect(origin: .zero, size: size)
    let visibleContours = contours.compactMap { visibleRect($0, in: bounds) }
    let contourIndex = RowIndex(visibleContours)
    var results: [PrivacyRedactionCandidate] = []

    for avatar in avatars {
      let side = max(avatar.width, avatar.height)
      guard side >= 12 else { continue }
      let avatarCore = avatar.insetBy(dx: min(3, side * 0.1), dy: min(3, side * 0.1))

      // Check both right-of-avatar (standard incoming / lists / cards) and left-of-avatar (outgoing).
      // Small inline avatars (20-26 px feed card author icons) sit beside nicknames
      // whose line height is nearly equal to the avatar height.
      let maxLineHeight = max(side * 0.82, min(side * 1.15, 24))
      var bestLine: RecognizedTextLine?
      var bestScore = CGFloat.infinity

      for line in textLines {
        let rect = line.rect
        // A "sender: message" preview is handled below; it is never the title.
        guard line.senderRect == nil else { continue }
        guard rect.height >= side * 0.12, rect.height <= maxLineHeight else { continue }
        guard rect.minY >= avatar.minY - side * 0.35,
              rect.minY <= avatar.minY + side * 0.52,
              rect.maxY <= avatar.maxY + side * 0.35 else { continue }
        let rightGap = rect.minX - avatar.maxX
        let leftGap = avatar.minX - rect.maxX
        let gap: CGFloat
        if (0...(side * 1.45)).contains(rightGap) {
          gap = rightGap
        } else if (0...(side * 1.45)).contains(leftGap) {
          gap = leftGap
        } else {
          continue
        }
        guard looksLikeNickname(line.text) else { continue }

        // Exclude text that sits inside a chat bubble beside the avatar (bubble does not contain the avatar).
        let insideMessageBubble = contourIndex.near(rect).contains { bubble in
          guard bubble.width >= rect.width + 6,
                bubble.height >= rect.height + 6,
                bubble.width <= size.width * 0.85,
                bubble.height <= side * 5.0,
                !bubble.intersects(avatarCore) else { return false }
          let overlap = bubble.intersection(rect)
          return !overlap.isNull && (overlap.width * overlap.height) / max(1, rect.width * rect.height) >= 0.85
        }
        if insideMessageBubble { continue }

        // Prefer the topmost line aligned with the avatar top and closest horizontally.
        let score = (rect.minY - avatar.minY) * 2.0 + gap * 0.25
        if score < bestScore {
          bestScore = score
          bestLine = line
        }
      }

      if let bestLine {
        let target = bestLine.nicknameRect.insetBy(dx: -3, dy: -2).integral.intersection(bounds)
        if !target.isEmpty && !target.isNull {
          results.append(.init(rect: target, confidence: 0.86))
        }
      } else {
        // Horizontal avatar strips / member grids place each nickname centered directly below its avatar.
        let hasHorizontalPeer = avatars.contains { peer in
          guard peer != avatar else { return false }
          let peerSide = max(peer.width, peer.height)
          return abs(peer.midY - avatar.midY) <= side * 0.3 &&
            (0.75...1.33).contains(peerSide / side) &&
            (side * 0.8...side * 3.5).contains(abs(peer.midX - avatar.midX))
        }
        if hasHorizontalPeer {
          var belowLine: RecognizedTextLine?
          var belowScore = CGFloat.infinity
          for line in textLines {
            let rect = line.rect
            guard line.senderRect == nil,
                  rect.height >= side * 0.12, rect.height <= side * 0.65,
                  rect.minY >= avatar.maxY - side * 0.12,
                  rect.minY <= avatar.maxY + side * 0.55,
                  rect.width <= side * 2.8,
                  abs(rect.midX - avatar.midX) <= max(side * 0.72, rect.width * 0.35),
                  looksLikeNickname(line.text) else { continue }
            let score = abs(rect.midX - avatar.midX) + (rect.minY - avatar.maxY) * 2.0
            if score < belowScore {
              belowScore = score
              belowLine = line
            }
          }
          if let belowLine {
            let target = belowLine.nicknameRect.insetBy(dx: -3, dy: -2).integral.intersection(bounds)
            if !target.isEmpty && !target.isNull {
              results.append(.init(rect: target, confidence: 0.85))
            }
          }
        }
      }

      // Preview / secondary lines in the same row: the sender before the colon
      // ("[9]林：…") and any @mentions are names too; the message stays visible.
      for line in textLines where line.senderRect != nil || !line.mentionRects.isEmpty {
        let rect = line.rect
        guard rect.height >= side * 0.12, rect.height <= side * 0.78,
              rect.minY >= avatar.minY - side * 0.35, rect.minY <= avatar.maxY,
              rect.maxY <= avatar.maxY + side * 0.4 else { continue }
        let rightGap = rect.minX - avatar.maxX, leftGap = avatar.minX - rect.maxX
        guard (0...(side * 1.45)).contains(rightGap) || (0...(side * 1.45)).contains(leftGap) else { continue }
        if let bestLine, abs(rect.minX - bestLine.rect.minX) > side * 0.35,
           abs(rect.maxX - bestLine.rect.maxX) > side * 0.35 { continue }
        let insideMessageBubble = contourIndex.near(rect).contains { bubble in
          guard bubble.width >= rect.width + 6, bubble.height >= rect.height + 6,
                bubble.width <= size.width * 0.85, bubble.height <= side * 5.0,
                !bubble.intersects(avatarCore) else { return false }
          let overlap = bubble.intersection(rect)
          return !overlap.isNull && (overlap.width * overlap.height) / max(1, rect.width * rect.height) >= 0.85
        }
        if insideMessageBubble { continue }
        for part in [line.senderRect].compactMap({ $0 }) + line.mentionRects {
          let target = part.insetBy(dx: -3, dy: -2).integral.intersection(bounds)
          if !target.isEmpty && !target.isNull { results.append(.init(rect: target, confidence: 0.84)) }
        }
      }
    }
    return results
  }

  nonisolated private struct AvatarRow {
    enum Direction { case left, right }
    let index: Int
    let rect: CGRect
    let direction: Direction
    let hasBubble: Bool
    let hasText: Bool
    let clipped: Bool
    let hasAlignedBubble: Bool
  }

  nonisolated private struct TextMessageRow {
    let avatar: AvatarRow
    let body: CGRect
    let end: CGRect
    let leadingInset: CGFloat
  }
}
