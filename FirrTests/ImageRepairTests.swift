import AppKit
import Testing
@testable import Firr

extension NativeApplicationTests {
@MainActor struct ImageRepairTests {
  private let area = CGRect(x: 88, y: 32, width: 144, height: 80)

  @Test(arguments: [2, 4, 16, 32, 64, 128], [0, 1, 2, 3])
  func periodicBackgroundsPreservePhaseAcrossPeriodsAndDirections(_ period: Int, _ direction: Int) throws {
    let source = try fixture(width: 360, height: 160) { x, y in
      let line: Bool
      switch direction {
      case 0: line = x % period < max(1, period / 2)
      case 1: line = y % period < max(1, period / 2)
      case 2: line = (x + y) % period < max(1, period / 2)
      default: line = x % period < max(1, period / 8) || y % period < max(1, period / 8)
      }
      return line ? SIMD4(180, 210, 235, 255) : SIMD4(240, 235, 200, 255)
    }
    try assertRepair(source, area: area)
  }

  @Test(arguments: [0, 1, 2])
  func gradientsAndObliqueStripesMeetTheSameQualityGate(_ kind: Int) throws {
    let source = try fixture(width: 320, height: 144) { x, y in
      if kind == 2 { let v: UInt8 = (x * 2 + y) % 30 < 15 ? 236 : 212; return SIMD4(v, v, v, 255) }
      return SIMD4(UInt8(180 + x / 8), UInt8(190 + y / 8), UInt8(200 + (x + y) / 12), 255)
    }
    try assertRepair(source, area: kind == 1 ? CGRect(x: 0, y: 0, width: 100, height: 60) : area)
  }

  @Test func actualUnionMaskLeavesGapsUntouchedAndRemovesEveryCoveredGlyph() throws {
    let source = try fixture(width: 320, height: 144) { x, _ in
      let v: UInt8 = x % 16 < 8 ? 238 : 214; return SIMD4(v, v, v, 255)
    }
    let boxes = [CGRect(x: 90, y: 32, width: 55, height: 25), CGRect(x: 170, y: 75, width: 55, height: 25)]
    let mask = CGMutablePath(); boxes.forEach { mask.addRect($0) }
    let input = try foreground(source, mask: mask)
    let session = AnnotationSession(image: input)
    var mark = AnnotationMark(tool: .erase, points: [area.origin, CGPoint(x: area.maxX, y: area.maxY)], intensity: 10)
    mark.textEffectRects = boxes.map { CGRect(x: ($0.minX - area.minX) / area.width, y: ($0.minY - area.minY) / area.height,
      width: $0.width / area.width, height: $0.height / area.height) }
    session.add(mark)
    let output = try AnnotationRenderer().render(session: session)
    try assertPixels(output, reference: source, input: input, mask: mask)
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(try AnnotationRenderer.pngData(for: AnnotationRenderer().render(session: reopened)) == AnnotationRenderer.pngData(for: output))
  }

  @Test func largeTiledRepairsKeepDimensionsAndUnmaskedPixels() throws {
    let source = try fixture(width: 800, height: 700) { x, y in
      SIMD4(UInt8(180 + x / 16), UInt8(190 + y / 16), 235, 255)
    }
    try assertRepair(source, area: CGRect(x: 50, y: 40, width: 650, height: 550))
  }

  @Test func wideHorizontalStripRepairDoesNotProduceTilingSeams() throws {
    let source = try fixture(width: 900, height: 120) { x, y in
      SIMD4(UInt8(200 + x / 32), UInt8(210 + y / 16), 230, 255)
    }
    let strip = CGRect(x: 50, y: 35, width: 800, height: 42)
    try assertRepair(source, area: strip)
  }

