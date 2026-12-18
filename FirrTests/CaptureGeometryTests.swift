import Testing
import AppKit
@testable import Firr

nonisolated struct CaptureGeometryTests {
  @Test func convertsRetinaSelectionFromBottomLeftToDisplayTopLeft() throws {
    let plan = try #require(CapturePlan(region: CGRect(x: 100, y: 200, width: 300, height: 150), displays: [
      CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
    ]))
    #expect(plan.width == 600 && plan.height == 300 && plan.scale == 2)
    #expect(plan.tiles[0].source == CGRect(x: 100, y: 550, width: 300, height: 150))
    #expect(plan.tiles[0].destination == CGRect(x: 0, y: 0, width: 600, height: 300))
  }
  @Test func compositesNegativeOriginMixedScaleScreensAtHighestScaleWithoutSeams() throws {
    let plan = try #require(CapturePlan(region: CGRect(x: -200, y: 100, width: 400, height: 300), displays: [
      CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2),
      CaptureDisplay(id: 2, frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), scale: 1)
    ]))
    #expect(plan.width == 800 && plan.height == 600)
    #expect(plan.tiles[0].source == CGRect(x: 0, y: 500, width: 200, height: 300))
    #expect(plan.tiles[1].source == CGRect(x: 1720, y: 680, width: 200, height: 300))
    #expect(plan.tiles[1].destination.maxX == plan.tiles[0].destination.minX)
    #expect(plan.tiles[1].destination == CGRect(x: 0, y: 0, width: 400, height: 600))
  }
  @Test func handlesScreenAbovePrimaryAndTransparentGaps() throws {
    let plan = try #require(CapturePlan(region: CGRect(x: 100, y: 800, width: 300, height: 500), displays: [
      CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2),
      CaptureDisplay(id: 2, frame: CGRect(x: 0, y: 1000, width: 1920, height: 1080), scale: 1)
    ]))
    #expect(plan.tiles[0].destination == CGRect(x: 0, y: 0, width: 600, height: 200))
    #expect(plan.tiles[1].source == CGRect(x: 100, y: 780, width: 300, height: 300))
    #expect(plan.tiles[1].destination == CGRect(x: 0, y: 400, width: 600, height: 600))
    #expect(plan.height == 1000)
  }
  @Test func ignoresUntouchedHigherScaleScreensAndRejectsInvalidRegions() throws {
    let displays = [CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 1),
                    CaptureDisplay(id: 2, frame: CGRect(x: 100, y: 0, width: 100, height: 100), scale: 2)]
    #expect(try #require(CapturePlan(region: CGRect(x: 0, y: 0, width: 50, height: 50), displays: displays)).scale == 1)
    #expect(CapturePlan(region: .zero, displays: displays) == nil)
    #expect(CapturePlan(region: CGRect(x: 500, y: 500, width: 50, height: 50), displays: displays) == nil)
    #expect(CapturePlan(region: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 50), displays: displays) == nil)
  }

  @Test(arguments: [1.0, 1.5, 2.0, 3.0] as [CGFloat], [0, 0.25, 0.5, 0.75] as [CGFloat])
  func sharedDisplayBoundaryHasNoSeam(scale: CGFloat, offset: CGFloat) throws {
    let left = CaptureDisplay(id: 1, frame: CGRect(x: -100, y: -80, width: 100, height: 180), scale: 1)
    let right = CaptureDisplay(id: 2, frame: CGRect(x: 0, y: -80, width: 100, height: 180), scale: scale)
    let region = CGRect(x: -20 + offset, y: -12.5, width: 50.25, height: 20.75)
    let plan = try #require(CapturePlan(region: region, displays: [left, right]))
    try #require(plan.tiles.count == 2)
    let output = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
    #expect(plan.tiles[0].destination.maxX == plan.tiles[1].destination.minX)
    for (tile, display) in zip(plan.tiles, [left, right]) {
      #expect(output.contains(tile.destination))
      #expect(CGRect(origin: .zero, size: display.frame.size).contains(tile.source))
      #expect(!tile.destination.isEmpty && !tile.source.isEmpty)
    }
  }

  @Test(arguments: [0.125, 0.25, 0.375] as [CGFloat])
  func rejectsOverlapThatProducesNoOutputPixels(_ overlap: CGFloat) {
    let display = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 1)
    let region = CGRect(x: 100 - overlap, y: 0, width: 10, height: 10)
    #expect(CapturePlan(region: region, displays: [display]) == nil)
  }

  @Test func rejectsNonFiniteRegionOverflowAndInfiniteDisplayFrames() {
    let normal = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 2)
    let infiniteDisplay = CaptureDisplay(id: 2, frame: CGRect(x: 0, y: 0, width: 100, height: CGFloat.infinity), scale: 1)
    let nanDisplay = CaptureDisplay(id: 3, frame: CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100), scale: 1)
    #expect(CapturePlan(region: CGRect(x: 1e308, y: 0, width: 10, height: 10), displays: [normal]) == nil)
    #expect(CapturePlan(region: CGRect(x: 10, y: 10, width: 50, height: 50), displays: [infiniteDisplay, nanDisplay]) == nil)
  }

  @Test func capturePlanInvariantsHoldAcrossSeededMultiDisplayLayouts() throws {
    var seed: UInt64 = 0xCA97_004E
    func nextDouble() -> CGFloat {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return CGFloat((seed >> 11) & 0xFFFF) / 65536.0
    }
    let scales: [CGFloat] = [1.0, 1.5, 2.0, 3.0]
    for i in 0..<250 {
      let s1 = scales[i % scales.count]
      let s2 = scales[(i / 4) % scales.count]
      let d1 = CaptureDisplay(id: 1, frame: CGRect(x: -400, y: -200, width: 400, height: 600), scale: s1)
      let d2 = CaptureDisplay(id: 2, frame: CGRect(x: 0, y: -100, width: 500, height: 500), scale: s2)
      let displays = [d1, d2]
      let rx = -500 + nextDouble() * 1000
      let ry = -250 + nextDouble() * 600
      let rw = (nextDouble() * 400 + 2) * (i % 7 == 0 ? -1 : 1)
      let rh = (nextDouble() * 300 + 2) * (i % 11 == 0 ? -1 : 1)
      let region = CGRect(x: rx, y: ry, width: rw, height: rh)
      guard let plan = CapturePlan(region: region, displays: displays) else { continue }
      #expect(plan.width > 0 && plan.height > 0)
      #expect(!plan.tiles.isEmpty)
      let outputRect = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
      let displayByID = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0) })
      for tile in plan.tiles {
        let display = try #require(displayByID[tile.displayID])
        let sourceFinite = tile.source.minX.isFinite && tile.source.minY.isFinite && tile.source.width.isFinite && tile.source.height.isFinite
        let destFinite = tile.destination.minX.isFinite && tile.destination.minY.isFinite && tile.destination.width.isFinite && tile.destination.height.isFinite
        #expect(sourceFinite && destFinite)
        #expect(!tile.source.isEmpty && !tile.destination.isEmpty)
        #expect(outputRect.contains(tile.destination))
        #expect(CGRect(origin: .zero, size: display.frame.size).insetBy(dx: -1e-9, dy: -1e-9).contains(tile.source))
      }
    }
  }
  @Test @MainActor func preservesDistinctQueuedEventCoordinates() throws {
    let window = NSWindow(contentRect: CGRect(x: 100, y: 200, width: 300, height: 300),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 10, y: 20),
      modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 1))
    let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: 70, y: 80),
      modifierFlags: [], timestamp: 2, windowNumber: window.windowNumber, context: nil,
      eventNumber: 2, clickCount: 1, pressure: 0))
    let start = RegionSelection.screenPoint(for: down, in: window)
    let end = RegionSelection.screenPoint(for: up, in: window)
    #expect(start == CGPoint(x: 110, y: 220))
    #expect(end == CGPoint(x: 170, y: 280))
    #expect(start != end)
  }

  @Test func convertsAndFiltersQuartzWindowFramesAcrossDisplays() {
    let displays = [
      CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1710, height: 1112), scale: 2),
      CaptureDisplay(id: 2, frame: CGRect(x: 1710, y: -328, width: 2560, height: 1440), scale: 1)
    ]
    func entry(_ rect: CGRect, layer: Int = 0, alpha: Double = 1, owner: String = "Safari", pid: Int32 = 100) -> [String: Any] {
      [
        kCGWindowLayer as String: layer,
        kCGWindowAlpha as String: alpha,
        kCGWindowOwnerName as String: owner,
        kCGWindowOwnerPID as String: pid,
        kCGWindowBounds as String: rect.dictionaryRepresentation
      ]
    }
    let raw: [[String: Any]] = [
      entry(CGRect(x: 2118, y: 82, width: 1770, height: 1243), owner: "Editor"),
      entry(CGRect(x: 100, y: 50, width: 400, height: 300), owner: "WindowManager"),
      entry(CGRect(x: 100, y: 50, width: 400, height: 300), layer: 25, owner: "Menu"),
      entry(CGRect(x: 100, y: 50, width: 400, height: 300), alpha: 0, owner: "Hidden"),
      entry(CGRect(x: 100, y: 50, width: 10, height: 10), owner: "Tiny"),
      entry(CGRect(x: -50, y: 100, width: 300, height: 200), owner: "ClippedLeft"),
      entry(CGRect(x: 200, y: 200, width: 300, height: 200), pid: 999)
    ]
    let frames = ScreenCaptureService.windowFrames(from: raw, displays: displays, excludingPID: 999)
    #expect(frames.count == 2)
    #expect(frames[0] == CGRect(x: 2118, y: -213, width: 1770, height: 1243))
    #expect(frames[1] == CGRect(x: 0, y: 812, width: 250, height: 200))
  }

}

