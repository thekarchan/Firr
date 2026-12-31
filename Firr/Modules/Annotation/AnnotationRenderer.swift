import Accelerate
import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// One instance per open editor; no global bitmap or Core Image context cache.
@MainActor final class AnnotationRenderer {
  private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

  enum Failure: LocalizedError {
    case cannotRender, cannotEncode, imageTooLarge, pendingPrivacyReview, pendingImageRepair
    var errorDescription: String? {
      if self == .pendingPrivacyReview { return NSLocalizedString("Apply or cancel redaction review before exporting.", comment: "") }
      if self == .pendingImageRepair { return NSLocalizedString("Image repair is in progress. Please try again when it finishes.", comment: "") }
      if self == .imageTooLarge { return NSLocalizedString("Image too large. Reduce the canvas size and try again.", comment: "") }
      return NSLocalizedString(self == .cannotRender ? "Unable to render annotations." : "Unable to save this image.", comment: "")
    }
  }
  private var magnifierCache: (document: AnnotationDocument, source: CGImage, images: [UUID: CGImage], result: CGImage)?
  private var spotlightSampleCache: (document: AnnotationDocument, source: CGImage, images: [UUID: CGImage],
                                     hiddenLabelID: UUID?, result: CGImage)?

  private var cachedSource: CGImage?
  private var patches: [UUID: (mark: AnnotationMark, image: CGImage)] = [:]
  private var repairWorks: [ImageRepairEngine.Key: ImageRepairEngine.Work] = [:]
  private var repairRevision: Int?
  private var repairGeneration = 0

  func cancelRepairPreparation() {
    repairGeneration += 1
    repairWorks.values.forEach { $0.cancel() }
    repairWorks.removeAll(); repairRevision = nil
  }