  @Test func textEraseInsideContainerPreservesContainerBorderAndExteriorBackground() throws {
    let outerColor = SIMD4<UInt8>(250, 244, 228, 255)
    let cardBg = SIMD4<UInt8>(243, 237, 223, 255)
    let borderColor = SIMD4<UInt8>(231, 225, 211, 255)

    let source = try fixture(width: 700, height: 140) { x, y in
      if y < 30 || y > 110 { return outerColor }
      if y == 30 || y == 70 || y == 110 { return borderColor }
      return cardBg
    }
    let box1 = CGRect(x: 90, y: 40, width: 60, height: 18)
    let box2 = CGRect(x: 450, y: 40, width: 80, height: 18)
    let mask = CGMutablePath()
    mask.addRect(box1); mask.addRect(box2)
    let input = try foreground(source, mask: mask)

    let session = AnnotationSession(image: input)
    let selection = CGRect(x: 50, y: 30, width: 600, height: 40)
    var mark = AnnotationMark(tool: .erase, points: [selection.origin, CGPoint(x: selection.maxX, y: selection.maxY)], intensity: 10)
    mark.textEffectRects = [box1, box2].map {
      CGRect(x: ($0.minX - selection.minX) / selection.width,
             y: ($0.minY - selection.minY) / selection.height,
             width: $0.width / selection.width,
             height: $0.height / selection.height)
    }
    session.add(mark)
    let output = try AnnotationRenderer().render(session: session)
    let outPix = pixels(output), inPix = pixels(input)

    // Verify card border at y=30 is unchanged across all x
    for x in 0..<700 {
      let idx = (30 * 700 + x) * 4
      for c in 0..<3 {
        #expect(outPix[idx + c] == inPix[idx + c])
      }
    }
    // Verify outer background at y=15 is unchanged across all x
    for x in 0..<700 {
      let idx = (15 * 700 + x) * 4
      for c in 0..<3 {
        #expect(outPix[idx + c] == inPix[idx + c])
      }
    }
    // Verify erased text boxes are filled with cardBg (not outerColor)
    for box in [box1, box2] {
      for y in Int(box.minY)..<Int(box.maxY) {
        for x in Int(box.minX)..<Int(box.maxX) {
          let idx = (y * 700 + x) * 4
          for c in 0..<3 {
            let diff = abs(Int(outPix[idx + c]) - Int(cardBg[c]))
            #expect(diff <= 4)
          }
        }
      }
    }
  }

  @Test func selectionDeletionInsideContainerFillsWithContainerColorNotExteriorBackground() throws {
    let exteriorColor = SIMD4<UInt8>(250, 250, 250, 255)
    let bubbleColor = SIMD4<UInt8>(157, 243, 159, 255)
    let textColor = SIMD4<UInt8>(24, 24, 24, 255)

    let source = try fixture(width: 220, height: 73) { x, y in
      if x >= 20 && x < 207 && y >= 16 && y < 53 {
        if x >= 28 && x < 185 && y >= 25 && y < 40 && (x % 7 < 3 || y % 5 < 2) {
          return textColor
        }
        return bubbleColor
      }
      return exteriorColor
    }

    let selection = CGRect(x: 26, y: 22, width: 165, height: 25)
    let session = AnnotationSession(image: source)
    session.tool = .select
    session.selectRegion(selection)
    session.deleteSelection()
    let rendered = try AnnotationRenderer().render(session: session)
    let pix = pixels(rendered)

    for y in Int(selection.minY)..<Int(selection.maxY) {
      for x in Int(selection.minX)..<Int(selection.maxX) {
        let idx = (y * 220 + x) * 4
        for c in 0..<3 {
          let diff = abs(Int(pix[idx + c]) - Int(bubbleColor[c]))
          #expect(diff <= 4, "Pixel at (\(x), \(y)) channel \(c) was \(pix[idx + c]), expected \(bubbleColor[c])")
        }
      }
    }
  }

  @Test func selectionWithTight1PixelPaddingInsideContainerFillsWithContainerColor() throws {
    let exteriorColor = SIMD4<UInt8>(250, 250, 250, 255)
    let bubbleColor = SIMD4<UInt8>(157, 243, 159, 255)
    let textColor = SIMD4<UInt8>(24, 24, 24, 255)

    let source = try fixture(width: 220, height: 73) { x, y in
      if x >= 20 && x < 207 && y >= 16 && y < 53 {
        if x >= 28 && x < 185 && y >= 20 && y < 45 && (x % 7 < 3 || y % 5 < 2) {
          return textColor
        }
        return bubbleColor
      }
      return exteriorColor
    }

    let selection = CGRect(x: 26, y: 17, width: 165, height: 32)
    let session = AnnotationSession(image: source)
    session.tool = .select
    session.selectRegion(selection)
    session.deleteSelection()
    let rendered = try AnnotationRenderer().render(session: session)
    let pix = pixels(rendered)

    for y in Int(selection.minY)..<Int(selection.maxY) {
      for x in Int(selection.minX)..<Int(selection.maxX) {
        let idx = (y * 220 + x) * 4
        for c in 0..<3 {
          let diff = abs(Int(pix[idx + c]) - Int(bubbleColor[c]))
          #expect(diff <= 4, "Pixel at (\(x), \(y)) channel \(c) was \(pix[idx + c]), expected \(bubbleColor[c])")
        }
      }
    }
  }

