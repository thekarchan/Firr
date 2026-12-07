import CoreGraphics
import Foundation
import os

/// Immutable requests and results cross one bounded CPU queue. No source images
/// or completed patches are retained globally after a job finishes.
nonisolated enum ImageRepairEngine {
  struct Request: @unchecked Sendable {
    let image: CGImage
    let region: CGRect
    let mask: CGPath
    let intensity: CGFloat
    init(image: CGImage, region: CGRect, mask: CGPath? = nil, intensity: CGFloat) {
      self.image = image
      self.region = region.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
      self.mask = mask?.copy() ?? CGPath(rect: self.region, transform: nil)
      self.intensity = intensity.isFinite ? min(40, max(2, intensity)) : 10
    }
  }
  struct Key: Hashable {
    let image: ObjectIdentifier
    let geometry: [Double]
    let intensity: Double
    init(_ request: Request) {
      image = ObjectIdentifier(request.image)
      intensity = Double(request.intensity)
      var values = [request.region.minX, request.region.minY, request.region.width, request.region.height].map(Double.init)
      request.mask.applyWithBlock { element in
        let e = element.pointee
        values.append(Double(e.type.rawValue))
        let count: Int
        switch e.type {
        case .moveToPoint, .addLineToPoint: count = 1
        case .addQuadCurveToPoint: count = 2
        case .addCurveToPoint: count = 3
        case .closeSubpath: count = 0
        @unknown default: count = 0
        }
        for i in 0..<count { values += [Double(e.points[i].x), Double(e.points[i].y)] }
      }
      geometry = values
    }
  }
  enum Failure: Error { case invalidImage, cancelled }
  /// All mutable job state is protected by a condition. Waiting exports reuse
  /// the exact job started by the canvas, rather than synthesizing a second patch.
  final class Work: @unchecked Sendable {
    private let condition = NSCondition()
    private var cancelled = false
    private var result: Result<CGImage, any Error>?
    var isFinished: Bool { condition.lock(); defer { condition.unlock() }; return result != nil }
    var isCancelled: Bool { condition.lock(); defer { condition.unlock() }; return cancelled }
    func cancel() { condition.lock(); cancelled = true; condition.unlock() }
    func check() throws { if isCancelled { throw Failure.cancelled } }
    func finish(_ result: Result<CGImage, any Error>) {
      condition.lock(); self.result = result; condition.broadcast(); condition.unlock()
    }
    func value() throws -> CGImage {
      condition.lock(); defer { condition.unlock() }
      while result == nil { condition.wait() }
      return try result!.get()
    }
  }
  private static let queue = DispatchQueue(label: "com.thekarchan.Firr.image-repair", qos: .userInitiated)
  static func schedule(_ request: Request, completion: (@Sendable (Result<CGImage, any Error>) -> Void)? = nil) -> Work {
    let work = Work()
    queue.async {
      let result = Result { try autoreleasepool { try repair(request, work: work) } }
      work.finish(result)
      completion?(result)
    }
    return work
  }
  static func patch(_ request: Request) throws -> CGImage { try schedule(request).value() }
  static func patchAsync(_ request: Request) async throws -> CGImage {
    let current = OSAllocatedUnfairLock<Work?>(uncheckedState: nil)
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        let work = schedule(request) { continuation.resume(with: $0) }
        current.withLock { $0 = work }
        if Task.isCancelled { work.cancel() }
      }
    } onCancel: { current.withLock { $0?.cancel() } }
  }

  private struct Plane {
    var a = SIMD4<Float>.zero, x = SIMD4<Float>.zero, y = SIMD4<Float>.zero
    func at(_ px: Int, _ py: Int) -> SIMD4<Float> { a + x * Float(px) + y * Float(py) }
  }
  private struct Raster {
    let width: Int, height: Int
    var pixels: [SIMD4<Float>]
    var hole: [Bool]
    func index(_ x: Int, _ y: Int) -> Int { y * width + x }
    func valid(_ x: Int, _ y: Int) -> Bool {
      x >= 0 && y >= 0 && x < width && y < height && !hole[index(x, y)]
    }
    func unmaskedPixel(_ x: Int, _ y: Int) -> SIMD4<Float>? {
      valid(x, y) ? pixels[index(x, y)] : nil
    }
  }
  private struct Shift { let dx: Int, dy: Int; let usePlane: Bool }
  private struct AxisProfile {
    let vertical: Bool
    let start: Int
    let colors: [SIMD4<Float>]
    let strokes: [Range<Int>]
    func color(at position: Int) -> SIMD4<Float> { colors[position - start] }
    func hasStroke(in range: Range<Int>) -> Bool { strokes.contains { $0.overlaps(range) } }
    func index(_ position: Int, _ line: Int, in raster: Raster) -> Int {
      vertical ? raster.index(line, position) : raster.index(position, line)
    }
  }
  private struct StructureSamples {
    let width: Int
    let height: Int
    let pixel: (Int, Int) -> SIMD4<Float>?

    func pixel(at position: Int, line: Int, vertical: Bool) -> SIMD4<Float>? {
      vertical ? pixel(line, position) : pixel(position, line)
    }
  }
  private static let structureFlank = 6

  private static func error(_ v: SIMD4<Float>) -> Float {
    max(abs(v.x), abs(v.y), abs(v.z), abs(v.w))
  }
  private static func repair(_ request: Request, work: Work) throws -> CGImage {
    try work.check()
    let region = request.region
    guard !region.isNull, region.width >= 1, region.height >= 1 else { throw Failure.invalidImage }
    let full = CGRect(x: 0, y: 0, width: request.image.width, height: request.image.height)
    let rectangularMask = request.mask.isRect(nil) && request.mask.boundingBoxOfPath.integral.intersection(full) == region
    // Keep the floating-point working set local even for a whole-page deletion.
    // Every tile excludes the complete original mask from its donor pool.
    // Wide horizontal strips (e.g. text bars, banners) or tall columns should not be
    // split into disjoint 256px chunks, which produces vertical/horizontal color seams.
    let totalArea = Int(region.width * region.height)
    let shouldTile = totalArea > 512 * 512 && min(region.width, region.height) > 128
    if shouldTile {
      // Detect continuous boundaries at the edges of the original mask, before
      // splitting it into tiles whose flanks may lie entirely inside the mask.
      let boundary = try tiledBoundaryProfile(request, rectangularMask: rectangularMask, work: work)
      guard let context = CGContext(data: nil, width: Int(region.width), height: Int(region.height), bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.invalidImage }
      context.translateBy(x: 0, y: region.height); context.scaleBy(x: 1, y: -1)
      context.setBlendMode(.copy)
      for y in stride(from: Int(region.minY), to: Int(region.maxY), by: 256) {
        for x in stride(from: Int(region.minX), to: Int(region.maxX), by: 256) {
          try work.check()
          let part = CGRect(x: x, y: y, width: min(256, Int(region.maxX) - x), height: min(256, Int(region.maxY) - y))
          let patch: CGImage
          if let boundary {
            guard let source = request.image.cropping(to: part) else { throw Failure.invalidImage }
            let raster = try rasterize(source, mask: request.mask, origin: part.origin)
            let columns = 0..<raster.width, rows = 0..<raster.height
            let output = try projectProfile(raster, profile: boundary, along: boundary.vertical ? rows : columns,
                                            across: boundary.vertical ? columns : rows,
                                            lineOffset: boundary.vertical ? x : y, work: work)
            patch = try makePatch(output, raster: raster, columns: columns, rows: rows)
          } else {
            patch = try repair(.init(image: request.image, region: part, mask: request.mask, intensity: request.intensity), work: work)
          }
          let local = part.offsetBy(dx: -region.minX, dy: -region.minY)
          context.saveGState()
          context.translateBy(x: local.minX, y: local.maxY); context.scaleBy(x: 1, y: -1)
          context.draw(patch, in: CGRect(origin: .zero, size: local.size))
          context.restoreGState()
        }
      }
      guard let result = context.makeImage() else { throw Failure.invalidImage }
      return result
    }
    let contextBounds = region.insetBy(dx: -256, dy: -256).intersection(full).integral
    guard let source = request.image.cropping(to: contextBounds) else { throw Failure.invalidImage }
    var raster = try rasterize(source, mask: request.mask, origin: contextBounds.origin)
    let ox = Int(region.minX - contextBounds.minX), oy = Int(region.minY - contextBounds.minY)
    let rw = Int(region.width), rh = Int(region.height)
    let columns = ox..<(ox + rw), rows = oy..<(oy + rh)
    if let output = try reconstructAlignedStructure(raster, columns: columns, rows: rows, work: work) {
      return try makePatch(output, raster: raster, columns: columns, rows: rows)
    }
    if rectangularMask {
      let samples = StructureSamples(width: raster.width, height: raster.height, pixel: raster.unmaskedPixel)
      if let profile = try separatorProfile(samples, columns: columns, rows: rows, work: work) {
        let output = try projectProfile(raster, profile: profile, along: profile.vertical ? rows : columns,
                                        across: profile.vertical ? columns : rows, work: work)
        return try makePatch(output, raster: raster, columns: columns, rows: rows)
      }
    }
    let samples = sampleIndices(raster, ox: ox, oy: oy, rw: rw, rh: rh)
    let (plane, planeCandidate) = fitPlane(raster, samples: samples)
    let structuralSamples = planeCandidate ? structuralIndices(raster, plane: plane, samples: samples) : []
    let periodicSamples = structuralSamples + samplePeriodicIndices(raster)
    let shifts = !planeCandidate || !structuralSamples.isEmpty
      ? try periodicShifts(raster, samples: periodicSamples, plane: plane, work: work) : []
    let isPlane = planeCandidate && shifts.isEmpty
    var output = raster.pixels
    if isPlane {
      for y in oy..<(oy + rh) {
        try work.check()
        for x in ox..<(ox + rw) where raster.hole[raster.index(x, y)] { output[raster.index(x, y)] = plane.at(x, y) }
      }
    } else {
      output = interpolate(raster, plane: plane)
      if !shifts.isEmpty {
        var unfilled = raster.hole
        for y in oy..<(oy + rh) {
          try work.check()
          for x in ox..<(ox + rw) where raster.hole[raster.index(x, y)] {
            var best: (distance: Int, x: Int, y: Int, usePlane: Bool)?
            for shift in shifts {
              let dx = shift.dx, dy = shift.dy
              let limit = max(raster.width, raster.height) / max(1, max(abs(dx), abs(dy))) + 1
              for sign in [-1, 1] {
                for step in 1...limit {
                  let px = x + dx * step * sign, py = y + dy * step * sign
                  if px < 0 || py < 0 || px >= raster.width || py >= raster.height { break }
                  if raster.valid(px, py) {
                    let distance = (px - x) * (px - x) + (py - y) * (py - y)
                    if best == nil || distance < best!.distance { best = (distance, px, py, shift.usePlane) }
                    break
                  }
                }
              }
            }
            if let best {
              let correction = best.usePlane ? plane.at(x, y) - plane.at(best.x, best.y) : .zero
              output[raster.index(x, y)] = raster.pixels[raster.index(best.x, best.y)] + correction
              unfilled[raster.index(x, y)] = false
            }
          }
        }
        if unfilled.contains(true) {
          // A partial lattice can run out of clean samples at an image edge.
          raster.hole = unfilled
          raster.pixels = output
          output = try synthesize(raster, initialized: output, work: work)
        }
      } else { output = try synthesize(raster, initialized: output, work: work) }
    }
    try work.check()
    return try makePatch(output, raster: raster, columns: columns, rows: rows,
                         plane: isPlane ? nil : plane, blendWidth: max(1, min(3, Int(request.intensity / 14))))
  }

  private static func tiledBoundaryProfile(_ request: Request, rectangularMask: Bool, work: Work) throws -> AxisProfile? {
    let region = request.region
    let full = CGRect(x: 0, y: 0, width: request.image.width, height: request.image.height)
    let flank = CGFloat(structureFlank)
    let outer = region.insetBy(dx: -flank, dy: -flank)
    // The flanks and the two faces fit in narrow strips at either orientation.
    // Only the output tiles need any pixels from the interior.
    let strips: [(bounds: CGRect, raster: Raster)] = try [
      CGRect(x: outer.minX, y: outer.minY, width: flank, height: outer.height),
      CGRect(x: region.maxX, y: outer.minY, width: flank, height: outer.height),
      CGRect(x: region.minX, y: outer.minY, width: region.width, height: flank),
      CGRect(x: region.minX, y: region.maxY, width: region.width, height: flank)
    ].compactMap { strip in
      try work.check()
      let bounds = strip.intersection(full)
      guard !bounds.isEmpty else { return nil }
      guard let image = request.image.cropping(to: bounds) else { throw Failure.invalidImage }
      return (bounds, try rasterize(image, mask: request.mask, origin: bounds.origin))
    }
    let samples = StructureSamples(width: request.image.width, height: request.image.height) { x, y in
      strips.lazy.compactMap { strip in
        strip.raster.unmaskedPixel(x - Int(strip.bounds.minX), y - Int(strip.bounds.minY))
      }.first
    }
    let columns = Int(region.minX)..<Int(region.maxX), rows = Int(region.minY)..<Int(region.maxY)
    for vertical in [false, true] {
      let along = vertical ? rows : columns, across = vertical ? columns : rows
      if let profile = try axisProfile(samples, along: along, across: across, vertical: vertical, allowOutliers: true, work: work),
         supportsIsolatedBoundary(samples, profile: profile, along: along, across: across) {
        return profile
      }
    }
    return rectangularMask ? try separatorProfile(samples, columns: columns, rows: rows, work: work) : nil
  }

  private static func makePatch(_ output: [SIMD4<Float>], raster: Raster, columns: Range<Int>, rows: Range<Int>,
                                plane: Plane? = nil, blendWidth: Int = 1) throws -> CGImage {
    let rw = columns.count, rh = rows.count
    guard let context = CGContext(data: nil, width: rw, height: rh, bitsPerComponent: 8, bytesPerRow: rw * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
      let data = context.data else { throw Failure.invalidImage }
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    for (y, py) in rows.enumerated() {
      for (x, px) in columns.enumerated() {
        let i = raster.index(px, py)
        var value = output[i]
        // Blend only similar predictions, inside the hole. Averaging across
        // contrasting stripe phases would destroy the very structure we repair.
        if let plane, raster.hole[i] {
          let base = plane.at(px, py)
          if error(value - base) <= 3,
             (1...blendWidth).contains(where: { d in raster.valid(px - d, py) || raster.valid(px + d, py) || raster.valid(px, py - d) || raster.valid(px, py + d) }) {
            value = value * 0.9 + base * 0.1
          }
        }
        let alpha = max(0, min(255, value.w))
        for c in 0..<4 { bytes[(y * rw + x) * 4 + c] = UInt8(max(0, min(c == 3 ? 255 : alpha, value[c])).rounded()) }
      }
    }
    guard let image = context.makeImage() else { throw Failure.invalidImage }
    return image
  }

  /// Clean matching flanks can establish the color of a table row or panel
  /// border even when neither the border nor its fill repeats periodically.
  private static func axisProfile(_ samples: StructureSamples, along: Range<Int>, across: Range<Int>,
                                  vertical: Bool, allowOutliers: Bool = false, work: Work) throws -> AxisProfile? {
    let alongLimit = vertical ? samples.height : samples.width
    let acrossLimit = vertical ? samples.width : samples.height
    let flank = structureFlank
    guard along.lowerBound >= flank, along.upperBound + flank <= alongLimit else { return nil }
    let start = max(0, across.lowerBound - 2), end = min(acrossLimit, across.upperBound + 2)
    let left = (along.lowerBound - flank)..<along.lowerBound
    let right = along.upperBound..<(along.upperBound + flank)
    var colors: [SIMD4<Float>] = []
    for line in start..<end {
      if line.isMultiple(of: 64) { try work.check() }
      func pixel(_ position: Int) -> SIMD4<Float>? {
        samples.pixel(at: position, line: line, vertical: vertical)
      }
      func matches(_ sample: SIMD4<Float>?, color: SIMD4<Float>) -> Bool {
        sample.map { error($0 - color) <= 2 } ?? false
      }
      let leading = left.map(pixel), trailing = right.map(pixel)
      if let firstColor = leading[0], leading.allSatisfy({ matches($0, color: firstColor) }),
         trailing.allSatisfy({ matches($0, color: firstColor) }) {
        colors.append(firstColor)
        continue
      }
      guard allowOutliers else { return nil }
      var best: (color: SIMD4<Float>, support: Int)?
      for case let color? in leading {
        let leftSupport = leading.count(where: { matches($0, color: color) })
        guard leftSupport >= 4 else { continue }
        let rightSupport = trailing.count(where: { matches($0, color: color) })
        let support = leftSupport + rightSupport
        if rightSupport >= 4, support > (best?.support ?? 0) {
          best = (color, support)
        }
      }
      guard let best else { return nil }
      colors.append(best.color)
    }
    var strokes: [Range<Int>] = []
    var index = 1
    while index < colors.count - 1 {
      let color = colors[index]
      var end = index + 1
      while end < colors.count && error(colors[end] - color) <= 2 { end += 1 }
      if end < colors.count, end - index <= 4, color.w >= 250,
         error(color - colors[index - 1]) >= 8, error(color - colors[end]) >= 8,
         error(colors[index - 1] - colors[end]) <= 8 {
        strokes.append((start + index)..<(start + end))
      }
      index = end
    }
    return AxisProfile(vertical: vertical, start: start, colors: colors, strokes: strokes)
  }

  private static func reconstructAlignedStructure(_ raster: Raster, columns: Range<Int>, rows: Range<Int>,
                                                  work: Work) throws -> [SIMD4<Float>]? {
    let samples = StructureSamples(width: raster.width, height: raster.height, pixel: raster.unmaskedPixel)
    let horizontal = try axisProfile(samples, along: columns, across: rows, vertical: false, work: work)
      .flatMap { $0.hasStroke(in: rows) ? $0 : nil }
    let vertical = try axisProfile(samples, along: rows, across: columns, vertical: true, work: work)
      .flatMap { $0.hasStroke(in: columns) ? $0 : nil }
    if let primary = horizontal ?? vertical,
       let output = try projectStructure(raster, primary: primary, crossing: horizontal == nil ? nil : vertical,
                                         columns: columns, rows: rows, work: work) {
      return output
    }
    // A nearby divider or glyph can interrupt either flank of a shaded band.
    // Keep this retry separate from the strict crossing-grid path.
    var profiles: [AxisProfile] = []
    for vertical in [false, true] {
      let along = vertical ? rows : columns, across = vertical ? columns : rows
      guard let profile = try axisProfile(samples, along: along, across: across, vertical: vertical,
                                          allowOutliers: true, work: work) else { continue }
      if profile.hasStroke(in: across),
         let output = try projectStructure(raster, primary: profile, crossing: nil, columns: columns, rows: rows,
                                           requireShadedBand: true, work: work) {
        return output
      }
      profiles.append(profile)
    }
    for profile in profiles {
      let along = profile.vertical ? rows : columns, across = profile.vertical ? columns : rows
      if supportsIsolatedBoundary(samples, profile: profile, along: along, across: across) {
        return try projectProfile(raster, profile: profile, along: along, across: across, work: work)
      }
    }
    return nil
  }

  /// Two flat surfaces may meet directly or share a thin separator. Verify
  /// both faces across the selection so an orthogonal grid cannot be flattened.
  private static func supportsIsolatedBoundary(_ samples: StructureSamples, profile: AxisProfile,
                                                along: Range<Int>, across: Range<Int>) -> Bool {
    let acrossLimit = profile.vertical ? samples.width : samples.height
    guard across.lowerBound >= 2, across.upperBound + 2 <= acrossLimit,
          let first = profile.colors.first, let last = profile.colors.last,
          first.w >= 250, last.w >= 250 else { return false }
    let leadingCount = profile.colors.prefix { error($0 - first) <= 2 }.count
    let trailingCount = profile.colors.reversed().prefix { error($0 - last) <= 2 }.count
    let strokeWidth = profile.colors.count - leadingCount - trailingCount
    let boundary = profile.start + leadingCount
    guard leadingCount >= 4, trailingCount >= 4, (0...4).contains(strokeWidth),
          boundary > across.lowerBound, boundary + strokeWidth < across.upperBound else { return false }
    if strokeWidth == 0 {
      guard error(first - last) >= 8 else { return false }
    } else {
      let stroke = profile.color(at: boundary)
      guard stroke.w >= 250, error(stroke - first) >= 8, error(stroke - last) >= 8,
            (boundary..<(boundary + strokeWidth)).allSatisfy({
              error(profile.color(at: $0) - stroke) <= 2
            }) else { return false }
    }
    let outside = [across.lowerBound - 2, across.lowerBound - 1, across.upperBound, across.upperBound + 1]
    return outside.allSatisfy { line in
      let color = profile.color(at: line)
      return along.allSatisfy { position in
        guard let pixel = samples.pixel(at: position, line: line, vertical: profile.vertical) else { return false }
        return error(pixel - color) <= 2
      }
    }
  }

  private static func separatorProfile(_ samples: StructureSamples, columns: Range<Int>, rows: Range<Int>,
                                       work: Work) throws -> AxisProfile? {
    var result: AxisProfile?
    for vertical in [false, true] {
      let along = vertical ? rows : columns, across = vertical ? columns : rows
      guard let profile = try separatorProfile(samples, along: along, across: across, vertical: vertical, work: work) else {
        continue
      }
      guard result == nil else { return nil }
      result = profile
    }
    return result
  }

  /// The two ends vote independently at each source coordinate. A cropped
  /// flank can still confirm a separator, and unrelated glyphs can leave gaps
  /// in the evidence for the flat surfaces.
  private static func separatorProfile(_ samples: StructureSamples, along: Range<Int>, across: Range<Int>,
                                       vertical: Bool, work: Work) throws -> AxisProfile? {
    let alongLimit = vertical ? samples.height : samples.width
    let acrossLimit = vertical ? samples.width : samples.height
    let leading = max(0, along.lowerBound - structureFlank)..<along.lowerBound
    let trailing = along.upperBound..<min(alongLimit, along.upperBound + structureFlank)
    guard leading.count >= 2, trailing.count >= 2 else { return nil }
    let start = max(0, across.lowerBound - structureFlank)
    let end = min(acrossLimit, across.upperBound + structureFlank)
    var leadingColors: [SIMD4<Float>?] = []
    var trailingColors: [SIMD4<Float>?] = []
    var agreed: [SIMD4<Float>?] = []
    for line in start..<end {
      if line.isMultiple(of: 64) { try work.check() }
      let first = structureConsensus(in: leading) { samples.pixel(at: $0, line: line, vertical: vertical) }
      let last = structureConsensus(in: trailing) { samples.pixel(at: $0, line: line, vertical: vertical) }
      leadingColors.append(first)
      trailingColors.append(last)
      if let first, let last, error(first - last) <= 2 {
        agreed.append(first)
      } else {
        agreed.append(nil)
      }
    }
    guard agreed.count >= 5 else { return nil }
    var separator: (stroke: Range<Int>, color: SIMD4<Float>, firstFace: SIMD4<Float>, lastFace: SIMD4<Float>)?
    var index = 2
    while index < agreed.count - 2 {
      if index.isMultiple(of: 64) { try work.check() }
      defer { index += 1 }
      guard let stroke = agreed[index], let firstFace = agreed[index - 1], let outerFirst = agreed[index - 2],
            stroke.w >= 250, firstFace.w >= 250, error(stroke - firstFace) >= 8,
            error(firstFace - outerFirst) <= 2 else { continue }
      var upper = index + 1
      while upper < agreed.count, let color = agreed[upper], error(color - stroke) <= 2 { upper += 1 }
      guard upper - index <= 4, upper + 1 < agreed.count,
            let lastFace = agreed[upper], let outerLast = agreed[upper + 1], lastFace.w >= 250,
            error(stroke - lastFace) >= 8, error(lastFace - outerLast) <= 2,
            ((start + index)..<(start + upper)).overlaps(across) else { continue }
      guard separator == nil else { return nil }
      separator = (index..<upper, stroke, firstFace, lastFace)
    }
    guard let separator else { return nil }
    func supportsFace(_ face: Range<Int>, color: SIMD4<Float>) -> Bool {
      let selected = face.clamped(to: (across.lowerBound - start)..<(across.upperBound - start))
      guard selected.allSatisfy({ agreed[$0].map { error($0 - color) <= 2 } ?? true }) else { return false }
      return [leadingColors, trailingColors].allSatisfy { flank in
        face.count(where: { flank[$0].map { error($0 - color) <= 2 } ?? false }) >= structureSupport(face.count)
      }
    }
    guard supportsFace(0..<separator.stroke.lowerBound, color: separator.firstFace),
          supportsFace(separator.stroke.upperBound..<agreed.count, color: separator.lastFace),
          try separatorFacesContinue(samples, along: along, across: across, acrossLimit: acrossLimit,
                                     vertical: vertical, first: separator.firstFace, last: separator.lastFace,
                                     work: work) else { return nil }
    let colors = across.map { line in
      let index = line - start
      if index < separator.stroke.lowerBound { return separator.firstFace }
      return index < separator.stroke.upperBound ? separator.color : separator.lastFace
    }
    let stroke = (start + separator.stroke.lowerBound)..<(start + separator.stroke.upperBound)
    return AxisProfile(vertical: vertical, start: across.lowerBound, colors: colors, strokes: [stroke])
  }

  private static func structureSupport(_ count: Int) -> Int {
    (count * 2 + 2) / 3
  }

  private static func structureConsensus(in band: Range<Int>, pixel: (Int) -> SIMD4<Float>?) -> SIMD4<Float>? {
    let colors = band.compactMap(pixel)
    return colors.first { color in
      colors.count(where: { error($0 - color) <= 2 }) >= structureSupport(band.count)
    }
  }

  /// An interruption at the same coordinate on both outside faces is
  /// evidence of a crossing line.
  private static func separatorFacesContinue(_ samples: StructureSamples, along: Range<Int>, across: Range<Int>,
                                             acrossLimit: Int, vertical: Bool, first: SIMD4<Float>, last: SIMD4<Float>,
                                             work: Work) throws -> Bool {
    let leading = max(0, across.lowerBound - structureFlank)..<across.lowerBound
    let trailing = across.upperBound..<min(acrossLimit, across.upperBound + structureFlank)
    guard leading.count >= 2, trailing.count >= 2 else { return false }
    var firstMatches = 0, lastMatches = 0
    for position in along {
      if position.isMultiple(of: 64) { try work.check() }
      let firstSample = structureConsensus(in: leading) { samples.pixel(at: position, line: $0, vertical: vertical) }
      let lastSample = structureConsensus(in: trailing) { samples.pixel(at: position, line: $0, vertical: vertical) }
      if let firstSample, let lastSample,
         error(firstSample - first) > 2, error(lastSample - last) > 2 { return false }
      if let firstSample, error(firstSample - first) <= 2 { firstMatches += 1 }
      if let lastSample, error(lastSample - last) <= 2 { lastMatches += 1 }
    }
    let support = structureSupport(along.count)
    return firstMatches >= support && lastMatches >= support
  }

  private static func projectProfile(_ raster: Raster, profile: AxisProfile, along: Range<Int>,
                                     across: Range<Int>, lineOffset: Int = 0, work: Work) throws -> [SIMD4<Float>] {
    var output = raster.pixels
    for line in across {
      try work.check()
      let color = profile.color(at: line + lineOffset)
      for position in along {
        let index = profile.index(position, line, in: raster)
        if raster.hole[index] { output[index] = color }
      }
    }
    return output
  }

  private static func projectStructure(_ raster: Raster, primary: AxisProfile, crossing: AxisProfile?,
                                       columns: Range<Int>, rows: Range<Int>, requireShadedBand: Bool = false,
                                       work: Work) throws -> [SIMD4<Float>]? {
    let crosses = crossing != nil
    // A single projection can hide the other axis of a regular grid. Require
    // an enclosed band or evidence of strokes in both directions.
    guard crosses || primary.strokes.count == 2 else { return nil }
    let along = primary.vertical ? rows : columns
    let across = primary.vertical ? columns : rows
    var output = try projectProfile(raster, profile: primary, along: along, across: across, work: work)
    if let crossing {
      for y in rows where !primary.strokes.contains(where: { $0.contains(y) }) {
        try work.check()
        for stroke in crossing.strokes {
          for x in stroke.clamped(to: columns) {
            let index = raster.index(x, y)
            if raster.hole[index] { output[index] = crossing.color(at: x) }
          }
        }
      }
    }
    var hasEnclosedBand = false
    for (first, second) in zip(primary.strokes, primary.strokes.dropFirst()) {
      try work.check()
      let band = first.upperBound..<second.lowerBound
      guard band.count >= 12, band.overlaps(across) else { continue }
      let background = primary.color(at: band.lowerBound)
      guard band.allSatisfy({ error(primary.color(at: $0) - background) <= 2 }) else { continue }
      let shadedBand = error(primary.color(at: first.lowerBound - 1) - background) > 2 &&
        error(primary.color(at: second.upperBound) - background) > 2
      guard !requireShadedBand || shadedBand else { continue }
      let restoredDivider = restoreBoundedDividers(raster, profile: primary, band: band, along: along, across: across,
                                                   background: background, output: &output)
      hasEnclosedBand = hasEnclosedBand || shadedBand || restoredDivider
    }
    return crosses || hasEnclosedBand ? output : nil
  }

  /// A header divider can lie entirely in the selection. Match its geometry
  /// against two unmasked dividers and draw with the unmasked stroke color.
  private static func restoreBoundedDividers(_ raster: Raster, profile: AxisProfile, band: Range<Int>,
                                            along: Range<Int>, across: Range<Int>, background: SIMD4<Float>,
                                            output: inout [SIMD4<Float>]) -> Bool {
    let limit = profile.vertical ? raster.height : raster.width
    func column(_ position: Int, matches color: SIMD4<Float>, unmasked: Bool) -> Bool {
      band.allSatisfy {
        let index = profile.index(position, $0, in: raster)
        return (!unmasked || !raster.hole[index]) && error(raster.pixels[index] - color) <= 2
      }
    }

    var donors: [(width: Int, color: SIMD4<Float>)] = []
    var template: (width: Int, color: SIMD4<Float>)?
    for position in 1..<(limit - 1) where !along.contains(position) {
      let color = raster.pixels[profile.index(position, band.lowerBound, in: raster)]
      guard error(color - background) >= 8, abs(color.w - background.w) <= 2,
            column(position - 1, matches: background, unmasked: true) else { continue }
      var width = 0
      while width < 4, position + width < limit - 1,
            column(position + width, matches: color, unmasked: true) { width += 1 }
      guard width > 0, column(position + width, matches: background, unmasked: true) else { continue }
      if donors.contains(where: { $0.width == width && error($0.color - color) <= 2 }) {
        template = (width, color)
        break
      }
      donors.append((width, color))
    }
    guard let template, along.count >= template.width else { return false }
    var restored = false
    for position in along.lowerBound...(along.upperBound - template.width) {
      let stroke = position..<(position + template.width)
      guard column(position - 1, matches: background, unmasked: false),
            column(stroke.upperBound, matches: background, unmasked: false),
            stroke.allSatisfy({ column($0, matches: template.color, unmasked: false) }) else { continue }
      for line in band.clamped(to: across) {
        for step in stroke {
          let index = profile.index(step, line, in: raster)
          if raster.hole[index] {
            output[index] = template.color
            restored = true
          }
        }
      }
    }
    return restored
  }

  private static func rasterize(_ image: CGImage, mask: CGPath, origin: CGPoint) throws -> Raster {
    let w = image.width, h = image.height
    guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
      let data = context.data,
      let maskContext = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
      let maskData = maskContext.data else { throw Failure.invalidImage }
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    maskContext.translateBy(x: -origin.x, y: CGFloat(h) + origin.y); maskContext.scaleBy(x: 1, y: -1)
    maskContext.setShouldAntialias(false); maskContext.setFillColor(gray: 1, alpha: 1)
    maskContext.addPath(mask); maskContext.fillPath()
    let bytes = data.assumingMemoryBound(to: UInt8.self), masks = maskData.assumingMemoryBound(to: UInt8.self)
    var pixels = [SIMD4<Float>](); pixels.reserveCapacity(w * h)
    var hole = [Bool](); hole.reserveCapacity(w * h)
    for i in 0..<(w * h) {
      pixels.append(SIMD4(Float(bytes[i * 4]), Float(bytes[i * 4 + 1]), Float(bytes[i * 4 + 2]), Float(bytes[i * 4 + 3])))
      hole.append(masks[i] > 127)
    }
    return Raster(width: w, height: h, pixels: pixels, hole: hole)
  }
  private static func sampleIndices(_ raster: Raster, ox: Int, oy: Int, rw: Int, rh: Int) -> [Int] {
    let maxBand = max(16, min(64, max(rw, rh)))
    let reqX = min(rw, 16), reqY = min(rh, 16)
    let targetSamples = min(256, max(32, (rw + rh) * 2))
    var perimeter: [Int] = []
    for band in [2, 4, 8, 16, 32, maxBand] {
      let minX = max(0, ox - band), maxX = min(raster.width - 1, ox + rw + band - 1)
      let minY = max(0, oy - band), maxY = min(raster.height - 1, oy + rh + band - 1)
      perimeter.removeAll(keepingCapacity: true)
      var minFoundX = Int.max, maxFoundX = Int.min
      var minFoundY = Int.max, maxFoundY = Int.min
      for y in minY...maxY {
        for x in minX...maxX {
          let i = raster.index(x, y)
          if !raster.hole[i] {
            perimeter.append(i)
            if x < minFoundX { minFoundX = x }
            if x > maxFoundX { maxFoundX = x }
            if y < minFoundY { minFoundY = y }
            if y > maxFoundY { maxFoundY = y }
          }
        }
      }
      if perimeter.count >= targetSamples, (maxFoundX - minFoundX) >= reqX, (maxFoundY - minFoundY) >= reqY {
        break
      }
    }
    if perimeter.count < 64 {
      for i in raster.pixels.indices where !raster.hole[i] {
        perimeter.append(i)
      }
    }
    guard perimeter.count > 512 else { return perimeter }
    var result: [Int] = []
    result.reserveCapacity(512)
    let step = Double(perimeter.count) / 512.0
    for s in 0..<512 {
      result.append(perimeter[Int(Double(s) * step)])
    }
    return result
  }
  private static func fitPlane(_ raster: Raster, samples: [Int]) -> (plane: Plane, isPlane: Bool) {
    guard !samples.isEmpty else {
      var total = SIMD4<Float>.zero, count: Float = 0
      for i in raster.pixels.indices where i < raster.width || i >= raster.pixels.count - raster.width || i % raster.width == 0 || i % raster.width == raster.width - 1 {
        total += raster.pixels[i]; count += 1
      }
      return (Plane(a: total / max(1, count)), false)
    }

    func olsPlane(_ indices: [Int]) -> Plane {
      guard indices.count >= 3 else {
        let total = indices.reduce(SIMD4<Float>.zero) { $0 + raster.pixels[$1] }
        return Plane(a: total / Float(max(1, indices.count)))
      }
      var n: Float = 0, sx: Float = 0, sy: Float = 0, xx: Float = 0, xy: Float = 0, yy: Float = 0
      var v = SIMD4<Float>.zero, vx = v, vy = v
      let invW = 1.0 / Float(raster.width), invH = 1.0 / Float(raster.height)
      for i in indices {
        let x = Float(i % raster.width) * invW, y = Float(i / raster.width) * invH
        n += 1; sx += x; sy += y; xx += x * x; xy += x * y; yy += y * y
        let pix = raster.pixels[i]
        v += pix; vx += pix * x; vy += pix * y
      }
      let a = xx - sx * sx / n, b = xy - sx * sy / n, c = yy - sy * sy / n
      let d = a * c - b * b
      guard abs(d) > 0.00001 else { return Plane(a: v / n) }
      let dx = ((vx - v * (sx / n)) * c - (vy - v * (sy / n)) * b) / d
      let dy = ((vy - v * (sy / n)) * a - (vx - v * (sx / n)) * b) / d
      return Plane(a: (v - dx * sx - dy * sy) / n, x: dx * invW, y: dy * invH)
    }

    func countInliers(_ p: Plane) -> (count: Int, inliers: [Int]) {
      var inliers: [Int] = []
      inliers.reserveCapacity(samples.count)
      for i in samples {
        let x = i % raster.width, y = i / raster.width
        if error(raster.pixels[i] - p.at(x, y)) <= 3.0 {
          inliers.append(i)
        }
      }
      return (inliers.count, inliers)
    }

    let baseline = olsPlane(samples)
    var bestInliers = countInliers(baseline).inliers

    let strideStep = max(1, samples.count / 16)
    for k in stride(from: 0, to: samples.count, by: strideStep) {
      let candidate = Plane(a: raster.pixels[samples[k]])
      let (c, ins) = countInliers(candidate)
      if c > bestInliers.count {
        bestInliers = ins
      }
    }

    var seed: UInt64 = 0x51A7C0DE
    let sampleCount = samples.count
    if sampleCount >= 3 {
      let invW = 1.0 / Float(raster.width), invH = 1.0 / Float(raster.height)
      for _ in 0..<48 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let i1 = samples[Int((seed >> 16) % UInt64(sampleCount))]
        let i2 = samples[Int((seed >> 32) % UInt64(sampleCount))]
        let i3 = samples[Int((seed >> 48) % UInt64(sampleCount))]
        guard i1 != i2, i2 != i3, i1 != i3 else { continue }
        let x1 = Float(i1 % raster.width) * invW, y1 = Float(i1 / raster.width) * invH
        let x2 = Float(i2 % raster.width) * invW, y2 = Float(i2 / raster.width) * invH
        let x3 = Float(i3 % raster.width) * invW, y3 = Float(i3 / raster.width) * invH
        let d = (x2 - x1) * (y3 - y1) - (x3 - x1) * (y2 - y1)
        guard abs(d) > 0.0001 else { continue }
        let v1 = raster.pixels[i1], v2 = raster.pixels[i2], v3 = raster.pixels[i3]
        let dx = ((v2 - v1) * (y3 - y1) - (v3 - v1) * (y2 - y1)) / d
        let dy = ((v3 - v1) * (x2 - x1) - (v2 - v1) * (x3 - x1)) / d
        let a = v1 - dx * x1 - dy * y1
        let candidate = Plane(a: a, x: dx * invW, y: dy * invH)
        let (c, ins) = countInliers(candidate)
        if c > bestInliers.count {
          bestInliers = ins
        }
      }
    }

    let inlierThreshold = max(16, Int(Float(sampleCount) * 0.65))
    if bestInliers.count >= inlierThreshold {
      let refitted = olsPlane(bestInliers)
      var errors: [Float] = []
      errors.reserveCapacity(bestInliers.count)
      for i in bestInliers {
        errors.append(error(raster.pixels[i] - refitted.at(i % raster.width, i / raster.width)))
      }
      errors.sort()
      let meanErr = errors.reduce(0, +) / Float(errors.count)
      let p95Err = errors[Int(Float(errors.count - 1) * 0.95)]
      if meanErr <= 1.5 && p95Err <= 3.0 {
        return (refitted, true)
      }
    }

    let fallback = bestInliers.count >= 16 ? olsPlane(bestInliers) : baseline
    return (fallback, false)
  }

  private static func samplePeriodicIndices(_ raster: Raster) -> [Int] {
    var result = [Int](), seed: UInt64 = 0x51A7
    for _ in 0..<8192 {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      let i = Int((seed >> 32) % UInt64(raster.pixels.count))
      if !raster.hole[i] { result.append(i) }
      if result.count == 512 { break }
    }
    return result
  }

  /// Sparse grid lines are a structural signal even when they occupy less than
  /// one percent of the neighborhood. Include them explicitly instead of letting
  /// robust plane fitting discard them as foreground outliers.
  private static func structuralIndices(_ raster: Raster, plane: Plane, samples: [Int]) -> [Int] {
    var result = [Int]()
    for i in samples {
      guard error(raster.pixels[i] - plane.at(i % raster.width, i / raster.width)) > 3 else { continue }
      result.append(i)
      if result.count == 128 { break }
    }
    return result
  }

  private static func periodicShifts(_ raster: Raster, samples: [Int], plane: Plane, work: Work) throws -> [Shift] {
    guard samples.count >= 32 else { return [] }
    let w = raster.width, h = raster.height
    var sampleX = [Int](); sampleX.reserveCapacity(samples.count)
    var sampleY = [Int](); sampleY.reserveCapacity(samples.count)
    var sampleP = [SIMD4<Float>](); sampleP.reserveCapacity(samples.count)
    for i in samples {
      sampleX.append(i % w)
      sampleY.append(i / w)
      sampleP.append(raster.pixels[i])
    }
    let sampleCount = samples.count
    var result = [Shift]()
    // Short displacements first preserve the fundamental phase, not an average
    // of neighboring periods. Two-dimensional offsets cover oblique stripes.
    try raster.pixels.withUnsafeBufferPointer { pixBuf in
      try raster.hole.withUnsafeBufferPointer { holeBuf in
        try sampleX.withUnsafeBufferPointer { sxBuf in
          try sampleY.withUnsafeBufferPointer { syBuf in
            try sampleP.withUnsafeBufferPointer { spBuf in
              for radius in 2...128 {
                try work.check()
                for dx in 0...radius {
                  let dyA = -radius + dx
                  let dyB = radius - dx
                  let dyCount = (dyA == dyB) ? 1 : 2
                  for dyIdx in 0..<dyCount {
                    let dy = dyIdx == 0 ? dyA : dyB
                    guard dx > 0 || dy > 0 else { continue }
                    let planeDelta = plane.x * Float(dx) + plane.y * Float(dy)
                    var sum: Float = 0, rawSum: Float = 0, count: Float = 0, bad = 0, rawBad = 0
                    for s in 0..<sampleCount {
                      let px = sxBuf[s] + dx, py = syBuf[s] + dy
                      guard px >= 0, py >= 0, px < w, py < h else { continue }
                      let pi = py * w + px
                      guard !holeBuf[pi] else { continue }
                      let raw = spBuf[s] - pixBuf[pi]
                      let delta = raw + planeDelta
                      let e = error(delta)
                      let re = error(raw)
                      sum += e; rawSum += re; count += 1
                      if e > 3 { bad += 1 }
                      if re > 3 { rawBad += 1 }
                      if (bad > 0 && rawBad > 0) || (count >= 8 && min(sum, rawSum) > 0.5 * count) { break }
                      if count == 384 { break }
                    }
                    if count >= 96, (sum <= 0.5 * count && bad == 0) || (rawSum <= 0.5 * count && rawBad == 0) {
                      if !result.contains(where: { $0.dx == dx && $0.dy == dy }) {
                        result.append(Shift(dx: dx, dy: dy, usePlane: rawBad != 0 || sum < rawSum))
                      }
                      if result.count == 12 { return }
                    }
                  }
                }
                if radius >= 32, result.count >= 4 { break }
              }
            }
          }
        }
      }
    }
    return result
  }

  private static func interpolate(_ raster: Raster, plane: Plane) -> [SIMD4<Float>] {
    let w = raster.width, h = raster.height
    var result = raster.pixels
    var sum = [SIMD4<Float>](repeating: .zero, count: w * h), weight = [Float](repeating: 0, count: w * h)
    raster.pixels.withUnsafeBufferPointer { pixBuf in
      raster.hole.withUnsafeBufferPointer { holeBuf in
        sum.withUnsafeMutableBufferPointer { sumBuf in
          weight.withUnsafeMutableBufferPointer { weightBuf in
            for vertical in [false, true] {
              let planeStep = vertical ? plane.y : plane.x
              let lines = vertical ? w : h, length = vertical ? h : w
              for reverse in [false, true] {
                for line in 0..<lines {
                  var nearestIndex = -1
                  var nearestPos = 0
                  for step in 0..<length {
                    let p = reverse ? length - step - 1 : step
                    let i = vertical ? (p * w + line) : (line * w + p)
                    if !holeBuf[i] {
                      nearestIndex = i
                      nearestPos = p
                    } else if nearestIndex >= 0 {
                      let delta = Float(p - nearestPos)
                      let factor = 1.0 / (delta * delta)
                      sumBuf[i] += (pixBuf[nearestIndex] + planeStep * delta) * factor
                      weightBuf[i] += factor
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    for i in result.indices where raster.hole[i] { result[i] = weight[i] > 0 ? sum[i] / weight[i] : plane.at(i % w, i / w) }
    return result
  }

  /// Masked, deterministic PatchMatch on 7x7 patches. A four-pixel target grid
  /// bounds work; the finest reconstruction copies texture rather than averaging
  /// it away. Coarse levels initialize the finer nearest-neighbor field.
  private static func synthesize(_ raster: Raster, initialized: [SIMD4<Float>], work: Work) throws -> [SIMD4<Float>] {
    var levels = [(raster, initialized)]
    while levels.count < 3, let last = levels.last, min(last.0.width, last.0.height) >= 64 {
      let old = last.0, ow = old.width, w = ow / 2, h = old.height / 2
      var pixels = [SIMD4<Float>](); pixels.reserveCapacity(w * h)
      var hole = [Bool](); hole.reserveCapacity(w * h)
      var initial = [SIMD4<Float>](); initial.reserveCapacity(w * h)
      old.pixels.withUnsafeBufferPointer { oldPix in
        last.1.withUnsafeBufferPointer { oldInit in
          old.hole.withUnsafeBufferPointer { oldHole in
            for y in 0..<h {
              let r0 = (y * 2) * ow
              let r1 = r0 + ow
              for x in 0..<w {
                let x2 = x * 2
                let i0 = r0 + x2, i1 = i0 + 1, i2 = r1 + x2, i3 = i2 + 1
                pixels.append((oldPix[i0] + oldPix[i1] + oldPix[i2] + oldPix[i3]) * 0.25)
                initial.append((oldInit[i0] + oldInit[i1] + oldInit[i2] + oldInit[i3]) * 0.25)
                hole.append(oldHole[i0] || oldHole[i1] || oldHole[i2] || oldHole[i3])
              }
            }
          }
        }
      }
      levels.append((Raster(width: w, height: h, pixels: pixels, hole: hole), initial))
    }
    var previous: (pixels: [SIMD4<Float>], width: Int, height: Int)?
    var seed: UInt64 = 0xF177C0DE
    @inline(__always) func random(_ upper: Int) -> Int {
      seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
      return Int(seed % UInt64(max(1, upper)))
    }
    for (level, initial) in levels.reversed() {
      try work.check()
      let w = level.width, h = level.height
      let iw = w + 1
      var result = initial
      if let previous {
        for i in result.indices where level.hole[i] {
          let x = min(previous.width - 1, (i % w) * previous.width / w)
          let y = min(previous.height - 1, (i / w) * previous.height / h)
          let prevColor = previous.pixels[y * previous.width + x]
          if error(prevColor - initial[i]) <= 32 {
            result[i] = prevColor
          }
        }
      }
      var integral = [Int](repeating: 0, count: iw * (h + 1))
      var weights = [Float](repeating: 1.0, count: w * h)
      level.hole.withUnsafeBufferPointer { holeBuf in
        integral.withUnsafeMutableBufferPointer { intBuf in
          weights.withUnsafeMutableBufferPointer { wtBuf in
            for y in 0..<h {
              var row = 0
              let rowBase = y * w
              let prevInt = y * iw
              let currInt = prevInt + iw
              for x in 0..<w {
                let idx = rowBase + x
                if holeBuf[idx] {
                  row += 1
                  wtBuf[idx] = 0.15
                }
                intBuf[currInt + x + 1] = intBuf[prevInt + x + 1] + row
              }
            }
          }
        }
      }
      var donors = [Int]()
      donors.reserveCapacity((w * h) / 4)
      integral.withUnsafeBufferPointer { intBuf in
        for y in stride(from: 3, to: h - 3, by: 2) {
          let a = (y - 3) * iw, b = (y + 4) * iw
          let rowBase = y * w
          for x in stride(from: 3, to: w - 3, by: 2) {
            if intBuf[b + x + 4] - intBuf[a + x + 4] - intBuf[b + x - 3] + intBuf[a + x - 3] == 0 {
              donors.append(rowBase + x)
            }
          }
        }
      }
      guard !donors.isEmpty else { previous = (result, w, h); continue }
      let gw = (w + 3) / 4, gh = (h + 3) / 4
      var field = [Int](repeating: -1, count: gw * gh)
      let totalPixels = w * h
      for iteration in 0..<5 {
        try work.check()
        let reverse = iteration % 2 == 1
        let stepDir = reverse ? 1 : -1
        level.pixels.withUnsafeBufferPointer { pixBuf in
          result.withUnsafeBufferPointer { resBuf in
            weights.withUnsafeBufferPointer { wtBuf in
              integral.withUnsafeBufferPointer { intBuf in
                donors.withUnsafeBufferPointer { donorBuf in
                  @inline(__always) func isDonor(_ x: Int, _ y: Int) -> Bool {
                    guard x >= 3, y >= 3, x + 3 < w, y + 3 < h else { return false }
                    let a = (y - 3) * iw, b = (y + 4) * iw
                    return intBuf[b + x + 4] - intBuf[a + x + 4] - intBuf[b + x - 3] + intBuf[a + x - 3] == 0
                  }
                  for row in 0..<gh {
                    let gy = reverse ? gh - row - 1 : row
                    for column in 0..<gw {
                      let gx = reverse ? gw - column - 1 : column
                      let x = min(w - 4, gx * 4 + 2), y = min(h - 4, gy * 4 + 2)
                      guard x >= 3, y >= 3 else { continue }
                      // O(1) integral-image check: skip 7x7 patch if it contains zero hole pixels.
                      if isDonor(x, y) { continue }
                      let fi = gy * gw + gx
                      @inline(__always) func score(_ candidate: Int, cutoff: Float) -> Float {
                        let cx = candidate % w, cy = candidate / w
                        guard isDonor(cx, cy) else { return .greatestFiniteMagnitude }
                        var sum: Float = 0
                        var aRow = (y - 3) * w + (x - 3)
                        var bRow = (cy - 3) * w + (cx - 3)
                        for _ in 0..<7 {
                          for dx in 0..<7 {
                            let d = resBuf[aRow + dx] - pixBuf[bRow + dx]
                            sum += (abs(d.x) + abs(d.y) + abs(d.z) + abs(d.w)) * wtBuf[aRow + dx]
                          }
                          if sum > cutoff { return sum }
                          aRow += w
                          bRow += w
                        }
                        return sum
                      }
                      var best = field[fi] >= 0 ? field[fi] : donorBuf[random(donorBuf.count)]
                      var bestScore = score(best, cutoff: .greatestFiniteMagnitude)
                      @inline(__always) func consider(_ candidate: Int) {
                        guard candidate >= 0, candidate < totalPixels else { return }
                        let s = score(candidate, cutoff: bestScore)
                        if s < bestScore { best = candidate; bestScore = s }
                      }
                      let nx1 = gx + stepDir
                      if nx1 >= 0, nx1 < gw {
                        let candidate = field[gy * gw + nx1]
                        if candidate >= 0 { consider(candidate + (gx - nx1) * 4) }
                      }
                      let ny2 = gy + stepDir
                      if ny2 >= 0, ny2 < gh {
                        let candidate = field[ny2 * gw + gx]
                        if candidate >= 0 { consider(candidate + (gy - ny2) * 4 * w) }
                      }
                      consider(donorBuf[random(donorBuf.count)])
                      var radius = max(w, h)
                      while radius >= 1 {
                        let cx = best % w + random(radius * 2 + 1) - radius
                        let cy = best / w + random(radius * 2 + 1) - radius
                        if isDonor(cx, cy) { consider(cy * w + cx) }
                        radius /= 2
                      }
                      field[fi] = best
                    }
                  }
                }
              }
            }
          }
        }
        for y in 0..<h {
          let rowBase = y * w
          let gy = min(gh - 1, y / 4)
          let cy = min(h - 4, gy * 4 + 2)
          for x in 0..<w where level.hole[rowBase + x] {
            let gx = min(gw - 1, x / 4), match = field[gy * gw + gx]
            if match >= 0 {
              let cx = min(w - 4, gx * 4 + 2)
              let sx = match % w + x - cx, sy = match / w + y - cy
              if level.valid(sx, sy) {
                let candidateColor = level.pixels[sy * w + sx]
                if error(candidateColor - initial[rowBase + x]) <= 48 {
                  result[rowBase + x] = candidateColor
                }
              }
            }
          }
        }
      }
      previous = (result, w, h)
    }
    return previous?.pixels ?? initialized
  }
}