extension NativeApplicationTests {
  @Suite(.serialized) @MainActor struct RegionSelectionPresentationTests {
    @Test func regionSelectionCommitsOnlyAfterMouseRelease() throws {
      let selection = RegionSelection(displays: [])
      let overlay = SelectionOverlayView(frame: CGRect(x: 0, y: 0, width: 300, height: 200),
        displayOrigin: CGPoint(x: 100, y: 200), selection: selection)
      let window = NSWindow(contentRect: CGRect(x: 100, y: 200, width: 300, height: 200),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false; window.contentView = overlay
      defer { selection.cancel(); window.close() }
      var results: [RegionSelection.Result?] = []
      selection.show { results.append($0) }
      func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      }
      overlay.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 20, y: 30)))
      overlay.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: 200, y: 120)))
      #expect(results.isEmpty)
      overlay.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 200, y: 120)))
      #expect(results.count == 1)
      #expect(try #require(results.first ?? nil).region == CGRect(x: 120, y: 230, width: 180, height: 90))
    }

    @Test func presentsAllFrozenDisplaysWithoutWindowAnimationAndCleansUpOnEscape() throws {
      let displays = ScreenCaptureService.displays
      try #require(!displays.isEmpty)
      let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(NSColor.red.cgColor)
      context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
      let image = try #require(context.makeImage())
      let existing = Set(NSApp.windows.map(\.windowNumber))
      var presented: [NSWindow] = []
      var firstDraws = 0
      var completions = 0
      let selection = RegionSelection(displays: displays,
        frozenImages: Dictionary(uniqueKeysWithValues: displays.map { ($0.id, image) })) {
          firstDraws += 1
          presented = NSApp.windows.filter { !existing.contains($0.windowNumber) && $0.isVisible }
          #expect(presented.count == displays.count)
          for display in displays {
            let panel = presented.first { $0.frame == display.frame }
            #expect(panel != nil)
            #expect(panel?.animationBehavior == NSWindow.AnimationBehavior.none)
            #expect(panel?.isOpaque == true)
            #expect(panel?.contentView?.bounds.size == display.frame.size)
          }
        }
      defer { selection.cancel() }
      selection.show { result in
        completions += 1
        #expect(result == nil)
      }
      #expect(firstDraws == 1)
      let panel = try #require(presented.first)
      let responder = try #require(panel.firstResponder as? NSView)
      // Exercise the same responder action as Esc, without posting global input.
      responder.cancelOperation(nil)
      #expect(completions == 1)
      #expect(presented.allSatisfy { !$0.isVisible && $0.contentView == nil })
      #expect(selection.selectedRegion == nil)
      selection.cancel()
      #expect(completions == 1 && firstDraws == 1)
    }

    @Test func selectedRegionDrawsRoundedMaskInsideAndKeepsOutsideUnchanged() throws {
      let selection = RegionSelection(displays: [])
      selection.begin(at: CGPoint(x: 80, y: 80))
      selection.drag(to: CGPoint(x: 180, y: 160))
      let overlay = SelectionOverlayView(frame: CGRect(x: 0, y: 0, width: 300, height: 250),
                                         displayOrigin: .zero, selection: selection)
      let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 250,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
      bitmap.bitmapData!.initialize(repeating: 0, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
      overlay.draw(overlay.bounds)
      NSGraphicsContext.restoreGraphicsState()
      let outside = try #require(bitmap.colorAt(x: 20, y: 20)?.alphaComponent)
      let inside = try #require(bitmap.colorAt(x: 120, y: 120)?.alphaComponent)
      let borderValues = (96...104).flatMap { y in
        (79...81).compactMap { bitmap.colorAt(x: $0, y: y)?.alphaComponent }
      }
      let border = try #require(borderValues.max())
      #expect(outside == 0)
      #expect(inside > 0.08 && inside < 0.16)
      #expect(border > 0.9)
      for corner in [CGPoint(x: 80, y: 80), CGPoint(x: 179, y: 80),
                     CGPoint(x: 80, y: 159), CGPoint(x: 179, y: 159)] {
        let alpha = try #require(bitmap.colorAt(x: Int(corner.x), y: bitmap.pixelsHigh - 1 - Int(corner.y))?.alphaComponent)
        #expect(alpha == 0)
      }
    }

    @Test func squareCornerStyleDrawsSharpSelectionCorners() throws {
      let selection = RegionSelection(displays: [], cornerStyle: .square)
      selection.begin(at: CGPoint(x: 80, y: 80))
      selection.drag(to: CGPoint(x: 180, y: 160))
      let overlay = SelectionOverlayView(frame: CGRect(x: 0, y: 0, width: 300, height: 250),
                                         displayOrigin: .zero, selection: selection, cornerStyle: .square)
      let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 250,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
      bitmap.bitmapData!.initialize(repeating: 0, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
      overlay.draw(overlay.bounds)
      NSGraphicsContext.restoreGraphicsState()
      for corner in [CGPoint(x: 80, y: 80), CGPoint(x: 179, y: 80),
                     CGPoint(x: 80, y: 159), CGPoint(x: 179, y: 159)] {
        let alpha = try #require(bitmap.colorAt(x: Int(corner.x), y: bitmap.pixelsHigh - 1 - Int(corner.y))?.alphaComponent)
        #expect(alpha > 0.05)
      }
    }

    @Test func hoveringMatchesFrontmostWindowAndClickingCapturesIt() throws {
      let front = CGRect(x: 150, y: 250, width: 200, height: 120)
      let back = CGRect(x: 100, y: 200, width: 400, height: 300)
      let selection = RegionSelection(displays: [], windowFrames: [front, back])
      var results: [RegionSelection.Result?] = []
      selection.show { results.append($0) }
      defer { selection.cancel() }

      selection.hover(at: CGPoint(x: 200, y: 300))
      #expect(selection.hoveredWindow == front)
      #expect(selection.displayedRegion == front)
      #expect(selection.isHighlightingHoveredWindow == true)

      selection.hover(at: CGPoint(x: 110, y: 210))
      #expect(selection.hoveredWindow == back)

      selection.begin(at: CGPoint(x: 110, y: 210))
      selection.drag(to: CGPoint(x: 112, y: 211))
      #expect(selection.isHighlightingHoveredWindow == true)
      selection.accept(at: CGPoint(x: 112, y: 211))
      #expect(results.count == 1)
      #expect(try #require(results.first ?? nil).region == back)
    }

    @Test func draggingFromInsideHoveredWindowCapturesManualRegionInstead() throws {
      let winFrame = CGRect(x: 100, y: 200, width: 400, height: 300)
      let selection = RegionSelection(displays: [], windowFrames: [winFrame])
      var results: [RegionSelection.Result?] = []
      selection.show { results.append($0) }
      defer { selection.cancel() }

      selection.hover(at: CGPoint(x: 150, y: 250))
      #expect(selection.displayedRegion == winFrame)

      selection.begin(at: CGPoint(x: 150, y: 250))
      selection.drag(to: CGPoint(x: 260, y: 340))
      #expect(selection.isHighlightingHoveredWindow == false)
      #expect(selection.displayedRegion == CGRect(x: 150, y: 250, width: 110, height: 90))
      selection.accept(at: CGPoint(x: 260, y: 340))
      #expect(results.count == 1)
      #expect(try #require(results.first ?? nil).region == CGRect(x: 150, y: 250, width: 110, height: 90))
    }

    @Test func clickingOutsideAnyWindowCancelsSelection() {
      let winFrame = CGRect(x: 100, y: 200, width: 200, height: 150)
      let selection = RegionSelection(displays: [], windowFrames: [winFrame])
      var results: [RegionSelection.Result?] = []
      selection.show { results.append($0) }
      defer { selection.cancel() }

      selection.hover(at: CGPoint(x: 20, y: 20))
      #expect(selection.hoveredWindow == nil)
      selection.begin(at: CGPoint(x: 20, y: 20))
      selection.accept(at: CGPoint(x: 20, y: 20))
      #expect(results.count == 1)
      #expect((results.first ?? nil) == nil)
    }

    @Test func hoveringInsideDetectedModalRefinesSelectionToModal() throws {
      let browserWindow = CGRect(x: 0, y: 0, width: 1200, height: 800)
      let modalDialog = CGRect(x: 400, y: 150, width: 400, height: 500)
      let selection = RegionSelection(displays: [], windowFrames: [browserWindow],
                                      detectedSubRegions: [modalDialog])
      var results: [RegionSelection.Result?] = []
      selection.show { results.append($0) }
      defer { selection.cancel() }

      selection.hover(at: CGPoint(x: 100, y: 100))
      #expect(selection.hoveredWindow == browserWindow)

      selection.hover(at: CGPoint(x: 500, y: 300))
      #expect(selection.hoveredWindow == modalDialog)

      selection.begin(at: CGPoint(x: 500, y: 300))
      selection.accept(at: CGPoint(x: 500, y: 300))
      #expect(results.count == 1)
      #expect(try #require(results.first ?? nil).region == modalDialog)
      #expect(try #require(results.first ?? nil).matchedCornerRadius != nil)
    }

    @Test func autoMatchedWindowUsesWindowCornerRadiusWhileManualDragUsesDefault() throws {
      let display = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 300, height: 200), scale: 2)
      let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 400,
                                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                              isPlanar: false, colorSpaceName: .deviceRGB,
                                              bytesPerRow: 0, bitsPerPixel: 0))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      NSColor.darkGray.setFill()
      NSRect(x: 0, y: 0, width: 600, height: 400).fill()
      NSColor.white.setFill()
      NSBezierPath(roundedRect: NSRect(x: 80, y: 60, width: 440, height: 280), xRadius: 32, yRadius: 32).fill()
      NSGraphicsContext.restoreGraphicsState()
      let frozen = try #require(rep.cgImage)
      let windowRect = CGRect(x: 40, y: 30, width: 220, height: 140)

      let selection = RegionSelection(displays: [display], frozenImages: [1: frozen],
                                      windowFrames: [windowRect], cornerStyle: .square)
      var results: [RegionSelection.Result?] = []
      selection.show { results.append($0) }
      defer { selection.cancel() }

      selection.hover(at: CGPoint(x: 150, y: 100))
      #expect(selection.activeCornerRadius >= 14 && selection.activeCornerRadius <= 18)

      selection.begin(at: CGPoint(x: 80, y: 80))
      selection.drag(to: CGPoint(x: 180, y: 140))
      #expect(selection.activeCornerRadius == 0)
      selection.accept(at: CGPoint(x: 180, y: 140))
      #expect(try #require(results.first ?? nil).matchedCornerRadius == nil)
    }
  }
}
