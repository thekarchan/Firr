import CoreGraphics
import Vision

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
    let rects: [CGRect]
    private var rows: [Int: [Int]] = [:]
    private static let rowHeight: CGFloat = 128

    init(_ rects: [CGRect]) {
      self.rects = rects
      for (index, rect) in rects.enumerated() where !rect.isNull && !rect.isEmpty {
        for row in Self.row(rect.minY)...Self.row(rect.maxY) { rows[row, default: []].append(index) }
      }
    }

    private static func row(_ y: CGFloat) -> Int { Int(floor(y / rowHeight)) }

    func near(_ rect: CGRect) -> [CGRect] {
      var visited = Set<Int>()
      var result: [CGRect] = []
      for row in Self.row(rect.minY)...Self.row(rect.maxY) {
        for index in rows[row] ?? [] where visited.insert(index).inserted { result.append(rects[index]) }
      }
      return result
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
    var contours: [CGRect] = [], textBoxes: [CGRect] = []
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
        // RGB components retain equally bright color boundaries. Edge
        // components fill in low-contrast outlines against local backgrounds.
        let components = try Self.colorComponents(input) + Self.edgeComponents(input)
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
        textBoxes += (text.results ?? []).compactMap { observation in
          let rect = Self.pixelRect(observation.boundingBox, size: stripSize)
          // Assign overlap to one strip to avoid counting the same OCR line twice.
          guard (first || rect.midY >= CGFloat(overlap / 2)),
                (last || rect.midY < stripSize.height - CGFloat(overlap / 2)) else { return nil }
          return rect.offsetBy(dx: 0, dy: area.minY)
        }
      }
    }
    try Task.checkCancellation()
    return Self.avatarCandidates(contours: contours, text: textBoxes, size: size, seed: seed)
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
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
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

  nonisolated private static func edgeComponents(_ image: CGImage) throws -> [CGRect] {
    let factor = min(1, 2048 / CGFloat(max(image.width, image.height)))
    let width = max(1, Int(CGFloat(image.width) * factor)), height = max(1, Int(CGFloat(image.height) * factor))
    guard width > 1, height > 1, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue), let data = context.data else { return [] }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    var edges = [Bool](repeating: false, count: width * height)
    for y in 1..<height {
      try Task.checkCancellation()
      for x in 1..<width {
        let index = y * width + x, pixel = index * 4
        guard bytes[pixel + 3] > 200 else { continue }
        let left = pixel - 4, above = pixel - width * 4
        let gradient = max(abs(Int(bytes[pixel]) - Int(bytes[left])), abs(Int(bytes[pixel + 1]) - Int(bytes[left + 1])),
          abs(Int(bytes[pixel + 2]) - Int(bytes[left + 2])), abs(Int(bytes[pixel]) - Int(bytes[above])),
          abs(Int(bytes[pixel + 1]) - Int(bytes[above + 1])), abs(Int(bytes[pixel + 2]) - Int(bytes[above + 2])))
        edges[index] = gradient >= 2
      }
    }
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
    var shapes: [CGRect] = []
    for rect in avatarShapes {
      if Task.isCancelled { return [] }
      // Suppress inner decoration and duplicate opposite-polarity outlines,
      // without letting a merged multi-element container swallow an avatar inside it.
      if shapes.contains(where: { existing in
        guard existing.width <= rect.width * 2.5, existing.height <= rect.height * 2.5 else { return false }
        let overlap = existing.intersection(rect)
        return !overlap.isNull && overlap.width * overlap.height / (rect.width * rect.height) > 0.72
      }) { continue }
      shapes.append(rect)
      if shapes.count == 1500 { break }
    }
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