  @Test func smallSelectionInsideTightContainerFillsWithContainerColor() throws {
    let exteriorColor = SIMD4<UInt8>(240, 240, 240, 255)
    let badgeColor = SIMD4<UInt8>(64, 128, 220, 255)
    let symbolColor = SIMD4<UInt8>(255, 255, 255, 255)

    let source = try fixture(width: 80, height: 80) { x, y in
      if x >= 30 && x < 50 && y >= 30 && y < 50 {
        if x >= 36 && x < 44 && y >= 36 && y < 44 {
          return symbolColor
        }
        return badgeColor
      }
      return exteriorColor
    }

    let selection = CGRect(x: 35, y: 35, width: 10, height: 10)
    let session = AnnotationSession(image: source)
    session.tool = .select
    session.selectRegion(selection)
    session.deleteSelection()
    let rendered = try AnnotationRenderer().render(session: session)
    let pix = pixels(rendered)

    for y in Int(selection.minY)..<Int(selection.maxY) {
      for x in Int(selection.minX)..<Int(selection.maxX) {
        let idx = (y * 80 + x) * 4
        for c in 0..<3 {
          let diff = abs(Int(pix[idx + c]) - Int(badgeColor[c]))
          #expect(diff <= 4, "Small badge pixel at (\(x), \(y)) channel \(c) was \(pix[idx + c]), expected \(badgeColor[c])")
        }
      }
    }
  }

  @Test(arguments: [CGFloat(0.5), 1, 1.25], [Double(0), 30, 45])
  func rotatedAndScaledGridRepairsUseTheSourcePixelMask(_ scale: CGFloat, _ angle: Double) throws {
    let source = try fixture(width: 320, height: 144) { x, y in
      let v: UInt8 = x % 16 < 2 || y % 16 < 2 ? 190 : 240
      return SIMD4(v, v, v, 255)
    }
    let frame = CGRect(x: 180 - 160 * scale, y: 100 - 72 * scale, width: 320 * scale, height: 144 * scale)
    let layer = CanvasImageLayer(id: UUID(), frame: frame, rotation: angle)
    let canvasRegion = CGRect(x: 140, y: 70, width: 80, height: 50)
    var inverse = CGAffineTransform(translationX: 180, y: 100).rotated(by: CGFloat(angle * .pi / 180))
      .scaledBy(x: scale, y: scale).translatedBy(x: -160, y: -72).inverted()
    let mask = CGPath(rect: canvasRegion, transform: &inverse)
    let input = try foreground(source, mask: mask)
    let output = try #require(try AnnotationRenderer().repairRegion(canvasRegion, in: input, layer: layer))
    try assertPixels(output, reference: source, input: input, mask: mask)
  }

  @Test(arguments: [CGRect(x: 130, y: 32, width: 80, height: 39),
                    CGRect(x: 144, y: 32, width: 66, height: 39),
                    CGRect(x: 130, y: 30, width: 88, height: 44)], [false, true])
  func selectionDeletionRestoresTableHeaderAndEnclosedDivider(_ selection: CGRect, _ transpose: Bool) async throws {
    let area = transpose
      ? CGRect(x: selection.minY, y: selection.minX, width: selection.height, height: selection.width) : selection
    func headerColor(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
      let header = (32...70).contains(y)
      let border = y == 32 || y == 70 || (header && [26, 75, 142, 216, 239, 286].contains(x))
      let adjacentLabel = (220..<222).contains(x) && (48..<55).contains(y)
      let value: UInt8 = adjacentLabel ? 31 : border ? 206 : header ? 249 : 255
      return SIMD4(value, value, value, 255)
    }
    let width = transpose ? 120 : 320, height = transpose ? 320 : 120
    let reference = try fixture(width: width, height: height) { x, y in
      transpose ? headerColor(y, x) : headerColor(x, y)
    }
    let input = try fixture(width: width, height: height) { column, row in
      let (x, y) = transpose ? (row, column) : (column, row)
      if (153..<192).contains(x), (44..<58).contains(y), x % 7 < 3 || y == 50 {
        return SIMD4(31, 31, 31, 255)
      }
      // A same-color mark that stops inside the band is content, not a divider.
      if x == 198, (38..<64).contains(y) { return SIMD4(206, 206, 206, 255) }
      return headerColor(x, y)
    }
    let session = AnnotationSession(image: input)
    session.tool = .select
    session.selectRegion(area)
    session.requestDeleteSelection()
    let task = try #require(session.imageRepairTask)
    await task.value
    #expect(session.lastCompletedImageRepair != nil)
    #expect(pixels(try AnnotationRenderer().render(session: session)) == pixels(reference))
  }