  /// Queue missing repairs without blocking drawing. Exports wait for the same
  /// jobs; the temporary preview never enters a flattened output.
  func prepareRepairPreview(image: CGImage, document: AnnotationDocument, revision: Int,
                            onReady: @escaping @MainActor @Sendable () -> Void) -> AnnotationDocument {
    if repairRevision != revision {
      repairGeneration += 1
      for (key, work) in repairWorks where !work.isFinished {
        work.cancel(); repairWorks.removeValue(forKey: key)
      }
      repairRevision = revision
    }
    let generation = repairGeneration
    var active = Set<ImageRepairEngine.Key>()
    func queue(_ request: ImageRepairEngine.Request) {
      let key = ImageRepairEngine.Key(request)
      active.insert(key)
      if repairWorks[key] != nil { return }
      repairWorks[key] = ImageRepairEngine.schedule(request) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, self.repairGeneration == generation, self.repairWorks[key] != nil else { return }
          onReady()
        }
      }
    }
    var preview = document
    preview.marks = document.marks.compactMap { mark in
      guard mark.tool == .erase else { return mark }
      if let request = effectRepairRequest(mark, image: image) {
        queue(request)
        return repairWorks[ImageRepairEngine.Key(request)]?.isFinished == true ? mark : nil
      }
      return mark
    }
    for (key, work) in repairWorks where !active.contains(key) {
      work.cancel(); repairWorks.removeValue(forKey: key)
    }
    return preview
  }

  private func erasePatch(_ request: ImageRepairEngine.Request) throws -> CGImage {
    let key = ImageRepairEngine.Key(request)
    if let work = repairWorks[key] { return try work.value() }
    let work = ImageRepairEngine.schedule(request)
    repairWorks[key] = work
    return try work.value()
  }

  private func effectRepairRequest(_ mark: AnnotationMark, image: CGImage) -> ImageRepairEngine.Request? {
    let region = mark.rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard !region.isNull, region.width >= 1, region.height >= 1 else { return nil }
    let mask = CGMutablePath()
    if let boxes = mark.textEffectRects {
      for box in boxes {
        mask.addRect(CGRect(x: mark.rect.minX + box.minX * mark.rect.width, y: mark.rect.minY + box.minY * mark.rect.height,
          width: box.width * mark.rect.width, height: box.height * mark.rect.height))
      }
    } else { mask.addRect(region) }
    return .init(image: image, region: region, mask: mask, intensity: mark.resolvedEffectIntensity)
  }

  func render(image: CGImage, marks: [AnnotationMark]) throws -> CGImage {
    try render(image: image, document: AnnotationDocument(marks: marks))
  }
  func render(image: CGImage, document: AnnotationDocument, images: [UUID: CGImage]? = nil,
              hiddenMeasurementLabelID: UUID? = nil) throws -> CGImage {
    let geometry = document.geometry(for: CGSize(width: image.width, height: image.height))
    try Self.validateSize(geometry.size)
    // CGImage is immutable. Reuse an already-normalized source when there is nothing to compose.
    if document == AnnotationDocument(), image.bitsPerComponent == 8, image.bitsPerPixel == 32,
       image.colorSpace?.name == CGColorSpace.sRGB,
       [.premultipliedFirst, .premultipliedLast].contains(image.alphaInfo) {
      magnifierCache = nil
      spotlightSampleCache = nil
      patches.removeAll()
      cachedSource = nil
      return image
    }
    guard geometry.crop.width >= 1, geometry.crop.height >= 1,
          let context = CGContext.makeSRGB(width: Int(geometry.size.width), height: Int(geometry.size.height)) else { throw Failure.cannotRender }
    context.translateBy(x: 0, y: geometry.size.height)
    context.scaleBy(x: 1, y: -1)
    try drawOutput(image: image, document: document, in: context, images: images,
                   hiddenMeasurementLabelID: hiddenMeasurementLabelID)
    guard let result = context.makeImage() else { throw Failure.cannotRender }
    return result
  }
  /// Output space starts at the top-left of the padded/cropped composition.
  func drawOutput(image: CGImage, document: AnnotationDocument, in context: CGContext, images: [UUID: CGImage]? = nil, hiddenMeasurementLabelID: UUID? = nil) throws {
    let lenses = document.marks.filter { $0.resolvedMagnification != nil }
    if !lenses.isEmpty {
      patches.removeAll(); cachedSource = nil
      try drawMagnifiers(image: image, document: document, lenses: lenses, images: images, in: context)
      return
    }
    magnifierCache = nil
    let spotlightSample: ((UUID) throws -> CGImage)?
    if document.marks.contains(where: { $0.spotlightMagnificationScale > 1 }) {
      spotlightSample = { id in
        try self.spotlightSample(for: id, image: image, document: document, images: images,
                                 hiddenMeasurementLabelID: hiddenMeasurementLabelID)
      }
    } else {
      spotlightSampleCache = nil
      spotlightSample = nil
    }
    let geometry = document.geometry(for: CGSize(width: image.width, height: image.height))
    if cachedSource !== image { patches.removeAll(); cachedSource = image }
    // The layered path does not call draw(image:marks:in:), which otherwise
    // releases removed effect patches. Undo/deletion must release those too.
    if !patches.isEmpty {
      let markIDs = Set(document.marks.map(\.id))
      patches = patches.filter { markIDs.contains($0.key) }
    }
    context.saveGState()
    defer { context.restoreGState() }
    if let background = document.background {
      context.setFillColor(background.cgColor)
      context.fill(CGRect(origin: .zero, size: geometry.size))
    } else if document.padding > 0 && !document.transparentPadding {
      context.setFillColor(NSColor.white.cgColor)
      context.fill(CGRect(origin: .zero, size: geometry.size))
    }
    if document.shadow && !document.hasBackgroundImageShadow {
      context.saveGState()
      context.setShadow(offset: CGSize(width: 0, height: 5), blur: 16, color: NSColor.black.withAlphaComponent(0.25).cgColor)
      context.setFillColor(NSColor.white.cgColor)
      let shadowRadius = document.layers.count <= 1 ? document.resolvedImageCornerRadius(for: geometry.contentRect.size) : 0
      if shadowRadius > 0 {
        context.addPath(CGPath(roundedRect: geometry.contentRect, cornerWidth: shadowRadius, cornerHeight: shadowRadius, transform: nil))
        context.fillPath()
      } else {
        context.fill(geometry.contentRect)
      }
      context.restoreGState()
    }
    if document.hasBackgroundImageShadow {
      drawBackgroundImageShadows(document: document, geometry: geometry,
        imageSize: CGSize(width: image.width, height: image.height), layered: images != nil && document.canvasSize != nil, in: context)
    }
    context.saveGState()
    do {
      defer { context.restoreGState() }
      let isLayered = images != nil && document.canvasSize != nil
      if document.crop != nil, !isLayered || document.layers.count <= 1 {
        let cropRadius = document.resolvedImageCornerRadius(for: geometry.contentRect.size)
        if cropRadius > 0 {
          context.addPath(CGPath(roundedRect: geometry.contentRect, cornerWidth: cropRadius, cornerHeight: cropRadius, transform: nil))
          context.clip()
        } else {
          context.clip(to: geometry.contentRect)
        }
      } else {
        context.clip(to: geometry.contentRect)
      }
      context.translateBy(x: geometry.inset - geometry.crop.minX, y: geometry.inset - geometry.crop.minY)
      if let images, document.canvasSize != nil {
        let canvasBounds = CGRect(origin: .zero, size: document.canvasSize ?? CGSize(width: image.width, height: image.height))
        if document.background == nil {
          Self.drawCanvasExtensionFills(document.extensionFills, background: nil, in: context)
        }
        let spotlightGeo = spotlightGeometry(for: document.marks)
        let firstSpotlightIndex = document.marks.firstIndex(where: {
          $0.tool == .spotlight && $0.rect.width >= 1 && $0.rect.height >= 1
        })
        let ids = Set(document.layers.map(\.id))
        for layer in document.layers {
          guard let source = images[layer.id] else { throw ImageAssetStore.Failure.invalidImage }
          context.saveGState()
          context.translateBy(x: layer.frame.midX, y: layer.frame.midY)
          context.rotate(by: CGFloat(layer.rotation * .pi / 180))
          let localFrame = CGRect(x: -layer.frame.width / 2, y: -layer.frame.height / 2, width: layer.frame.width, height: layer.frame.height)
          layer.contentMask?.clip(to: localFrame, in: context)
          let layerRadius = document.resolvedImageCornerRadius(for: localFrame.size)
          if layerRadius > 0 {
            context.addPath(CGPath(roundedRect: localFrame, cornerWidth: layerRadius, cornerHeight: layerRadius, transform: nil))
            context.clip()
          }
          drawImage(source, in: localFrame, context: context)
          context.restoreGState()
          for (index, mark) in document.marks.enumerated() where mark.imageID == layer.id && mark.solidRedaction != true {
            if let firstSpotlightIndex, index >= firstSpotlightIndex { continue }
            context.saveGState()
            if [.blur, .pixelate, .erase].contains(mark.tool), layerRadius > 0 {
              var rotation = CGAffineTransform(translationX: layer.frame.midX, y: layer.frame.midY)
                .rotated(by: CGFloat(layer.rotation * .pi / 180)).translatedBy(x: -layer.frame.midX, y: -layer.frame.midY)
              context.addPath(CGPath(roundedRect: layer.frame, cornerWidth: layerRadius, cornerHeight: layerRadius, transform: &rotation))
              context.clip()
            }
            defer { context.restoreGState() }
            try draw(mark, image: image, in: context, hidingMeasurementLabel: mark.id == hiddenMeasurementLabelID)
          }
        }
        for (index, mark) in document.marks.enumerated() where mark.solidRedaction != true {
          if let id = mark.imageID, ids.contains(id) { continue }
          if let firstSpotlightIndex, index >= firstSpotlightIndex { continue }
          try draw(mark, image: image, in: context, hidingMeasurementLabel: mark.id == hiddenMeasurementLabelID)
        }
        if let firstSpotlightIndex {
          var spotlightMaskDrawn = false
          var strokedSpotlightIDs = Set<UUID>()
          let remainingMarks = Array(document.marks[firstSpotlightIndex...])
          try drawMarks(remainingMarks, image: image, in: context, bounds: canvasBounds,
                        hiddenMeasurementLabelID: hiddenMeasurementLabelID,
                        spotlightGeo: spotlightGeo, spotlightSample: spotlightSample, spotlightMaskDrawn: &spotlightMaskDrawn,
                        strokedSpotlightIDs: &strokedSpotlightIDs)
        }
        try drawSolidRedactions(document.marks, image: image, in: context)
      } else {
        let uncroppedRadius = document.crop == nil
          ? document.resolvedImageCornerRadius(for: CGSize(width: image.width, height: image.height)) : 0
        try draw(image: image, marks: document.marks, in: context, hiddenMeasurementLabelID: hiddenMeasurementLabelID,
                 spotlightSample: spotlightSample, cornerRadius: uncroppedRadius)
      }
    }
    if document.border {
      context.setStrokeColor(NSColor.black.withAlphaComponent(0.4).cgColor)
      context.setLineWidth(2)
      let borderRect = geometry.contentRect.insetBy(dx: 1, dy: 1)
      let borderRadius = document.layers.count <= 1 ? max(0, document.resolvedImageCornerRadius(for: geometry.contentRect.size) - 1) : 0
      if borderRadius > 0 {
        context.addPath(CGPath(roundedRect: borderRect, cornerWidth: borderRadius, cornerHeight: borderRadius, transform: nil))
        context.strokePath()
      } else {
        context.stroke(borderRect)
      }
    }
  }
  /// All lenses sample the same composition, including redactions added after the lens.
  /// Lens objects are excluded entirely so overlapping lenses cannot recurse.
  private func drawMagnifiers(image: CGImage, document: AnnotationDocument, lenses: [AnnotationMark],
                              images: [UUID: CGImage]?, in context: CGContext) throws {
    var sourceDocument = document
    sourceDocument.marks.removeAll { $0.resolvedMagnification != nil }
    let sources = images ?? [:]
    let sample: CGImage
    if let cache = magnifierCache, cache.document == sourceDocument, cache.source === image,
       cache.images.count == sources.count, sources.allSatisfy({ cache.images[$0.key] === $0.value }) {
      sample = cache.result
    } else {
      sample = try render(image: image, document: sourceDocument, images: images)
      magnifierCache = (sourceDocument, image, sources, sample)
    }
    let geometry = document.geometry(for: CGSize(width: image.width, height: image.height))
    context.saveGState()
    defer { context.restoreGState() }
    drawImage(sample, in: CGRect(origin: .zero, size: geometry.size), context: context)
    context.clip(to: geometry.contentRect)
    context.translateBy(x: geometry.inset - geometry.crop.minX, y: geometry.inset - geometry.crop.minY)
    let sampleRect = CGRect(x: geometry.crop.minX - geometry.inset, y: geometry.crop.minY - geometry.inset,
                            width: geometry.size.width, height: geometry.size.height)
    for lens in lenses {
      guard let scale = lens.resolvedMagnification, lens.rect.width > 0, lens.rect.height > 0 else { continue }
      var transform = lens.selectionRotation
      guard let path = lens.closedShapePath.copy(using: &transform) else { continue }
      drawMagnifiedSample(sample, in: sampleRect, through: path, mark: lens, scale: scale, context: context)
      var border = lens
      border.magnification = nil
      border.fillColor = nil
      try draw(border, image: image, in: context)
    }
    try drawSolidRedactions(document.marks, image: image, in: context)
  }

  private func spotlightSample(for id: UUID, image: CGImage, document: AnnotationDocument,
                               images: [UUID: CGImage]?, hiddenMeasurementLabelID: UUID?) throws -> CGImage {
    guard let index = document.marks.firstIndex(where: { $0.id == id }) else { throw Failure.cannotRender }
    var source = document
    source.crop = nil
    source.padding = 0
    source.border = false
    source.shadow = false
    // Sample earlier annotations in stacking order, plus later effects that hide source pixels.
    source.marks = document.marks.enumerated().compactMap { offset, mark in
      guard mark.tool != .spotlight else { return nil }
      return offset < index || mark.solidRedaction == true || [.blur, .pixelate, .erase].contains(mark.tool) ? mark : nil
    }
    let sources = images ?? [:]
    if let cache = spotlightSampleCache, cache.document == source, cache.source === image,
       cache.hiddenLabelID == hiddenMeasurementLabelID,
       cache.images.count == sources.count, sources.allSatisfy({ cache.images[$0.key] === $0.value }) {
      return cache.result
    }
    let sample = try render(image: image, document: source, images: images, hiddenMeasurementLabelID: hiddenMeasurementLabelID)
    spotlightSampleCache = (source, image, sources, hiddenMeasurementLabelID, sample)
    return sample
  }

  private func drawMagnifiedSample(_ image: CGImage, in rect: CGRect, through path: CGPath,
                                   mark: AnnotationMark, scale: CGFloat, context: CGContext) {
    context.saveGState()
    defer { context.restoreGState() }
    context.addPath(path)
    context.clip()
    let rotation = mark.selectionRotation
    context.concatenate(rotation)
    mark.contentMask?.clip(to: mark.contentMaskFrame, in: context)
    context.concatenate(rotation.inverted())
    let center = mark.rotationCenter
    context.translateBy(x: center.x, y: center.y)
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: -center.x, y: -center.y)
    context.interpolationQuality = .high
    // Copy also replaces transparent pixels instead of exposing the unmagnified image below.
    context.setBlendMode(.copy)
    drawImage(image, in: rect, context: context)
  }

  /// Cast only the exterior shadow: transparent source pixels and image colors stay untouched.
  private func drawBackgroundImageShadows(document: AnnotationDocument, geometry: AnnotationGeometry,
                                          imageSize: CGSize, layered: Bool, in context: CGContext) {
    let outputBounds = CGRect(origin: .zero, size: geometry.size)
    let cropRadius = layered ? 0 : document.resolvedImageCornerRadius(for: geometry.crop.size)
    let cropPath = cropRadius > 0
      ? CGPath(roundedRect: geometry.crop, cornerWidth: cropRadius, cornerHeight: cropRadius, transform: nil)
      : CGPath(rect: geometry.crop, transform: nil)
    let frames: [(CGRect, Double)] = layered ? document.layers.map { ($0.frame, $0.rotation) } : [(CGRect(origin: .zero, size: imageSize), 0)]
    for (frame, angle) in frames {
      let center = CGPoint(x: frame.midX, y: frame.midY)
      var rotation = CGAffineTransform(translationX: center.x, y: center.y)
        .rotated(by: CGFloat(angle * .pi / 180)).translatedBy(x: -center.x, y: -center.y)
      let frameRadius = document.resolvedImageCornerRadius(for: frame.size)
      let framePath = frameRadius > 0
        ? CGPath(roundedRect: frame, cornerWidth: frameRadius, cornerHeight: frameRadius, transform: &rotation)
        : CGPath(rect: frame, transform: &rotation)
      let path = framePath.intersection(cropPath)
      guard !path.isEmpty else { continue }
      var offset = CGAffineTransform(translationX: geometry.inset - geometry.crop.minX, y: geometry.inset - geometry.crop.minY)
      guard let outputPath = path.copy(using: &offset) else { continue }
      context.saveGState()
      context.addRect(outputBounds); context.addPath(outputPath)
      context.clip(using: .evenOdd)
      context.setShadow(offset: CGSize(width: 0, height: 3), blur: 12, color: CGColor(gray: 0, alpha: 0.12))
      // Match the canvas fill so subpixel clipping cannot leave a dark outline at fractional zoom.
      context.setFillColor((document.background ?? AnnotationColor(red: 1, green: 1, blue: 1)).cgColor)
      context.addPath(outputPath); context.fillPath()
      context.restoreGState()
    }
  }

  func png(image: CGImage, marks: [AnnotationMark]) throws -> Data {
    try Self.pngData(for: render(image: image, marks: marks))
  }
  nonisolated static func pngData(for image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
      throw Failure.cannotEncode
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw Failure.cannotEncode }
    return data as Data
  }

  /// The caller supplies a top-left coordinate system in original image pixels.
  private func draw(image: CGImage, marks: [AnnotationMark], in context: CGContext,
                    hiddenMeasurementLabelID: UUID?, spotlightSample: ((UUID) throws -> CGImage)?,
                    cornerRadius: CGFloat = 0) throws {
    if cachedSource !== image { patches.removeAll(); cachedSource = image }
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    context.saveGState()
    defer { context.restoreGState() }
    context.clip(to: bounds)
    context.saveGState()
    if cornerRadius > 0 {
      context.addPath(CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
      context.clip()
    }
    drawImage(image, in: bounds, context: context)
    context.restoreGState()
    let spotlightGeo = spotlightGeometry(for: marks)
    var spotlightMaskDrawn = false
    var strokedSpotlightIDs = Set<UUID>()
    try drawMarks(marks, image: image, in: context, bounds: bounds,
                  hiddenMeasurementLabelID: hiddenMeasurementLabelID,
                  spotlightGeo: spotlightGeo, spotlightSample: spotlightSample, spotlightMaskDrawn: &spotlightMaskDrawn,
                  strokedSpotlightIDs: &strokedSpotlightIDs, cornerRadius: cornerRadius)
    try drawSolidRedactions(marks, image: image, in: context)
    // Undo removes patches too; redo recomputes them from the immutable source.
    if !patches.isEmpty {
      let ids = Set(marks.map(\.id))
      patches = patches.filter { ids.contains($0.key) }
    }
  }

  private struct SpotlightGeometry {
    let opening: CGPath
    let outlines: [UUID: CGPath]
    let spotlights: [AnnotationMark]
  }

  private struct SpotlightGeometryKey: Equatable {
    let id: UUID
    let points: [CGPoint]
    let rotation: Double
    let roundedCorners: Bool?
    let spotlightShape: AnnotationSpotlightShape?
    let spotlightMagnificationPercent: Int?
  }

  private var spotlightGeometryCache: (keys: [SpotlightGeometryKey], geometry: SpotlightGeometry)?

  /// Unite openings before clipping so overlapping regions and antialiased edges stay undimmed.
  private func spotlightGeometry(for marks: [AnnotationMark]) -> SpotlightGeometry? {
    var seen = Set<UUID>()
    let spotlights = marks.filter { $0.tool == .spotlight && $0.rect.width >= 1 && $0.rect.height >= 1 && seen.insert($0.id).inserted }
    guard !spotlights.isEmpty else {
      spotlightGeometryCache = nil
      return nil
    }
    let keys = spotlights.map {
      SpotlightGeometryKey(
        id: $0.id,
        points: $0.points,
        rotation: $0.rotation,
        roundedCorners: $0.roundedCorners,
        spotlightShape: $0.spotlightShape,
        spotlightMagnificationPercent: $0.spotlightMagnificationPercent
      )
    }
    if let cached = spotlightGeometryCache, cached.keys == keys {
      return SpotlightGeometry(opening: cached.geometry.opening, outlines: cached.geometry.outlines, spotlights: spotlights)
    }
    var opening: CGPath?
    var outlines: [UUID: CGPath] = [:]
    for mark in spotlights {
      let shape = mark.closedShapePath
      var transform = mark.selectionRotation
      let transformed = shape.copy(using: &transform) ?? shape
      outlines[mark.id] = transformed
      opening = opening.map { $0.union(transformed) } ?? transformed.normalized()
    }
    guard let opening else { return nil }
    let geometry = SpotlightGeometry(opening: opening, outlines: outlines, spotlights: spotlights)
    spotlightGeometryCache = (keys, geometry)
    return geometry
  }

  private func clipToRotatedContentMask(of mark: AnnotationMark, in context: CGContext) {
    guard let contentMask = mark.contentMask else { return }
    let center = mark.rotationCenter
    let transform = CGAffineTransform(translationX: center.x, y: center.y)
      .rotated(by: CGFloat(mark.rotation * .pi / 180)).translatedBy(x: -center.x, y: -center.y)
    context.concatenate(transform)
    contentMask.clip(to: mark.contentMaskFrame, in: context)
    context.concatenate(transform.inverted())
  }

  private func drawSpotlightMask(spotlights: [AnnotationMark], opening: CGPath, bounds: CGRect, in context: CGContext) {
    context.saveGState()
    defer { context.restoreGState() }
    context.clip(to: bounds)
    context.addRect(bounds)
    context.addPath(opening)
    context.clip(using: .evenOdd)
    // A spotlight's shade covers the canvas, including areas outside its outline.
    // Region deletion must remove that shade as well as its border.
    for mark in spotlights where mark.contentMask != nil {
      clipToRotatedContentMask(of: mark, in: context)
    }
    // Keep source transparency; the overlay changes color without creating opaque canvas pixels.
    context.setBlendMode(.sourceAtop)
    context.setFillColor(CGColor(gray: 0, alpha: 0.22))
    context.fill(bounds)
  }

  private func drawSpotlightStroke(mark: AnnotationMark, path: CGPath, in context: CGContext) {
    context.saveGState()
    defer { context.restoreGState() }
    clipToRotatedContentMask(of: mark, in: context)
    // Draw strokes after the mask so their chosen color remains undimmed.
    context.setBlendMode(.normal)
    context.setLineJoin(.round)
    context.setStrokeColor(mark.color.cgColor)
    context.setLineWidth(mark.width)
    context.addPath(path)
    context.strokePath()
  }

  private func drawMarks(_ marks: [AnnotationMark], image: CGImage, in context: CGContext, bounds: CGRect,
                         hiddenMeasurementLabelID: UUID? = nil, spotlightGeo: SpotlightGeometry?,
                         spotlightSample: ((UUID) throws -> CGImage)? = nil,
                         spotlightMaskDrawn: inout Bool, strokedSpotlightIDs: inout Set<UUID>,
                         cornerRadius: CGFloat = 0) throws {
    for mark in marks where mark.solidRedaction != true {
      if mark.tool == .spotlight {
        if let path = spotlightGeo?.outlines[mark.id] {
          if !spotlightMaskDrawn, let geo = spotlightGeo {
            drawSpotlightMask(spotlights: geo.spotlights, opening: geo.opening, bounds: bounds, in: context)
            spotlightMaskDrawn = true
          }
          if strokedSpotlightIDs.insert(mark.id).inserted {
            let scale = mark.spotlightMagnificationScale
            if scale > 1, let sample = try spotlightSample?(mark.id) {
              drawMagnifiedSample(sample, in: bounds, through: path, mark: mark, scale: scale, context: context)
            }
            drawSpotlightStroke(mark: mark, path: path, in: context)
          }
        }
      } else {
        if [.blur, .pixelate, .erase].contains(mark.tool), cornerRadius > 0 {
          context.saveGState()
          context.addPath(CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
          context.clip()
          defer { context.restoreGState() }
          try draw(mark, image: image, in: context, hidingMeasurementLabel: mark.id == hiddenMeasurementLabelID)
        } else {
          try draw(mark, image: image, in: context, hidingMeasurementLabel: mark.id == hiddenMeasurementLabelID)
        }
      }
    }
  }

  // Image effects sample the source pixels. Draw opaque privacy masks after
  // those effects so a later mark cannot replace the mask with a source patch.
  private func drawSolidRedactions(_ marks: [AnnotationMark], image: CGImage, in context: CGContext) throws {
    for mark in marks where mark.solidRedaction == true {
      try draw(mark, image: image, in: context)
    }
  }

  static func drawCanvasExtensionFills(_ fills: [CanvasExtensionFill], background: AnnotationColor?, in context: CGContext) {
    for fill in fills {
      context.setFillColor((background ?? fill.color).cgColor)
      context.fill(fill.rect)
    }
  }

  func drawCanvasOverflow(_ marks: [AnnotationMark], image: CGImage, expanded: CGRect, fills: [CanvasExtensionFill],
                          background: AnnotationColor?, in context: CGContext) throws {
    context.saveGState()
    defer { context.restoreGState() }
    Self.drawCanvasExtensionFills(fills, background: background, in: context)
    context.clip(to: fills.map(\.rect))
    var maskDrawn = false
    var strokedIDs = Set<UUID>()
    try drawMarks(marks, image: image, in: context, bounds: expanded, spotlightGeo: spotlightGeometry(for: marks),
                  spotlightMaskDrawn: &maskDrawn, strokedSpotlightIDs: &strokedIDs)
  }

  func drawCachedOutput(_ cached: CGImage, size: CGSize, in context: CGContext) {
    drawImage(cached, in: CGRect(origin: .zero, size: size), context: context)
  }

  func drawDraftMark(_ mark: AnnotationMark, image: CGImage, document: AnnotationDocument,
                     images: [UUID: CGImage]?, in context: CGContext) throws {
    let geometry = document.geometry(for: CGSize(width: image.width, height: image.height))
    context.saveGState()
    defer { context.restoreGState() }
    let isLayered = images != nil && document.canvasSize != nil
    if document.crop != nil, !isLayered || document.layers.count <= 1 {
      let cropRadius = document.resolvedImageCornerRadius(for: geometry.contentRect.size)
      if cropRadius > 0 {
        context.addPath(CGPath(roundedRect: geometry.contentRect, cornerWidth: cropRadius, cornerHeight: cropRadius, transform: nil))
        context.clip()
      } else {
        context.clip(to: geometry.contentRect)
      }
    } else {
      context.clip(to: geometry.contentRect)
    }
    context.translateBy(x: geometry.inset - geometry.crop.minX, y: geometry.inset - geometry.crop.minY)
    try draw(mark, image: image, in: context)
  }

  private func draw(_ mark: AnnotationMark, image: CGImage, in context: CGContext, hidingMeasurementLabel: Bool = false) throws {
    guard let start = mark.points.first else { return }
    context.saveGState()
    defer { context.restoreGState() }
    if mark.rotation != 0 {
      let center = mark.rotationCenter
      context.translateBy(x: center.x, y: center.y)
      context.rotate(by: CGFloat(mark.rotation * .pi / 180))
      context.translateBy(x: -center.x, y: -center.y)
    }
    mark.contentMask?.clip(to: mark.contentMaskFrame, in: context)
    if mark.solidRedaction == true {
      context.setBlendMode(.copy)
      context.setAlpha(1)
      context.setShouldAntialias(false)
      context.setFillColor(CGColor(gray: 0, alpha: 1))
      context.fill(mark.rect.integral)
      return
    }
    if let boxes = mark.textEffectRects {
      if mark.tool == .erase, let request = effectRepairRequest(mark, image: image) {
        let patch = try erasePatch(request)
        for box in boxes {
          context.addRect(CGRect(x: mark.rect.minX + box.minX * mark.rect.width,
            y: mark.rect.minY + box.minY * mark.rect.height, width: box.width * mark.rect.width, height: box.height * mark.rect.height))
        }
        context.clip()
        context.setBlendMode(.copy)
        drawImage(patch, in: request.region, context: context)
        return
      }
      for box in boxes {
        var fragment = mark
        fragment.textEffectRects = nil; fragment.rotation = 0; fragment.contentMask = nil
        let rect = CGRect(x: mark.rect.minX + box.minX * mark.rect.width,
                          y: mark.rect.minY + box.minY * mark.rect.height,
                          width: box.width * mark.rect.width, height: box.height * mark.rect.height)
        fragment.points = [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)]
        try draw(fragment, image: image, in: context, hidingMeasurementLabel: hidingMeasurementLabel)
      }
      return
    }
    context.setStrokeColor(mark.color.cgColor)
    context.setFillColor(mark.color.cgColor)
    context.setLineWidth(mark.width)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    switch mark.tool {
    case .select, .crop, .ocr, .eyedropper, .spotlight, .capture: break
    case .ruler:
      guard mark.points.count == 2 else { return }
      let end = mark.points[1]
      let angle = atan2(end.y - start.y, end.x - start.x)
      let tick = mark.measurementTickLength
      context.move(to: start); context.addLine(to: end)
      for point in [start, end] {
        context.move(to: CGPoint(x: point.x - sin(angle) * tick, y: point.y + cos(angle) * tick))
        context.addLine(to: CGPoint(x: point.x + sin(angle) * tick, y: point.y - cos(angle) * tick))
      }
      context.strokePath()
      if hidingMeasurementLabel { return }
      context.saveGState()
      context.concatenate(mark.measurementLabelTransform)
      let label = mark.measurementLocalLabelRect
      let cornerRadius = mark.measurementLabelCornerRadius
      context.setFillColor(mark.color.cgColor)
      context.addPath(CGPath(roundedRect: label, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
      context.fillPath()
      drawText(mark.measurementText, at: CGPoint(x: label.minX + mark.measurementLabelPaddingX, y: label.minY + mark.measurementLabelPaddingY),
               font: mark.measurementFont, color: .white, context: context)
      context.restoreGState()
    case .rectangle, .circle:
      if let fill = mark.fillColor {
        if fill.isRainbow == true {
          drawRainbowShapeFill(for: mark, in: context)
          if mark.width > 0 {
            context.addPath(mark.closedShapePath)
            context.strokePath()
          }
        } else {
          context.addPath(mark.closedShapePath)
          context.setFillColor(fill.cgColor)
          if mark.width > 0 {
            context.drawPath(using: .fillStroke)
          } else {
            context.fillPath()
          }
        }
      } else if mark.width > 0 {
        context.addPath(mark.closedShapePath)
        context.strokePath()
      }
    case .arrow:
      context.addPath(mark.arrowGeometry.path)
      if mark.resolvedArrowStyle == .tapered {
        context.fillPath()
      } else {
        context.strokePath()
      }
    case .line, .highlighter, .freeDraw:
      if mark.tool == .highlighter {
        context.setAlpha(0.3)
        context.setLineWidth(max(4, mark.width * 4))
      }
      context.addPath(mark.strokePath)
      context.strokePath()
    case .text:
      if mark.isTextBubble {
        drawTextBubble(mark, in: context)
        drawBubbleText(mark, in: context)
      } else {
        drawText(mark.text, at: start, font: .systemFont(ofSize: mark.fontSize, weight: .regular), color: mark.color.nsColor, context: context)
      }
    case .step:
      let radius = mark.stepRadius
      if mark.usesFixedStepTail {
        context.addPath(mark.stepPath); context.fillPath()
      } else {
        if mark.points.count > 1 {
          let tip = mark.points[1], dx = tip.x - start.x, dy = tip.y - start.y
          if hypot(dx, dy) > radius {
            let angle = atan2(dy, dx), spread: CGFloat = 0.38
            context.move(to: CGPoint(x: start.x + radius * cos(angle - spread), y: start.y + radius * sin(angle - spread)))
            context.addLine(to: tip)
            context.addLine(to: CGPoint(x: start.x + radius * cos(angle + spread), y: start.y + radius * sin(angle + spread)))
            context.closePath(); context.fillPath()
          }
        }
        context.fillEllipse(in: CGRect(x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2))
      }
      let text = String(mark.number)
      let font = NSFont.systemFont(ofSize: radius * 1.15, weight: .regular)
      let luminance = 0.2126 * mark.color.red + 0.7152 * mark.color.green + 0.0722 * mark.color.blue
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
        attributes: [.font: font, .foregroundColor: luminance > 0.6 ? NSColor.black : NSColor.white]))
      // Center visible digit outlines rather than the font's asymmetric line box.
      let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
      context.saveGState()
      context.translateBy(x: start.x, y: start.y); context.scaleBy(x: 1, y: -1)
      context.textMatrix = .identity; context.textPosition = CGPoint(x: -ink.midX, y: -ink.midY)
      CTLineDraw(line, context)
      context.restoreGState()
    case .blur, .pixelate, .erase:
      let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
      let region = mark.rect.integral.intersection(bounds)
      guard region.width > 0, region.height > 0 else { return }
      let patch: CGImage
      if let cached = patches[mark.id], cached.mark == mark { patch = cached.image }
      else {
        let candidate: CGImage?
        if mark.tool == .blur {
          candidate = Self.blurRegion(region, in: image, radius: max(0.5, mark.resolvedEffectIntensity))
        } else if mark.tool == .pixelate {
          candidate = Self.pixelateRegion(region, in: image, scale: max(1, mark.resolvedEffectIntensity * 3))
        } else {
          candidate = try erasePatch(.init(image: image, region: region, intensity: mark.resolvedEffectIntensity))
        }
        guard let result = candidate else { throw Failure.cannotRender }
        patch = result
        patches[mark.id] = (mark, patch)
      }
      if mark.tool == .erase { context.setBlendMode(.copy) }
      drawImage(patch, in: region, context: context)
    }
  }

  private func drawRainbowShapeFill(for mark: AnnotationMark, in context: CGContext) {
    let box = mark.rect
    let bands = AnnotationColor.rainbowBands
    guard box.width > 0, box.height > 0, !bands.isEmpty else { return }
    context.saveGState()
    defer { context.restoreGState() }
    context.addPath(mark.closedShapePath)
    context.clip()
    context.setShouldAntialias(false)
    let count = CGFloat(bands.count)
    for (index, band) in bands.enumerated() {
      let minY = index == 0 ? box.minY : (box.minY + box.height * CGFloat(index) / count).rounded()
      let maxY = index == bands.count - 1 ? box.maxY : (box.minY + box.height * CGFloat(index + 1) / count).rounded()
      guard maxY > minY else { continue }
      context.setFillColor(band.cgColor)
      context.fill(CGRect(x: box.minX, y: minY, width: box.width, height: maxY - minY))
    }
  }

  private static func blurImage(_ image: CGImage, radius: CGFloat) -> CGImage? {
    let w = image.width, h = image.height
    guard w > 0, h > 0 else { return nil }
    let bytesPerRow = w * 4
    guard let srcContext = CGContext.makeSRGB(width: w, height: h, bytesPerRow: bytesPerRow, bigEndian: true),
          let dstContext = CGContext.makeSRGB(width: w, height: h, bytesPerRow: bytesPerRow, bigEndian: true),
          let srcData = srcContext.data, let dstData = dstContext.data else { return nil }
    srcContext.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let rawKernel = max(3, Int(round(radius * 2)))
    let kernel = UInt32(rawKernel % 2 == 0 ? rawKernel + 1 : rawKernel)
    var srcBuffer = vImage_Buffer(data: srcData, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: bytesPerRow)
    var dstBuffer = vImage_Buffer(data: dstData, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: bytesPerRow)
    let error = vImageTentConvolve_ARGB8888(&srcBuffer, &dstBuffer, nil, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend))
    guard error == kvImageNoError else { return srcContext.makeImage() }
    return dstContext.makeImage()
  }

  private static func blurRegion(_ region: CGRect, in image: CGImage, radius: CGFloat) -> CGImage? {
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let pad = ceil(max(2, radius * 2))
    let expanded = region.insetBy(dx: -pad, dy: -pad).integral.intersection(bounds)
    guard !expanded.isNull, expanded.width > 0, expanded.height > 0,
          let source = image.cropping(to: expanded),
          let blurred = blurImage(source, radius: radius) else { return nil }
    let cropRect = CGRect(x: region.minX - expanded.minX, y: region.minY - expanded.minY, width: region.width, height: region.height).integral
    return blurred.cropping(to: cropRect) ?? blurred
  }

  private static func pixelateRegion(_ region: CGRect, in image: CGImage, scale: CGFloat) -> CGImage? {
    guard let cropped = image.cropping(to: region) else { return nil }
    let w = cropped.width, h = cropped.height
    guard w > 0, h > 0 else { return nil }
    let bytesPerRow = w * 4
    guard let context = CGContext.makeSRGB(width: w, height: h, bytesPerRow: bytesPerRow, bigEndian: true),
          let data = context.data else { return nil }
    context.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    let pixels = data.assumingMemoryBound(to: UInt32.self)
    let block = max(2, Int(round(scale)))
    for by in stride(from: 0, to: h, by: block) {
      let bh = min(block, h - by)
      for bx in stride(from: 0, to: w, by: block) {
        let bw = min(block, w - bx)
        var rSum = 0, gSum = 0, bSum = 0, aSum = 0
        let count = bw * bh
        var rowBase = bytes.advanced(by: by * bytesPerRow + bx * 4)
        for _ in 0..<bh {
          var p = rowBase
          for _ in 0..<bw {
            rSum += Int(p[0])
            gSum += Int(p[1])
            bSum += Int(p[2])
            aSum += Int(p[3])
            p = p.advanced(by: 4)
          }
          rowBase = rowBase.advanced(by: bytesPerRow)
        }
        var packed: UInt32 = 0
        withUnsafeMutableBytes(of: &packed) { buf in
          buf[0] = UInt8(rSum / count)
          buf[1] = UInt8(gSum / count)
          buf[2] = UInt8(bSum / count)
          buf[3] = UInt8(aSum / count)
        }
        var pixelRow = pixels.advanced(by: by * w + bx)
        for _ in 0..<bh {
          UnsafeMutableBufferPointer(start: pixelRow, count: bw).update(repeating: packed)
          pixelRow = pixelRow.advanced(by: w)
        }
      }
    }
    return context.makeImage()
  }

  /// Repair source pixels, preserving the layer transform and existing transparency masks.
  /// The canvas rectangle becomes a quadrilateral in a rotated/scaled source image.
  func repairRegion(_ area: CGRect, in image: CGImage, layer: CanvasImageLayer) throws -> CGImage? {
    guard let input = try regionRepairRequest(area, image: image, layer: layer) else { return nil }
    return try applyRegionPatch(erasePatch(input), input: input)
  }
  func repairRegionAsync(_ area: CGRect, in image: CGImage, layer: CanvasImageLayer) async throws -> CGImage? {
    guard let input = try regionRepairRequest(area, image: image, layer: layer) else { return nil }
    let patch = try await ImageRepairEngine.patchAsync(input)
    try Task.checkCancellation()
    return try applyRegionPatch(patch, input: input)
  }
  private func regionRepairRequest(_ area: CGRect, image: CGImage, layer: CanvasImageLayer) throws -> ImageRepairEngine.Request? {
    guard layer.frame.width > 0, layer.frame.height > 0 else { throw Failure.cannotRender }
    let pixelToCanvas = CGAffineTransform(translationX: layer.frame.midX, y: layer.frame.midY)
      .rotated(by: CGFloat(layer.rotation * .pi / 180))
      .scaledBy(x: layer.frame.width / CGFloat(image.width), y: layer.frame.height / CGFloat(image.height))
      .translatedBy(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2)
    let inverse = pixelToCanvas.inverted()
    let corners = [area.origin, CGPoint(x: area.maxX, y: area.minY),
      CGPoint(x: area.maxX, y: area.maxY), CGPoint(x: area.minX, y: area.maxY)].map { $0.applying(inverse) }
    let path = CGMutablePath()
    if layer.rotation == 0 {
      path.addRect(CGRect(x: corners[0].x, y: corners[0].y,
                          width: corners[2].x - corners[0].x, height: corners[2].y - corners[0].y))
    } else {
      path.addLines(between: corners)
      path.closeSubpath()
    }
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let region = path.boundingBoxOfPath.integral.intersection(bounds)
    guard !region.isNull, region.width >= 1, region.height >= 1 else { return nil }
    return .init(image: image, region: region, mask: path, intensity: 10)
  }
  private func applyRegionPatch(_ patch: CGImage, input: ImageRepairEngine.Request) throws -> CGImage {
    let image = input.image, region = input.region
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    guard let context = CGContext.makeSRGB(width: image.width, height: image.height) else { throw Failure.cannotRender }
    context.translateBy(x: 0, y: CGFloat(image.height)); context.scaleBy(x: 1, y: -1)
    context.setBlendMode(.copy)
    drawImage(image, in: bounds, context: context)
    context.setShouldAntialias(false)
    context.addPath(input.mask); context.clip()
    drawImage(patch, in: region, context: context)
    guard let result = context.makeImage() else { throw Failure.cannotRender }
    return result
  }

  static func validateSize(_ size: CGSize) throws {
    guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
      size.width <= 32768, size.height <= 32768, size.width * size.height <= 100_000_000 else { throw Failure.imageTooLarge }
  }
  static func compose(layers: [CanvasImageLayer], images: [UUID: CGImage], size: CGSize, extensionFills: [CanvasExtensionFill] = [],
                      background: AnnotationColor? = nil, cornerRadius: CGFloat = 0) throws -> CGImage {
    try validateSize(size)
    guard let context = CGContext.makeSRGB(width: Int(ceil(size.width)), height: Int(ceil(size.height))) else { throw Failure.cannotRender }
    context.translateBy(x: 0, y: CGFloat(context.height)); context.scaleBy(x: 1, y: -1)
    drawCanvasExtensionFills(extensionFills, background: background, in: context)
    for layer in layers {
      guard let image = images[layer.id] else { throw ImageAssetStore.Failure.invalidImage }
      context.saveGState()
      context.translateBy(x: layer.frame.midX, y: layer.frame.midY)
      context.rotate(by: CGFloat(layer.rotation * .pi / 180))
      let frame = CGRect(x: -layer.frame.width / 2, y: -layer.frame.height / 2, width: layer.frame.width, height: layer.frame.height)
      layer.contentMask?.clip(to: frame, in: context)
      if cornerRadius.isFinite, cornerRadius > 0, frame.width > 0, frame.height > 0 {
        let r = min(cornerRadius, min(frame.width, frame.height) / 2)
        context.addPath(CGPath(roundedRect: frame, cornerWidth: r, cornerHeight: r, transform: nil))
        context.clip()
      }
      context.scaleBy(x: 1, y: -1)
      context.draw(image, in: frame)
      context.restoreGState()
    }
    guard let image = context.makeImage() else { throw Failure.cannotRender }
    return image
  }
  func selectionDocument(session: AnnotationSession, objectsOnly: Bool = false) -> AnnotationDocument {
    var document = session.renderingDocument
    if objectsOnly || session.selectionRegion != nil { document.imageCornerRadius = nil }
    if objectsOnly { document.background = nil; document.transparentPadding = true }
    if (objectsOnly || session.selectionRegion == nil) && session.selectedBounds != nil {
      document.layers = session.imageLayers.filter { session.selectedImageIDs.contains($0.id) }
      document.canvasSize = session.bounds.size
      document.extensionFills = []
      document.marks = document.marks.filter { mark in
        session.selectedMarkIDs.contains(mark.id) || mark.imageID.map { session.selectedImageIDs.contains($0) } == true ||
          (mark.solidRedaction == true && document.layers.contains { $0.displayBounds.intersects(mark.hitBounds) })
      }
    }
    if let region = objectsOnly ? session.selectedObjectBounds(in: document) : session.selectedBounds {
      document.crop = region.integral.intersection(session.bounds)
      document.padding = 0; document.shadow = false; document.border = false
    }
    return document
  }
  func render(session: AnnotationSession, selection: Bool = false, region: CGRect? = nil, objectsOnly: Bool = false) throws -> CGImage {
    guard !session.isRepairingImage else { throw Failure.pendingImageRepair }
    guard !session.hasPendingPrivacyRedaction else { throw Failure.pendingPrivacyReview }
    var document = selection ? selectionDocument(session: session, objectsOnly: objectsOnly) : session.renderingDocument
    var image = session.image
    if selection && (objectsOnly || session.selectionRegion == nil) && session.selectedBounds != nil {
      image = try Self.compose(layers: document.layers, images: session.sourceImages, size: session.bounds.size)
    }
    if let region {
      document.crop = region.integral.intersection(session.bounds)
      document.padding = 0; document.shadow = false; document.border = false
    }
    return try render(image: image, document: document, images: session.sourceImages)
  }
  private func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.maxY)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    context.restoreGState()
  }
  func drawBubbleText(_ mark: AnnotationMark, in context: CGContext, color: NSColor? = nil) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    let rect = mark.textContentRect
    (mark.text as NSString).draw(with: CGRect(origin: rect.origin,
      size: CGSize(width: mark.textWrapWidth ?? rect.width, height: rect.height)),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: NSFont.systemFont(ofSize: mark.fontSize, weight: .regular), .foregroundColor: color ?? mark.color.bubbleForegroundColor])
  }
  func drawTextBubble(_ mark: AnnotationMark, in context: CGContext, bodyRect: CGRect? = nil) {
    let path = bodyRect.map { mark.textBubblePath(in: $0) } ?? mark.textBubblePath
    context.saveGState()
    context.setFillColor(mark.color.nsColor.withAlphaComponent(0.7).cgColor)
    context.addPath(path); context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.setStrokeColor(mark.color.nsColor.cgColor)
    context.setLineWidth(max(1.5, (mark.fontSize * 0.08).rounded()))
    context.addPath(path); context.strokePath()
    context.restoreGState()
  }
  private func drawText(_ text: String, at point: CGPoint, font: NSFont, color: NSColor, context: CGContext) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    (text as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
    NSGraphicsContext.restoreGraphicsState()
  }
}