  @Test func selectionDeletionKeepsDifferentColorsOnEitherSideOfABand() throws {
    let area = CGRect(x: 68, y: 32, width: 24, height: 39)
    let source = try fixture(width: 160, height: 110) { x, y in
      let border = y == 32 || y == 70
      let value: UInt8 = border ? 180 : (33..<70).contains(y) ? (x < 80 ? 245 : 215) : 255
      return SIMD4(value, value, value, 255)
    }
    let text = CGRect(x: 74, y: 47, width: 12, height: 8)
    let input = try foreground(source, mask: CGPath(rect: text, transform: nil))
    let session = AnnotationSession(image: input)
    session.tool = .select
    session.selectRegion(area)
    session.deleteSelection()
    let output = pixels(try AnnotationRenderer().render(session: session))
    let left = Int(output[(51 * source.width + 69) * 4])
    let right = Int(output[(51 * source.width + 90) * 4])
    #expect(left - right >= 15)
  }

  @Test func selectionDeletionRejoinsNonperiodicCrossingStrokes() throws {
    let area = CGRect(x: 64, y: 30, width: 26, height: 36)
    let reference = try fixture(width: 160, height: 110) { x, y in
      let value: UInt8 = (45...46).contains(y) || x == 77 ? 208 : 250
      return SIMD4(value, value, value, 255)
    }
    let input = try foreground(reference, mask: CGPath(rect: area, transform: nil))
    let session = AnnotationSession(image: input)
    session.tool = .select
    session.selectRegion(area)
    session.deleteSelection()
    #expect(pixels(try AnnotationRenderer().render(session: session)) == pixels(reference))
  }

  @Test(arguments: [0, 1, 2], [false, true])
  func selectionDeletionPreservesIsolatedUIBoundary(_ kind: Int, _ transpose: Bool) throws {
    let selection = CGRect(x: 67, y: 38, width: 107, height: 40)
    let area = transpose
      ? CGRect(x: selection.minY, y: selection.minX, width: selection.height, height: selection.width) : selection
    func background(_ x: Int, _ y: Int) -> UInt8 {
      if (65...66).contains(x), (49...63).contains(y) { return 22 }
      switch kind {
      case 0: return y == 56 ? 224 : 248
      case 1: return y < 56 ? 253 : 225
      default: return y == 56 ? 170 : y < 56 ? 247 : 219
      }
    }
    let width = transpose ? 126 : 250, height = transpose ? 250 : 126
    let reference = try fixture(width: width, height: height) { column, row in
      let (x, y) = transpose ? (row, column) : (column, row)
      let value = background(x, y)
      return SIMD4(value, value, value, 255)
    }
    let input = try fixture(width: width, height: height) { column, row in
      let (x, y) = transpose ? (row, column) : (column, row)
      let text = (91...151).contains(x) && (51...62).contains(y) && (x % 9 < 4 || y == 57)
      let value: UInt8 = text ? 22 : background(x, y)
      return SIMD4(value, value, value, 255)
    }
    let session = AnnotationSession(image: input)
    session.tool = .select
    session.selectRegion(area)
    session.deleteSelection()
    #expect(pixels(try AnnotationRenderer().render(session: session)) == pixels(reference))
  }

  @Test(arguments: [550, 560], [false, true])
  func selectionDeletionPreservesAContinuousBoundaryAcrossTiles(_ selectionWidth: Int, _ transpose: Bool) throws {
    let area = transpose
      ? CGRect(x: 40, y: 44, width: 475, height: selectionWidth)
      : CGRect(x: 44, y: 40, width: selectionWidth, height: 475)
    let reference = try fixture(width: transpose ? 580 : 660, height: transpose ? 660 : 580) { x, y in
      let line = transpose ? x : y
      let value: UInt8 = line == 225 ? 151 : line < 225 ? 250 : 213
      return SIMD4(value, value, value, 255)
    }
    let input = try foreground(reference, mask: CGPath(rect: area, transform: nil))
    let session = AnnotationSession(image: input)
    session.tool = .select
    session.selectRegion(area)
    session.deleteSelection()
    #expect(pixels(try AnnotationRenderer().render(session: session)) == pixels(reference))
  }

  @Test(arguments: [false, true], [false, true])
  func selectionDeletionPreservesADarkSeparatorNearTheMaskAndImageEdges(_ tiled: Bool, _ transpose: Bool) throws {
    let width = tiled ? 660 : 160
    let height = tiled ? 583 : 126
    let area = CGRect(x: 40, y: tiled ? 20 : 70, width: tiled ? 475 : 95,
                      height: tiled ? 560 : 54)
    let separator = 41
    func oriented(_ rect: CGRect) -> CGRect {
      transpose ? CGRect(x: rect.minY, y: rect.minX, width: rect.height, height: rect.width) : rect
    }
    let reference = try fixture(width: transpose ? height : width, height: transpose ? width : height) { x, y in
      let column = transpose ? y : x
      let value: UInt8 = column == separator ? 59 : column < separator ? 29 : 24
      return SIMD4(value, value, value, 255)
    }
    let glyph = oriented(CGRect(x: 65, y: area.minY - 4, width: 12, height: 3))
    let neighboringGlyph = try foreground(reference, mask: CGPath(rect: glyph, transform: nil))
    let input = try foreground(neighboringGlyph, mask: CGPath(rect: oriented(area), transform: nil))
    let session = AnnotationSession(image: input)
    let renderer = AnnotationRenderer()
    session.tool = .select
    session.selectRegion(oriented(area))
    session.deleteSelection()
    #expect(pixels(try renderer.render(session: session)) == pixels(neighboringGlyph))

    let nextArea = CGRect(x: area.minX, y: area.minY - 6, width: 78, height: 10)
    session.selectRegion(oriented(nextArea))
    session.deleteSelection()
    #expect(pixels(try renderer.render(session: session)) == pixels(reference))
  }

  @Test(arguments: [false, true])
  func ambiguousSeparatorUsesExistingRepair(_ crosses: Bool) throws {
    let area = CGRect(x: 40, y: 70, width: 95, height: 53)
    let source = try fixture(width: 160, height: 126) { x, y in
      let separator = crosses || y < 123 ? 41 : 42
      let value: UInt8 = crosses && y == 88 ? 78 : x == separator ? 59 : x < separator ? 29 : 24
      return SIMD4(value, value, value, 255)
    }
    let input = try foreground(source, mask: CGPath(rect: area, transform: nil))
    let rectangular = ImageRepairEngine.Request(image: input, region: area, intensity: 10)
    // The second rectangle is off-image, so both requests rasterize the same mask.
    let compoundMask = CGMutablePath()
    compoundMask.addRect(area)
    compoundMask.addRect(CGRect(x: -10, y: -10, width: 1, height: 1))
    let compound = ImageRepairEngine.Request(image: input, region: area, mask: compoundMask, intensity: 10)
    #expect(pixels(try ImageRepairEngine.patch(rectangular)) == pixels(try ImageRepairEngine.patch(compound)))
  }

  @Test func sparseLongPeriodGridLinesAreNotClassifiedAsPlainBackground() throws {
    let source = try fixture(width: 512, height: 256) { x, y in
      let v: UInt8 = x % 128 == 0 || y % 128 == 0 ? 190 : 240
      return SIMD4(v, v, v, 255)
    }
    let selection = CGRect(x: 192, y: 96, width: 160, height: 80)
    let input = try foreground(source, mask: CGPath(rect: selection, transform: nil))
    let layer = CanvasImageLayer(id: UUID(), frame: CGRect(x: 0, y: 0, width: 512, height: 256))
    let result = try #require(try AnnotationRenderer().repairRegion(selection, in: input, layer: layer))
    let output = pixels(result)
    #expect(output[(120 * 512 + 256) * 4] == 190)
    #expect(output[(128 * 512 + 220) * 4] == 190)
    try assertPixels(result, reference: source, input: input, mask: CGPath(rect: selection, transform: nil))
  }

  @Test func previewPreparationDoesNotWaitAndCancellationCannotCommitStalePixels() async throws {
    let source = try fixture(width: 400, height: 240) { x, y in
      var n = UInt64(x * 31337 + y * 1337) ^ 0x5A17C0DE
      n ^= n << 13; n ^= n >> 7; n ^= n << 17
      let v = UInt8(236 + Int(n % 13) - 6); return SIMD4(v, v, v, 255)
    }
    let input = try foreground(source, mask: CGPath(rect: area, transform: nil))
    let session = AnnotationSession(image: input)
    var mark = AnnotationMark(tool: .erase, points: [area.origin, CGPoint(x: area.maxX, y: area.maxY)], intensity: 10)
    mark.imageID = session.primaryID
    session.add(mark)
    let renderer = AnnotationRenderer()
    var ready = false
    let clock = ContinuousClock.now
    _ = renderer.prepareRepairPreview(image: session.image, document: session.document, revision: session.revision) { ready = true }
    #expect(ContinuousClock.now - clock < .milliseconds(100))
    for _ in 0..<1000 where !ready { try await Task.sleep(for: .milliseconds(10)) }
    #expect(ready)
    let first = try renderer.render(session: session)
    let second = try renderer.render(session: session)
    #expect(try AnnotationRenderer.pngData(for: first) == AnnotationRenderer.pngData(for: second))
    renderer.cancelRepairPreparation()
    session.select(nil); session.tool = .select; session.selectRegion(area.insetBy(dx: -4, dy: -4))
    let before = session.document
    session.requestDeleteSelection()
    let task = session.imageRepairTask
    #expect(session.isRepairingImage)
    #expect(throws: AnnotationRenderer.Failure.pendingImageRepair) { try renderer.render(session: session) }
    try await Task.sleep(for: .milliseconds(5))
    session.setBackground(.red)
    let changed = session.document
    await task?.value
    #expect(session.document == changed && changed.marks == before.marks && !session.isRepairingImage)
    session.requestDeleteSelection()
    let cancelled = session.imageRepairTask
    session.cancelImageRepair()
    await cancelled?.value
    #expect(session.document == changed)
  }

  @Test(.enabled(if: !_isDebugAssertConfiguration(), "Performance protocol runs in Release"))
  func releaseRepairPerformanceIncludesActualSelectCommit() async throws {
    let selection = CGRect(x: 400, y: 300, width: 256, height: 128)
    var records = [[String: Any]]()
    for kind in 0..<3 {
      let source = try fixture(width: 1200, height: 800) { x, y in
        if kind == 2 {
          var n = UInt64(x * 31337 + y * 1337) ^ 0x5A17C0DE
          n ^= n << 13; n ^= n >> 7; n ^= n << 17
          let v = UInt8(236 + Int(n % 13) - 6); return SIMD4(v, v, v, 255)
        }
        let line = kind == 0 ? x % 32 < 16 : x % 64 < 4 || y % 64 < 4
        let v: UInt8 = line ? 210 : 240
        return SIMD4(v, v, v, 255)
      }
      let mask = CGPath(rect: selection, transform: nil), input = try foreground(source, mask: mask)
      for commit in [false, true] {
        var times = [Double]()
        for run in 0..<33 {
          let started = ContinuousClock.now
          if commit {
            let session = AnnotationSession(image: input)
            session.tool = .select; session.selectRegion(selection); session.requestDeleteSelection()
            await session.imageRepairTask?.value
            #expect(!session.isRepairingImage && session.selectionRegion == nil)
            let output = try AnnotationRenderer().render(session: session)
            #expect(output.width == 1200 && output.height == 800)
          } else {
            _ = try await ImageRepairEngine.patchAsync(.init(image: input, region: selection, mask: mask, intensity: 10))
          }
          let duration = (ContinuousClock.now - started).components
          if run >= 3 { times.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15) }
        }
        let sorted = times.sorted(), p95 = sorted[28]
        #expect(p95 <= 300)
        records.append(["pattern": ["stripes", "grid", "paper"][kind], "operation": commit ? "select-commit-render" : "kernel",
          "warmup": 3, "runs": times, "p95_ms": p95, "p50_ms": sorted[14], "max_ms": sorted.last!,
          "source_dimensions": [1200, 800], "selection_dimensions": [256, 128], "budget_ms": 300])
      }
    }
    print("FIRR_REPAIR_BENCHMARK=" + String(data: try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys]), encoding: .utf8)!)
  }

  @Test func transparentBackgroundRestorationPreservesAlphaAndZeroPixels() throws {
    let source = try fixture(width: 200, height: 160) { x, y in
      if x >= 60 && x < 140 && y >= 40 && y < 120 {
        return SIMD4(220, 50, 50, 255)
      }
      return SIMD4(0, 0, 0, 0)
    }
    let deleteArea = CGRect(x: 50, y: 30, width: 100, height: 100)
    let session = AnnotationSession(image: source)
    session.tool = .select
    session.selectRegion(deleteArea)
    session.deleteSelection()
    let rendered = try AnnotationRenderer().render(session: session)
    let pix = pixels(rendered)
    for y in 60..<100 {
      for x in 70..<130 {
        let idx = (y * 200 + x) * 4
        #expect(pix[idx + 3] == 0)
      }
    }
  }

  @Test func multiLayerSecondaryImageEnclosureDeletesSecondaryLayerAndRepairsBase() throws {
    let base = try fixture(width: 400, height: 300) { x, y in
      let v: UInt8 = x % 32 < 16 ? 220 : 240
      return SIMD4(v, v, v, 255)
    }
    let secondary = try fixture(width: 100, height: 80) { _, _ in
      SIMD4(255, 0, 0, 255)
    }
    let session = AnnotationSession(image: base)
    try session.append(secondary, at: CGPoint(x: 100, y: 80))
    #expect(session.document.layers.count == 2)
    let secondaryID = try #require(session.document.layers.first { $0.id != session.primaryID }?.id)

    let deleteArea = CGRect(x: 80, y: 60, width: 140, height: 120)
    session.tool = .select
    session.selectRegion(deleteArea)
    session.deleteSelection()

    #expect(session.document.layers.count == 1)
    #expect(session.document.layers.first?.id != secondaryID)

    session.undoManager.undo()
    #expect(session.document.layers.count == 2)
    #expect(session.document.layers.contains { $0.id == secondaryID })

    session.undoManager.redo()
    #expect(session.document.layers.count == 1)
  }

  @Test func multiLayerPartialOverlapRepairsBothIntersectingLayers() throws {
    let base = try fixture(width: 400, height: 300) { x, y in
      let v: UInt8 = x % 32 < 16 ? 210 : 240
      return SIMD4(v, v, v, 255)
    }
    let overlay = try fixture(width: 120, height: 120) { x, y in
      let v: UInt8 = y % 20 < 10 ? 100 : 180
      return SIMD4(v, 50, 50, 255)
    }
    let session = AnnotationSession(image: base)
    try session.append(overlay, at: CGPoint(x: 100, y: 80))

    let deleteArea = CGRect(x: 160, y: 120, width: 120, height: 80)
    session.tool = .select
    session.selectRegion(deleteArea)
    session.deleteSelection()

    #expect(session.document.layers.count == 2)
    let rendered = try AnnotationRenderer().render(session: session)
    #expect(rendered.width >= 400 && rendered.height >= 300)
  }

  @Test func selectionWithVectorMarksRemovesContainedMarksAndClipsIntersecting() throws {
    let source = try fixture(width: 400, height: 300) { x, y in
      let v: UInt8 = x % 32 < 16 ? 210 : 240
      return SIMD4(v, v, v, 255)
    }
    let session = AnnotationSession(image: source)
    let contained = AnnotationMark(tool: .arrow, points: [CGPoint(x: 130, y: 110), CGPoint(x: 170, y: 130)])
    session.add(contained)
    let crossing = AnnotationMark(tool: .line, points: [CGPoint(x: 50, y: 120), CGPoint(x: 250, y: 120)], width: 4)
    session.add(crossing)
    #expect(session.marks.count == 2)

    let deleteArea = CGRect(x: 100, y: 80, width: 100, height: 80)
    session.tool = .select
    session.selectRegion(deleteArea)
    session.deleteSelection()

    #expect(!session.marks.contains { $0.id == contained.id })
    let remaining = try #require(session.marks.first { $0.id == crossing.id })
    #expect(remaining.contentMask != nil)

    session.undoManager.undo()
    #expect(session.marks.count == 2)
    #expect(session.marks.contains { $0.id == contained.id })
    #expect(session.marks.first { $0.id == crossing.id }?.contentMask == nil)
  }

  @Test func selectionWithActiveRegionEffectDirectlyRemovesEffect() throws {
    let source = try fixture(width: 300, height: 200) { x, y in
      let v: UInt8 = x % 16 < 8 ? 200 : 240
      return SIMD4(v, v, v, 255)
    }
    let session = AnnotationSession(image: source)
    let region = CGRect(x: 50, y: 50, width: 100, height: 80)
    session.selectRegion(region)
    session.activateTool(.blur)
    #expect(session.selectedRegionEffect?.tool == .blur)
    #expect(session.marks.count == 1)

    session.deleteSelection()
    #expect(session.selectedRegionEffect == nil)
    #expect(session.marks.isEmpty)
    #expect(session.selectionRegion == nil)
  }

  @Test func consecutiveSelectionDeletionsAndChainedUndoRedo() throws {
    let source = try fixture(width: 500, height: 300) { x, y in
      if x >= 50 && x < 130 && y >= 50 && y < 110 {
        return SIMD4(255, 0, 0, 255)
      }
      if x >= 250 && x < 350 && y >= 150 && y < 230 {
        return SIMD4(0, 255, 0, 255)
      }
      let v: UInt8 = x % 32 < 16 ? 200 : 240
      return SIMD4(v, v, v, 255)
    }
    let origData = try AnnotationRenderer.pngData(for: source)
    let session = AnnotationSession(image: source)
    session.tool = .select

    session.selectRegion(CGRect(x: 50, y: 50, width: 80, height: 60))
    session.deleteSelection()
    let step1Image = try AnnotationRenderer().render(session: session)
    let step1Data = try AnnotationRenderer.pngData(for: step1Image)
    #expect(step1Data != origData)

    session.selectRegion(CGRect(x: 250, y: 150, width: 100, height: 80))
    session.deleteSelection()
    let step2Image = try AnnotationRenderer().render(session: session)
    let step2Data = try AnnotationRenderer.pngData(for: step2Image)
    #expect(step2Data != step1Data)

    session.undoManager.undo()
    let undo1Image = try AnnotationRenderer().render(session: session)
    #expect(try AnnotationRenderer.pngData(for: undo1Image) == step1Data)

    session.undoManager.undo()
    let undo2Image = try AnnotationRenderer().render(session: session)
    #expect(try AnnotationRenderer.pngData(for: undo2Image) == origData)

    session.undoManager.redo()
    let redo1Image = try AnnotationRenderer().render(session: session)
    #expect(try AnnotationRenderer.pngData(for: redo1Image) == step1Data)

    session.undoManager.redo()
    let redo2Image = try AnnotationRenderer().render(session: session)
    #expect(try AnnotationRenderer.pngData(for: redo2Image) == step2Data)
  }

  private func assertRepair(_ source: CGImage, area: CGRect) throws {
    let mask = CGPath(rect: area, transform: nil)
    let input = try foreground(source, mask: mask)
    let session = AnnotationSession(image: input)
    session.tool = .select; session.selectRegion(area); session.deleteSelection()
    try assertPixels(AnnotationRenderer().render(session: session), reference: source, input: input, mask: mask)
    #expect(session.bounds.size == CGSize(width: source.width, height: source.height))
  }
  private func assertPixels(_ output: CGImage, reference: CGImage, input: CGImage, mask: CGPath) throws {
    #expect(output.width == input.width && output.height == input.height)
    let a = pixels(output), b = pixels(reference), original = pixels(input)
    // A selected pixel is defined by the rasterized mask, not by whether its
    // mathematical center lies inside a curved path. This is also the public
    // Core Graphics pixel convention used by the test foreground and engine.
    let bitmap = try #require(CGContext(data: nil, width: input.width, height: input.height, bitsPerComponent: 8,
      bytesPerRow: input.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    bitmap.translateBy(x: 0, y: CGFloat(input.height)); bitmap.scaleBy(x: 1, y: -1)
    bitmap.setShouldAntialias(false); bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.addPath(mask); bitmap.fillPath()
    let membership = bitmap.data!.assumingMemoryBound(to: UInt8.self)
    var sum = 0, count = 0, close = 0, outside = 0
    for y in 0..<input.height {
      for x in 0..<input.width {
        let i = (y * input.width + x) * 4
        let inside = membership[y * input.width + x] > 127
        if inside {
          let e = (0..<3).map { abs(Int(a[i + $0]) - Int(b[i + $0])) }.max()!
          sum += e; count += 1; if e <= 3 { close += 1 }
        } else if (0..<4).contains(where: { a[i + $0] != original[i + $0] }) {
          outside += 1
        }
      }
    }
    #expect(count > 0 && Double(sum) / Double(max(1, count)) <= 3)
    #expect(Double(close) / Double(max(1, count)) >= 0.95)
    #expect(outside == 0)
  }
  private func fixture(width: Int, height: Int, color: (Int, Int) -> SIMD4<UInt8>) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    let p = context.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height { for x in 0..<width { let v = color(x, y); for c in 0..<4 { p[(y * width + x) * 4 + c] = v[c] } } }
    return try #require(context.makeImage())
  }
  private func foreground(_ source: CGImage, mask: CGPath) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
    context.translateBy(x: 0, y: CGFloat(source.height)); context.scaleBy(x: 1, y: -1)
    context.addPath(mask); context.clip(); context.setFillColor(NSColor.black.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: source.width, height: source.height))
    return try #require(context.makeImage())
  }
  private func pixels(_ image: CGImage) -> [UInt8] {
    let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
  }
}
}
