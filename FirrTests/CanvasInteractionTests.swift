import AppKit
import Testing
import SwiftData
import SwiftUI
@testable import Firr

extension NativeApplicationTests {

@MainActor struct CanvasInteractionTests {
  @Test(arguments: [AnnotationTool.rectangle, .circle])
  func shapeFillFollowsDrawingAndSelection(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 120))
    session.tool = tool
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    func draw(at x: CGFloat) throws {
      let start = canvas.viewPoint(CGPoint(x: x, y: 20))
      let end = canvas.viewPoint(CGPoint(x: x + 30, y: 60))
      canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    }

    try draw(at: 20)
    let first = try #require(session.marks.first)
    #expect(first.fillColor == nil)

    let blue = AnnotationColor(red: 0, green: 0, blue: 1)
    session.setShapeFill(blue, for: tool)
    #expect(session.marks.first?.fillColor == blue)
    #expect(session.marks.first?.color == first.color)
    let otherTool: AnnotationTool = tool == .rectangle ? .circle : .rectangle
    #expect(session.preferredShapeFill(for: otherTool) == nil)

    try draw(at: 80)
    #expect(session.marks.map(\.fillColor) == [blue, blue])
    session.tool = .select
    session.setShapeFill(.rainbow, for: .select)
    #expect(session.marks.map(\.fillColor) == [blue, .rainbow])
    #expect(session.preferredShapeFill(for: tool) == .rainbow)
    session.setShapeFill(nil, for: .select)
    #expect(session.marks.map(\.fillColor) == [blue, nil])
    session.undoManager.undo()
    #expect(session.marks.map(\.fillColor) == [blue, .rainbow])
    session.undoManager.undo()
    #expect(session.marks.map(\.fillColor) == [blue, blue])
    session.undoManager.redo()
    #expect(session.marks.map(\.fillColor) == [blue, .rainbow])
    session.undoManager.redo()
    #expect(session.marks.map(\.fillColor) == [blue, nil])
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle, .arrow])
  func escapeImmediatelyAfterDraggingCommitsDrawnMarkAndIgnoresDelayedMouseUp(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 240, height: 180))
    session.tool = tool
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 180),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    let start = canvas.viewPoint(CGPoint(x: 30, y: 30))
    let end = canvas.viewPoint(CGPoint(x: 140, y: 110))
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    // Simulate Escape arriving before mouseUp (e.g. macOS Three-Finger Drag release delay or fast Esc).
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false, keyCode: 53))
    canvas.keyDown(with: escape)

    #expect(session.marks.count == 1)
    #expect(session.marks.first?.tool == tool)
    #expect(session.selectedID == nil)
    #expect(session.tool == .select)

    // Delayed mouseUp arriving afterwards must not duplicate the committed mark.
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.marks.count == 1)
  }

  @Test func escapeWithoutRealDragOrOnNonDrawnToolStillCancelsWithoutCommitting() throws {
    let session = AnnotationSession(image: try image(width: 240, height: 180))
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 180),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    let start = canvas.viewPoint(CGPoint(x: 40, y: 40))
    let tiny = canvas.viewPoint(CGPoint(x: 42, y: 42))
    let end = canvas.viewPoint(CGPoint(x: 140, y: 120))
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false, keyCode: 53))

    // Tiny rectangle drag (< 5px) must not commit on Escape.
    session.tool = .rectangle
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, tiny, canvas: canvas, window: window))
    canvas.keyDown(with: escape)
    canvas.mouseUp(with: try mouse(.leftMouseUp, tiny, canvas: canvas, window: window))
    #expect(session.marks.isEmpty && session.tool == .select)

    // Non-drawn effect/crop tools must still cancel on Escape without applying.
    for tool in [AnnotationTool.crop, .blur] {
      session.tool = tool
      canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
      canvas.keyDown(with: escape)
      canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
      #expect(session.marks.isEmpty && session.document.crop == nil && session.tool == .select)
    }
  }

  @Test func arrowStyleFollowsDrawingSelectionAndCurvedNodeInsertion() throws {
    let oldArrowStyle = Preferences[.annotationArrowStyle]
    defer { Preferences[.annotationArrowStyle] = oldArrowStyle }
    Preferences[.annotationArrowStyle] = .line

    let session = AnnotationSession(
      image: try image(width: 240, height: 160),
      styleDefaults: AnnotationToolStyleDefaults(persistent: true)
    )
    session.tool = .arrow
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 160),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    func drawArrow(y: CGFloat) throws {
      let start = canvas.viewPoint(CGPoint(x: 30, y: y))
      let end = canvas.viewPoint(CGPoint(x: 190, y: y))
      canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    }

    try drawArrow(y: 40)
    #expect(session.marks.first?.resolvedArrowStyle == .line)
    #expect(session.marks.first?.arrowStyle == nil)

    // Switching arrow style while arrow tool is active updates the just-drawn arrow and persists default.
    session.setArrowStyle(.tapered)
    #expect(session.marks.first?.resolvedArrowStyle == .tapered)
    #expect(Preferences[.annotationArrowStyle] == .tapered)

    // Next drawn arrow uses the persisted tapered style.
    try drawArrow(y: 100)
    #expect(session.marks.map(\.resolvedArrowStyle) == [.tapered, .tapered])

    // Double-clicking a tapered arrow in Select mode inserts a curve node.
    session.tool = .select
    let mid = canvas.viewPoint(CGPoint(x: 110, y: 100))
    canvas.mouseDown(with: try mouse(.leftMouseDown, mid, canvas: canvas, window: window, clicks: 2))
    canvas.mouseUp(with: try mouse(.leftMouseUp, mid, canvas: canvas, window: window, clicks: 2))
    #expect(session.marks[1].points.count == 3)
    #expect(session.marks[1].resolvedArrowStyle == .tapered)

    // Undo / redo restores style changes cleanly.
    session.setArrowStyle(.line)
    #expect(session.marks[1].resolvedArrowStyle == .line)
    session.undoManager.undo()
    #expect(session.marks[1].resolvedArrowStyle == .tapered)
    session.undoManager.redo()
    #expect(session.marks[1].resolvedArrowStyle == .line)
  }

  @Test(arguments: [false, true])
  func drawingPastAnEdgeUsesTheUnclampedPointerAndCommitsOnlyOnRelease(_ cancel: Bool) throws {
    let session = AnnotationSession(image: try image(width: 120, height: 80))
    session.tool = .rectangle
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let before = session.document
    let start = CGPoint(x: 90, y: 50)
    let end = CGPoint(x: 145, y: 75)
    let startInView = canvas.viewPoint(start), endInView = canvas.viewPoint(end)
    canvas.mouseDown(with: try mouse(.leftMouseDown, startInView, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, endInView, canvas: canvas, window: window, flags: .shift))
    #expect(session.document == before)
    if cancel {
      canvas.cancelDraft()
      #expect(session.document == before)
    } else {
      canvas.mouseUp(with: try mouse(.leftMouseUp, endInView, canvas: canvas, window: window, flags: .shift))
      let mark = try #require(session.marks.first)
      #expect(mark.rect == CGRect(x: 90, y: 50, width: 55, height: 55))
      #expect(session.bounds.contains(mark.hitBounds))
      #expect(session.bounds.width > 145 && session.bounds.height > 105)
    }
  }

  @Test func rulerCanFinishOnTheWorkspaceBeyondTheCanvas() throws {
    let session = AnnotationSession(image: try image(width: 120, height: 80))
    session.tool = .ruler
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = canvas.viewPoint(CGPoint(x: 90, y: 40))
    let end = canvas.viewPoint(CGPoint(x: 140, y: 40))
    #expect(canvas.bounds.contains(end) && !canvas.imageRect.contains(end))
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window, flags: .option))
    canvas.mouseUp(with: try mouse(.leftMouseUp, start, canvas: canvas, window: window, flags: .option))
    #expect(session.marks.isEmpty && session.bounds.width == 120)
    canvas.mouseDown(with: try mouse(.leftMouseDown, end, canvas: canvas, window: window, flags: .option))
    let mark = try #require(session.marks.first)
    #expect(mark.measuredDistance == 50)
    #expect(session.bounds.width > 140 && session.bounds.contains(mark.hitBounds))
  }

  @Test func drawingStartingOutsideCanvasPreviewsAndCommitsSampledBackground() throws {
    let session = AnnotationSession(image: try image(width: 120, height: 80))
    session.tool = .rectangle
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    let startPoint = CGPoint(x: 140, y: 30)
    let endPoint = CGPoint(x: 180, y: 70)
    let startInView = canvas.viewPoint(startPoint), endInView = canvas.viewPoint(endPoint)
    #expect(!canvas.imageRect.contains(startInView))

    canvas.mouseDown(with: try mouse(.leftMouseDown, startInView, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, endInView, canvas: canvas, window: window))
    let sample = CGPoint(x: 150, y: 10)
    let sourceColor = try #require(ColorSampling.hex(image: session.image, point: CGPoint(x: 119, y: 10)))
    #expect(ColorSampling.hex(image: try renderedCanvas(canvas), point: canvas.viewPoint(sample)) == sourceColor)
    canvas.mouseUp(with: try mouse(.leftMouseUp, endInView, canvas: canvas, window: window))

    let mark = try #require(session.marks.first)
    #expect(mark.tool == .rectangle)
    #expect(session.bounds.width >= 180)
    #expect(!session.document.extensionFills.isEmpty)
    #expect(ColorSampling.hex(image: session.image, point: sample) == sourceColor)
    #expect(session.bounds.contains(mark.hitBounds))
  }

  @Test func drawingStartingTopLeftOutsideCanvasShiftsLayersAndFillsBackground() throws {
    let session = AnnotationSession(image: try image(width: 120, height: 80))
    session.tool = .circle
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    let startPoint = CGPoint(x: -40, y: -30)
    let endPoint = CGPoint(x: -10, y: -5)
    let startInView = canvas.viewPoint(startPoint), endInView = canvas.viewPoint(endPoint)
    #expect(!canvas.imageRect.contains(startInView))

    canvas.mouseDown(with: try mouse(.leftMouseDown, startInView, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, endInView, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, endInView, canvas: canvas, window: window))

    let mark = try #require(session.marks.first)
    #expect(mark.tool == .circle)
    #expect(!session.document.extensionFills.isEmpty)
    #expect(session.bounds.contains(mark.hitBounds))
    let primaryLayer = try #require(session.imageLayers.first)
    #expect(primaryLayer.frame.minX > 0 || primaryLayer.frame.minY > 0)
  }

  @Test(arguments: ["rectangle", "bubble", "tail"], [CGFloat(-45), 345])
  func draggingAnnotationsPastVerticalEdges(_ part: String, _ y: CGFloat) throws {
    let session = AnnotationSession(image: try image(width: 420, height: 300))
    let mark = part == "rectangle"
      ? AnnotationMark(tool: .rectangle, points: [CGPoint(x: 90, y: 80), CGPoint(x: 270, y: 190)])
      : session.makeTextBubble(text: "备注", at: CGPoint(x: 150, y: 130))
    session.add(mark)
    session.tool = .select
    session.select(mark.id)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = canvas
    defer { window.close() }
    let before = session.document
    let start: CGPoint
    if part == "tail" { start = try #require(mark.editableTailTip) }
    else if part == "bubble" { start = CGPoint(x: mark.textBubbleRect.midX, y: mark.textBubbleRect.midY) }
    else { start = CGPoint(x: 135, y: 80) }
    let end = canvas.viewPoint(CGPoint(x: start.x, y: y))
    canvas.mouseDown(with: try mouse(.leftMouseDown, canvas.viewPoint(start), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    let moved = session.marks[0]
    let shift = session.imageLayers[0].frame.minY
    let index = part == "tail" ? 1 : 0
    #expect(abs(moved.points[index].y - shift - mark.points[index].y - (y - start.y)) < 0.1)
    #expect(session.bounds.height > 300)
    #expect(session.bounds.insetBy(dx: -0.01, dy: -0.01).contains(moved.hitBounds))
    session.undoManager.undo()
    #expect(session.document == before)
  }

  @Test(arguments: [false, true])
  func canvasExpansionSamplesEachSideAndPreservesColorsOnExportAndReopen(_ vertical: Bool) throws {
    let context = try #require(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
    context.setFillColor(CGColor(srgbRed: 0.7, green: 0.9, blue: 0.8, alpha: 1))
    context.fill(vertical ? CGRect(x: 0, y: 40, width: 120, height: 40) : CGRect(x: 60, y: 0, width: 60, height: 80))
    let source = try #require(context.makeImage())
    let session = AnnotationSession(image: source)
    let first = vertical ? CGPoint(x: 30, y: -12) : CGPoint(x: -12, y: 30)
    let last = vertical ? CGPoint(x: 80, y: 92) : CGPoint(x: 132, y: 60)
    session.add(AnnotationMark(tool: .rectangle, points: [first, last]))

    let renderer = AnnotationRenderer()
    let originalFrame = try #require(session.imageLayers.first?.frame)
    let firstPixel = vertical ? CGPoint(x: 10, y: 2) : CGPoint(x: 2, y: 10)
    let lastPixel = vertical ? CGPoint(x: 10, y: originalFrame.maxY + 3) : CGPoint(x: originalFrame.maxX + 3, y: 10)
    let firstColor = ColorSampling.hex(image: source, point: firstPixel)
    let lastColor = ColorSampling.hex(image: source, point: vertical ? CGPoint(x: 10, y: 79) : CGPoint(x: 119, y: 10))
    #expect(firstColor != lastColor)
    let exported = try renderer.render(session: session)
    for image in [session.image, exported] {
      #expect(ColorSampling.hex(image: image, point: firstPixel) == firstColor)
      #expect(ColorSampling.hex(image: image, point: lastPixel) == lastColor)
    }

    session.undoManager.undo()
    #expect(session.document.extensionFills.isEmpty)
    session.undoManager.redo()
    let archive = try PropertyListEncoder().encode(session.archive())
    let reopened = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self, from: archive))
    #expect(reopened.document.extensionFills == session.document.extensionFills)
    #expect(ColorSampling.hex(image: reopened.image, point: firstPixel) == firstColor)
    #expect(ColorSampling.hex(image: reopened.image, point: lastPixel) == lastColor)
  }

  @Test(arguments: [false, true])
  func complexCanvasEdgePicksHighestProportionColorAndExplicitBackgroundTakesPrecedence(_ striped: Bool) throws {
    let context = try #require(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let darkSlate = CGColor(srgbRed: 0.16, green: 0.24, blue: 0.36, alpha: 1)
    context.setFillColor(darkSlate)
    context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
    context.clip(to: CGRect(x: 110, y: 0, width: 10, height: 80))
    if striped {
      // Three distinct bands (40% red, 35% green, 25% blue): must pick the 40% dominant band rather than white or channel-median black.
      context.setFillColor(CGColor(srgbRed: 0.80, green: 0.12, blue: 0.16, alpha: 1))
      context.fill(CGRect(x: 110, y: 0, width: 10, height: 32))
      context.setFillColor(CGColor(srgbRed: 0.12, green: 0.72, blue: 0.24, alpha: 1))
      context.fill(CGRect(x: 110, y: 32, width: 10, height: 28))
      context.setFillColor(CGColor(srgbRed: 0.14, green: 0.28, blue: 0.84, alpha: 1))
      context.fill(CGRect(x: 110, y: 60, width: 10, height: 20))
    } else {
      // Non-uniform gradient lingering in dark slate across 55% of the edge before ramping to light gray.
      let gradient = try #require(CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [
          CGColor(srgbRed: 0.16, green: 0.24, blue: 0.36, alpha: 1),
          CGColor(srgbRed: 0.18, green: 0.26, blue: 0.38, alpha: 1),
          CGColor(srgbRed: 0.78, green: 0.80, blue: 0.82, alpha: 1)
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
      ))
      context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 80), options: [])
    }
    let source = try #require(context.makeImage())
    let expectedHex: String
    if striped {
      expectedHex = try #require(ColorSampling.hex(image: source, point: CGPoint(x: 119, y: 70)))
    } else {
      expectedHex = try #require(ColorSampling.edgeBackgroundColor(image: source, edge: .right)?.hexString)
      #expect(expectedHex != "#FFFFFF")
    }

    let session = AnnotationSession(image: source)
    let mark = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 100, y: 30), CGPoint(x: 145, y: 50)])
    session.add(mark)
    let sample = CGPoint(x: 135, y: 10)
    let sampledHex = try #require(ColorSampling.hex(image: session.image, point: sample))
    #expect(sampledHex == expectedHex)
    #expect(sampledHex != "#FFFFFF")

    let blue = AnnotationColor(red: 0, green: 0, blue: 1)
    session.setBackground(blue)
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: sample) == blue.hexString)
    session.undoManager.undo()
    #expect(ColorSampling.hex(image: session.image, point: sample) == expectedHex)
  }

  @Test func partiallyTransparentAndFullyTransparentEdgesResolveDominantOrWhiteFallback() throws {
    let context = try #require(CGContext(data: nil, width: 100, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    // Left half opaque dark background with rounded-corner-like transparent ends (30% transparent, 70% dark).
    context.setFillColor(CGColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1))
    context.fill(CGRect(x: 0, y: 12, width: 50, height: 56))
    // Right edge completely transparent.
    let source = try #require(context.makeImage())
    let darkHex = try #require(ColorSampling.hex(image: source, point: CGPoint(x: 2, y: 40)))

    let session = AnnotationSession(image: source)
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: -20, y: 30), CGPoint(x: 120, y: 50)]))
    let leftSample = CGPoint(x: 2, y: 10)
    let rightSample = CGPoint(x: 130, y: 10)
    #expect(ColorSampling.hex(image: session.image, point: leftSample) == darkHex)
    #expect(ColorSampling.hex(image: session.image, point: rightSample) == "#FFFFFF")
  }

  @Test func legacyCanvasExpansionReopensWithItsOriginalWhiteFill() throws {
    let session = AnnotationSession(image: try image())
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 100, y: 30), CGPoint(x: 145, y: 50)]))
    var legacy = session.document
    legacy.canvasWhiteRegions = legacy.extensionFills.map(\.rect)
    legacy.canvasExtensionFills = nil
    let current = try session.archive()
    let oldArchive = CanvasArchive(primaryID: current.primaryID, resources: current.resources, timeline: [legacy], index: 0)
    let data = try PropertyListEncoder().encode(oldArchive)
    let reopened = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self, from: data))
    #expect(ColorSampling.hex(image: reopened.image, point: CGPoint(x: 135, y: 10)) == "#FFFFFF")
  }

  @Test func drawingOutsideCanvasMaintainsVisualStabilityWithoutJitter() throws {
    let session = AnnotationSession(image: try image(width: 120, height: 80))
    session.tool = .arrow
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    let primaryLayerBefore = try #require(session.imageLayers.first)
    let viewPosBefore = canvas.viewPoint(primaryLayerBefore.frame.origin)

    // 1. Draw arrow starting top-left outside canvas
    let start1 = canvas.viewPoint(CGPoint(x: -40, y: -30))
    let end1 = canvas.viewPoint(CGPoint(x: 20, y: 20))
    canvas.mouseDown(with: try mouse(.leftMouseDown, start1, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end1, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end1, canvas: canvas, window: window))

    let primaryLayerAfter1 = try #require(session.imageLayers.first)
    let viewPosAfter1 = canvas.viewPoint(primaryLayerAfter1.frame.origin)
    #expect(abs(viewPosAfter1.x - viewPosBefore.x) < 0.001)
    #expect(abs(viewPosAfter1.y - viewPosBefore.y) < 0.001)

    // 2. Draw another arrow starting bottom-right outside canvas
    let start2 = canvas.viewPoint(CGPoint(x: 180, y: 140))
    let end2 = canvas.viewPoint(CGPoint(x: 80, y: 50))
    canvas.mouseDown(with: try mouse(.leftMouseDown, start2, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end2, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end2, canvas: canvas, window: window))

    let primaryLayerAfter2 = try #require(session.imageLayers.first)
    let viewPosAfter2 = canvas.viewPoint(primaryLayerAfter2.frame.origin)
    #expect(abs(viewPosAfter2.x - viewPosBefore.x) < 0.001)
    #expect(abs(viewPosAfter2.y - viewPosBefore.y) < 0.001)
  }

  @Test func strokeCrossingTheEdgeExpandsCanvasEvenWithBothEndpointsInside() throws {
    let session = AnnotationSession(image: try image(width: 120, height: 80))
    session.add(AnnotationMark(tool: .line, points: [CGPoint(x: 20, y: 2), CGPoint(x: 100, y: 2)], width: 12))
    let mark = try #require(session.marks.first)
    #expect(session.bounds.contains(mark.hitBounds))
    #expect(session.imageLayers.first?.frame.minY == 4)
    session.undoManager.undo()
    #expect(session.bounds.height == 80)
    session.undoManager.redo()
    #expect(session.bounds.contains(mark.hitBounds))
  }

  @Test(arguments: [false, true])
  func canvasExpansionFitsTheViewport(_ initiallyFit: Bool) throws {
    let session = AnnotationSession(image: try image(width: 120, height: 80))
    session.updateViewport(size: CGSize(width: 240, height: 160), backingScale: 1)
    if initiallyFit { session.zoomToFit() } else { session.applyInitialZoom(2) }
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 90, y: 30), CGPoint(x: 150, y: 55)]))
    #expect(session.bounds.width > 150)
    #expect(session.zoom == 0 && session.pan == .zero)
    #expect(abs(session.bounds.width * session.displayScale - 240) < 0.001)
    session.updateViewport(size: CGSize(width: 120, height: 160), backingScale: 1)
    #expect(abs(session.bounds.width * session.displayScale - 120) < 0.001)
  }

  @Test(arguments: [AnnotationTool.arrow, .text])
  func marqueeRetainsItsShadeAndBoundsWhenItContainsAMark(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(.white, width: 200, height: 200))
    let origin = CGPoint(x: 65, y: 65)
    let points = tool == .text ? [origin] : [origin, CGPoint(x: 120, y: 120)]
    var mark = AnnotationMark(tool: tool, points: points, text: "Note")
    if tool == .text {
      mark.textBubble = true
      mark.textSize = 24
    }
    session.add(mark)
    session.tool = .select
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    func red(at point: CGPoint, in bitmap: NSBitmapImageRep) throws -> CGFloat {
      let sample = canvas.viewPoint(point)
      return try #require(bitmap.colorAt(x: Int(sample.x), y: Int(sample.y))?.usingColorSpace(.deviceRGB)).redComponent
    }

    session.select(mark.id)
    let baseline = NSBitmapImageRep(cgImage: try renderedCanvas(canvas))
    let outside = CGPoint(x: 180, y: 20)
    let inside = CGPoint(x: 125, y: 100)
    let unshadedOutside = try red(at: outside, in: baseline)
    let unshadedInside = try red(at: inside, in: baseline)
    #expect(unshadedOutside > 0.96)
    let marquee = CGRect(x: 10, y: 10, width: 155, height: 150)
    let start = CGPoint(x: marquee.maxX, y: marquee.maxY)
    let marqueeStart = canvas.viewPoint(start)
    let marqueeEnd = canvas.viewPoint(marquee.origin)
    #expect(canvas.rotationCursor(at: marqueeStart) == nil)
    #expect(canvas.shapeNodeCursor(at: marqueeStart) == nil)
    #expect(session.selectableHits(at: start).isEmpty)
    canvas.mouseDown(with: try mouse(.leftMouseDown, marqueeStart, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, marqueeEnd, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, marqueeEnd, canvas: canvas, window: window))

    #expect(session.selectedMarkIDs == [mark.id])
    #expect(session.selectionRegion == marquee)
    let rendered = NSBitmapImageRep(cgImage: try renderedCanvas(canvas))
    let shadedOutside = try red(at: outside, in: rendered)
    let selectedInside = try red(at: inside, in: rendered)
    #expect(shadedOutside < unshadedOutside - 0.04)
    #expect(abs(selectedInside - unshadedInside) < 0.01)
  }

  @Test func stepToolCanBePlacedOutsideImageAndExpandsCanvas() throws {
    let session = AnnotationSession(image: try image(width: 120, height: 80))
    session.tool = .step
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    let outsidePoint = CGPoint(x: 150, y: 40)
    let viewPoint = canvas.viewPoint(outsidePoint)
    #expect(!canvas.imageRect.contains(viewPoint))

    canvas.mouseDown(with: try mouse(.leftMouseDown, viewPoint, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, viewPoint, canvas: canvas, window: window))

    let mark = try #require(session.marks.first)
    #expect(mark.tool == .step)
    #expect(!session.document.extensionFills.isEmpty)
    #expect(session.bounds.contains(mark.hitBounds))
    #expect(session.bounds.width >= 150)
  }

  @Test func nonExtendingToolsOutsideImageDoNotExpandCanvas() throws {
    let session = AnnotationSession(image: try image(width: 120, height: 80))
    session.tool = .blur
    session.applyInitialZoom(1)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    let startPoint = CGPoint(x: 150, y: 40)
    let endPoint = CGPoint(x: 180, y: 60)
    let startInView = canvas.viewPoint(startPoint), endInView = canvas.viewPoint(endPoint)
    #expect(!canvas.imageRect.contains(startInView))

    canvas.mouseDown(with: try mouse(.leftMouseDown, startInView, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, endInView, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, endInView, canvas: canvas, window: window))

    #expect(session.marks.isEmpty)
    #expect(session.document.extensionFills.isEmpty)
    #expect(session.bounds.width == 120 && session.bounds.height == 80)
  }

  @Test func shapeNodeCursorHasWhiteFillAndAnOpaqueDarkOutline() throws {
    let image = AnnotationCanvas.shapeNodeCursor.image
    let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let bitmap = NSBitmapImageRep(cgImage: cgImage)
    var white = 0, dark = 0
    for y in 0..<bitmap.pixelsHigh {
      for x in 0..<bitmap.pixelsWide {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.9 else { continue }
        if min(color.redComponent, color.greenComponent, color.blueComponent) > 0.9 { white += 1 }
        if max(color.redComponent, color.greenComponent, color.blueComponent) < 0.3 { dark += 1 }
      }
    }
    #expect(white > 10 && dark > 5)
    #expect(AnnotationCanvas.shapeNodeCursor.hotSpot == NSPoint(x: 1.5, y: 1.5))
  }

  @Test(arguments: [AnnotationTool.rectangle, .arrow, .ruler, .step], [false, true])
  func shapeNodeDragUsesWhiteCursorAndResetsAfterReleaseOrCancel(_ tool: AnnotationTool, _ cancel: Bool) throws {
    let session = AnnotationSession(image: try image(width: 400, height: 300))
    let mark = AnnotationMark(tool: tool, points: [CGPoint(x: 120, y: 100), CGPoint(x: 220, y: 180)])
    session.add(mark); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { canvas.cancelDraft(); window.close() }
    let start: CGPoint
    if tool == .step { start = try #require(mark.editableTailTip) }
    else if tool == .rectangle {
      start = session.selectionHandlePosition(.topLeft, in: try #require(session.selectionWireframeBounds))
    } else { start = try #require(mark.points.first) }
    let before = session.document
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    #expect(canvas.isManipulatingShapeNode && NSCursor.current === AnnotationCanvas.shapeNodeCursor)
    let end = CGPoint(x: start.x + 20, y: start.y + 15)
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    #expect(NSCursor.current === AnnotationCanvas.shapeNodeCursor)
    if cancel { canvas.cancelDraft() }
    else { canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window)) }
    #expect(!canvas.isManipulatingShapeNode && NSCursor.current !== AnnotationCanvas.shapeNodeCursor)
    if cancel { #expect(session.document == before) }
  }

  @Test(arguments: [UInt16(51), UInt16(117)], [false, true])
  func selectRegionDeleteRestoresBackgroundThroughCanvasAndWindow(_ key: UInt16, _ throughWindow: Bool) async throws {
    let session = AnnotationSession(image: try image(.red, width: 120, height: 80))
    let mark = AnnotationMark(tool: .line, points: [CGPoint(x: 10, y: 40), CGPoint(x: 110, y: 40)],
      color: AnnotationColor(.blue), width: 8)
    session.add(mark); session.tool = .select
    let original = session.document
    let controller = AnnotationWindowController(session: session, onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    session.selectRegion(CGRect(x: 40, y: 20, width: 40, height: 40))
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
      isARepeat: false, keyCode: key))
    if throughWindow { window.sendEvent(event) }
    else { AnnotationCanvas(session: session, renderer: AnnotationRenderer()).keyDown(with: event) }
    await session.imageRepairTask?.value
    let output = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 60, y: 40)) == "#FF0000")
    #expect(output.width == 120 && output.height == 80)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 20, y: 40)) == "#0000FF")
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 100, y: 60)) == "#FF0000")
    #expect(session.marks.count == 1 && session.marks[0].id == mark.id)
    #expect(session.selectionRegion == nil && session.selectedMarkIDs.isEmpty)
    let deleted = session.document
    session.undoManager.undo(); #expect(session.document == original)
    session.undoManager.redo(); #expect(session.document == deleted)
    let restored = try AnnotationSession(archive: session.archive())
    #expect(restored.document == deleted)
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: restored), point: CGPoint(x: 60, y: 40)) == "#FF0000")
    // Deletion affects existing content only; later marks can occupy the cleared region.
    session.add(AnnotationMark(tool: .line, points: [CGPoint(x: 45, y: 40), CGPoint(x: 75, y: 40)],
      color: AnnotationColor(.green), width: 8))
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: CGPoint(x: 60, y: 40)) == "#00FF00")
  }

  @Test func regionDeleteRepairsAllOverlappingImagesAndSurvivesCrop() throws {
    let session = AnnotationSession(image: try image(.red, width: 120, height: 80))
    try session.append(image(.blue, width: 120, height: 80))
    session.selectedImageIDs = [session.imageLayers[1].id]
    session.moveSelection(by: CGSize(width: -80, height: 0))
    session.selectRegion(CGRect(x: 50, y: 20, width: 40, height: 40)); session.tool = .select
    session.deleteSelection()
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: CGPoint(x: 60, y: 30)) == "#0000FF")
    #expect(ColorSampling.hex(image: session.image, point: CGPoint(x: 60, y: 30)) == "#0000FF")
    for layer in session.imageLayers {
      let source = try #require(session.sourceImages[layer.id])
      #expect(ColorSampling.hex(image: source, point: CGPoint(x: layer.frame.minX == 0 ? 60 : 20, y: 30)) ==
        (layer.frame.minX == 0 ? "#FF0000" : "#0000FF"))
    }
    session.selectRegion(CGRect(x: 70, y: 30, width: 40, height: 40)); session.deleteSelection()
    // Overlapping removals must not restore their intersection.
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: CGPoint(x: 80, y: 40)) == "#0000FF")
    session.cropImages(to: CGRect(x: 10, y: 10, width: 130, height: 60))
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: CGPoint(x: 60, y: 30)) == "#0000FF")
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: CGPoint(x: 120, y: 40)) == "#0000FF")
  }

  @Test func regionDeleteKeepsRotatedRepairsWithObjectsAndObjectDeleteStillRemovesEffects() throws {
    let session = AnnotationSession(image: try image(.red, width: 120, height: 120))
    var doc = session.document
    doc.layers = session.imageLayers; doc.layers[0].rotation = 45; doc.canvasSize = session.bounds.size
    session.replaceDocument(doc, name: "Rotate")
    session.tool = .select; session.selectRegion(CGRect(x: 50, y: 50, width: 20, height: 20))
    session.deleteSelection()
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: CGPoint(x: 60, y: 60)) == "#FF0000")
    session.selectedImageIDs = [session.imageLayers[0].id]; session.moveSelection(by: CGSize(width: 10, height: 0))
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: CGPoint(x: 70, y: 60)) == "#FF0000")
    session.selectRegion(CGRect(x: 10, y: 10, width: 20, height: 20)); session.applyBlurToSelection(intensity: 10)
    session.tool = .select
    let masks = session.document.layers
    session.deleteSelection()
    #expect(session.marks.isEmpty && session.document.layers == masks)
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle, .blur, .pixelate, .erase, .spotlight, .text, .ruler], [false, true])
  func regionDeleteClipsExistingMarksAndMagnifiers(_ tool: AnnotationTool, _ rotated: Bool) throws {
    let session = AnnotationSession(image: try image(.white, width: 160, height: 120))
    var mark = AnnotationMark(tool: tool, points: [CGPoint(x: 10, y: 30), CGPoint(x: 140, y: 90)],
      width: 8, text: "Selection content", fontSize: 24)
    if tool == .rectangle { mark.magnification = 2 }
    mark.rotation = rotated ? 25 : 0
    session.add(mark); session.tool = .select
    let before = try AnnotationRenderer().render(session: session)
    session.selectRegion(CGRect(x: 60, y: 40, width: 40, height: 40)); session.deleteSelection()
    let output = try AnnotationRenderer().render(session: session)
    for x in [65, 80, 95] {
      for y in [45, 60, 75] {
        #expect(ColorSampling.hex(image: output, point: CGPoint(x: x, y: y)) == "#FFFFFF")
        #expect(session.annotationHits(at: CGPoint(x: x, y: y)).isEmpty)
      }
    }
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 20, y: 100)) ==
      ColorSampling.hex(image: before, point: CGPoint(x: 20, y: 100)))
  }

  @Test(arguments: [false, true])
  func regionDeleteRemovesScreenshotTextAndRestoresItsBackground(_ gray: Bool) throws {
    let source = try deletionFixture(background: gray ? NSColor(white: 0.8, alpha: 1) : .white)
    let session = AnnotationSession(image: source)
    session.add(AnnotationMark(tool: .line, points: [CGPoint(x: 10, y: 55), CGPoint(x: 140, y: 55)],
      color: AnnotationColor(.red), width: 4))
    session.tool = .select
    let renderer = AnnotationRenderer(), original = session.document, index = session.timelineIndex
    let before = try renderer.render(session: session)
    let area = CGRect(x: 30, y: 25, width: 85, height: 55)
    session.selectRegion(area); session.deleteSelection()
    let after = try renderer.render(session: session)
    let background = ColorSampling.hex(image: source, point: CGPoint(x: 5, y: 5))
    #expect(ColorSampling.hex(image: before, point: CGPoint(x: 70, y: 55)) != background)
    for y in stride(from: 0, to: 120, by: 5) {
      for x in stride(from: 0, to: 160, by: 5) {
        let point = CGPoint(x: x, y: y)
        #expect(ColorSampling.hex(image: after, point: point) ==
          (area.contains(point) ? background : ColorSampling.hex(image: before, point: point)))
      }
    }
    #expect(after.width == 160 && after.height == 120 && session.document.crop == nil)
    #expect(session.timelineIndex == index + 1 && session.imageLayers.count == 1)
    let repaired = session.document
    session.undoManager.undo(); #expect(session.document == original)
    #expect(try AnnotationRenderer.pngData(for: renderer.render(session: session)) == AnnotationRenderer.pngData(for: before))
    session.undoManager.redo(); #expect(session.document == repaired)
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(try AnnotationRenderer.pngData(for: renderer.render(session: reopened)) == AnnotationRenderer.pngData(for: after))
    session.selectRegion(CGRect(x: 45, y: 30, width: 80, height: 55)); session.deleteSelection()
    #expect(ColorSampling.hex(image: try renderer.render(session: session), point: CGPoint(x: 70, y: 55)) == background)
  }

  @Test(arguments: [UInt16(51), UInt16(117)], [false, true])
  func selectDeleteWithoutSelectionIsANoopAndSelectedImageDeletionWorks(_ key: UInt16, _ throughWindow: Bool) throws {
    let session = AnnotationSession(image: try image(.white))
    session.tool = .select; session.select(nil)
    let controller = AnnotationWindowController(session: session, onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
      isARepeat: false, keyCode: key))
    let original = session.document, index = session.timelineIndex, resources = session.resources
    if throughWindow { window.sendEvent(event) } else { canvas.keyDown(with: event) }
    #expect(session.document == original && session.timelineIndex == index && session.resources == resources)
    try session.append(image(.blue, width: 30, height: 30))
    let selected = session.imageLayers[1].id
    session.selectedID = nil; session.selectedIDs = []; session.selectedImageIDs = [selected]
    let withImage = session.document
    if throughWindow { window.sendEvent(event) } else { canvas.keyDown(with: event) }
    #expect(session.imageLayers.count == 1 && session.imageLayers[0].id == session.primaryID)
    #expect(session.document.canvasSize == withImage.canvasSize)
    session.undoManager.undo(); #expect(session.document == withImage)
  }

  @Test func regionRepairUsesRotatedScaledSourceCoordinatesAndKeepsOutsidePixels() throws {
    let session = AnnotationSession(image: try deletionFixture(background: .white))
    var doc = session.document
    doc.layers = [CanvasImageLayer(id: session.primaryID, frame: CGRect(x: 20, y: 10, width: 96, height: 72), rotation: 45)]
    doc.canvasSize = session.bounds.size
    session.replaceDocument(doc, name: "Fixture")
    let renderer = AnnotationRenderer(), before = try renderer.render(session: session)
    let area = CGRect(x: 40, y: 25, width: 50, height: 40)
    session.tool = .select; session.selectRegion(area); session.deleteSelection()
    print("DEBUG: session.message: '\(session.message)'")
    print("DEBUG: imageLayers count: \(session.imageLayers.count)")
    if let layer = session.imageLayers.first {
      print("DEBUG: layer ID: \(layer.id), hasSource: \(session.sourceImages[layer.id] != nil)")
      if let src = session.sourceImages[layer.id] {
        print("DEBUG: color at source (68, 57): \(String(describing: ColorSampling.hex(image: src, point: CGPoint(x: 68, y: 57))))")
      }
    }
    let after = try renderer.render(session: session)
    print("DEBUG: color at before (64, 40): \(String(describing: ColorSampling.hex(image: before, point: CGPoint(x: 64, y: 40))))")
    print("DEBUG: color at after (64, 40): \(String(describing: ColorSampling.hex(image: after, point: CGPoint(x: 64, y: 40))))")
    #expect(ColorSampling.hex(image: before, point: CGPoint(x: 64, y: 40)) != "#FFFFFF")
    #expect(ColorSampling.hex(image: after, point: CGPoint(x: 64, y: 40)) == "#FFFFFF")
    for y in stride(from: 0, to: 120, by: 5) {
      for x in stride(from: 0, to: 160, by: 5) {
        let point = CGPoint(x: x, y: y)
        if !area.insetBy(dx: -2, dy: -2).contains(point) {
          #expect(ColorSampling.hex(image: after, point: point) == ColorSampling.hex(image: before, point: point))
        }
      }
    }
    let layer = try #require(session.imageLayers.first)
    #expect(layer.frame == doc.layers[0].frame && layer.rotation == 45 && layer.contentMask == nil)
    session.selectedImageIDs = [layer.id]; session.moveSelection(by: CGSize(width: 10, height: 0))
    #expect(ColorSampling.hex(image: try renderer.render(session: session), point: CGPoint(x: 74, y: 40)) == "#FFFFFF")
  }

  @Test(arguments: [false, true])
  func regionRepairPreservesSourceTransparencyAndEarlierDeletionMasks(_ transparent: Bool) throws {
    let session = AnnotationSession(image: try deletionFixture(background: transparent ? .clear : .white))
    var doc = session.document
    doc.layers = session.imageLayers; doc.canvasSize = session.bounds.size
    var mask = CanvasContentMask()
    mask.remove(CGRect(x: 5, y: 5, width: 15, height: 15), from: doc.layers[0].frame, rotation: 0,
      center: CGPoint(x: 80, y: 60))
    doc.layers[0].contentMask = mask
    session.replaceDocument(doc, name: "Legacy mask")
    session.tool = .select; session.selectRegion(CGRect(x: 30, y: 25, width: 85, height: 55)); session.deleteSelection()
    let reopened = try AnnotationSession(archive: session.archive())
    let result = try AnnotationRenderer().render(session: reopened)
    #expect(reopened.imageLayers[0].contentMask == mask)
    #expect(ColorSampling.hex(image: result, point: CGPoint(x: 10, y: 10)) == nil)
    #expect(ColorSampling.hex(image: result, point: CGPoint(x: 70, y: 55)) == (transparent ? nil : "#FFFFFF"))
  }

  @Test func regionDeleteRemovesSpotlightShadeOutsideItsOpening() throws {
    let session = AnnotationSession(image: try image(.white, width: 160, height: 120))
    session.add(AnnotationMark(tool: .spotlight, points: [CGPoint(x: 60, y: 40), CGPoint(x: 110, y: 90)], width: 2))
    let renderer = AnnotationRenderer(), before = try renderer.render(session: session)
    session.tool = .select; session.selectRegion(CGRect(x: 5, y: 5, width: 25, height: 25)); session.deleteSelection()
    let after = try renderer.render(session: session)
    #expect(ColorSampling.hex(image: after, point: CGPoint(x: 15, y: 15)) == "#FFFFFF")
    #expect(ColorSampling.hex(image: after, point: CGPoint(x: 40, y: 15)) == ColorSampling.hex(image: before, point: CGPoint(x: 40, y: 15)))
  }

  @Test func regionDeleteRepairsEachOverlappingSourceAndPublishesAtomically() throws {
    let session = AnnotationSession(image: try deletionFixture(background: .red))
    try session.append(deletionFixture(background: .blue))
    session.selectedImageIDs = [session.imageLayers[1].id]
    session.moveSelection(by: CGSize(width: -120, height: 0))
    let area = CGRect(x: 25, y: 20, width: 115, height: 70)
    session.tool = .select; session.selectRegion(area); session.deleteSelection()
    for (index, layer) in session.imageLayers.enumerated() {
      let source = try #require(session.sourceImages[layer.id])
      #expect(ColorSampling.hex(image: source, point: CGPoint(x: 70, y: 55)) == (index == 0 ? "#FF0000" : "#0000FF"))
    }
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: CGPoint(x: 110, y: 55)) == "#0000FF")
    var invalid = session.document
    invalid.layers.append(CanvasImageLayer(id: UUID(), frame: session.bounds))
    session.replaceDocument(invalid, name: "Missing resource fixture")
    session.message = ""
    let resources = session.resources, index = session.timelineIndex, sourceIDs = Set(session.sourceImages.keys)
    session.selectRegion(area); session.deleteSelection()
    #expect(session.document == invalid && session.timelineIndex == index && session.resources == resources)
    #expect(Set(session.sourceImages.keys) == sourceIDs && session.selectionRegion == area && !session.message.isEmpty)
  }

  private func deletionFixture(background: NSColor) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: 120); context.scaleBy(x: 1, y: -1)
    context.setFillColor(background.cgColor); context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    ("删除文字" as NSString).draw(at: CGPoint(x: 35, y: 32),
      withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    context.setFillColor(NSColor.black.cgColor); context.fill(CGRect(x: 60, y: 45, width: 20, height: 20))
    return try #require(context.makeImage())
  }

  @Test(arguments: [0.0, -Double.pi / 2, Double.pi, -Double.pi / 4], [0.0, 35.0])
  func newStepUsesTheLastCommittedVisibleTailDirection(_ angle: Double, _ rotation: Double) throws {
    let session = AnnotationSession(image: try image(width: 500, height: 400))
    var old = session.makeStep(at: CGPoint(x: 120, y: 120)); old.rotation = rotation
    session.add(old)
    session.moveStepTail(old.id, to: CGPoint(x: 120 + cos(angle) * 80, y: 120 + sin(angle) * 80))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.select(nil); session.tool = .step
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 300, y: 250), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 300, y: 250), canvas: canvas, window: window))
    #expect(session.marks.count == 2 && session.marks[1].number == 2 && session.selectedMarkIDs == [session.marks[1].id])
    for mark in [session.marks[1], session.makeStep(at: CGPoint(x: 4, y: 4))] {
      let tip = try #require(mark.stepTailTip), center = mark.rotationCenter
      let dx = tip.x - center.x, dy = tip.y - center.y
      #expect((dx * cos(angle) + dy * sin(angle)) / hypot(dx, dy) > 0.999999)
      let geometry = mark.stepTailGeometry(toward: mark.stepLocalTailTip)
      #expect(abs(hypot(geometry.tip.x - geometry.anchor.x, geometry.tip.y - geometry.anchor.y) - mark.stepTailLength) < 0.001)
    }
  }

  @Test func stepDirectionStaysInItsCanvasAndIgnoresLegacyPreferencesPreviewsAndNotes() throws {
    let key = Preferences.Key<String>("firr.annotationStepTailAngle", default: "", store: Preferences.Keys.annotationAlwaysOnTop.store)
    let saved = Preferences[key]
    defer { Preferences[key] = saved }
    Preferences[key] = String(Double.pi)
    let session = AnnotationSession(image: try image(width: 500, height: 400))
    let other = AnnotationSession(image: try image(width: 500, height: 400))
    let origin = CGPoint(x: 200, y: 200)
    let defaultTip = try #require(session.makeStep(at: origin).stepTailTip)
    #expect(defaultTip.x < origin.x && defaultTip.y > origin.y)
    let step = session.makeStep(at: CGPoint(x: 120, y: 120)); session.add(step)
    session.moveStepTail(step.id, to: CGPoint(x: 40, y: 120))
    let committedTip = try #require(session.makeStep(at: origin).stepTailTip)
    #expect(committedTip.x < origin.x && abs(committedTip.y - origin.y) < 0.001)
    _ = session.stepTailDocument(for: step.id, to: CGPoint(x: 120, y: 40))
    #expect(session.makeStep(at: origin).stepTailTip == committedTip)
    var note = AnnotationMark(tool: .text, points: [CGPoint(x: 200, y: 120), CGPoint(x: 260, y: 200)], text: "Note")
    note.textBubble = true; session.add(note); session.moveStepTail(note.id, to: CGPoint(x: 250, y: 250))
    session.tool = .select; session.tool = .step
    #expect(session.makeStep(at: origin).stepTailTip == committedTip)
    let fresh = AnnotationSession(image: try image(width: 500, height: 400))
    let restored = try AnnotationSession(archive: session.archive())
    for canvas in [other, fresh, restored] {
      let tip = try #require(canvas.makeStep(at: origin).stepTailTip)
      let dx = tip.x - origin.x, dy = tip.y - origin.y
      #expect(dx < 0 && dy > 0 && abs(dx + dy) < 0.001)
    }
    #expect(restored.marks.first?.stepTailTip == session.marks.first?.stepTailTip)
    #expect(Preferences[key] == String(Double.pi))
  }
  @Test(arguments: [AnnotationTool.circle, .rectangle], [0.0, 35.0])
  func closedShapeNodesFollowThePaintedPerimeterAndDragWithoutJumping(_ tool: AnnotationTool, _ rotation: Double) throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    var mark = AnnotationMark(tool: tool, points: [CGPoint(x: 180, y: 140), CGPoint(x: 380, y: 220)], width: 6)
    mark.rotation = rotation; session.add(mark); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { canvas.cancelDraft(); window.close() }
    let rect = try #require(session.selectionWireframeBounds)
    let outline = try #require(mark.selectionOutline)
    let perimeter = outline.copy(strokingWithWidth: 1, lineCap: .round, lineJoin: .round, miterLimit: 10)
    for handle in CanvasResizeHandle.allCases {
      #expect(perimeter.contains(session.selectionHandlePosition(handle, in: rect)))
    }
    let start = session.selectionHandlePosition(.bottomRight, in: rect)
    let fixed = session.selectionHandlePosition(.topLeft, in: rect)
    let before = session.document, index = session.timelineIndex
    // Press slightly off-center: a click or a zero-distance drag must not alter geometry.
    let pressed = CGPoint(x: start.x + 2, y: start.y - 2)
    canvas.mouseDown(with: try mouse(.leftMouseDown, pressed, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, pressed, canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index)
    let target = CGPoint(x: fixed.x + (start.x - fixed.x) * 1.5 + 2,
                         y: fixed.y + (start.y - fixed.y) * 1.5 - 2)
    canvas.mouseDown(with: try mouse(.leftMouseDown, pressed, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, target, canvas: canvas, window: window))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, target, canvas: canvas, window: window))
    let changed = try #require(session.marks.first)
    #expect(abs(changed.rect.width - mark.rect.width * 1.5) < 0.001)
    #expect(abs(changed.width - 9) < 0.001 && changed.rotation == rotation)
    let afterFixed = changed.outlineHandlePosition(.topLeft)
    #expect(hypot(afterFixed.x - fixed.x, afterFixed.y - fixed.y) < 0.001)
    #expect(session.timelineIndex == index + 1)
    session.undoManager.undo(); #expect(session.document == before)
    session.undoManager.redo(); #expect(session.marks.first == changed)
  }

  @Test(arguments: [AnnotationTool.circle, .rectangle], [NSAppearance.Name.aqua, .darkAqua])
  func closedShapeSelectionHasNoShadeAndNodesHugTheContour(_ tool: AnnotationTool, _ appearance: NSAppearance.Name) throws {
    let session = AnnotationSession(image: try image(.white, width: 500, height: 300))
    session.add(AnnotationMark(tool: tool, points: [CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 200)], width: 3))
    session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: appearance); window.contentView = canvas
    defer { window.close() }
    canvas.layoutSubtreeIfNeeded()
    let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
    canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
    func brightness(_ point: CGPoint) throws -> CGFloat {
      let p = CGPoint(x: canvas.imageRect.minX + point.x * canvas.imageRect.width / 500,
                      y: canvas.imageRect.minY + point.y * canvas.imageRect.width / 500)
      let factor = CGFloat(bitmap.pixelsWide) / canvas.bounds.width
      return try #require(bitmap.colorAt(x: Int(p.x * factor), y: Int(p.y * factor))?.usingColorSpace(.deviceRGB)).redComponent
    }
    #expect(try brightness(CGPoint(x: 250, y: 150)) > 0.95)
    #expect(try brightness(CGPoint(x: 50, y: 50)) > 0.95)
    let rect = try #require(session.selectionWireframeBounds)
    for handle in CanvasResizeHandle.allCases {
      #expect(try brightness(session.selectionHandlePosition(handle, in: rect)) > 0.9)
    }
    try recordPromptPreview(window: window, name: "contour-\(tool.rawValue)-\(appearance.rawValue)")
  }

  @Test(arguments: [0.5, 2.0])
  func contourNodeHitTestingAndCancellationFollowZoomAndPan(_ zoom: Double) throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    session.add(AnnotationMark(tool: .circle, points: [CGPoint(x: 250, y: 170), CGPoint(x: 350, y: 230)], width: 3))
    session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(zoom * session.backingScaleFactor); session.pan = CGSize(width: 12, height: -8)
    let rect = try #require(session.selectionWireframeBounds)
    let start = session.selectionHandlePosition(.topLeft, in: rect)
    let fixed = session.selectionHandlePosition(.bottomRight, in: rect)
    let target = CGPoint(x: fixed.x + (start.x - fixed.x) * 1.25, y: fixed.y + (start.y - fixed.y) * 1.25)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * zoom, y: canvas.imageRect.minY + point.y * zoom)
    }
    let before = session.document, index = session.timelineIndex
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(start), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, local(target), canvas: canvas, window: window))
    canvas.cancelOperation(nil)
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(target), canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index)
    session.select(session.marks[0].id)
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(start), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, local(target), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(target), canvas: canvas, window: window))
    #expect(abs(session.marks[0].rect.width - 125) < 0.001)
    #expect(session.timelineIndex == index + 1)
  }

  @Test(arguments: PrivacyRedactionKind.allCases)
  func privacyProgressPreservesTheImageSizeAndZoomPixels(_ kind: PrivacyRedactionKind) async throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 300))
    let controller = AnnotationWindowController(session: session, onClose: {})
    let window = try #require(controller.window)
    window.setContentSize(NSSize(width: 1200, height: 400))
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    func statusPixels() throws -> Data {
      let view = try #require(window.contentView)
      view.layoutSubtreeIfNeeded()
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
      let image = try #require(bitmap.cgImage)
      let strip = try #require(image.cropping(to: CGRect(x: CGFloat(bitmap.pixelsWide) - 120 * scale, y: 0,
        width: 120 * scale, height: 48 * scale)))
      return try #require(NSBitmapImageRep(cgImage: strip).representation(using: .png, properties: [:]))
    }
    try await Task.sleep(for: .milliseconds(60))
    _ = try statusPixels()
    try await Task.sleep(for: .milliseconds(40))
    let idle = try statusPixels()
    #expect(!idle.isEmpty)
    session.privacyDetectionKind = kind; session.isDetectingPrivacy = true
    try await Task.sleep(for: .milliseconds(60))
    #expect(try statusPixels() == idle)
    try recordPromptPreview(window: window, name: "privacy-progress-" + kind.rawValue)
    session.cancelPrivacyRedaction()
    try await Task.sleep(for: .milliseconds(40))
    #expect(session.privacyDetectionKind == nil && !session.isDetectingPrivacy)
    #expect(try statusPixels() == idle)
  }

  @Test func committedNoteCanBeDraggedImmediatelyAfterTextInput() throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { canvas.cancelDraft(); window.close() }
    session.tool = .text
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 100, y: 100), canvas: canvas, window: window))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try #require(field.currentEditor() as? NSTextView)
    field.stringValue = "输入后移动备注"; editor.string = field.stringValue
    #expect(canvas.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(!session.isEditingAnnotation && session.tool == .select)
    let original = try #require(session.marks.first)
    let start = CGPoint(x: original.textBubbleRect.midX, y: original.textBubbleRect.midY)
    let end = CGPoint(x: start.x + 35, y: start.y + 25)
    let time = ProcessInfo.processInfo.systemUptime
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window, timestamp: time))
    let before = session.document, index = session.timelineIndex
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, timestamp: time + 0.05))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window, timestamp: time + 0.1))
    try #require(session.marks[0].points == original.points.map { CGPoint(x: $0.x + 35, y: $0.y + 25) })
    #expect(session.timelineIndex == index + 1)
    let moved = session.document
    session.undoManager.undo(); #expect(session.document == before)
    session.undoManager.redo(); #expect(session.document == moved)
  }

  @Test(arguments: [false, true], ["light", "dark"])
  func selectionDimsOnlyOutsideAfterMouseUpAndStaysOutOfExport(_ darkImage: Bool, _ appearance: String) throws {
    let session = AnnotationSession(image: try image(darkImage ? NSColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1) : .white,
      width: 200, height: 200))
    session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    func renderedCanvas() throws -> CGImage { try self.renderedCanvas(canvas) }
    let start = CGPoint(x: 40, y: 40), end = CGPoint(x: 160, y: 160), inside = CGPoint(x: 100, y: 100)
    let outside = CGPoint(x: 20, y: 20)
    let background = try #require(ColorSampling.hex(image: session.image, point: inside))
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    let preview = try renderedCanvas()
    #expect(ColorSampling.hex(image: preview, point: inside) == background)
    let dimmed = try #require(ColorSampling.hex(image: preview, point: outside))
    #expect(try #require(Int(dimmed.dropFirst(), radix: 16)) < #require(Int(background.dropFirst(), radix: 16)))
    let sourceComponent = darkImage ? 51 : 255
    let expectedComponent = Int((Double(sourceComponent) * 0.90).rounded())
    let actualComponent = try #require(Int(dimmed.suffix(2), radix: 16))
    #expect(abs(actualComponent - expectedComponent) <= 1)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    let selected = try renderedCanvas()
    #expect(ColorSampling.hex(image: selected, point: inside) == background)
    #expect(ColorSampling.hex(image: selected, point: outside) == dimmed)
    let exported = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: exported, point: inside) == background)
    #expect(ColorSampling.hex(image: exported, point: outside) == background)
    session.select(nil)
    #expect(ColorSampling.hex(image: try renderedCanvas(), point: inside) == background)
    #expect(ColorSampling.hex(image: try renderedCanvas(), point: outside) == background)
  }

  @Test(arguments: [AnnotationTool.blur, .pixelate, .erase], [false, true])
  func activeEffectSelectionDimsOnlyAfterSwitchingToSelect(_ tool: AnnotationTool, _ darkImage: Bool) throws {
    let session = AnnotationSession(image: try image(darkImage ? NSColor(white: 0.2, alpha: 1) : .white,
      width: 200, height: 200))
    session.selectRegion(CGRect(x: 40, y: 40, width: 120, height: 120))
    session.activateTool(tool)
    #expect(session.tool == tool && session.editableImageEffect != nil)
    let document = session.document
    let renderer = AnnotationRenderer()
    let exported = try renderer.render(session: session)
    let canvas = AnnotationCanvas(session: session, renderer: renderer)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let inside = CGPoint(x: 100, y: 100), outside = CGPoint(x: 20, y: 20)
    let sourceHex = try #require(ColorSampling.hex(image: exported, point: outside))
    let sourceComponent = try #require(Int(sourceHex.suffix(2), radix: 16))
    for dark in [false, true, false] {
      canvas.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      let preview = try renderedCanvas(canvas)
      #expect(ColorSampling.hex(image: preview, point: inside) == ColorSampling.hex(image: exported, point: inside))
      #expect(ColorSampling.hex(image: preview, point: outside) == sourceHex)
      try recordPromptPreview(window: window, name: "unshaded-effect-\(tool.rawValue)-\(darkImage ? "dark-image" : "light-image")-\(dark ? "dark" : "light")")
      session.tool = .select
      let selected = try renderedCanvas(canvas)
      let outsideHex = try #require(ColorSampling.hex(image: selected, point: outside))
      let actual = try #require(Int(outsideHex.suffix(2), radix: 16))
      let expected = Int((Double(sourceComponent) * 0.90).rounded())
      #expect(abs(actual - expected) <= 1)
      #expect(ColorSampling.hex(image: selected, point: inside) == ColorSampling.hex(image: exported, point: inside))
      session.tool = tool
      #expect(ColorSampling.hex(image: try renderedCanvas(canvas), point: outside) == sourceHex)
      #expect(session.document == document)
    }
    let exportedAfter = try renderer.render(session: session)
    #expect(ColorSampling.hex(image: exportedAfter, point: inside) == ColorSampling.hex(image: exported, point: inside))
    #expect(ColorSampling.hex(image: exportedAfter, point: outside) == ColorSampling.hex(image: exported, point: outside))
    session.select(nil)
    #expect(session.editableImageEffect == nil && session.selectionRegion == nil && session.document == document)
    let deselected = try renderedCanvas(canvas)
    #expect(ColorSampling.hex(image: deselected, point: inside) == ColorSampling.hex(image: exported, point: inside))
    #expect(ColorSampling.hex(image: deselected, point: outside) == ColorSampling.hex(image: exported, point: outside))
  }

  @Test(arguments: AnnotationTool.allCases.filter { $0 != .select }, [NSAppearance.Name.aqua, .darkAqua])
  func nonSelectToolsKeepRetainedSelectionsWithoutAnExteriorShade(_ tool: AnnotationTool, _ appearance: NSAppearance.Name) throws {
    let session = AnnotationSession(image: try image(.white, width: 240, height: 240))
    let markTool: AnnotationTool = [.crop, .ocr, .eyedropper, .capture].contains(tool) ? .rectangle : tool
    let mark = AnnotationMark(tool: markTool, points: [CGPoint(x: 80, y: 80), CGPoint(x: 160, y: 160)], text: "Note", fontSize: 20)
    session.add(mark); session.tool = tool
    let selected = session.selectedMarkIDs, document = session.document
    try #require(selected == [mark.id])
    let renderer = AnnotationRenderer()
    let exported = try renderer.render(session: session)
    let canvas = AnnotationCanvas(session: session, renderer: renderer)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    canvas.appearance = NSAppearance(named: appearance)
    defer { window.close() }
    let outside = CGPoint(x: 20, y: 20)
    #expect(ColorSampling.hex(image: try renderedCanvas(canvas), point: outside)
      == ColorSampling.hex(image: exported, point: outside))
    #expect(session.selectedMarkIDs == selected && session.document == document)
  }

  @Test(arguments: [AnnotationTool.crop, .ocr, .blur, .pixelate], [NSAppearance.Name.aqua, .darkAqua])
  func nonSelectRegionDraftsKeepTheExteriorUnshaded(_ tool: AnnotationTool, _ appearance: NSAppearance.Name) throws {
    let session = AnnotationSession(image: try image(.white, width: 240, height: 240))
    session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    canvas.appearance = NSAppearance(named: appearance)
    defer { canvas.cancelDraft(); window.close() }
    let document = session.document
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 80, y: 80), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 160, y: 160), canvas: canvas, window: window))
    #expect(ColorSampling.hex(image: try renderedCanvas(canvas), point: CGPoint(x: 20, y: 20)) == "#FFFFFF")
    #expect(session.document == document)
    try recordPromptPreview(window: window, name: "unshaded-draft-\(tool.rawValue)-\(appearance.rawValue)")
    canvas.cancelDraft()
    #expect(session.document == document)
  }

  @Test(arguments: [AnnotationTool.rectangle, .arrow], [0.75, 2.0])
  func selectObjectRemainsUndimmedDuringDragCropPaddingZoomAndPan(_ tool: AnnotationTool, _ zoom: Double) throws {
    let session = AnnotationSession(image: try image(.white, width: 240, height: 240))
    session.setCrop(CGRect(x: 20, y: 20, width: 200, height: 200))
    session.setFrame(padding: 12)
    let mark = AnnotationMark(tool: tool, points: [CGPoint(x: 60, y: 60), CGPoint(x: 140, y: 140)], width: 2)
    session.add(mark); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.appearance = NSAppearance(named: .aqua)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 500),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(zoom * session.backingScaleFactor)
    session.pan = CGSize(width: 10, height: -8)
    let geometry = session.document.geometry(for: session.bounds.size)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + (point.x - geometry.crop.minX + geometry.inset) * zoom,
        y: canvas.imageRect.minY + (point.y - geometry.crop.minY + geometry.inset) * zoom)
    }
    let oldInterior = local(CGPoint(x: 65, y: 115))
    let newInterior = local(CGPoint(x: 165, y: 115))
    let selected = try renderedCanvas(canvas)
    #expect(ColorSampling.hex(image: selected, point: oldInterior) == "#FFFFFF")
    #expect(ColorSampling.hex(image: selected, point: newInterior) == "#FFFFFF")
    let before = session.document
    let start = local(tool == .arrow ? CGPoint(x: 100, y: 100) : CGPoint(x: 90, y: 60))
    let end = start.applying(CGAffineTransform(translationX: 40 * zoom, y: 0))
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    let dragging = try renderedCanvas(canvas)
    #expect(ColorSampling.hex(image: dragging, point: oldInterior) == "#FFFFFF")
    #expect(ColorSampling.hex(image: dragging, point: newInterior) == "#FFFFFF")
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(ColorSampling.hex(image: try renderedCanvas(canvas), point: newInterior) == "#FFFFFF")
    session.select(nil)
    #expect(ColorSampling.hex(image: try renderedCanvas(canvas), point: oldInterior) == "#FFFFFF")
  }

  @Test(arguments: [false, true], ["partial", "endpoints", "all"])
  func commandMarqueeRequiresAllArrowNodesDuringDragAndOnMouseUp(_ command: Bool, _ coverage: String) throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 300))
    let mark = AnnotationMark(tool: .arrow,
      points: [CGPoint(x: 100, y: 100), CGPoint(x: 180, y: 220), CGPoint(x: 300, y: 100)], width: 4)
    session.add(mark); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.zoomToActual()
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * canvas.imageRect.width / 400,
              y: canvas.imageRect.minY + point.y * canvas.imageRect.height / 300)
    }
    let first = CGPoint(x: 60, y: 30)
    let last = CGPoint(x: coverage == "partial" ? 150 : 330, y: coverage == "all" ? 250 : 140)
    let flags: NSEvent.ModifierFlags = command ? [.command] : []
    let expected: Set<UUID> = !command || coverage == "all" ? [mark.id] : []
    let before = session.document, index = session.timelineIndex
    for reversed in [false, true] {
      // Command must also bypass the node controls of an already selected arrow.
      session.select(command ? mark.id : nil)
      let start = local(reversed ? last : first), end = local(reversed ? first : last)
      canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window, flags: flags))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, flags: flags))
      #expect(session.selectedIDs == expected)
      #expect(session.selectionRegion != nil)
      canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window, flags: flags))
      #expect(session.selectedIDs == expected)
      #expect(session.selectionRegion != nil)
      #expect(session.selectedImageIDs.isEmpty)
      #expect(session.document == before && session.timelineIndex == index)
    }
  }

  @Test(arguments: [AnnotationTool.select, .ruler], [CGFloat(0.75), CGFloat(2)])
  func rulerLabelSelectionShowsEndpointHandlesOnlyWhileSelected(_ tool: AnnotationTool, _ zoom: CGFloat) throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 400))
    let endpoints = [CGPoint(x: 140, y: 160), CGPoint(x: 240, y: 200)]
    let mark = AnnotationMark(tool: .ruler, points: endpoints, color: AnnotationColor(red: 1, green: 0, blue: 0), width: 6)
    session.add(mark); session.select(nil); session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(zoom * session.backingScaleFactor)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * zoom, y: canvas.imageRect.minY + point.y * zoom)
    }
    func renderedCanvas() throws -> CGImage {
      let context = try #require(CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.translateBy(x: 0, y: 400); context.scaleBy(x: 1, y: -1)
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      canvas.draw(canvas.bounds)
      return try #require(context.makeImage())
    }
    let unselected = try renderedCanvas()
    let label = mark.measurementLabelRect
    let point = local(CGPoint(x: label.midX, y: label.midY))
    canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, point, canvas: canvas, window: window))
    #expect(session.selectedID == mark.id && session.selectionRegion == nil)
    let selected = try renderedCanvas()
    for endpoint in endpoints {
      #expect(ColorSampling.hex(image: selected, point: local(endpoint)) == "#FFFFFF")
      #expect(ColorSampling.hex(image: unselected, point: local(endpoint)) == "#FF0000")
    }
    #expect(session.activeResizeHandles(for: try #require(session.selectedBounds)).isEmpty)
    session.select(nil)
    let deselected = try renderedCanvas()
    let exported = try AnnotationRenderer().render(session: session)
    for endpoint in endpoints {
      #expect(ColorSampling.hex(image: deselected, point: local(endpoint)) == "#FF0000")
      #expect(ColorSampling.hex(image: exported, point: endpoint) == "#FF0000")
    }
  }

  @Test(arguments: [AnnotationTool.select, .ruler])
  func rulerVerticalLabelSupportsDoubleClickValueAndUnitEditing(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 400))
    let mark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 200, y: 60), CGPoint(x: 200, y: 300)])
    session.add(mark); session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let point = CGPoint(x: 200, y: 180)
    canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window, clicks: 2))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    #expect(field.frame.width > field.frame.height && field.font?.pointSize == 12)
    field.stringValue = "20 mm"; (field.currentEditor() as? NSTextView)?.string = "20 mm"
    canvas.commitText()
    #expect(session.marks[0].measurementText == "20 mm" && session.marks[0].points == mark.points)
    #expect(session.marks[0].measurementLabelRect.height > session.marks[0].measurementLabelRect.width)
  }

  @Test func rulerUnchangedRoundedLabelPreservesExactGeometry() throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 400))
    let mark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 60, y: 100), CGPoint(x: 300.123, y: 100)], width: 2)
    session.add(mark); session.tool = .ruler
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 180, y: 100), canvas: canvas, window: window, clicks: 2))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    #expect(field.stringValue == "240.12 px")
    canvas.commitText()
    #expect(session.marks[0].measurementOverride == nil && session.marks[0].measuredDistance == mark.measuredDistance)
  }

  @Test func rulerHostedEditorKeepsNumericFieldThroughLayoutAndMouseUp() async throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    session.add(AnnotationMark(tool: .ruler, points: [CGPoint(x: 100, y: 150), CGPoint(x: 400, y: 150)], width: 2))
    session.tool = .ruler
    let controller = AnnotationWindowController(session: session, onClose: {})
    let window = try #require(controller.window), content = try #require(window.contentView)
    defer { window.close() }
    window.makeKeyAndOrderFront(nil)
    content.layoutSubtreeIfNeeded()
    func findCanvas(_ view: NSView) -> AnnotationCanvas? {
      if let canvas = view as? AnnotationCanvas { return canvas }
      for child in view.subviews { if let canvas = findCanvas(child) { return canvas } }
      return nil
    }
    let canvas = try #require(findCanvas(content))
    let point = CGPoint(x: canvas.imageRect.minX + 250 * canvas.imageRect.width / 600,
                        y: canvas.imageRect.minY + 150 * canvas.imageRect.height / 400)
    for count in [1, 2] {
      window.sendEvent(try mouse(.leftMouseDown, point, canvas: canvas, window: window, clicks: count))
      window.sendEvent(try mouse(.leftMouseUp, point, canvas: canvas, window: window, clicks: count))
    }
    try await Task.sleep(for: .milliseconds(40))
    content.layoutSubtreeIfNeeded()
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    #expect(session.isEditingAnnotation)
    let editor = try #require(field.currentEditor() as? NSTextView)
    #expect(!editor.isContinuousSpellCheckingEnabled && !editor.isGrammarCheckingEnabled)
    #expect(!editor.isAutomaticSpellingCorrectionEnabled && !editor.isAutomaticTextCompletionEnabled)
    #expect(editor.string == "300 px")
    editor.string = "12.5 cm"
    #expect(canvas.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(session.marks[0].measurementText == "12.5 cm" && !session.isEditingAnnotation)
    #expect(window.firstResponder === canvas)
    window.sendEvent(try mouse(.leftMouseDown, point, canvas: canvas, window: window, clicks: 2))
    let cancelledField = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let cancelledEditor = try #require(cancelledField.currentEditor() as? NSTextView)
    #expect(cancelledEditor.string == "12.5 cm")
    cancelledEditor.string = "900 mm"
    #expect(canvas.control(cancelledField, textView: cancelledEditor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    #expect(session.marks[0].measurementText == "12.5 cm" && !session.isEditingAnnotation)
    #expect(window.firstResponder === canvas)
  }

  @Test(arguments: [false, true])
  func selectedArrowShowsOnlyItsNodesWithoutObjectHandles(_ curved: Bool) throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    let points = curved
      ? [CGPoint(x: 120, y: 200), CGPoint(x: 300, y: 100), CGPoint(x: 480, y: 240)]
      : [CGPoint(x: 120, y: 200), CGPoint(x: 480, y: 240)]
    let mark = AnnotationMark(tool: .arrow, points: points, width: 4)
    session.add(mark); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
    let rect = try #require(session.selectedBounds)
    #expect(session.activeResizeHandles(for: rect).isEmpty)
    for point in canvas.rotationHandlePoints(for: rect) { #expect(canvas.rotationCursor(at: point) == nil) }
    func pixels() throws -> [UInt8] {
      let context = try #require(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 600 * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.translateBy(x: 0, y: 400); context.scaleBy(x: 1, y: -1)
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      canvas.draw(canvas.bounds)
      let data = try #require(context.data)
      return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 600 * 400 * 4))
    }
    let selected = try pixels()
    session.select(nil)
    let baseline = try pixels()
    let dimmedBackground = selected[0..<4]
    var changedNodes = Set<Int>(), unexpectedPixels = 0
    for y in 0..<400 {
      for x in 0..<600 {
        let offset = (y * 600 + x) * 4
        guard selected[offset..<(offset + 4)] != baseline[offset..<(offset + 4)] else { continue }
        let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
        if let index = points.firstIndex(where: { hypot(point.x - $0.x, point.y - $0.y) <= 7 }) {
          if rect.contains(point) { changedNodes.insert(index) }
        } else if !rect.insetBy(dx: -1, dy: -1).contains(point) {
          // The exterior is uniformly shaded; an object handle would interrupt it.
          if selected[offset..<(offset + 4)] != dimmedBackground { unexpectedPixels += 1 }
        } else if rect.insetBy(dx: 1, dy: 1).contains(point) { unexpectedPixels += 1 }
      }
    }
    #expect(changedNodes == Set(points.indices))
    #expect(unexpectedPixels == 0)
    // Region and group selections retain their shared object controls.
    session.selectRegion(CGRect(x: 80, y: 60, width: 440, height: 240))
    #expect(session.activeResizeHandles(for: try #require(session.selectedBounds)) == CanvasResizeHandle.allCases)
    session.select(mark.id)
    let other = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 80, y: 60), CGPoint(x: 160, y: 120)])
    session.add(other); session.select(.mark(mark.id), additive: true)
    #expect(session.activeResizeHandles(for: try #require(session.selectedBounds)) == CanvasResizeHandle.allCases)
  }

  @Test(arguments: [CGFloat(0.5), CGFloat(1), CGFloat(2)], [false, true])
  func arrowBodyClickSelectsAndDragMovesEveryNode(_ zoom: CGFloat, _ curved: Bool) throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    let points = curved
      ? [CGPoint(x: 120, y: 200), CGPoint(x: 300, y: 100), CGPoint(x: 480, y: 240)]
      : [CGPoint(x: 120, y: 200), CGPoint(x: 480, y: 240)]
    let mark = AnnotationMark(tool: .arrow, points: points, width: 4)
    session.add(mark); session.select(nil); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(zoom)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * canvas.imageRect.width / 600,
              y: canvas.imageRect.minY + point.y * canvas.imageRect.height / 400)
    }
    let segment = try #require(mark.arrowGeometry.segments.first)
    let start = CGPoint(x: (segment.start.x + 3 * segment.control1.x + 3 * segment.control2.x + segment.end.x) / 8,
                        y: (segment.start.y + 3 * segment.control1.y + 3 * segment.control2.y + segment.end.y) / 8)
    let delta = CGSize(width: 20, height: 30)
    let target = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
    let before = session.document, index = session.timelineIndex
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(start), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(start), canvas: canvas, window: window))
    #expect(session.selectedIDs == [mark.id] && session.document == before && session.timelineIndex == index)
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(start), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, local(target), canvas: canvas, window: window))
    #expect(session.document == before && session.selectionRegion == nil)
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(target), canvas: canvas, window: window))
    #expect(session.timelineIndex == index + 1 && session.marks[0].points.count == points.count)
    for (actual, original) in zip(session.marks[0].points, points) {
      #expect(abs(actual.x - original.x - delta.width) < 0.000001)
      #expect(abs(actual.y - original.y - delta.height) < 0.000001)
    }
  }

  @Test(arguments: [CGFloat(0.5), CGFloat(1), CGFloat(2)])
  func arrowDoubleClickAddsOrderedNodesAndContextMenuDeletesOnlyInteriorNodes(_ zoom: CGFloat) throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    let start = CGPoint(x: 120, y: 200), end = CGPoint(x: 480, y: 200)
    let mark = AnnotationMark(tool: .arrow, points: [start, end], width: 6)
    session.add(mark); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(zoom)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * canvas.imageRect.width / 600,
              y: canvas.imageRect.minY + point.y * canvas.imageRect.height / 400)
    }
    let node = CGPoint(x: 300, y: 200), target = CGPoint(x: 300, y: 100)
    let index = session.timelineIndex
    // Real double-clicks deliver a complete single click before their second mouse-down.
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(node), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(node), canvas: canvas, window: window))
    #expect(session.selectionRegion == nil && session.timelineIndex == index)
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(node), canvas: canvas, window: window, clicks: 2))
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(node), canvas: canvas, window: window, clicks: 2))
    #expect(session.marks[0].points == [start, node, end] && session.timelineIndex == index + 1)
    let before = session.document
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(node), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, local(target), canvas: canvas, window: window))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(target), canvas: canvas, window: window))
    #expect(session.marks[0].points == [start, target, end] && session.timelineIndex == index + 2)
    let segment = try #require(session.marks[0].arrowGeometry.segments.first)
    let samples = segment.flattened(tolerance: 0.1), addition = samples[samples.count / 2]
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(addition), canvas: canvas, window: window, clicks: 2))
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(addition), canvas: canvas, window: window, clicks: 2))
    #expect(session.marks[0].points.count == 4 && session.marks[0].points[2] == target)
    let inserted = session.marks[0].points[1]
    let menu = try #require(canvas.menu(for: mouse(.rightMouseDown, local(inserted), canvas: canvas, window: window)))
    let item = try #require(menu.items.first)
    #expect(item.isEnabled && session.selectedImageIDs.isEmpty)
    #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
    #expect(session.marks[0].points == [start, target, end])
    let endpointMenu = try #require(canvas.menu(for: mouse(.rightMouseDown, local(start), canvas: canvas, window: window)))
    #expect(endpointMenu.items.first?.isEnabled == false && session.selectedImageIDs.isEmpty)
    let finalMenu = try #require(canvas.menu(for: mouse(.rightMouseDown, local(target), canvas: canvas, window: window)))
    let finalItem = try #require(finalMenu.items.first)
    #expect(NSApp.sendAction(try #require(finalItem.action), to: finalItem.target, from: finalItem))
    #expect(session.marks[0].points == [start, end])
  }

  @Test(arguments: [CGFloat(0.5), CGFloat(1), CGFloat(2)], [false, true])
  func arrowNodeHitRadiusUsesViewPointsAndEscCancelsPreview(_ zoom: CGFloat, _ outside: Bool) throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    let points = [CGPoint(x: 120, y: 200), CGPoint(x: 300, y: 100), CGPoint(x: 480, y: 200)]
    session.add(AnnotationMark(tool: .arrow, points: points, width: 2)); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(zoom)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * canvas.imageRect.width / 600,
              y: canvas.imageRect.minY + point.y * canvas.imageRect.height / 400)
    }
    let p = local(points[1]), start = CGPoint(x: p.x + (outside ? 7.5 : 6.5), y: p.y)
    let target = CGPoint(x: 300, y: 140), before = session.document, index = session.timelineIndex
    if !outside {
      canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, start, canvas: canvas, window: window))
      #expect(session.document == before && session.timelineIndex == index)
    }
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, local(target), canvas: canvas, window: window))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(target), canvas: canvas, window: window))
    if outside { #expect(session.marks[0].points[1] != target) }
    else {
      #expect(session.marks[0].points == [points[0], target, points[2]])
      #expect(session.timelineIndex == index + 1)
      canvas.mouseDown(with: try mouse(.leftMouseDown, local(target), canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, local(points[1]), canvas: canvas, window: window))
      let committed = session.document
      canvas.cancelOperation(nil)
      canvas.mouseUp(with: try mouse(.leftMouseUp, local(points[1]), canvas: canvas, window: window))
      #expect(session.document == committed && session.timelineIndex == index + 1)
    }
  }

  @Test func arrowToolSwitchCancelsNodePreviewAndStraightDrawingKeepsShiftConstraint() throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 400))
    session.tool = .arrow
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = CGPoint(x: 100, y: 100), end = CGPoint(x: 300, y: 120)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, flags: .shift))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window, flags: .shift))
    #expect(session.marks.count == 1 && session.marks[0].points.count == 2 && session.tool == .arrow)
    #expect(abs(session.marks[0].points[1].y - start.y) < 0.000001)
    session.tool = .select
    let before = session.document
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 120, y: 140), canvas: canvas, window: window))
    session.tool = .rectangle
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 120, y: 140), canvas: canvas, window: window))
    #expect(session.document == before)
  }

  @Test(arguments: [CGFloat(0.5), CGFloat(1), CGFloat(2)])
  func rulerTwoClicksTrackUnpressedMouseAndKeepPreviewOutOfExports(_ zoom: CGFloat) throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    session.tool = .ruler
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(zoom)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * canvas.imageRect.width / 600,
              y: canvas.imageRect.minY + point.y * canvas.imageRect.height / 400)
    }
    let start = CGPoint(x: 200, y: 150), end = CGPoint(x: 260, y: 230)
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(start), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(start), canvas: canvas, window: window))
    #expect(session.marks.isEmpty && canvas.rulerPreview?.points == [start, start])
    // A normal mouseMoved event with no button down must update both line and number.
    canvas.mouseMoved(with: try mouse(.mouseMoved, local(end), canvas: canvas, window: window))
    #expect(canvas.rulerPreview?.points == [start, end] && canvas.rulerPreview?.measurementText == "100 px")
    #expect(session.marks.isEmpty && session.timelineIndex == 0)
    #expect(try AnnotationSession(archive: session.archive()).marks.isEmpty)
    let exported = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: exported, point: start) == "#FFFFFF")
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(end), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(end), canvas: canvas, window: window))
    #expect(session.marks.count == 1 && canvas.rulerPreview == nil && session.tool == .ruler)
    #expect(session.marks[0].points == [start, end] && session.marks[0].measurementText == "100 px")
    let second = CGPoint(x: 360, y: 100)
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(second), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(second), canvas: canvas, window: window))
    canvas.mouseMoved(with: try mouse(.mouseMoved, local(CGPoint(x: 400, y: 100)), canvas: canvas, window: window))
    #expect(canvas.rulerPreview?.measurementText == "40 px")
    canvas.cancelOperation(nil)
    #expect(canvas.rulerPreview == nil && session.marks.count == 1 && session.tool == .select)
    session.tool = .ruler
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(second), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(second), canvas: canvas, window: window))
    session.tool = .arrow; session.tool = .ruler
    #expect(canvas.rulerPreview == nil)
  }

  @Test func rulerAllowsRepeatedMeasurementsByDragAndClickWithoutCrashingNearEdges() throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 400))
    session.tool = .ruler
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    // 1. Snapping near and beyond canvas edges must not crash
    let edgePoints = [
      CGPoint(x: -7.5, y: -7.5), CGPoint(x: -5, y: 200), CGPoint(x: 200, y: -5),
      CGPoint(x: 407.5, y: 407.5), CGPoint(x: 405, y: 200), CGPoint(x: 200, y: 405),
      CGPoint(x: Double.nan, y: 100), CGPoint(x: 100, y: Double.infinity)
    ]
    for pt in edgePoints {
      _ = session.snapRulerPoint(pt, scale: 1)
    }

    // 2. Drag to draw first ruler
    let r1Start = CGPoint(x: 50, y: 60), r1End = CGPoint(x: 150, y: 60)
    canvas.mouseDown(with: try mouse(.leftMouseDown, r1Start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, r1End, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, r1End, canvas: canvas, window: window))
    #expect(session.marks.count == 1 && session.tool == .ruler && canvas.rulerPreview == nil)
    #expect(session.marks[0].points == [r1Start, r1End])

    // 3. Immediately drag to draw a second ruler (repeated use)
    let r2Start = CGPoint(x: 50, y: 120), r2End = CGPoint(x: 250, y: 120)
    canvas.mouseDown(with: try mouse(.leftMouseDown, r2Start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, r2End, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, r2End, canvas: canvas, window: window))
    #expect(session.marks.count == 2 && session.tool == .ruler && canvas.rulerPreview == nil)
    #expect(session.marks[1].points == [r2Start, r2End])

    // 4. Repeated use with two-click interaction mode
    let r3Start = CGPoint(x: 50, y: 180), r3End = CGPoint(x: 180, y: 180)
    canvas.mouseDown(with: try mouse(.leftMouseDown, r3Start, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, r3Start, canvas: canvas, window: window))
    #expect(session.marks.count == 2 && canvas.rulerPreview != nil && session.tool == .ruler)
    canvas.mouseMoved(with: try mouse(.mouseMoved, r3End, canvas: canvas, window: window))
    canvas.mouseDown(with: try mouse(.leftMouseDown, r3End, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, r3End, canvas: canvas, window: window))
    #expect(session.marks.count == 3 && session.tool == .ruler && canvas.rulerPreview == nil)
    #expect(session.marks[2].points == [r3Start, r3End])

    // 5. Repeated use again by drag
    let r4Start = CGPoint(x: 50, y: 240), r4End = CGPoint(x: 320, y: 240)
    canvas.mouseDown(with: try mouse(.leftMouseDown, r4Start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, r4End, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, r4End, canvas: canvas, window: window))
    #expect(session.marks.count == 4 && session.tool == .ruler && canvas.rulerPreview == nil)
    #expect(session.marks[3].points == [r4Start, r4End])
  }

  @Test(arguments: [AnnotationTool.select, .ruler], [0, 1])
  func rulerEndpointsDragIndependentlyAndResetOnlyTheirOverride(_ tool: AnnotationTool, _ endpoint: Int) throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 400))
    let mark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 70, y: 100), CGPoint(x: 270, y: 100)], width: 2)
    let other = AnnotationMark(tool: .ruler, points: [CGPoint(x: 70, y: 300), CGPoint(x: 270, y: 300)], width: 2)
    session.add(other); session.editMeasurement(id: other.id, value: 500)
    session.add(mark); session.editMeasurement(id: mark.id, value: 800)
    session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let target = CGPoint(x: mark.points[endpoint].x + 20, y: 140), before = session.document
    canvas.mouseDown(with: try mouse(.leftMouseDown, mark.points[endpoint], canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, target, canvas: canvas, window: window))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, target, canvas: canvas, window: window))
    #expect(session.marks[1].points[endpoint] == target && session.marks[1].points[1 - endpoint] == mark.points[1 - endpoint])
    #expect(session.marks[1].measurementOverride == nil && session.marks[0].measurementOverride == 500)
    #expect(session.tool == tool)
    let after = session.document
    canvas.mouseDown(with: try mouse(.leftMouseDown, target, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: target.x + 20, y: target.y + 20), canvas: canvas, window: window))
    canvas.cancelOperation(nil)
    #expect(session.document == after)
  }

  @Test(arguments: [AnnotationTool.select, .ruler])
  func rulerDoubleClickEditingCanRepeatCommitCancelRejectAndMove(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 400))
    let mark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 60, y: 100), CGPoint(x: 300, y: 100)], width: 2)
    session.add(mark); session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    func edit(_ text: String, clicks: Int = 2) throws -> NSTextField {
      let point = CGPoint(x: 180, y: 100)
      #expect(session.marks[0].measurementLabelRect.contains(point))
      #expect(session.hits(at: point).first == .mark(mark.id))
      let event = try mouse(.leftMouseDown, point, canvas: canvas, window: window, clicks: clicks)
      #expect(event.clickCount == clicks)
      canvas.mouseDown(with: event)
      let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
      field.stringValue = text; (field.currentEditor() as? NSTextView)?.string = text
      return field
    }
    let firstField = try edit("200")
    let editor = (firstField.currentEditor() as? NSTextView) ?? NSTextView()
    #expect(canvas.control(firstField, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(session.marks[0].measurementOverride == 200 && session.marks[0].points == mark.points)
    _ = try edit("300 mm", clicks: 4)
    canvas.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
    #expect(session.marks[0].measurementText == "300 mm")
    for invalid in ["", "-1", "NaN", "inf", "12abc", "1,000,000", "1e999"] {
      let field = try edit(invalid)
      canvas.commitText()
      #expect(session.marks[0].measurementOverride == 300 && session.isEditingAnnotation && !session.message.isEmpty)
      #expect(canvas.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
      #expect(!session.isEditingAnnotation && session.tool == tool)
    }
    let field = try edit("900")
    _ = canvas.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
    #expect(session.marks[0].measurementOverride == 300)
    for (input, value) in [(".5", 0.5), ("1.", 1.0), ("0", 0.0), ("300", 300.0)] {
      _ = try edit(input)
      canvas.commitText()
      #expect(session.marks[0].measurementOverride == value && session.marks[0].resolvedMeasurementUnit == "mm")
    }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 180, y: 100), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 200, y: 130), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 200, y: 130), canvas: canvas, window: window))
    #expect(session.marks[0].points == mark.points.map { CGPoint(x: $0.x + 20, y: $0.y + 30) })
    #expect(session.marks[0].measurementOverride == 300 && session.tool == tool)
  }

  @Test(arguments: ["mark", "image", "mixed", "region"])
  func escapeClearsSelectionBeforeRequestingCopyAndClose(_ selection: String) throws {
    let session = AnnotationSession(image: try image())
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 30, y: 30)]))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    switch selection {
    case "image": session.selectedID = nil; session.selectedIDs = []; session.selectedImageIDs = [session.primaryID]
    case "mixed": session.selectedImageIDs = [session.primaryID]
    case "region": session.selectRegion(CGRect(x: 10, y: 10, width: 60, height: 60))
    default: break
    }
    let document = session.document
    var closeRequests = 0
    session.onEscape = { closeRequests += 1 }
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil,
      characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    canvas.keyDown(with: escape)
    #expect(closeRequests == 0 && session.document == document)
    #expect(session.selectedID == nil && session.selectedIDs.isEmpty && session.selectedImageIDs.isEmpty)
    #expect(session.selectionRegion == nil && session.tool == .select)
    canvas.keyDown(with: escape)
    #expect(closeRequests == 1)
  }

  @Test func transparentAndOutsidePointerSamplesClearThePreviousColor() throws {
    let context = try #require(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(NSColor.red.cgColor); context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    context.clear(CGRect(x: 1, y: 0, width: 1, height: 1))
    let session = AnnotationSession(image: try #require(context.makeImage()))
    session.tool = .eyedropper
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    func event(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(CGPoint(x: x, y: canvas.imageRect.midY), to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1))
    }
    let redX = canvas.imageRect.minX + canvas.imageRect.width * 0.25
    let clearX = canvas.imageRect.minX + canvas.imageRect.width * 0.75
    canvas.mouseMoved(with: try event(.mouseMoved, x: redX))
    #expect(session.colorHexToCopy == "#FF0000")
    canvas.mouseMoved(with: try event(.mouseMoved, x: clearX))
    #expect(session.colorHexToCopy == nil && session.colorHexLabel == "—")
    let changeCount = Clipboard.defaultPasteboard.changeCount
    canvas.mouseDown(with: try event(.leftMouseDown, x: clearX))
    #expect(Clipboard.defaultPasteboard.changeCount == changeCount)
    canvas.mouseMoved(with: try event(.mouseMoved, x: redX))
    canvas.mouseMoved(with: try event(.mouseMoved, x: -10))
    #expect(session.colorHexToCopy == nil)
    canvas.mouseMoved(with: try event(.mouseMoved, x: redX))
    let exit = try #require(NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    canvas.mouseExited(with: exit)
    #expect(session.colorHexToCopy == nil && session.color == .red)
  }

  @Test func undoIsBoundedAcrossPruningUndoRedoAndReopening() throws {
    let session = AnnotationSession(image: try image())
    for i in 0..<125 { session.setFrame(padding: i % 128) }
    let final = session.document
    #expect(session.timeline.count == 101)
    for _ in 0..<100 { session.undoManager.undo() }
    #expect(!session.undoManager.canUndo && session.document.padding == 24)
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.document == session.document && reopened.undoManager.canRedo)
    for _ in 0..<100 { session.undoManager.redo(); reopened.undoManager.redo() }
    #expect(session.document == final && reopened.document == final)
    session.undoManager.undo(); session.setFrame(border: true)
    #expect(!session.undoManager.canRedo)
    session.undoManager.undo(); session.undoManager.redo()
    #expect(session.document.border)
  }
  @Test func discardedImageBranchesReleaseTheirEncodedAndDecodedResources() throws {
    let session = AnnotationSession(image: try image())
    try session.append(image(.blue))
    let abandoned = session.imageLayers[1].id
    session.undoManager.undo(); session.setFrame(border: true)
    #expect(session.resources[abandoned] == nil && session.sourceImages[abandoned] == nil)
    #expect(try session.archive().resources.count == 1)
  }
  @Test func versionOneWithoutExplicitFontSizeRestoresAndInvalidGeometryIsRejected() throws {
    let session = AnnotationSession(image: try image())
    session.add(AnnotationMark(tool: .text, points: [CGPoint(x: 10, y: 10)], width: 3, text: "legacy"))
    let archive = try session.archive()
    let restored = try AnnotationSession(archive: archive)
    #expect(restored.marks[0].fontSize == 18 && restored.marks[0].textSize == nil)
    var bad = session.document
    bad.canvasSize = CGSize(width: CGFloat.infinity, height: 100)
    let invalid = CanvasArchive(primaryID: archive.primaryID, resources: archive.resources, timeline: [bad], index: 0)
    #expect(throws: (any Error).self) { try AnnotationSession(archive: invalid) }
    bad.canvasSize = nil; bad.marks[0].points = [CGPoint(x: CGFloat.nan, y: 10)]
    #expect(throws: (any Error).self) {
      try AnnotationSession(archive: CanvasArchive(primaryID: archive.primaryID, resources: archive.resources, timeline: [bad], index: 0))
    }
  }
  @Test(arguments: [false, true])
  func failedCopyResolvesAllPayloadsBeforeChangingClipboard(_ empty: Bool) throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    board.clearContents(); board.setString("retain previous copy", forType: .string)
    let count = board.changeCount
    let item = HistoryItem(contents: empty ? [] : [
      HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("incomplete replacement".utf8)),
      HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue)
    ])
    #expect(!Clipboard.shared.copy(item, recordCopy: false))
    #expect(board.changeCount == count && board.string(forType: .string) == "retain previous copy")
  }
  @Test func quotaRejectsGrowthWithoutDeletingAnExistingDocument() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.Quota.\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let key = String(repeating: "a", count: 64), second = String(repeating: "b", count: 64)
    let session = AnnotationSession(image: try image()), store = CanvasDocumentStore(root: root)
    try store.write(session.archive(), key: key)
    let path = root.appending(path: "Projects/\(key).canvas"), original = try Data(contentsOf: path)
    let limited = CanvasDocumentStore(root: root, byteLimit: Int64(original.count))
    session.setFrame(border: true)
    #expect(throws: (any Error).self) { try limited.write(session.archive(), key: second) }
    #expect(try Data(contentsOf: path) == original)
    #expect(try limited.read(key: second) == nil)
    let overBudget = CanvasDocumentStore(root: root, byteLimit: 0)
    let existing = try #require(try overBudget.read(key: key))
    try overBudget.write(existing, key: key)
    #expect(try Data(contentsOf: path) == original)
  }
  @Test func failedPublicationRestoresThePreviousEditableDocument() throws {
    enum Expected: Error { case failure }
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.Transaction.\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CanvasDocumentStore(root: root), session = AnnotationSession(image: try image())
    let key = String(repeating: "c", count: 64), other = String(repeating: "d", count: 64)
    try store.write(session.archive(), key: key)
    session.setFrame(border: true)
    #expect(throws: Expected.self) {
      try store.withStoredArchive(session.archive(), key: key) { throw Expected.failure }
    }
    #expect(try store.read(key: key)?.timeline.last?.border == false)
    #expect(throws: Expected.self) {
      try store.withStoredArchive(session.archive(), key: other) { throw Expected.failure }
    }
    #expect(try store.read(key: other) == nil)
  }
  @Test func quotaFailureDoesNotPublishHistoryOrOverwriteClipboard() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.PublishQuota.\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let session = AnnotationSession(image: try image()), history = History()
    session.add(AnnotationMark(tool: .text, points: [CGPoint(x: 3, y: 3)], text: UUID().uuidString, fontSize: 12))
    let output = try AnnotationRenderer().render(session: session)
    let asset = try Storage.shared.assets.save(image: output)
    let count = try Storage.shared.context.fetchCount(FetchDescriptor<HistoryItem>())
    let changes = Clipboard.defaultPasteboard.changeCount
    #expect(throws: (any Error).self) {
      try AnnotationExport.publish(image: output, copy: true, history: history,
        archive: session.archive(), store: CanvasDocumentStore(root: root, byteLimit: 0))
    }
    #expect(try Storage.shared.context.fetchCount(FetchDescriptor<HistoryItem>()) == count)
    #expect(Clipboard.defaultPasteboard.changeCount == changes && history.items.isEmpty)
    #expect(throws: (any Error).self) { try Storage.shared.assets.data(for: asset.originalPath) }
  }
  @Test func unknownVersionRemainsIntactAndCannotBeOverwritten() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.FutureCanvas.\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CanvasDocumentStore(root: root), id = UUID(), key = id.uuidString
    let path = root.appending(path: "Drafts/\(key).canvas")
    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: ["version": 2], format: .binary, options: 0)
    try data.write(to: path)
    #expect(throws: (any Error).self) { try store.read(key: key, draft: true) }
    let coordinator = AnnotationEditorCoordinator()
    coordinator.offerRecovery(store: store)
    #expect(coordinator.openEditorCount == 0 && store.draftIDs() == [id])
    #expect(throws: (any Error).self) { try store.write(AnnotationSession(image: image()).archive(), key: key, draft: true) }
    #expect(try Data(contentsOf: path) == data)
  }
  @Test func editorLimitRetainsExcessRecoveryDrafts() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.WindowLimit.\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CanvasDocumentStore(root: root), coordinator = AnnotationEditorCoordinator(editorLimit: 1)
    let session = AnnotationSession(image: try image())
    for _ in 0..<2 { try store.write(session.archive(), key: UUID().uuidString, draft: true) }
    coordinator.offerRecovery(store: store)
    defer { coordinator.captureTarget?.window?.close() }
    #expect(coordinator.openEditorCount == 1 && store.draftIDs().count == 2)
    #expect(coordinator.open(session: AnnotationSession(image: try image())) == nil)
    #expect(coordinator.openEditorCount == 1)
  }
  @Test(arguments: [AnnotationTool.rectangle, .circle, .line, .arrow, .spotlight])
  func shiftConstrainsTheCommittedDrawing(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 40, y: 40), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 100, y: 80), canvas: canvas, window: window, flags: .shift))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 100, y: 80), canvas: canvas, window: window, flags: .shift))
    let mark = try #require(session.marks.first)
    #expect(abs(mark.rect.width - mark.rect.height) < 0.00001)
    session.undoManager.undo(); #expect(session.marks.isEmpty)
  }
  @Test(arguments: [AnnotationTool.freeDraw, .highlighter])
  func shiftStraightensStrokeToolsToFortyFiveDegrees(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = CGPoint(x: 40, y: 40)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 80, y: 60), canvas: canvas, window: window, flags: .shift))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 120, y: 112), canvas: canvas, window: window, flags: .shift))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 120, y: 112), canvas: canvas, window: window, flags: .shift))
    let mark = try #require(session.marks.first)
    #expect(mark.points.count == 2 && mark.points[0] == start)
    let end = mark.points[1]
    #expect(abs(abs(end.x - start.x) - abs(end.y - start.y)) < 0.0001)
  }

  @Test func shiftConstrainsCropToSquare() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    #expect(session.constrainedDrawingPoint(CGPoint(x: 100, y: 70), from: CGPoint(x: 40, y: 40), tool: .crop) == CGPoint(x: 100, y: 100))
    #expect(session.constrainedDrawingPoint(CGPoint(x: 100, y: 70), from: CGPoint(x: 40, y: 40), tool: .select) == CGPoint(x: 100, y: 100))
    let p = session.constrainedDrawingPoint(CGPoint(x: 100, y: 46), from: CGPoint(x: 40, y: 40), tool: .highlighter)
    #expect(abs(p.y - 40) < 0.0001)
  }

  @Test func shiftMarqueeSelectionIsSquare() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 40, y: 40), canvas: canvas, window: window, flags: .shift))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 120, y: 80), canvas: canvas, window: window, flags: .shift))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 120, y: 80), canvas: canvas, window: window, flags: .shift))
    #expect(session.selectionRegion == CGRect(x: 40, y: 40, width: 80, height: 80))
  }

  @Test func shiftHeldBeforeDragMovesSelectedMarkAlongAxisAndShiftClickStillToggles() throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 80, y: 80), CGPoint(x: 140, y: 140)]))
    let original = session.marks[0]
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    #expect(session.selectedIDs == [original.id])
    let start = CGPoint(x: 95, y: 80), end = CGPoint(x: 145, y: 90)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window, flags: .shift))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, flags: .shift))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window, flags: .shift))
    #expect(session.marks[0].points == original.points.map { CGPoint(x: $0.x + 50, y: $0.y) })
    #expect(session.selectedIDs == [original.id])
    let edge = CGPoint(x: 150, y: 80)
    canvas.mouseDown(with: try mouse(.leftMouseDown, edge, canvas: canvas, window: window, flags: .shift))
    canvas.mouseUp(with: try mouse(.leftMouseUp, edge, canvas: canvas, window: window, flags: .shift))
    #expect(session.selectedIDs.isEmpty)
  }

  @Test func shiftConstrainsArrowNodeDragToFortyFiveDegrees() throws {
    let session = AnnotationSession(image: try image(width: 400, height: 400))
    let start = CGPoint(x: 100, y: 200), end = CGPoint(x: 300, y: 200)
    session.add(AnnotationMark(tool: .arrow, points: [start, end], width: 4)); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let target = CGPoint(x: 300, y: 215)
    canvas.mouseDown(with: try mouse(.leftMouseDown, end, canvas: canvas, window: window, flags: .shift))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, target, canvas: canvas, window: window, flags: .shift))
    canvas.mouseUp(with: try mouse(.leftMouseUp, target, canvas: canvas, window: window, flags: .shift))
    #expect(session.marks[0].points.count == 2 && abs(session.marks[0].points[1].y - start.y) < 0.0001)
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle])
  func shapesAllowFreeAspectAndRetainTheirVariantAfterDrawing(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 40, y: 40), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 120, y: 80), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 120, y: 80), canvas: canvas, window: window))
    let mark = try #require(session.marks.first)
    #expect(mark.rect.width == 80 && mark.rect.height == 40)
    #expect(mark.tool == tool && session.tool == tool && session.shapeTool == tool)
    #expect(mark.roundedCorners == (tool == .rectangle ? true : nil))
  }

  @Test(arguments: AnnotationSpotlightShape.allCases, [false, true])
  func spotlightDragUsesItsOwnShapeAndShiftConstraint(_ shape: AnnotationSpotlightShape, _ shift: Bool) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    #expect(session.spotlightShape == .rectangle)
    session.tool = .spotlight; session.spotlightShape = shape
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let flags: NSEvent.ModifierFlags = shift ? .shift : []
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 40, y: 40), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 120, y: 80), canvas: canvas, window: window, flags: flags))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 120, y: 80), canvas: canvas, window: window, flags: flags))
    let mark = try #require(session.marks.first)
    #expect(mark.tool == .spotlight && mark.spotlightShape == shape)
    #expect(mark.rect.width == 80 && mark.rect.height == (shift ? 80 : 40))
    #expect(session.tool == .spotlight && session.spotlightShape == shape)
    session.undoManager.undo(); #expect(session.marks.isEmpty)
  }

  @Test(arguments: AnnotationSpotlightShape.allCases)
  func spotlightBlankClickRevealsResizeNodesOnLatestDrawing(_ shape: AnnotationSpotlightShape) throws {
    let session = AnnotationSession(image: try image(width: 240, height: 160))
    session.tool = .spotlight; session.spotlightShape = shape
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 160),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    func drag(from start: CGPoint, to end: CGPoint) throws {
      canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    }

    try drag(from: CGPoint(x: 20, y: 25), to: CGPoint(x: 75, y: 80))
    try drag(from: CGPoint(x: 115, y: 40), to: CGPoint(x: 170, y: 100))
    let drawings = session.marks
    try #require(drawings.count == 2)
    #expect(session.tool == .spotlight && canvas.shapeNodeCursorRects.isEmpty)

    try drag(from: CGPoint(x: 90, y: 130), to: CGPoint(x: 92, y: 133))
    #expect(session.tool == .select && session.selectedMarkIDs == [drawings[1].id])
    #expect(session.marks == drawings && canvas.shapeNodeCursorRects.count == 8)

    let bounds = try #require(session.selectionWireframeBounds)
    let node = canvas.viewPoint(session.selectionHandlePosition(.right, in: bounds))
    canvas.mouseMoved(with: try mouse(.mouseMoved, node, canvas: canvas, window: window))
    #expect(NSCursor.current == AnnotationCanvas.shapeNodeCursor)
    try drag(from: node, to: CGPoint(x: node.x + 20, y: node.y))
    #expect(session.marks.first == drawings[0] && session.marks.last?.id == drawings[1].id)
    #expect(session.marks.last?.rect.width == drawings[1].rect.width + 20)
    session.undoManager.undo()
    #expect(session.marks == drawings)
  }

  @Test func spotlightShapeAdjustmentAndCornerResizeInSelectMode() throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    session.tool = .spotlight
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    // 1. Draw rectangle spotlight
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 50, y: 50), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 150, y: 130), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 150, y: 130), canvas: canvas, window: window))
    #expect(session.marks.count == 1)
    let markID = session.marks[0].id
    #expect(session.marks[0].spotlightShape == .rectangle)

    // 2. Switch to select tool
    session.tool = .select
    #expect(session.selectedOutlineMark()?.id == markID)
    #expect(session.selectedOutlineMark()?.selectionOutline != nil)

    // 3. Move spotlight in select mode
    let beforeMove = session.marks[0].rect
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 100, y: 90), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 120, y: 100), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 120, y: 100), canvas: canvas, window: window))
    #expect(session.marks[0].rect == beforeMove.offsetBy(dx: 20, dy: 10))

    // 4. Adjust corner handle (resizes rectangle spotlight)
    let rectBeforeResize = session.marks[0].rect
    let cornerHandle = CanvasResizeHandle.bottomRight
    let cornerStart = session.selectionHandlePosition(cornerHandle, in: rectBeforeResize)
    let cornerEnd = CGPoint(x: cornerStart.x + 20, y: cornerStart.y + 20)
    canvas.mouseDown(with: try mouse(.leftMouseDown, cornerStart, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, cornerEnd, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, cornerEnd, canvas: canvas, window: window))
    #expect(session.marks[0].rect.width > rectBeforeResize.width)
    #expect(session.marks[0].rect.height > rectBeforeResize.height)

    // 5. Switch spotlight shape to circle in select mode
    session.setSpotlightShape(.circle, for: markID)
    #expect(session.marks[0].spotlightShape == .circle)
    #expect(session.selectedOutlineMark()?.spotlightShape == .circle)

    // 6. Move circle spotlight in select mode
    let circleBeforeMove = session.marks[0].rect
    let center = CGPoint(x: circleBeforeMove.midX, y: circleBeforeMove.midY)
    canvas.mouseDown(with: try mouse(.leftMouseDown, center, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: center.x - 15, y: center.y - 15), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: center.x - 15, y: center.y - 15), canvas: canvas, window: window))
    #expect(session.marks[0].rect == circleBeforeMove.offsetBy(dx: -15, dy: -15))

    // 7. Adjust side handle (stretches circle spotlight)
    let sideStart = session.selectionHandlePosition(.right, in: session.marks[0].rect)
    let sideEnd = CGPoint(x: sideStart.x + 25, y: sideStart.y)
    let widthBeforeSide = session.marks[0].rect.width
    canvas.mouseDown(with: try mouse(.leftMouseDown, sideStart, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, sideEnd, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, sideEnd, canvas: canvas, window: window))
    #expect(abs(session.marks[0].rect.width - (widthBeforeSide + 25)) < 0.001)

    // 8. Switch back to rectangle
    session.setSpotlightShape(.rectangle, for: markID)
    #expect(session.marks[0].spotlightShape == .rectangle)
  }

  @Test func spotlightMagnificationPreviewsAndCommitsOnceWithScaledHandles() async throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let spotlight = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 80, y: 80), CGPoint(x: 180, y: 140)], width: 4)
    session.add(spotlight)
    let before = session.document
    let index = session.timelineIndex
    session.beginSpotlightMagnificationAdjustment(for: spotlight.id)
    #expect(session.spotlightMagnificationFeedbackID == nil)
    session.setSpotlightMagnification(30, for: spotlight.id)
    session.setSpotlightMagnification(140, for: spotlight.id)
    #expect(session.document == before)
    let preview = try #require(session.renderingDocument.marks.first)
    #expect(preview.spotlightOpeningRect.size == CGSize(width: 200, height: 120))
    #expect(preview.outlineHandlePosition(.right) == CGPoint(x: 232, y: 110))
    #expect(session.spotlightMagnificationFeedbackID == spotlight.id)
    session.endSpotlightMagnificationAdjustment()
    #expect(session.spotlightMagnificationFeedbackID == nil)
    #expect(session.timelineIndex == index + 1)
    #expect(session.annotationHits(at: CGPoint(x: 224, y: 110)).contains(.mark(spotlight.id)))
    let bounds = try #require(session.selectionWireframeBounds)
    session.resizeSelection(from: bounds, handle: .right, to: CGPoint(x: 252, y: 110))
    let resized = try #require(session.marks.first)
    #expect(resized.outlineHandlePosition(.left) == preview.outlineHandlePosition(.left))
    #expect(resized.outlineHandlePosition(.right) == CGPoint(x: 252, y: 110))
    #expect(resized.rect.width == 110)
    session.undoManager.undo()
    #expect(session.marks.first?.spotlightMagnificationPercent == 100)

    for (digit, code, percent) in [("1", UInt16(18), 10), ("9", 25, 90), ("0", 29, 0)] {
      let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: 0, context: nil, characters: digit, charactersIgnoringModifiers: digit,
        isARepeat: false, keyCode: code))
      canvas.keyDown(with: event)
      #expect(session.spotlightMagnification(for: spotlight.id) == percent)
      #expect(session.marks.first?.points == spotlight.points)
      #expect(session.spotlightMagnificationFeedbackID == spotlight.id)
    }
    try await Task.sleep(for: .seconds(1))
    #expect(session.spotlightMagnificationFeedbackID == nil)
    session.undoManager.undo()
    #expect(session.marks.first?.spotlightMagnificationPercent == 90)
    session.duplicateSelection(by: CGSize(width: 8, height: 8))
    let archive = try PropertyListDecoder().decode(CanvasArchive.self, from: PropertyListEncoder().encode(session.archive()))
    let recovered = try AnnotationSession(archive: archive)
    #expect(recovered.marks.map(\.spotlightMagnificationPercent) == [90, 90])
  }

  @Test(arguments: [
    AnnotationTool.spotlight, .rectangle, .circle, .line, .arrow,
    .freeDraw, .highlighter, .text, .step, .ruler, .blur, .pixelate, .erase
  ])
  func allToolsMoveInSelectMode(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    let clickPoint: CGPoint
    let initialMark: AnnotationMark
    switch tool {
    case .text:
      clickPoint = CGPoint(x: 80, y: 80)
      initialMark = AnnotationMark(tool: .text, points: [CGPoint(x: 60, y: 70)], text: "Test", fontSize: 24)
    case .step:
      clickPoint = CGPoint(x: 100, y: 100)
      initialMark = AnnotationMark(tool: .step, points: [CGPoint(x: 100, y: 100)])
    case .freeDraw, .highlighter:
      clickPoint = CGPoint(x: 100, y: 80)
      initialMark = AnnotationMark(tool: tool, points: [CGPoint(x: 50, y: 50), CGPoint(x: 100, y: 80), CGPoint(x: 150, y: 120)])
    default:
      clickPoint = CGPoint(x: 100, y: 85)
      initialMark = AnnotationMark(tool: tool, points: [CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 120)])
    }
    session.add(initialMark)
    session.tool = .select
    let before = session.document
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let endPoint = CGPoint(x: clickPoint.x + 20, y: clickPoint.y + 10)
    canvas.mouseDown(with: try mouse(.leftMouseDown, clickPoint, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, endPoint, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, endPoint, canvas: canvas, window: window))

    #expect(session.marks.count == 1)
    let movedMark = session.marks[0]
    #expect(movedMark.rect == before.marks[0].rect.offsetBy(dx: 20, dy: 10))
    session.undoManager.undo()
    #expect(session.document == before)
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle, .arrow, .spotlight, .freeDraw, .line])
  func freshlyDrawnStrokeCanBeMovedWithoutSwitchingTools(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { canvas.cancelDraft(); window.close() }
    session.tool = tool
    let start = CGPoint(x: 50, y: 50), end = CGPoint(x: 160, y: 130)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    let mark = try #require(session.marks.first)
    let before = session.document, index = session.timelineIndex
    let onStroke = CGPoint(x: 105, y: tool.isShape || tool == .spotlight ? 50 : 90)
    let offStroke = CGPoint(x: 86, y: 90)
    canvas.mouseMoved(with: try mouse(.mouseMoved, offStroke, canvas: canvas, window: window))
    #expect(NSCursor.current == AnnotationCanvas.cursor(for: tool))
    canvas.mouseMoved(with: try mouse(.mouseMoved, onStroke, canvas: canvas, window: window))
    #expect(NSCursor.current == AnnotationCanvas.moveCursor)
    canvas.mouseDown(with: try mouse(.leftMouseDown, onStroke, canvas: canvas, window: window))
    #expect(NSCursor.current == .closedHand)
    let destination = CGPoint(x: onStroke.x + 30, y: onStroke.y + 20)
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, destination, canvas: canvas, window: window))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, destination, canvas: canvas, window: window))
    #expect(session.tool == tool && session.marks.map(\.id) == [mark.id])
    #expect(session.marks.first?.points == mark.points.map { CGPoint(x: $0.x + 30, y: $0.y + 20) })
    #expect(session.timelineIndex == index + 1)
    session.undoManager.undo()
    #expect(session.document == before)
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle, .arrow, .freeDraw])
  func clickingBlankAreaAfterDrawingShapeSelectsItAndShowsNodes(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { canvas.cancelDraft(); window.close() }
    session.tool = tool
    let start = CGPoint(x: 50, y: 50), end = CGPoint(x: 160, y: 130)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    let mark = try #require(session.marks.first)
    #expect(session.tool == tool)

    // Click on blank area -> switches to .select tool, shows nodes, allows direct adjustments
    let blankPoint = CGPoint(x: 250, y: 250)
    canvas.mouseDown(with: try mouse(.leftMouseDown, blankPoint, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, blankPoint, canvas: canvas, window: window))
    #expect(session.tool == .select)
    #expect(session.selectedMarks.map(\.id) == [mark.id])
    #expect(canvas.shapeNodeCursorRects.count == (tool == .arrow ? 2 : 8))

    // Verify hover near edge displays move cross cursor in select mode
    let onStroke: CGPoint
    if tool == .rectangle { onStroke = CGPoint(x: 80, y: 50) }
    else if tool == .circle { onStroke = CGPoint(x: 156, y: 75) }
    else { onStroke = CGPoint(x: 105, y: 90) }
    canvas.mouseMoved(with: try mouse(.mouseMoved, onStroke, canvas: canvas, window: window))
    #expect(NSCursor.current == AnnotationCanvas.moveCursor)

    // Directly adjust the drawn shape/arrow
    if tool == .arrow {
      // Adjust arrow by dragging end node
      let endNode = mark.points[1]
      canvas.mouseDown(with: try mouse(.leftMouseDown, endNode, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: endNode.x + 20, y: endNode.y), canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: endNode.x + 20, y: endNode.y), canvas: canvas, window: window))
      let adjusted = try #require(session.marks.first)
      #expect(adjusted.points[1].x == endNode.x + 20)
      #expect(adjusted.points[1].y == endNode.y)

      // Move arrow from shaft
      let newStroke = CGPoint(x: (adjusted.points[0].x + adjusted.points[1].x) / 2,
                              y: (adjusted.points[0].y + adjusted.points[1].y) / 2)
      canvas.mouseDown(with: try mouse(.leftMouseDown, newStroke, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: newStroke.x + 15, y: newStroke.y + 10), canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: newStroke.x + 15, y: newStroke.y + 10), canvas: canvas, window: window))
      let moved = try #require(session.marks.first)
      #expect(moved.points[0].x == adjusted.points[0].x + 15)
      #expect(moved.points[0].y == adjusted.points[0].y + 10)
    } else {
      let wireframe = try #require(session.selectionWireframeBounds)
      let handle = CanvasResizeHandle.bottomRight
      let handlePos = session.selectionHandlePosition(handle, in: wireframe)
      canvas.mouseDown(with: try mouse(.leftMouseDown, handlePos, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: handlePos.x + 20, y: handlePos.y + 20), canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: handlePos.x + 20, y: handlePos.y + 20), canvas: canvas, window: window))
      let resized = try #require(session.marks.first)
      #expect(resized.rect.width > mark.rect.width)

      // Directly adjust the drawn shape by moving from edge
      let currentStroke = tool == .rectangle ? CGPoint(x: 80, y: 50) : (tool == .circle ? CGPoint(x: 176, y: 75) : CGPoint(x: (resized.rect.minX + resized.rect.maxX) / 2, y: (resized.rect.minY + resized.rect.maxY) / 2))
      canvas.mouseDown(with: try mouse(.leftMouseDown, currentStroke, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: currentStroke.x + 15, y: currentStroke.y + 10), canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: currentStroke.x + 15, y: currentStroke.y + 10), canvas: canvas, window: window))
      let moved = try #require(session.marks.first)
      #expect(moved.rect.origin.x == resized.rect.origin.x + 15)
      #expect(moved.rect.origin.y == resized.rect.origin.y + 10)
    }
  }

  func trackpadClickBlankAreaAfterDrawingShapeSelectsIt(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { canvas.cancelDraft(); window.close() }
    session.tool = tool
    let start = CGPoint(x: 50, y: 50), end = CGPoint(x: 160, y: 130)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    let mark = try #require(session.marks.first)
    #expect(session.tool == tool)

    // Trackpad click with realistic 3.5 points of jiggle on blank area
    let blankPoint = CGPoint(x: 250, y: 250)
    let jigglePoint = CGPoint(x: 252, y: 253)
    canvas.mouseDown(with: try mouse(.leftMouseDown, blankPoint, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, jigglePoint, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, jigglePoint, canvas: canvas, window: window))
    #expect(session.tool == .select)
    #expect(session.selectedMarks.map(\.id) == [mark.id])
    #expect(canvas.shapeNodeCursorRects.count == (tool == .arrow ? 2 : 8))
  }

  @Test func arrowsMoveInImagePixelsAndShiftMovesTenWithoutChangingTextTools() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 50, y: 50)]))
    let original = session.document
    session.setExplicitZoom(8)
    #expect(session.nudgeSelection(keyCode: 124, modifiers: []))
    #expect(session.marks[0].points[0] == CGPoint(x: 51, y: 50))
    #expect(session.nudgeSelection(keyCode: 125, modifiers: .shift))
    #expect(session.marks[0].points[0] == CGPoint(x: 51, y: 60))
    session.undoManager.undo(); session.undoManager.undo()
    #expect(session.document == original)
    session.tool = .text
    #expect(!session.nudgeSelection(keyCode: 124, modifiers: []))
    session.tool = .select
    #expect(!session.nudgeSelection(keyCode: 124, modifiers: .command))
  }

  private func image(_ color: NSColor = .red, width: Int = 120, height: Int = 80) throws -> CGImage {
    let c = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.setFillColor(color.cgColor); c.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(c.makeImage())
  }
  private func renderedCanvas(_ canvas: AnnotationCanvas) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: Int(canvas.bounds.width), height: Int(canvas.bounds.height),
      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: canvas.bounds.height); context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    canvas.effectiveAppearance.performAsCurrentDrawingAppearance { canvas.draw(canvas.bounds) }
    return try #require(context.makeImage())
  }
  @Test func explicitCopiesDeduplicateBeforeHistoryHasBeenOpened() throws {
    let firstHistory = History(), nextLaunchHistory = History()
    let text = "#FIRR-TEST-" + UUID().uuidString
    _ = try firstHistory.addText(text)
    let before = try Storage.shared.context.fetchCount(FetchDescriptor<HistoryItem>())
    let copiedAgain = try nextLaunchHistory.addText(text)
    defer { nextLaunchHistory.delete(copiedAgain) }
    #expect(nextLaunchHistory.items.count == 1)
    #expect(try Storage.shared.context.fetchCount(FetchDescriptor<HistoryItem>()) == before)
  }
  @Test func threeImagesAppendWithoutOverlapAtOriginalPixels() throws {
    let session = AnnotationSession(image: try image())
    try session.append(image(.blue, width: 40, height: 100))
    try session.append(image(.green, width: 70, height: 60))
    #expect(session.imageLayers.map(\.frame.minX) == [0, 120, 160])
    #expect(session.imageLayers.allSatisfy { $0.frame.minY == 0 })
    #expect(session.bounds.size == CGSize(width: 230, height: 100))
    #expect(ColorSampling.hex(image: session.image, point: CGPoint(x: 130, y: 20)) == "#0000FF")
    session.undoManager.undo()
    #expect(session.imageLayers.count == 2 && session.image.width == 160)
    session.undoManager.redo()
    #expect(session.imageLayers.count == 3 && session.image.width == 230)
  }
  @Test func imagePasteUsesSelectedRightEdgeAndAllowsOverlappingOtherImages() throws {
    let session = AnnotationSession(image: try image())
    try session.append(image(.blue, width: 40, height: 100))
    let blue = session.imageLayers[1]
    session.selectedImageIDs = [session.primaryID]
    session.moveSelection(by: CGSize(width: 30, height: 40))
    try session.append(image(.green, width: 70, height: 60))
    #expect(session.imageLayers[1] == blue)
    #expect(session.imageLayers[2].frame == CGRect(x: 150, y: 40, width: 70, height: 60))
    #expect(session.imageLayers[2].frame.intersects(blue.frame))
    #expect(ColorSampling.hex(image: session.image, point: CGPoint(x: 155, y: 50)) == "#00FF00")
    session.select(nil)
    try session.append(image(.white, width: 20, height: 20))
    #expect(session.imageLayers[3].frame.origin == CGPoint(x: 220, y: 40))
  }

  @Test func imageGroupMovementKeepsRelativePositionsAtCanvasBoundary() throws {
    let session = AnnotationSession(image: try image())
    try session.append(image(.blue, width: 40, height: 40))
    let before = session.imageLayers
    session.selectedImageIDs = Set(before.map(\.id))
    session.moveSelection(by: CGSize(width: -80, height: 20))
    #expect(session.imageLayers[0].frame.origin == CGPoint(x: 0, y: 20))
    #expect(session.imageLayers[1].frame.origin == CGPoint(x: before[1].frame.minX, y: 20))
  }

  @Test(arguments: [CGFloat(0.5), 1, 2], [false, true])
  func selectedImageDragCreatesARegionWithoutSnappingOrMovingObjects(_ zoom: CGFloat, _ cancel: Bool) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    try session.append(image(.blue, width: 80, height: 80))
    let id = session.imageLayers[1].id
    session.moveSelection(by: CGSize(width: 60, height: 60))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 275, y: 75), CGPoint(x: 285, y: 85)]))
    session.selectedImageIDs = [id]; session.selectedIDs = []; session.selectedID = nil
    session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(zoom * session.backingScaleFactor)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * zoom, y: canvas.imageRect.minY + point.y * zoom)
    }
    let before = session.document, index = session.timelineIndex
    let start = local(CGPoint(x: 300, y: 100)), end = local(CGPoint(x: 240 + 4 / zoom, y: 40 + 5 / zoom))
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    #expect(session.selectionRegion != nil && session.selectedImageIDs.isEmpty && canvas.alignmentGuides.isEmpty)
    #expect(session.document == before && session.timelineIndex == index)
    if cancel { canvas.cancelOperation(nil) }
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index)
    #expect(canvas.alignmentGuides.isEmpty && session.pan == .zero)
    #expect(session.selectedImageIDs.isEmpty)
    #expect(cancel ? session.selectionRegion == nil : session.selectionRegion != nil)
  }

  @Test func draggingSelectedImageAcrossAnotherImageKeepsBothImagesInPlace() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    try session.append(image(.blue, width: 80, height: 80))
    session.moveSelection(by: CGSize(width: 60, height: 60))
    session.tool = .select
    let before = session.document, index = session.timelineIndex
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 340, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = CGPoint(x: 300, y: 100), end = CGPoint(x: 120, y: 120)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index)
    #expect(canvas.alignmentGuides.isEmpty && session.selectedImageIDs.isEmpty && session.selectionRegion != nil)
    #expect(ColorSampling.hex(image: try AnnotationRenderer().render(session: session), point: end) == "#FF0000")
  }

  @Test func draggingMarkFromMixedSelectionMovesOnlyMarks() throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    try session.append(image(.blue, width: 100, height: 100))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 160)]))
    let mark = session.marks[0]
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 200, y: 200), CGPoint(x: 220, y: 220)]))
    let other = session.marks[1]
    session.selectedIDs = [mark.id]; session.selectedID = mark.id
    session.selectedImageIDs = Set(session.imageLayers.map(\.id)); session.tool = .select
    let layers = session.imageLayers, before = session.document, index = session.timelineIndex
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = CGPoint(x: 120, y: 120), end = CGPoint(x: 150, y: 140)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    #expect(session.document == before && session.selectedImageIDs.isEmpty)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.imageLayers == layers && session.marks[1] == other)
    #expect(session.marks[0].points == mark.points.map { CGPoint(x: $0.x + 30, y: $0.y + 20) })
    #expect(session.timelineIndex == index + 1)
  }

  @Test func imageSnappingIgnoresDistantEdgesAndPreservesAxisLocks() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    try session.append(image(.blue, width: 80, height: 80))
    let far = session.snappingImageMovement(by: CGSize(width: 4, height: 300), tolerance: 6)
    #expect(far.delta == CGSize(width: 4, height: 300) && far.guides.isEmpty)
    let locked = session.snappingImageMovement(by: CGSize(width: 40, height: 4), tolerance: 6, vertical: false)
    #expect(locked.delta == CGSize(width: 40, height: 4))
    #expect(locked.guides.isEmpty)
    let outside = session.snappingImageMovement(by: CGSize(width: 7, height: 7), tolerance: 6)
    #expect(outside.delta == CGSize(width: 7, height: 7) && outside.guides.isEmpty)
  }

  @Test(arguments: ["left", "right", "top", "bottom", "below"])
  func imageEdgesSnapWhileOverlappingOrTouching(_ edge: String) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    try session.append(image(.blue, width: 80, height: 80))
    let delta: CGSize, expected: CGSize
    switch edge {
    case "left": delta = CGSize(width: -196, height: 60); expected = CGSize(width: -200, height: 60)
    case "right": delta = CGSize(width: -76, height: 60); expected = CGSize(width: -80, height: 60)
    case "top": delta = CGSize(width: -100, height: 4); expected = CGSize(width: -100, height: 0)
    case "bottom": delta = CGSize(width: -100, height: 124); expected = CGSize(width: -100, height: 120)
    default: delta = CGSize(width: -100, height: 204); expected = CGSize(width: -100, height: 200)
    }
    let snapped = session.snappingImageMovement(by: delta, tolerance: 6)
    #expect(snapped.delta == expected && snapped.guides.count == 1)
  }

  @Test func pastedImageGroupsKeepRelativeGeometryAndRotationToTheRight() throws {
    let source = AnnotationSession(image: try image(width: 100, height: 100))
    try source.append(image(.blue, width: 60, height: 40))
    source.transformSelection(rotation: 90)
    let original = source.imageLayers
    let sourceBounds = original.map(\.displayBounds).reduce(CGRect.null) { $0.union($1) }
    let target = AnnotationSession(image: try image(width: 300, height: 200))
    try target.pasteEditableObjects(from: source.archive())
    let pasted = Array(target.imageLayers.suffix(2))
    for (before, after) in zip(original, pasted) {
      #expect(after.id != before.id && after.rotation == before.rotation && after.frame.size == before.frame.size)
      #expect(abs(after.frame.minX - before.frame.minX - (300 - sourceBounds.minX)) < 0.0001)
      #expect(abs(after.frame.minY - before.frame.minY + sourceBounds.minY) < 0.0001)
    }
    let bounds = pasted.map(\.displayBounds).reduce(CGRect.null) { $0.union($1) }
    #expect(abs(bounds.minX - 300) < 0.0001 && abs(bounds.minY) < 0.0001)
  }
  @Test func movingAndDeletingAnImageCarriesItsMarksAndCanUndo() throws {
    let session = AnnotationSession(image: try image())
    session.add(AnnotationMark(tool: .rectangle, points: [.init(x: 10, y: 10), .init(x: 40, y: 30)]))
    let mark = try #require(session.marks.first)
    #expect(mark.imageID == session.primaryID)
    session.selectedImageIDs = [session.primaryID]; session.selectedIDs = []; session.selectedID = nil
    session.moveSelection(by: CGSize(width: 20, height: 30))
    #expect(session.imageLayers[0].frame.origin == CGPoint(x: 20, y: 30))
    #expect(session.marks[0].points[0] == CGPoint(x: 30, y: 40))
    session.deleteSelection()
    #expect(session.imageLayers.isEmpty && session.marks.isEmpty)
    session.undoManager.undo()
    #expect(session.imageLayers.count == 1 && session.marks.count == 1)
  }
  @Test func archiveRestoresLayersCropUndoAndRedoAfterReopen() throws {
    let session = AnnotationSession(image: try image())
    try session.append(image(.blue, width: 50, height: 50))
    session.setCrop(CGRect(x: 15, y: 15, width: 100, height: 40))
    session.undoManager.undo()
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.imageLayers.count == 2 && reopened.document.crop == nil)
    #expect(reopened.undoManager.canRedo && reopened.undoManager.canUndo)
    reopened.undoManager.redo()
    #expect(reopened.document.crop == CGRect(x: 15, y: 15, width: 100, height: 40))
    reopened.undoManager.undo(); reopened.undoManager.undo()
    #expect(reopened.imageLayers.count == 1)
  }
  @Test func newEditAfterUndoDropsAbandonedBranch() throws {
    let session = AnnotationSession(image: try image())
    session.setFrame(padding: 16); session.setFrame(padding: 32); session.undoManager.undo()
    session.setFrame(border: true)
    #expect(!session.undoManager.canRedo)
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.document.padding == 16 && reopened.document.border)
    #expect(!reopened.undoManager.canRedo)
  }
  @Test func archiveStorageKeepsSourceAfterHistoryAssetRemovalAndCollectsOnlyOrphans() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.CanvasTests.\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CanvasDocumentStore(root: root), session = AnnotationSession(image: try image())
    let key = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64), draft = UUID()
    session.add(AnnotationMark(tool: .text, points: [.init(x: 10, y: 10)], text: "editable"))
    try store.write(session.archive(), key: key); try store.write(session.archive(), key: other)
    try store.write(session.archive(), key: draft.uuidString, draft: true)
    try store.collect(keeping: [key])
    #expect(try store.read(key: other) == nil)
    let restored = try AnnotationSession(archive: #require(try store.read(key: key)))
    #expect(restored.marks.first?.text == "editable")
    #expect(store.draftIDs() == [draft])
    store.removeDraft(draft); #expect(store.draftIDs().isEmpty)
    #expect(throws: (any Error).self) { try store.write(session.archive(), key: "../../outside") }
  }
  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func transparentPNGPreviewShowsAnOpaqueDistinctCheckerboard(_ appearanceName: NSAppearance.Name) throws {
    let previous = Preferences[.translucentPanelBackground]
    Preferences[.translucentPanelBackground] = false
    defer { Preferences[.translucentPanelBackground] = previous }
    let context = try #require(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(NSColor.red.cgColor); context.fill(CGRect(x: 40, y: 24, width: 16, height: 16))
    // Exercise PNG decoding too, rather than testing an already-decoded alpha buffer only.
    let png = try AnnotationRenderer.pngData(for: #require(context.makeImage()))
    let session = AnnotationSession(image: try AnnotationEditorCoordinator.decode(png))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    // Use a wider canvas so areas outside imageRect are also exercised for full-canvas checkerboard.
    canvas.frame = CGRect(x: 0, y: 0, width: 200, height: 64)
    let appearance = try #require(NSAppearance(named: appearanceName)); canvas.appearance = appearance
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 64,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0))
    let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = graphics
    appearance.performAsCurrentDrawingAppearance { canvas.draw(canvas.bounds) }
    let first = try #require(bitmap.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
    let second = try #require(bitmap.colorAt(x: 12, y: 4)?.usingColorSpace(.sRGB))
    #expect(first.alphaComponent > 0.99 && second.alphaComponent > 0.99,
      "preview alpha: \(first.alphaComponent), \(second.alphaComponent)")
    #expect(abs(first.redComponent - second.redComponent) >= 0.08,
      "checker contrast: \(first), \(second)")
    let insideFirst = try #require(bitmap.colorAt(x: Int(canvas.imageRect.minX) + 4, y: 4)?.usingColorSpace(.sRGB))
    let insideSecond = try #require(bitmap.colorAt(x: Int(canvas.imageRect.minX) + 12, y: 4)?.usingColorSpace(.sRGB))
    #expect(abs(insideFirst.redComponent - insideSecond.redComponent) >= 0.08,
      "inside imageRect checker contrast: \(insideFirst), \(insideSecond)")
    let output = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 4, y: 4)) == nil)
  }

  @Test func transparentBackgroundIsNotAFlattenedCheckerboard() throws {
    let session = AnnotationSession(image: try image())
    try session.append(image(.blue, width: 40, height: 40))
    let output = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 130, y: 60)) == nil)
    session.setFrame(padding: 16); session.setBackground(nil)
    let padded = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: padded, point: CGPoint(x: 2, y: 2)) == nil)
    session.setBackground(.init(red: 0, green: 1, blue: 0))
    let filled = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: filled, point: CGPoint(x: 2, y: 2)) == "#00FF00")
  }
  @Test func regionCommandCopyPasteAndDuplicateKeepOnlySelectedEditableObjects() throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let oldOCR = Preferences[.ocrModuleEnabled]
    Preferences[.ocrModuleEnabled] = false
    defer { Preferences[.ocrModuleEnabled] = oldOCR }
    let source = AnnotationSession(image: try image(width: 300, height: 200))
    source.add(AnnotationMark(tool: .text, points: [CGPoint(x: 30, y: 30)], width: 3,
      text: UUID().uuidString, fontSize: 18))
    let original = source.marks[0]
    source.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 240, y: 150), CGPoint(x: 280, y: 180)]))
    let outside = source.marks[1]
    source.setBackground(.init(red: 0, green: 1, blue: 0))
    source.selectRegion(CGRect(x: 20, y: 20, width: 40, height: 40))
    let sourceController = AnnotationWindowController(session: source, onClose: {})
    let targetController = AnnotationWindowController(image: try image(width: 300, height: 200), onClose: {})
    let window = try #require(sourceController.window)
    defer { window.close(); targetController.window?.close() }
    func command(_ key: String, code: UInt16, target: NSWindow? = nil) throws -> NSEvent {
      try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: (target ?? window).windowNumber, context: nil, characters: key,
        charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
    }
    let before = source.document
    window.sendEvent(try command("c", code: 8))
    let key = try #require(board.string(forType: AnnotationExport.editableObjectsType))
    defer {
      if let copied = History.shared.items.first(where: { $0.item.imageAsset?.fingerprint == key }) { History.shared.delete(copied) }
    }
    let archive = try #require(try CanvasDocumentStore.shared.read(key: key))
    #expect(archive.timeline[archive.index].marks.map(\.id) == [original.id])
    #expect(archive.timeline[archive.index].layers.isEmpty)
    #expect(archive.timeline[archive.index].background == nil)
    #expect(source.document == before && source.selectionRegion != nil)
    let png = try #require(board.data(forType: .png))
    let preview = try AnnotationEditorCoordinator.decode(png)
    #expect(preview.width > 40) // Copy the whole selected object, rather than clipping it to the marquee.
    let targetWindow = try #require(targetController.window)
    targetWindow.sendEvent(try command("v", code: 9, target: targetWindow))
    let target = targetController.session
    let pasted = try #require(target.marks.first)
    #expect(target.marks.count == 1 && target.imageLayers.count == 1)
    #expect(pasted.id != original.id && pasted.text == original.text && pasted.fontSize == original.fontSize)
    #expect(pasted.width == original.width && pasted.color == original.color && pasted.rotation == original.rotation)
    #expect(pasted.imageID == nil)
    board.clearContents()
    board.setString("Previous clipboard content", forType: .string)
    window.sendEvent(try command("d", code: 2))
    #expect(source.marks.count == 3 && source.marks[0] == original && source.marks[1] == outside)
    #expect(source.marks[2].id != original.id && source.marks[2].text == original.text)
    #expect(board.string(forType: AnnotationExport.editableObjectsType) == key)
    #expect(board.data(forType: .png) == png)
    targetWindow.sendEvent(try command("v", code: 9, target: targetWindow))
    #expect(target.marks.count == 2 && target.imageLayers.count == 1)
    #expect(target.marks[1].text == original.text && target.marks[1].id != pasted.id)
  }

  @Test func commandDuplicateWithoutSelectedObjectsPreservesClipboardAndDocument() throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    board.clearContents()
    board.setString("Keep this clipboard", forType: .string)
    let session = AnnotationSession(image: try image())
    session.selectRegion(CGRect(x: 10, y: 10, width: 20, height: 20))
    let controller = AnnotationWindowController(session: session, onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    let before = session.document, changeCount = board.changeCount
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "d",
      charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2))
    window.sendEvent(event)
    #expect(session.document == before && board.changeCount == changeCount)
    #expect(board.string(forType: .string) == "Keep this clipboard")
  }

  @Test func canvasClipboardShortcutsRouteEachOperationOnce() throws {
    let session = AnnotationSession(image: try image())
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    var copies = 0, pastes = 0, combined = 0
    session.onCopy = { copies += 1 }
    session.onPaste = { pastes += 1 }
    session.onCopyAndPaste = { combined += 1 }
    for (key, code) in [("c", UInt16(8)), ("v", UInt16(9)), ("d", UInt16(2))] {
      let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: 0, context: nil, characters: key,
        charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
      #expect(canvas.performKeyEquivalent(with: event))
    }
    #expect(copies == 1 && pastes == 1 && combined == 1)
  }

  @Test func pastedImageObjectsKeepResourcesAndAttachedAnnotationProperties() throws {
    let source = AnnotationSession(image: try image(width: 200, height: 200))
    try source.append(image(.blue, width: 50, height: 50))
    let layerID = source.imageLayers[1].id
    var mark = AnnotationMark(tool: .step, points: [CGPoint(x: 220, y: 20), CGPoint(x: 235, y: 35)], width: 4, number: 7)
    mark.rotation = 15
    source.add(mark)
    source.selectRegion(CGRect(x: 200, y: 0, width: 50, height: 50))
    source.select(AnnotationSession.Hit.image(layerID))
    let full = try source.archive()
    let copied = CanvasArchive(primaryID: full.primaryID, resources: full.resources,
      timeline: [AnnotationRenderer().selectionDocument(session: source, objectsOnly: true)], index: 0)
    let target = AnnotationSession(image: try image(width: 300, height: 200))
    let before = target.document, index = target.timelineIndex
    try target.pasteEditableObjects(from: copied)
    let layer = try #require(target.imageLayers.last), pasted = try #require(target.marks.first)
    #expect(target.imageLayers.count == 2 && target.marks.count == 1 && layer.id != layerID)
    #expect(layer.frame.origin == CGPoint(x: 300, y: 0))
    #expect(pasted.points == mark.points.map { CGPoint(x: $0.x + 100, y: $0.y) })
    #expect(pasted.imageID == layer.id && pasted.number == 7 && pasted.rotation == 15 && pasted.points.count == 2)
    #expect(target.resources[layer.id] == source.resources[layerID])
    #expect(target.timelineIndex == index + 1)
    target.undoManager.undo(); #expect(target.document == before)
    target.undoManager.redo()
    #expect(try AnnotationSession(archive: target.archive()).document == target.document)
  }

  @Test func invalidEditablePasteLeavesTheTargetDocumentAndResourcesIntact() throws {
    let target = AnnotationSession(image: try image(width: 100, height: 100))
    let before = target.document, resources = target.resources, index = target.timelineIndex
    let invalid = CanvasArchive(primaryID: UUID(), resources: [:], timeline: [AnnotationDocument()], index: 0)
    #expect(throws: (any Error).self) { try target.pasteEditableObjects(from: invalid) }
    #expect(target.document == before && target.resources == resources && target.timelineIndex == index)
  }

  @Test func selectedImageCopyExcludesOtherImagesAndIncludesAssociatedMarks() throws {
    let session = AnnotationSession(image: try image())
    try session.append(image(.blue, width: 40, height: 40))
    let id = session.imageLayers[1].id
    session.add(AnnotationMark(tool: .line, points: [.init(x: 125, y: 20), .init(x: 150, y: 20)], color: .init(red: 0, green: 1, blue: 0)))
    session.selectedImageIDs = [id]; session.selectedIDs = []; session.selectedID = nil
    let renderer = AnnotationRenderer(), output = try renderer.render(session: session, selection: true)
    #expect(output.width == 40 && output.height == 40)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 10, y: 20)) == "#00FF00")
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 10, y: 5)) == "#0000FF")
    let all = try renderer.render(session: session)
    #expect(all.width == 160 && all.height == 80)
  }
  @Test func aCopiedSelectionReopensWithItsOwnCropAndEditableLayer() throws {
    let session = AnnotationSession(image: try image())
    try session.append(image(.blue, width: 40, height: 40))
    let archive = try session.archive(), document = AnnotationRenderer().selectionDocument(session: session)
    let selectionArchive = CanvasArchive(primaryID: archive.primaryID, resources: archive.resources, timeline: [document], index: 0)
    let restored = try AnnotationSession(archive: selectionArchive)
    #expect(restored.imageLayers.count == 1)
    #expect(try AnnotationRenderer().render(session: restored).width == 40)
    #expect(restored.document.crop == document.crop)
  }
  @Test func imageStackingAlsoOrdersItsAttachedAnnotations() throws {
    let session = AnnotationSession(image: try image())
    session.add(AnnotationMark(tool: .line, points: [.init(x: 5, y: 20), .init(x: 30, y: 20)], color: .init(red: 0, green: 1, blue: 0)))
    try session.append(image(.blue, width: 40, height: 40))
    session.moveSelection(by: CGSize(width: -120, height: 0))
    let renderer = AnnotationRenderer()
    #expect(ColorSampling.hex(image: try renderer.render(session: session), point: CGPoint(x: 10, y: 20)) == "#0000FF")
    session.reorderSelection(front: false)
    #expect(ColorSampling.hex(image: try renderer.render(session: session), point: CGPoint(x: 10, y: 20)) == "#00FF00")
  }
  @Test func originalPixelSamplingIgnoresAnnotationsAndConvertsToUppercaseHEX() throws {
    let session = AnnotationSession(image: try image())
    session.add(AnnotationMark(tool: .line, points: [.init(x: 5, y: 20), .init(x: 110, y: 20)], color: .init(red: 0, green: 0, blue: 1), width: 20))
    let (source, point) = try #require(session.samplingSource(at: CGPoint(x: 40, y: 20)))
    #expect(ColorSampling.hex(image: source, point: point) == "#FF0000")
    let output = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 40, y: 20)) == "#0000FF")
  }
  @Test func textCanBeReeditedAndLayerTransformsAreUndoable() throws {
    let session = AnnotationSession(image: try image())
    session.add(AnnotationMark(tool: .text, points: [.init(x: 10, y: 10)], text: "before"))
    let id = try #require(session.marks.first?.id)
    session.editText(id: id, text: "after")
    #expect(session.marks[0].text == "after")
    session.transformSelection(scale: 1.2, rotation: 15)
    #expect(session.marks[0].rotation == 15)
    session.undoManager.undo(); #expect(session.marks[0].rotation == 0)
    session.undoManager.undo(); #expect(session.marks[0].text == "before")
  }
  @Test func escapeCancelsToolBeforeInvokingWholeCanvasCopyAndClose() throws {
    let session = AnnotationSession(image: try image()), renderer = AnnotationRenderer()
    let canvas = AnnotationCanvas(session: session, renderer: renderer)
    var exits = 0; session.onEscape = { exits += 1 }; session.tool = .eyedropper
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    canvas.keyDown(with: escape)
    #expect(session.tool == .select && exits == 0)
    canvas.keyDown(with: escape); #expect(exits == 1)
  }
  @Test func panningAndZoomDoNotChangeStoredGeometryOrExportPixels() throws {
    let session = AnnotationSession(image: try image())
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
    let before = canvas.imageRect
    session.setExplicitZoom(2); session.pan = CGSize(width: 23, height: -14)
    #expect(canvas.imageRect.width == 240 && canvas.imageRect != before)
    #expect(session.document == AnnotationDocument() && !session.undoManager.canUndo)
    #expect(try AnnotationRenderer().render(session: session).width == 120)
  }
  @Test func cutBreaksAndLateRecognitionRespectClipboardOwnership() {
    #expect(OCRTextFormatting.cutBreaks("hello\r\nworld") == "hello world")
    #expect(OCRTextFormatting.cutBreaks("识别\n内容") == "识别内容")
    #expect(OCRTextFormatting.cutBreaks(" \n ") == "")
    #expect(OCRTextFormatting.mayCopy(startChangeCount: 9, currentChangeCount: 9))
    #expect(!OCRTextFormatting.mayCopy(startChangeCount: 9, currentChangeCount: 10))
  }
  @Test func invalidOutputSizeFailsBeforeAllocating() {
    for size in [CGSize(width: 40000, height: 1), CGSize(width: 12000, height: 12000), CGSize(width: CGFloat.infinity, height: 2)] {
      #expect(throws: AnnotationRenderer.Failure.imageTooLarge) { try AnnotationRenderer.validateSize(size) }
    }
  }
  @Test func folderSaveAlwaysCreatesANewPNG() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.SaveTests.\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let image = try image(), first = try CaptureFolder.save(image, to: root), second = try CaptureFolder.save(image, to: root)
    #expect(first != second && first.pathExtension == "png")
    #expect(try AnnotationEditorCoordinator.decode(Data(contentsOf: second)).width == 120)
  }
  @Test func scrollingFramesAreMatchedAndBlankOrReverseContentIsRejected() throws {
    let c = try #require(CGContext(data: nil, width: 120, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for y in 0..<300 {
      for x in stride(from: 0, to: 120, by: 6) {
        let value = CGFloat((y * 73 + x * 47 + y * x) % 255) / 255
        c.setFillColor(CGColor(gray: value, alpha: 1)); c.fill(CGRect(x: x, y: y, width: 6, height: 1))
      }
    }
    let source = try #require(c.makeImage())
    let first = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: 120, height: 180)))
    let next = try #require(source.cropping(to: CGRect(x: 0, y: 100, width: 120, height: 180)))
    #expect(try ScrollingStitcher.overlap(previous: first, next: next) == 80)
    let combined = try ScrollingStitcher.append(existing: first, previous: first, next: next)
    #expect(combined.height == 280)
    #expect(try ScrollingStitcher.append(existing: combined, previous: next, next: next) === combined)
    #expect(throws: (any Error).self) { try ScrollingStitcher.overlap(previous: first, next: image(.white, width: 120, height: 180)) }
  }
  @Test func fillCanvasAspectFillScalesLayerToCoverAndCenters() throws {
    let session = AnnotationSession(image: try image(.red, width: 100, height: 100))
    try session.append(image(.blue, width: 100, height: 100))
    #expect(session.imageLayers.count == 2)
    #expect(session.document.canvasSize == CGSize(width: 200, height: 100))

    let secondID = session.imageLayers[1].id
    session.selectedImageIDs = [secondID]
    session.deleteSelection()
    #expect(session.imageLayers.count == 1)
    #expect(session.imageLayers[0].frame == CGRect(x: 0, y: 0, width: 100, height: 100))
    #expect(session.document.canvasSize == CGSize(width: 200, height: 100))

    session.fillCanvas(aspectFill: true)
    #expect(session.imageLayers.count == 1)
    let filledFrame = session.imageLayers[0].frame
    #expect(filledFrame.width == 200 && filledFrame.height == 200)
    #expect(filledFrame.origin == CGPoint(x: 0, y: -50))
    #expect(session.document.canvasSize == CGSize(width: 200, height: 100))

    let renderer = AnnotationRenderer()
    let rendered = try renderer.render(session: session)
    #expect(rendered.width == 200 && rendered.height == 100)
    #expect(ColorSampling.hex(image: rendered, point: CGPoint(x: 10, y: 10)) == "#FF0000")
    #expect(ColorSampling.hex(image: rendered, point: CGPoint(x: 190, y: 50)) == "#FF0000")

    session.undoManager.undo()
    #expect(session.imageLayers[0].frame == CGRect(x: 0, y: 0, width: 100, height: 100))
    session.undoManager.redo()
    #expect(session.imageLayers[0].frame == CGRect(x: 0, y: -50, width: 200, height: 200))
  }
  @Test func fillCanvasCarriesAttachedMarksProportionally() throws {
    let session = AnnotationSession(image: try image(.red, width: 100, height: 100))
    try session.append(image(.blue, width: 100, height: 100))
    session.selectedImageIDs = [session.imageLayers[1].id]
    session.deleteSelection()

    session.add(AnnotationMark(tool: .line, points: [CGPoint(x: 20, y: 30), CGPoint(x: 40, y: 60)], width: 6))
    #expect(session.marks.count == 1)

    session.fillCanvas(aspectFill: true)
    let mark = session.marks[0]
    #expect(mark.points[0] == CGPoint(x: 40, y: 10))
    #expect(mark.points[1] == CGPoint(x: 80, y: 70))
    #expect(mark.width == 12)
  }
  @Test func fitCanvasToImageShrinksCanvasToLayerBounds() throws {
    let session = AnnotationSession(image: try image(.red, width: 100, height: 100))
    try session.append(image(.blue, width: 100, height: 100))
    session.selectedImageIDs = [session.imageLayers[1].id]
    session.deleteSelection()
    #expect(session.document.canvasSize == CGSize(width: 200, height: 100))

    session.fitCanvasToImage()
    #expect(session.document.canvasSize == CGSize(width: 100, height: 100))
    #expect(session.imageLayers[0].frame == CGRect(x: 0, y: 0, width: 100, height: 100))

    let rendered = try AnnotationRenderer().render(session: session)
    #expect(rendered.width == 100 && rendered.height == 100)
  }
  @Test func spaceDragPansCanvasWithoutDisplacingImage() throws {
    let session = AnnotationSession(image: try image(.red, width: 100, height: 100))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = canvas

    let spaceDown = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
    canvas.keyDown(with: spaceDown)
    #expect(session.isSpaceHeld)

    let ptStart = canvas.convert(CGPoint(x: 100, y: 100), to: nil)
    let ptDrag = canvas.convert(CGPoint(x: 130, y: 120), to: nil)

    let mouseDown = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: ptStart, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseDown(with: mouseDown)

    let mouseDragged = try #require(NSEvent.mouseEvent(with: .leftMouseDragged, location: ptDrag, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseDragged(with: mouseDragged)
    #expect(session.pan == CGSize(width: 30, height: 20))
    #expect(session.imageLayers[0].frame.origin == .zero)

    let mouseUp = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: ptDrag, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseUp(with: mouseUp)

    let spaceUp = try #require(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
    canvas.keyUp(with: spaceUp)
    #expect(!session.isSpaceHeld)
  }
  @Test func commandDraggingOnImageForcesMarqueeSelection() throws {
    let session = AnnotationSession(image: try image(.red, width: 100, height: 100))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 20, y: 20), CGPoint(x: 40, y: 40)]))
    let markID = try #require(session.marks.first?.id)
    session.tool = .select

    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = canvas

    // In local canvas coordinates, image bounds (0..100, 0..100) are mapped to imageRect (0..200, 0..200).
    // Mark at (20..40, 20..40) is at local (40..80, 40..80).
    // Drag marquee from local (10, 10) to local (120, 120) which covers (5..60, 5..60) in image coordinates.
    let ptStart = canvas.convert(CGPoint(x: 10, y: 10), to: nil)
    let ptEnd = canvas.convert(CGPoint(x: 120, y: 120), to: nil)

    let mouseDown = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: ptStart, modifierFlags: [.command], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseDown(with: mouseDown)

    let mouseDragged = try #require(NSEvent.mouseEvent(with: .leftMouseDragged, location: ptEnd, modifierFlags: [.command], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseDragged(with: mouseDragged)

    #expect(session.selectionRegion != nil)
    #expect(session.selectedIDs.contains(markID))
    #expect(session.selectedImageIDs.isEmpty)
    #expect(session.imageLayers[0].frame.origin == .zero)

    let mouseUp = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: ptEnd, modifierFlags: [.command], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseUp(with: mouseUp)
    #expect(session.selectionRegion != nil)

    // Single click without dragging clears selectionRegion
    let clickDown = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: canvas.convert(CGPoint(x: 170, y: 170), to: nil), modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseDown(with: clickDown)
    let clickUp = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: canvas.convert(CGPoint(x: 170, y: 170), to: nil), modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseUp(with: clickUp)
    #expect(session.selectionRegion == nil)
  }

  @Test func zoomPopoverKeyboardShortcutsWorkWhileItsControlsOwnFocus() async throws {
    let session = AnnotationSession(image: try image())
    session.zoomToActual()
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 312, height: 360),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = NSHostingController(rootView: AnnotationZoomPopover(session: session))
    window.makeKeyAndOrderFront(nil)
    defer { window.contentViewController = nil; window.close() }
    try await Task.sleep(for: .milliseconds(50))
    for (key, code, expected) in [("=", UInt16(24), CGFloat(1.25)), ("-", 27, 1), ("0", 29, 0), ("1", 18, 1)] {
      let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
        charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
      #expect(window.performKeyEquivalent(with: event), "Unconsumed zoom shortcut: \(key)")
      #expect(abs(session.zoom - expected) < 0.0001)
    }
  }

  @Test func manualZoomControlsAndClamping() throws {
    let session = AnnotationSession(image: try image(.red, width: 100, height: 100))
    #expect(session.zoom == 0)

    session.zoomIn()
    #expect(abs(session.zoom - 1.25) < 0.001)

    session.zoomIn()
    #expect(abs(session.zoom - 1.5625) < 0.001)

    session.zoomOut()
    #expect(abs(session.zoom - 1.25) < 0.001)

    session.zoomToFit()
    #expect(session.zoom == 0)
    #expect(session.pan == .zero)

    session.zoomToActual()
    #expect(session.zoom == 1.0)
    #expect(session.pan == .zero)

    session.setExplicitZoom(2.5)
    #expect(session.zoom == 2.5)

    // Clamping limits (0.05 to 16.0)
    session.setExplicitZoom(100.0)
    #expect(session.zoom == 8.0)

    session.setExplicitZoom(0.001)
    #expect(session.zoom == 0.1)
  }
  @Test func cropTrimsImageResourcesAndDeletesOutsideLayersWithoutResizingCanvas() throws {
    let session = AnnotationSession(image: try image(.red, width: 200, height: 160))
    try session.append(image(.blue, width: 100, height: 160))
    let before = session.document, originalLayers = session.imageLayers
    let originalSize = session.bounds.size
    session.tool = .crop
    let area = CGRect(x: 25, y: 30, width: 100, height: 80)
    session.cropImages(to: area)
    #expect(session.document.crop == nil && session.bounds.size == originalSize)
    #expect(session.document.canvasSize == originalSize && session.imageLayers.count == 1)
    let layer = try #require(session.imageLayers.first), source = try #require(session.sourceImages[layer.id])
    #expect(layer.id != originalLayers[0].id && layer.frame == area)
    #expect(source.width == 100 && source.height == 80 && session.tool == .select)
    let output = try AnnotationRenderer().render(session: session)
    #expect(output.width == 300 && output.height == 160)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 40, y: 40)) == "#FF0000")
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 10, y: 10)) == nil)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 220, y: 40)) == nil)
    let after = session.document
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.document == after && reopened.imageLayers.count == 1)
    session.undoManager.undo(); #expect(session.document == before && session.imageLayers == originalLayers)
    session.undoManager.redo(); #expect(session.document == after)
    // A later crop cannot reveal pixels removed by the first crop.
    session.cropImages(to: CGRect(origin: .zero, size: originalSize))
    #expect(session.imageLayers[0].frame == area)
  }

  @Test func rotatedImageCropKeepsVisiblePixelsAndOneUndo() throws {
    let session = AnnotationSession(image: try image(.red, width: 200, height: 200))
    session.selectedImageIDs = [session.primaryID]
    session.transformSelection(rotation: 45)
    let before = session.document, canvasSize = session.bounds.size
    let renderedBefore = try AnnotationRenderer().render(session: session)
    let area = CGRect(x: 60, y: 60, width: 80, height: 80)
    session.cropImages(to: area)
    let layer = try #require(session.imageLayers.first)
    #expect(layer.frame == area && layer.rotation == 0 && session.bounds.size == canvasSize)
    let renderedAfter = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: renderedAfter, point: CGPoint(x: 100, y: 100)) == ColorSampling.hex(image: renderedBefore, point: CGPoint(x: 100, y: 100)))
    #expect(ColorSampling.hex(image: renderedAfter, point: CGPoint(x: 30, y: 100)) == nil)
    session.undoManager.undo(); #expect(session.document == before)
  }

  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func emptyHelpCreatesNoPanelAndLongMessagesFitTheScreen(_ appearance: NSAppearance.Name) throws {
    let previous = NSApp.appearance
    NSApp.appearance = NSAppearance(named: appearance)
    defer { NSApp.appearance = previous }
    let hint = AnnotationHelpView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = hint; window.orderFront(nil)
    defer { hint.hideHelp(); window.close() }
    hint.showHelp()
    #expect(hint.panel == nil)
    hint.isMessage = true
    hint.text = NSLocalizedString("Saving to Photos…", comment: "")
    hint.showHelp()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    let shortPanel = try #require(hint.panel)
    let anchor = window.convertToScreen(window.contentLayoutRect)
    let hintScreen = NSScreen.hintScreenFrame(for: anchor)
    let ocrFrame = OCRResultPanel.overlayFrame(anchor: anchor, visibleFrame: hintScreen)
    #expect(shortPanel.frame.width == 250)
    #expect(shortPanel.frame.height <= 64)
    #expect(shortPanel.frame.midX == ocrFrame.midX && shortPanel.frame.maxY == ocrFrame.maxY)
    #expect(!shortPanel.hidesOnDeactivate && !shortPanel.canBecomeKey)
    try recordPromptPreview(window: hint.panel, name: "message-short-" + String(describing: appearance))
    hint.text = NSLocalizedString("Photos has not confirmed saving. Check Photos before trying again.", comment: "")
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    #expect(shortPanel.frame.height <= 96)
    #expect(shortPanel.frame.midX == ocrFrame.midX && shortPanel.frame.maxY == ocrFrame.maxY)
    hint.text = String(repeating: "A long operation message. ", count: 40)
    hint.showHelp()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    let panel = try #require(hint.panel)
    let screen = hintScreen
    #expect(panel.frame.width == 250)
    try recordPromptPreview(window: panel, name: "message-long-" + String(describing: appearance))
    #expect(screen.contains(panel.frame))
    #expect(panel.frame.midX == screen.midX && panel.frame.maxY == screen.maxY - 60, "panel: \(panel.frame), screen: \(screen)")
  }

  @Test(arguments: [false, true])
  func immediateHelpAppearsOnEnterAndClosesOnExitWithoutTakingFocus(_ usesRichText: Bool) throws {
    let screen = try #require(NSScreen.main).visibleFrame
    let content = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
    let hint = AnnotationHelpView(frame: CGRect(x: 30, y: 140, width: 32, height: 32))
    if usesRichText { hint.richText = Text(AnnotationTool.crop.tooltip) }
    else { hint.text = AnnotationTool.crop.tooltip }
    content.addSubview(hint)
    let window = NSWindow(contentRect: CGRect(x: screen.midX - 150, y: screen.midY - 100, width: 300, height: 200),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = content; window.orderFront(nil)
    defer { hint.hideHelp(); window.close() }
    let responder = window.firstResponder
    let enter = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    hint.mouseEntered(with: enter)
    #expect(hint.panel?.isVisible == true && hint.panel?.ignoresMouseEvents == true)
    #expect(window.firstResponder === responder && hint.hitTest(.zero) == nil)
    let panel = try #require(hint.panel)
    let bubble = try #require(panel.contentView as? AnnotationHelpBubble)
    if !usesRichText {
      let label = try #require(bubble.subviews.first?.subviews.first as? NSTextField)
      #expect(label.stringValue == AnnotationTool.crop.tooltip)
    }
    let anchor = window.convertToScreen(hint.convert(hint.bounds, to: nil))
    #expect(abs(panel.frame.midX - anchor.midX) <= 0.5)
    #expect(panel.frame.maxY == anchor.minY - 4)
    #expect(panel.parent === window)
    try recordPromptPreview(window: panel, name: "control-help-\(usesRichText ? "rich" : "plain")")
    let initialFrame = panel.frame
    window.setFrameOrigin(CGPoint(x: window.frame.minX + 40, y: window.frame.minY + 30))
    #expect(panel.frame == initialFrame.offsetBy(dx: 40, dy: 30))

    hint.mouseExited(with: enter)
    #expect(hint.panel == nil && window.childWindows?.isEmpty != false)
  }

  @Test func toolbarHelpPointsToItsControlAndFollowsTheWindowWithoutTakingFocus() throws {
    let screen = try #require(NSScreen.main).visibleFrame
    let content = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
    let hint = AnnotationHelpView(frame: CGRect(x: 30, y: 140, width: 32, height: 32))
    hint.anchorsToControl = true; hint.text = "Copy (⌘C)"
    content.addSubview(hint)
    let window = NSWindow(contentRect: CGRect(x: screen.midX - 150, y: screen.midY - 100, width: 300, height: 200),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = content; window.orderFront(nil)
    defer { hint.hideHelp(); window.close() }
    let responder = window.firstResponder, wasKey = window.isKeyWindow
    hint.showHelp()
    let panel = try #require(hint.panel)
    let bubble = try #require(panel.contentView as? AnnotationHelpBubble)
    #expect(bubble.cornerRadius == bubble.bodyRect.height / 2)
    let width = Int(ceil(bubble.bounds.width)), height = Int(ceil(bubble.bounds.height))
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    bubble.drawBubble(in: context)
    let rgba = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    func alphaAt(_ x: Int, _ y: Int) -> UInt8 { rgba[((height - 1 - y) * width + x) * 4 + 3] }
    let midX = Int(bubble.bodyRect.midX), midY = Int(bubble.bodyRect.midY)
    let bottomShadowY = Int(bubble.bodyRect.minY) - 2
    #expect(alphaAt(midX, midY) == 255)
    #expect(alphaAt(midX, bottomShadowY) > 10 && alphaAt(midX, bottomShadowY) < 255)
    let anchor = window.convertToScreen(hint.convert(hint.bounds, to: nil))
    #expect(abs(panel.frame.midX - anchor.midX) <= 0.5)
    #expect(panel.frame.maxY == anchor.minY - 4)
    #expect(panel.parent === window && panel.ignoresMouseEvents && !panel.canBecomeKey)
    #expect(window.firstResponder === responder && window.isKeyWindow == wasKey)
    let initialFrame = panel.frame
    window.setFrameOrigin(CGPoint(x: window.frame.minX + 40, y: window.frame.minY + 30))
    #expect(panel.frame == initialFrame.offsetBy(dx: 40, dy: 30))
    hint.hideHelp()
    #expect(hint.panel == nil && window.childWindows?.isEmpty != false)
  }

  @Test(arguments: [CGRect(x: -1440, y: 0, width: 1440, height: 900),
                    CGRect(x: 1920, y: 1080, width: 1080, height: 1920)])
  func toolbarHelpStaysOnScreenAndFlipsAboveControlsNearTheBottom(_ screen: CGRect) {
    for x in [screen.minX + 12, screen.maxX - 44] {
      for bottom in [false, true] {
        let anchor = CGRect(x: x, y: bottom ? screen.minY + 12 : screen.maxY - 80, width: 32, height: 32)
        let placement = ControlHintPlacement(size: CGSize(width: 160, height: 28), anchor: anchor, screenFrame: screen)
        #expect(screen.contains(placement.frame))
        #expect(placement.tipAtTop != bottom)
        #expect(placement.frame.minX + placement.tipX == anchor.midX)
        if bottom { #expect(placement.frame.minY == anchor.maxY + 4) }
        else { #expect(placement.frame.maxY == anchor.minY - 4) }
      }
    }
  }

  @Test(arguments: [AnnotationTool.arrow, .rectangle, .circle, .freeDraw, .highlighter, .blur, .pixelate, .spotlight, .step, .crop])
  func drawingToolsUseExpectedToolAcrossTwoGestures(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 400, height: 400))
    session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    for offset in [CGFloat(0), CGFloat(100)] {
      let beforeGesture = session.document
      let start = CGPoint(x: 30 + offset, y: 30 + offset), end = CGPoint(x: 90 + offset, y: 90 + offset)
      canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
      #expect(session.tool == (tool == .crop ? .select : tool))
      if tool == .crop, offset > 0 { #expect(session.document == beforeGesture) }
    }
    if tool == .crop { #expect(session.document.crop == nil && session.document.canvasSize == CGSize(width: 400, height: 400)) }
    else { #expect(session.marks.count == 2) }
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    canvas.keyDown(with: escape)
    #expect(session.tool == .select)
  }

  @Test(arguments: [CGFloat(60), CGFloat(520)])
  func bubblePlaceholderAndTypingShareAdaptiveLayoutWithoutSavingPlaceholder(_ x: CGFloat) throws {
    let session = AnnotationSession(image: try image(width: 600, height: 400))
    session.tool = .text
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: x, y: 60), canvas: canvas, window: window))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let placeholder = try #require(canvas.currentEditingBubble(includePlaceholder: true))
    #expect(placeholder.text == NSLocalizedString("Enter annotation text", comment: ""))
    #expect(placeholder.textBubbleRect.contains(placeholder.textContentRect))
    #expect(field.placeholderString == nil && session.marks.isEmpty)
    canvas.appearance = NSAppearance(named: .darkAqua)
    let darkPlaceholderColor = try #require(canvas.bubblePlaceholderColor(for: placeholder).usingColorSpace(.sRGB))
    #expect(darkPlaceholderColor.redComponent > 0.85 && darkPlaceholderColor.alphaComponent > 0.8)
    let activeFieldColor = try #require(field.textColor?.usingColorSpace(.sRGB))
    #expect(activeFieldColor.redComponent > 0.95 && activeFieldColor.greenComponent > 0.95 && activeFieldColor.blueComponent > 0.95)
    #expect(canvas.currentEditingBubble()?.text == "")
    func type(_ text: String) throws -> AnnotationMark {
      field.stringValue = text; (field.currentEditor() as? NSTextView)?.string = text
      canvas.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
      return try #require(canvas.currentEditingBubble(includePlaceholder: true))
    }
    let short = try type("Hi"), longer = try type("Hello there"), multiline = try type(String(repeating: "自适应文字 ", count: 12))
    #expect(longer.textBubbleRect.width > short.textBubbleRect.width || longer.textBubbleRect.height > short.textBubbleRect.height)
    #expect(multiline.textBubbleRect.height > short.textBubbleRect.height)
    let cleared = try type("")
    #expect(cleared.textBubbleRect == placeholder.textBubbleRect)
    canvas.commitText()
    #expect(session.marks.isEmpty && session.tool == .select)
    session.tool = .text
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: x, y: 160), canvas: canvas, window: window))
    let next = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    next.stringValue = "实际文字"; (next.currentEditor() as? NSTextView)?.string = "实际文字"
    canvas.commitText()
    #expect(session.marks.count == 1 && session.marks[0].text == "实际文字" && session.tool == .select)
    #expect(try AnnotationSession(archive: session.archive()).marks[0].text == "实际文字")
  }

  @Test func textBubbleCommitsToSelectToolAndSupportsMoveReeditAndTailDrag() throws {
    let session = AnnotationSession(image: try image(width: 600, height: 400))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    for (point, text) in [(CGPoint(x: 80, y: 80), "First bubble"), (CGPoint(x: 330, y: 200), "Second bubble")] {
      session.tool = .text
      canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window))
      #expect(canvas.shapeNodeCursorRects.count == 3)
      let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
      field.stringValue = text
      (field.currentEditor() as? NSTextView)?.string = text
      canvas.commitText()
      #expect(session.tool == .select)
      #expect(canvas.shapeNodeCursorRects.count == 3)
    }
    #expect(session.marks.count == 2 && session.marks.allSatisfy(\.isTextBubble))
    let original = session.marks[0], point = CGPoint(x: original.textBubbleRect.midX, y: original.textBubbleRect.midY)
    let end = CGPoint(x: point.x + 25, y: point.y + 35)
    canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, timestamp: 0.05))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window, timestamp: 0.1))
    #expect(session.marks[0].points == original.points.map { CGPoint(x: $0.x + 25, y: $0.y + 35) })
    #expect(session.tool == .select)
    let moved = session.marks[0]
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: point.x + 25, y: point.y + 35), canvas: canvas, window: window, clicks: 2))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    field.stringValue = "Edited"; (field.currentEditor() as? NSTextView)?.string = "Edited"
    canvas.commitText()
    #expect(session.marks[0].text == "Edited" && session.marks[0].points == moved.points && session.tool == .select)
    let tip = try #require(session.marks[0].editableTailTip), target = CGPoint(x: tip.x + 50, y: tip.y + 20)
    let beforeTail = session.document
    canvas.mouseDown(with: try mouse(.leftMouseDown, tip, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, target, canvas: canvas, window: window))
    #expect(session.document == beforeTail)
    canvas.mouseUp(with: try mouse(.leftMouseUp, target, canvas: canvas, window: window))
    #expect(session.marks[0].points[1] == target && session.marks[0].points[0] == moved.points[0])
    session.undoManager.undo(); #expect(session.document == beforeTail)
    let restored = try AnnotationSession(archive: session.archive())
    #expect(restored.document == session.document && restored.marks[0].isTextBubble)
  }

  @Test(arguments: [Double(0), Double(35), Double(90)])
  func bubbleSelectionShowsOnlyTailTipNodeAndKeepsItOutOfExport(_ rotation: Double) throws {
    let session = AnnotationSession(image: try image(.red, width: 600, height: 400))
    var mark = session.makeTextBubble(text: "节点位置", at: CGPoint(x: 180, y: 100))
    mark.points[1] = CGPoint(x: 200, y: 280); mark.rotation = rotation
    session.add(mark); session.tool = .select; session.select(mark.id)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    #expect(session.activeResizeHandles(for: try #require(session.selectionWireframeBounds)) == [.left, .right])
    let tip = try #require(mark.editableTailTip)
    let base = mark.rotatedPoint(mark.textBubbleTailBase())
    let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
    canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
    let rendered = try #require(bitmap.cgImage), scale = CGFloat(rendered.width) / 600
    let exported = try AnnotationRenderer().render(session: session)
    let tipPoint = canvas.viewPoint(tip)
    #expect(ColorSampling.hex(image: rendered, point: CGPoint(x: tipPoint.x * scale, y: tipPoint.y * scale)) == "#FFFFFF")
    #expect(ColorSampling.hex(image: exported, point: tip) != "#FFFFFF")
    let basePoint = canvas.viewPoint(base)
    #expect(ColorSampling.hex(image: rendered, point: CGPoint(x: basePoint.x * scale, y: basePoint.y * scale)) != "#FFFFFF")
    try recordPromptPreview(window: window, name: "bubble-tail-nodes-\(Int(rotation))")
    session.select(nil)
    #expect(session.selectedMarks.isEmpty)
  }

  @Test(arguments: [Double(0), Double(35), Double(90)])
  func bubbleTailTipDragAutomaticallyMovesAttachmentAcrossEdges(_ rotation: Double) throws {
    let session = AnnotationSession(image: try image(width: 600, height: 500))
    var bubble = session.makeTextBubble(text: "Tail attachment", at: CGPoint(x: 200, y: 210))
    bubble.rotation = rotation
    session.add(bubble); session.tool = .select; session.select(bubble.id)
    let mark = try #require(session.marks.first)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let original = session.document
    let body = mark.textBubbleRect
    let start = canvas.viewPoint(try #require(mark.editableTailTip))
    let rightTarget = mark.rotatedPoint(CGPoint(x: body.maxX + 80, y: body.midY))
    let end = canvas.viewPoint(rightTarget)
    #expect(canvas.shapeNodeCursor(at: start) === AnnotationCanvas.shapeNodeCursor)

    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    #expect(canvas.isManipulatingShapeNode)
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    #expect(session.document == original)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    let moved = session.marks[0]
    #expect(moved.textBubbleTailAnchor == nil)
    #expect(moved.resolvedTextBubbleTailAnchor.edge == .right)
    #expect(abs(moved.textBubbleTailBase().x - body.maxX) < 0.01)
    #expect(moved.textBubbleRect == body)
    session.undoManager.undo(); #expect(session.document == original)
    session.undoManager.redo(); #expect(session.marks[0] == moved)

    let movedTip = canvas.viewPoint(try #require(moved.editableTailTip))
    let topTarget = canvas.viewPoint(mark.rotatedPoint(CGPoint(x: body.midX, y: body.minY - 70)))
    canvas.mouseDown(with: try mouse(.leftMouseDown, movedTip, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, topTarget, canvas: canvas, window: window))
    canvas.cancelOperation(nil)
    canvas.mouseUp(with: try mouse(.leftMouseUp, topTarget, canvas: canvas, window: window))
    #expect(session.marks[0] == moved && !canvas.isManipulatingShapeNode)

    session.select(mark.id)
    canvas.mouseDown(with: try mouse(.leftMouseDown, movedTip, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, topTarget, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, topTarget, canvas: canvas, window: window))
    #expect(session.marks[0].resolvedTextBubbleTailAnchor.edge == .top)
    #expect(abs(session.marks[0].textBubbleTailBase().y - body.minY) < 0.01)
    let restored = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self,
      from: PropertyListEncoder().encode(session.archive())))
    #expect(restored.document == session.document)
  }

  @Test func bubbleTailAutoAdaptsOnTipMoveAndPreservesLegacyArchive() throws {
    let session = AnnotationSession(image: try image(width: 600, height: 400))
    var mark = session.makeTextBubble(text: "自动连接点", at: CGPoint(x: 180, y: 120))
    mark.textBubbleTailAnchor = TextBubbleTailAnchor(edge: .bottom, fraction: 0.5) // Legacy saved anchor.
    let body = mark.textBubbleRect
    session.add(mark); session.select(mark.id); session.tool = .select
    let legacy = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self,
      from: PropertyListEncoder().encode(session.archive())))
    #expect(legacy.marks[0].textBubbleTailAnchor == TextBubbleTailAnchor(edge: .bottom, fraction: 0.5))

    let cases: [(CGPoint, TextBubbleTailAnchor.Edge)] = [
      (CGPoint(x: body.minX - 80, y: body.midY), .left),
      (CGPoint(x: body.maxX + 80, y: body.midY), .right),
      (CGPoint(x: body.midX, y: body.minY - 70), .top),
      (CGPoint(x: body.minX + 10, y: body.maxY + 80), .bottom),
    ]
    for (target, expectedEdge) in cases {
      let before = session.document
      session.moveStepTail(mark.id, to: target)
      let moved = session.marks[0]
      #expect(moved.textBubbleTailAnchor == nil && moved.textBubbleRect == body)
      #expect(moved.resolvedTextBubbleTailAnchor.edge == expectedEdge)
      #expect(moved.textBubblePath.contains(CGPoint(x: body.midX, y: body.midY)))
      var curves = 0
      moved.textBubblePath.applyWithBlock { if $0.pointee.type == .addCurveToPoint || $0.pointee.type == .addQuadCurveToPoint { curves += 1 } }
      #expect(curves >= 4)
      session.undoManager.undo(); #expect(session.document == before)
      session.undoManager.redo(); #expect(session.marks[0].resolvedTextBubbleTailAnchor.edge == expectedEdge)
    }
    session.editText(id: mark.id, text: "长度发生变化，连接点自动适配")
    #expect(session.marks[0].textBubbleTailAnchor == nil)
    let duplicate = session.duplicatedSelectionDocument(by: CGSize(width: 20, height: 20), identifiers: session.duplicationIdentifiers())
    #expect(duplicate.marks.count == 2 && duplicate.marks[1].textBubbleTailAnchor == nil)
    let restored = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self,
      from: PropertyListEncoder().encode(session.archive())))
    #expect(restored.document == session.document && restored.marks[0].textBubbleTailAnchor == nil)
  }

  @Test func shortBubbleAutomaticallyAdaptsTailAttachmentAcrossAllEdges() throws {
    let session = AnnotationSession(image: try image(width: 240, height: 200))
    let mark = session.makeTextBubble(text: ".", at: CGPoint(x: 100, y: 100))
    session.add(mark)
    let body = mark.textBubbleRect
    let targets: [(CGPoint, TextBubbleTailAnchor.Edge)] = [
      (CGPoint(x: body.midX, y: body.minY - 50), .top),
      (CGPoint(x: body.midX, y: body.maxY + 50), .bottom),
      (CGPoint(x: body.minX - 50, y: body.midY), .left),
      (CGPoint(x: body.maxX + 50, y: body.midY), .right),
    ]
    for (target, expectedEdge) in targets {
      session.moveStepTail(mark.id, to: target)
      let updated = session.marks[0]
      #expect(updated.resolvedTextBubbleTailAnchor.edge == expectedEdge)
      #expect(updated.textBubblePath.contains(CGPoint(x: body.midX, y: body.midY)))
    }
  }

  @Test(arguments: [CGFloat(60), CGFloat(740)])
  func bubbleCompositionFreezesWidthUntilUnmarkAndResizesAfterReplacement(_ x: CGFloat) throws {
    let session = AnnotationSession(image: try image(width: 800, height: 500)); session.tool = .text
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: x, y: 60), canvas: canvas, window: window))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try #require(field.currentEditor() as? AnnotationBubbleFieldEditor)
    editor.insertText("文字", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    let width = field.frame.width
    editor.setMarkedText("pin yin zheng zai shu ru", selectedRange: NSRange(location: 23, length: 0),
      replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
    #expect(editor.hasMarkedText() && field.frame.width == width)
    let composing = try #require(canvas.currentEditingBubble())
    #expect(abs(canvas.editingBubbleContentRect(for: composing).width * (canvas.imageRect.width / 800) + 14 - field.frame.width) < 0.001)
    editor.unmarkText()
    #expect(!editor.hasMarkedText())
    if x == 60 { #expect(field.frame.width > width) }
    editor.insertText("粘贴的一段较长文字", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    let pastedWidth = field.frame.width, pastedHeight = field.frame.height
    editor.insertText("短", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    #expect(field.frame.width <= pastedWidth)
    #expect(field.frame.width < pastedWidth || field.frame.height < pastedHeight)
    let committedWidth = field.frame.width
    editor.setMarkedText("qu xiao", selectedRange: NSRange(location: 7, length: 0),
      replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
    #expect(field.frame.width == committedWidth)
    editor.insertText("", replacementRange: editor.markedRange())
    #expect(!editor.hasMarkedText() && field.frame.width == committedWidth)
    canvas.commitText()
    #expect(session.marks.count == 1 && session.marks[0].text == "短")
  }

  @Test func newMultilineBubbleKeepsItsTailOutsideTheGrowingBody() throws {
    let session = AnnotationSession(image: try image(width: 600, height: 400)); session.tool = .text
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 60, y: 60), canvas: canvas, window: window))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try #require(field.currentEditor() as? AnnotationBubbleFieldEditor)
    editor.insertText("第一行\n第二行\n第三行", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    let bubble = try #require(canvas.currentEditingBubble())
    #expect(bubble.points[1].y > bubble.textBubbleRect.maxY)
    canvas.commitText()
    #expect(session.marks[0].text == bubble.text && session.marks[0].points == bubble.points)
    #expect(session.marks[0].textBubbleTailAnchor == bubble.textBubbleTailAnchor)
  }

  @Test func reeditingBubbleWithNewlinesShiftsTailByExactEdgeDisplacement() throws {
    let session = AnnotationSession(image: try image(width: 600, height: 400))
    let initial = session.makeTextBubble(text: "第一行", at: CGPoint(x: 60, y: 60))
    session.add(initial); session.tool = .select; session.select(initial.id)
    let original = session.marks[0], originalBody = original.textBubbleRect, originalTip = original.points[1]
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    let center = canvas.viewPoint(CGPoint(x: originalBody.midX, y: originalBody.midY))
    canvas.mouseDown(with: try mouse(.leftMouseDown, center, canvas: canvas, window: window, clicks: 2))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try #require(field.currentEditor() as? AnnotationBubbleFieldEditor)

    // Trailing newline immediately expands height and shifts the bottom tail by the exact same delta.
    editor.insertText("第一行\n", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    let trailingNewlineBubble = try #require(canvas.currentEditingBubble())
    let trailingDeltaY = trailingNewlineBubble.textBubbleRect.maxY - originalBody.maxY
    #expect(trailingDeltaY > 0)
    #expect(abs((trailingNewlineBubble.points[1].y - originalTip.y) - trailingDeltaY) < 0.01)

    // Multi-line edit keeps exact bottom-edge displacement both live and after commit.
    editor.insertText("第一行\n第二行\n第三行", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    let liveBubble = try #require(canvas.currentEditingBubble())
    let liveDeltaY = liveBubble.textBubbleRect.maxY - originalBody.maxY
    #expect(liveDeltaY > trailingDeltaY)
    #expect(abs((liveBubble.points[1].y - originalTip.y) - liveDeltaY) < 0.01)
    #expect(abs(liveBubble.points[1].x - originalTip.x) < 0.01)

    canvas.commitText()
    let committed = session.marks[0]
    let committedDeltaY = committed.textBubbleRect.maxY - originalBody.maxY
    #expect(abs((committed.points[1].y - originalTip.y) - committedDeltaY) < 0.01)
    #expect(committed.points[1].y > committed.textBubbleRect.maxY)

    // Right-edge tail shifts horizontally by exact right-edge growth when text widens.
    let rightTip = CGPoint(x: committed.textBubbleRect.maxX + 60, y: committed.textBubbleRect.midY)
    session.moveStepTail(committed.id, to: rightTip)
    let beforeWiden = session.marks[0]
    let beforeWidenBody = beforeWiden.textBubbleRect
    session.editText(id: committed.id, text: "这是一行明显更宽的备注文字用于验证右边箭头位移")
    let widened = session.marks[0]
    let widenDeltaX = widened.textBubbleRect.maxX - beforeWidenBody.maxX
    #expect(widenDeltaX > 0)
    #expect(abs((widened.points[1].x - beforeWiden.points[1].x) - widenDeltaX) < 0.01)
  }

  // 859842cb: changing text preserves the tail tip's normal distance to its anchored edge.
  @Test(arguments: [TextBubbleTailAnchor.Edge.top, .right, .bottom, .left], [60.0, 100.0, 160.0] as [CGFloat])
  func textEditsPreserveTailOffsetOnEveryEdge(edge: TextBubbleTailAnchor.Edge, width: CGFloat) throws {
    let session = AnnotationSession(image: try image(width: 600, height: 400))
    var mark = session.makeTextBubble(text: "Original", at: CGPoint(x: 160, y: 160), wrapWidth: width)
    let rect = mark.textBubbleRect
    let horizontal = edge == .left || edge == .right
    func edgePosition(in rect: CGRect) -> CGFloat {
      switch edge {
      case .top: rect.minY
      case .right: rect.maxX
      case .bottom: rect.maxY
      case .left: rect.minX
      }
    }
    let normalOffset: CGFloat = edge == .top || edge == .left ? -32 : 32
    let tip = edgePosition(in: rect) + normalOffset
    mark.points[1] = horizontal ? CGPoint(x: tip, y: rect.midY) : CGPoint(x: rect.midX, y: tip)
    mark.textBubbleTailAnchor = TextBubbleTailAnchor(edge: edge, fraction: 0.5)
    session.add(mark)
    for text in ["一", "One\nTwo\n", "One long line that may wrap across several lines", "Original"] {
      session.editText(id: mark.id, text: text)
      let edited = try #require(session.marks.first)
      let point = edited.points[1]
      #expect(edited.text == text)
      #expect(edited.textBubbleTailAnchor == mark.textBubbleTailAnchor)
      #expect(abs((horizontal ? point.x : point.y) - edgePosition(in: edited.textBubbleRect) - normalOffset) < 0.01)
      #expect((horizontal ? point.y : point.x) == (horizontal ? mark.points[1].y : mark.points[1].x))
    }
  }

  @Test func solidRedactionAndMultipleObjectsDoNotOpenAnEffectEditor() throws {
    let session = AnnotationSession(image: try image(width: 400, height: 300))
    var solid = AnnotationMark(tool: .pixelate, points: [CGPoint(x: 40, y: 40), CGPoint(x: 140, y: 120)])
    solid.solidRedaction = true
    session.add(solid); session.tool = .select; session.select(solid.id)
    session.editSelectedImageEffectRegion(); #expect(session.selectionRegion == nil)
    let blur = AnnotationMark(tool: .blur, points: [CGPoint(x: 200, y: 40), CGPoint(x: 300, y: 120)])
    session.add(blur); session.select(solid.id); session.select(.mark(blur.id), additive: true)
    let before = session.document
    session.editSelectedImageEffectRegion()
    #expect(session.selectionRegion == nil && session.document == before)
    session.select(nil); session.editSelectedImageEffectRegion()
    #expect(session.selectionRegion == nil && session.document == before)
  }

  @Test(arguments: ["blur", "pixelate", "erase", "rectangle", "arrow", "ruler", "text", "multiple", "region"],
        ["image", "padding", "checkerboard"])
  func selectBlankClickClearsObjectNodesAndEffectRegion(_ selection: String, _ location: String) throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 300))
    session.setFrame(padding: 24)
    let region = CGRect(x: 0, y: 0, width: 100, height: 80)
    if selection == "region" {
      session.selectRegion(region)
    } else if selection == "text" {
      session.add(session.makeTextBubble(text: "备注", at: region.origin))
    } else {
      let tool = AnnotationTool(rawValue: selection) ?? .rectangle
      session.add(AnnotationMark(tool: tool, points: [region.origin, CGPoint(x: region.maxX, y: region.maxY)]))
      if selection == "multiple" {
        let first = try #require(session.marks.first)
        let second = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 180, y: 40), CGPoint(x: 240, y: 120)])
        session.add(second); session.select(.mark(first.id), additive: true)
      }
    }
    session.tool = .select
    if ["blur", "pixelate", "erase"].contains(selection) { session.editSelectedImageEffectRegion() }
    #expect(session.selectionWireframeBounds != nil)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(session.backingScaleFactor)
    let scale = canvas.imageRect.width / 448
    let point: CGPoint
    switch location {
    case "image": point = CGPoint(x: canvas.imageRect.minX + 324 * scale, y: canvas.imageRect.minY + 244 * scale)
    case "padding": point = CGPoint(x: canvas.imageRect.minX + 12 * scale, y: canvas.imageRect.minY + 260 * scale)
    default: point = CGPoint(x: 20, y: 20)
    }
    #expect(canvas.bounds.contains(point))
    #expect(canvas.imageRect.contains(point) == (location != "checkerboard"))
    let before = session.document, index = session.timelineIndex
    canvas.needsDisplay = false
    canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window))
    #expect(session.selectedMarkIDs.isEmpty && session.selectedImageIDs.isEmpty)
    #expect(session.selectionRegion == nil && session.selectionWireframeBounds == nil)
    #expect(canvas.needsDisplay)
    canvas.mouseUp(with: try mouse(.leftMouseUp, point, canvas: canvas, window: window))
    #expect(session.selectedMarkIDs.isEmpty && session.selectedImageIDs.isEmpty)
    #expect(session.selectionRegion == nil && session.selectionWireframeBounds == nil)
    #expect(session.document == before && session.timelineIndex == index)
  }

  @Test(arguments: [false, true])
  func selectSurroundingBlankPreservesShiftSelectionAndSpacePanning(_ space: Bool) throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 300))
    let mark = AnnotationMark(tool: .rectangle, points: [.zero, CGPoint(x: 100, y: 80)])
    session.add(mark); session.tool = .select; session.isSpaceHeld = space
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(session.backingScaleFactor)
    let before = session.document, index = session.timelineIndex
    let start = CGPoint(x: 20, y: 20), end = space ? CGPoint(x: 40, y: 30) : start
    let flags: NSEvent.ModifierFlags = space ? [] : .shift
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window, flags: flags))
    if space { canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window)) }
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window, flags: flags))
    #expect(session.selectedMarkIDs == [mark.id] && session.selectionRegion == nil)
    #expect(session.pan == (space ? CGSize(width: 20, height: 10) : .zero))
    #expect(session.document == before && session.timelineIndex == index)
  }

  @Test(arguments: [AnnotationTool.blur, .pixelate, .erase], ["image", "annotation", "padding", "checkerboard"])
  func appliedEffectClickOutsideHidesItsNodesWithoutSwitchingToSelect(_ tool: AnnotationTool, _ location: String) throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 300))
    session.setFrame(padding: 24)
    let other = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 220, y: 140), CGPoint(x: 300, y: 220)])
    session.add(other)
    session.selectRegion(CGRect(x: 0, y: 0, width: 100, height: 80))
    session.activateTool(tool)
    let effect = try #require(session.selectedRegionEffect)
    #expect(session.tool == tool)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(session.backingScaleFactor)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x + 24, y: canvas.imageRect.minY + point.y + 24)
    }
    let point: CGPoint
    switch location {
    case "image": point = local(CGPoint(x: 340, y: 250))
    case "annotation": point = local(CGPoint(x: 220, y: 180))
    case "padding": point = local(CGPoint(x: -12, y: 40))
    default: point = CGPoint(x: 20, y: 20)
    }
    let before = session.document, index = session.timelineIndex
    canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window))
    #expect(!session.selectedMarkIDs.contains(effect.id) && session.selectionRegion == nil)
    canvas.mouseUp(with: try mouse(.leftMouseUp, point, canvas: canvas, window: window))
    #expect(!session.selectedMarkIDs.contains(effect.id) && session.selectionRegion == nil)
    #expect(session.selectedRegionEffect == nil && session.editableImageEffect == nil)
    #expect(session.marks.first(where: { $0.id == effect.id }) == effect)
    #expect(session.marks.first(where: { $0.id == other.id }) == before.marks.first(where: { $0.id == other.id }))
    #expect(session.tool == (tool == .erase ? .select : tool))
    #expect(session.selectionWireframeBounds == nil && session.selectedMarkIDs.isEmpty)
    #expect(session.document == before && session.timelineIndex == index)
  }

  @Test(arguments: [AnnotationTool.blur, .pixelate])
  func dismissingAppliedEffectStillAllowsDraggingANewRegionWithItsIntensity(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 300))
    session.selectRegion(CGRect(x: 20, y: 20, width: 80, height: 60))
    if tool == .blur { session.applyBlurToSelection(intensity: 23) }
    else { session.applyPixelateToSelection(intensity: 23) }
    let original = try #require(session.selectedRegionEffect)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = CGPoint(x: 220, y: 160), end = CGPoint(x: 320, y: 240)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    #expect(session.selectedMarkIDs.isEmpty && session.selectionRegion == nil)
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    let added = try #require(session.selectedRegionEffect)
    #expect(session.marks.count == 2 && added.id != original.id)
    #expect(added.tool == tool && added.resolvedEffectIntensity == 23)
    #expect(added.rect == CGRect(x: 220, y: 160, width: 100, height: 80))
    #expect(session.marks.first(where: { $0.id == original.id }) == original)
  }

  @Test(arguments: [AnnotationTool.blur, .pixelate, .erase])
  func clickingExistingEffectOpensItsRegionWithoutChangingDocument(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 400, height: 300))
    session.selectRegion(CGRect(x: 40, y: 40, width: 100, height: 80))
    if tool == .erase { session.applyEraseToSelection(intensity: 23) }
    else if tool == .blur { session.applyBlurToSelection(intensity: 23) }
    else { session.applyPixelateToSelection(intensity: 23) }
    let mark = try #require(session.marks.first)
    #expect(mark.imageID == session.primaryID)
    session.select(nil); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let before = session.document, index = session.timelineIndex, point = CGPoint(x: 90, y: 80)
    let selectionTools: [AnnotationTool] = tool == .erase ? [.select] : [.select, tool]
    for selectionTool in selectionTools {
      session.select(nil); session.tool = selectionTool
      canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, point, canvas: canvas, window: window))
      #expect(session.selectedRegionEffect?.id == mark.id && session.selectionRegion == mark.rect)
      #expect(session.imageEffectIntensity == 23 && session.tool == selectionTool)
      #expect(session.document == before && session.timelineIndex == index)
    }
    session.beginImageEffectAdjustment(); session.setImageEffectIntensity(12)
    #expect(session.document == before && session.renderingDocument.marks[0].resolvedEffectIntensity == 12)
    session.endImageEffectAdjustment()
    #expect(session.marks.count == 1 && session.marks[0].id == mark.id && session.marks[0].resolvedEffectIntensity == 12)
    session.undoManager.undo(); #expect(session.document == before)
    let end = CGPoint(x: 190, y: 180)
    canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.marks.count == 1 && session.marks[0].rect == mark.rect.offsetBy(dx: 100, dy: 100))
    session.select(nil)
    let moved = session.document
    canvas.mouseDown(with: try mouse(.leftMouseDown, end, canvas: canvas, window: window, flags: .command))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window, flags: .command))
    #expect(session.selectionRegion == nil && session.selectedMarks.isEmpty && session.document == moved)
  }

  @Test(arguments: ["click", "early-drag", "move", "escape", "resign", "resign-active", "double-click"], [false, true])
  func noteAndStepDirectDragRespectCancellation(_ action: String, _ numbered: Bool) throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    let mark = numbered ? AnnotationMark(tool: .step, points: [CGPoint(x: 100, y: 100), CGPoint(x: 130, y: 130)], number: 8)
      : session.makeTextBubble(text: "拖动备注", at: CGPoint(x: 100, y: 100))
    session.add(mark); session.select(nil); session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let body = numbered ? mark.stepBodyRect : mark.textBubbleRect
    let start = CGPoint(x: body.midX, y: body.midY)
    let end = CGPoint(x: start.x + 40, y: start.y + 50), before = session.document, index = session.timelineIndex
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    #expect(session.selectedID == mark.id && (numbered ? session.activeResizeHandles(for: body).isEmpty : session.activeResizeHandles(for: body) == [.left, .right]))
    switch action {
    case "early-drag":
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, timestamp: 0.1))
    case "move":
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, timestamp: 0.6))
      #expect(session.document == before)
    case "escape": _ = session.cancelCurrentOperation?()
    case "resign": NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    case "resign-active":
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, timestamp: 0.6))
      NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    case "double-click":
      canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window, clicks: 2, timestamp: 0.2))
      #expect(session.isEditingAnnotation && canvas.subviews.contains { $0 is NSTextField })
    default: break
    }
    canvas.mouseUp(with: try mouse(.leftMouseUp, action == "click" ? start : end, canvas: canvas, window: window, timestamp: action == "early-drag" ? 0.2 : 0.9))
    if action == "move" || action == "early-drag" {
      #expect(session.marks[0].points == mark.points.map { CGPoint(x: $0.x + 40, y: $0.y + 50) })
      #expect(session.timelineIndex == index + 1)
      session.undoManager.undo(); #expect(session.document == before)
    } else { #expect(session.document == before && session.timelineIndex == index) }
    canvas.cancelDraft()
  }

  @Test(arguments: [AnnotationTool.select, .step])
  func newlyCreatedStepCanBeDraggedImmediatelyWithEitherSelectionOrStepTool(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(.white, width: 600, height: 400))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { canvas.cancelDraft(); window.close() }
    session.tool = .step
    let creation = CGPoint(x: 150, y: 100)
    canvas.mouseDown(with: try mouse(.leftMouseDown, creation, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, creation, canvas: canvas, window: window))
    let mark = try #require(session.marks.first)
    #expect(session.selectedMarks.map(\.id) == [mark.id] && session.tool == .step)
    let tip = try #require(mark.editableTailTip)
    #expect(canvas.shapeNodeCursor(at: canvas.viewPoint(tip)) == AnnotationCanvas.shapeNodeCursor)
    session.tool = tool
    let start = CGPoint(x: mark.stepBodyRect.midX, y: mark.stepBodyRect.midY)
    let end = CGPoint(x: start.x + 35, y: start.y + 25)
    let before = session.document, index = session.timelineIndex
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window, timestamp: 1))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, timestamp: 1.05))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window, timestamp: 1.1))
    #expect(session.marks.count == 1 && session.marks[0].number == mark.number)
    #expect(session.marks[0].points == mark.points.map { CGPoint(x: $0.x + 35, y: $0.y + 25) })
    #expect(session.timelineIndex == index + 1)
    let moved = session.document
    session.undoManager.undo(); #expect(session.document == before)
    session.undoManager.redo(); #expect(session.document == moved)
  }

  @Test(arguments: [false, true], [CGFloat(480), CGFloat(1200)])
  func ocrClickUsesRegionOrWholeCanvasAndRestoresSelectBeforeSubmission(_ hasRegion: Bool, _ width: CGFloat) async throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 300))
    session.tool = .arrow
    let region = CGRect(x: 20, y: 30, width: 80, height: 60)
    if hasRegion { session.selectRegion(region) }
    let controller = AnnotationWindowController(session: session, onClose: {})
    controller.window?.setContentSize(CGSize(width: width, height: 400))
    var submissions = 0
    var finish: ((Result<String, Error>) -> Void)?
    session.onRecognize = { received in
      #expect(received == (hasRegion ? region : nil))
      controller.recognize(region: received, perform: { image, completion in
        submissions += 1; finish = completion
        #expect(image.width == (hasRegion ? 80 : 400) && image.height == (hasRegion ? 60 : 300))
      })
    }
    controller.copyText()
    #expect(session.isRecognizing && session.tool == .select && submissions == 0)
    controller.copyText(); #expect(session.isRecognizing)
    for _ in 0..<100 where finish == nil { await Task.yield() }
    #expect(submissions == 1)
    try recordPromptPreview(window: controller.window, name: "ocr-\(hasRegion ? "region" : "full")-busy-\(Int(width))")
    session.tool = .arrow
    let complete = try #require(finish)
    complete(.success("识别文字"))
    #expect(!session.isRecognizing && session.tool == .arrow)
    controller.window?.close()
  }

  @Test func ocrCancellationIgnoresLateResultsAndRenderFailureClearsBusy() async throws {
    let session = AnnotationSession(image: try image(.white, width: 400, height: 300))
    let controller = AnnotationWindowController(session: session, onClose: {})
    var callbacks: [(Result<String, Error>) -> Void] = []
    session.onRecognize = { region in controller.recognize(region: region, perform: { _, finish in callbacks.append(finish) }) }
    session.requestRecognition()
    for _ in 0..<100 where callbacks.isEmpty { await Task.yield() }
    #expect(callbacks.count == 1)
    session.cancelRecognition(); #expect(!session.isRecognizing)
    session.requestRecognition()
    for _ in 0..<100 where callbacks.count < 2 { await Task.yield() }
    try #require(callbacks.count == 2)
    callbacks[0](.success("迟到结果")); #expect(session.isRecognizing)
    callbacks[1](.failure(CancellationError())); #expect(!session.isRecognizing)
    session.selectionRegion = .zero
    session.requestRecognition()
    for _ in 0..<100 where session.isRecognizing { await Task.yield() }
    #expect(!session.isRecognizing && callbacks.count == 2)
    session.selectionRegion = nil
    session.requestRecognition(); session.cancelRecognition()
    for _ in 0..<10 { await Task.yield() }
    #expect(callbacks.count == 2 && !session.isRecognizing)
    session.setOCRAvailability(false); session.requestRecognition()
    #expect(!session.isRecognizing && callbacks.count == 2)
    controller.window?.close()
  }

  @Test func commandReturnAddsNewlineAndPlainReturnCommitsBubble() throws {
    let session = AnnotationSession(image: try image(.white, width: 500, height: 300)); session.tool = .text
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 60, y: 60), canvas: canvas, window: window))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.insertText("第一行", replacementRange: NSRange(location: 0, length: 0))
    let newline = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    #expect(canvas.performKeyEquivalent(with: newline))
    editor.insertText("第二行", replacementRange: editor.selectedRange())
    #expect(session.isEditingAnnotation && session.marks.isEmpty && editor.string == "第一行\n第二行")
    #expect(canvas.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(session.tool == .select && session.marks.first?.text == "第一行\n第二行")
  }

  private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, canvas: AnnotationCanvas, window: NSWindow,
                     flags: NSEvent.ModifierFlags = [], clicks: Int = 1, timestamp: TimeInterval = 0) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: flags,
      timestamp: timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
  }
  @Test(arguments: [false, true], [false, true])
  func imageBodyDragSelectsRegionWithoutMovingImagesOrMarks(_ appended: Bool, _ selected: Bool) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    if appended { try session.append(image(width: 200, height: 200)) }
    let offset: CGFloat = appended ? 200 : 0
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 20 + offset, y: 20)])); session.select(nil)
    if selected { session.selectedImageIDs = [session.imageLayers[appended ? 1 : 0].id] }
    session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: appended ? 400 : 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let before = session.document, index = session.timelineIndex
    let start = CGPoint(x: 100 + offset, y: 100), end = CGPoint(x: 150 + offset, y: 160)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    #expect(session.document == before && session.selectionRegion == CGRect(x: start.x, y: start.y, width: 50, height: 60))
    #expect(session.selectedImageIDs.isEmpty)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index)
    #expect(session.selectionRegion == CGRect(x: start.x, y: start.y, width: 50, height: 60))
    #expect(session.selectedImageIDs.isEmpty)
    session.isSpaceHeld = true
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    if appended {
      #expect(session.pan == .zero)
      #expect(session.selectionRegion == nil)
      #expect(session.imageLayers[1].frame.origin == CGPoint(x: 250, y: 60))
      #expect(session.timelineIndex == index + 1)
    } else {
      #expect(session.pan == CGSize(width: 50, height: 60))
      #expect(session.document == before && session.timelineIndex == index)
    }
    session.isSpaceHeld = false
  }

  @Test func repeatedRegionSelectCopyAndPasteOnSameImage() throws {
    let session = AnnotationSession(image: try image(width: 240, height: 200))
    session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let renderer = AnnotationRenderer()

    // First marquee selection on the primary image, copy and paste onto the same canvas.
    let firstStart = CGPoint(x: 10, y: 10), firstEnd = CGPoint(x: 70, y: 60)
    canvas.mouseDown(with: try mouse(.leftMouseDown, firstStart, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, firstEnd, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, firstEnd, canvas: canvas, window: window))
    #expect(session.selectionRegion == CGRect(x: 10, y: 10, width: 60, height: 50))
    let firstCutout = try renderer.render(session: session, selection: true)
    try session.append(firstCutout, at: CGPoint(x: 10, y: 10))
    #expect(session.imageLayers.count == 2)
    #expect(session.selectedImageIDs == [session.imageLayers[1].id])
    #expect(session.selectionRegion == nil)

    // Second marquee selection on the primary image after pasting must still work.
    let secondStart = CGPoint(x: 100, y: 20), secondEnd = CGPoint(x: 170, y: 90)
    canvas.mouseDown(with: try mouse(.leftMouseDown, secondStart, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, secondEnd, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, secondEnd, canvas: canvas, window: window))
    #expect(session.selectionRegion == CGRect(x: 100, y: 20, width: 70, height: 70))
    #expect(session.selectedImageIDs.isEmpty)
    let secondCutout = try renderer.render(session: session, selection: true)
    try session.append(secondCutout, at: CGPoint(x: 100, y: 20))
    #expect(session.imageLayers.count == 3)
    #expect(session.selectedImageIDs == [session.imageLayers[2].id])
    #expect(session.selectionRegion == nil)

    // Third marquee selection starting on a pasted image body must also work.
    let thirdStart = CGPoint(x: 110, y: 30), thirdEnd = CGPoint(x: 200, y: 130)
    canvas.mouseDown(with: try mouse(.leftMouseDown, thirdStart, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, thirdEnd, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, thirdEnd, canvas: canvas, window: window))
    #expect(session.selectionRegion == CGRect(x: 110, y: 30, width: 90, height: 100))
    #expect(session.selectedImageIDs.isEmpty)
  }

  @Test func spaceDragOnAppendedImageMovesImagePosition() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    try session.append(image(width: 150, height: 150))
    #expect(session.imageLayers.count == 2)
    let appendedID = session.imageLayers[1].id
    let initialFrame = session.imageLayers[1].frame
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    session.isSpaceHeld = true
    let start = canvas.viewPoint(CGPoint(x: initialFrame.midX, y: initialFrame.midY))
    let end = canvas.viewPoint(CGPoint(x: initialFrame.midX + 40, y: initialFrame.midY + 30))
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    session.isSpaceHeld = false

    #expect(session.pan == .zero)
    #expect(session.selectedImageIDs.contains(appendedID))
    let movedLayer = try #require(session.imageLayers.first(where: { $0.id == appendedID }))
    #expect(abs(movedLayer.frame.origin.x - (initialFrame.origin.x + 40)) < 0.001)
    #expect(abs(movedLayer.frame.origin.y - (initialFrame.origin.y + 30)) < 0.001)

    // Verify undo restores original position
    session.undoManager.undo()
    let restoredLayer = try #require(session.imageLayers.first(where: { $0.id == appendedID }))
    #expect(abs(restoredLayer.frame.origin.x - initialFrame.origin.x) < 0.001)
    #expect(abs(restoredLayer.frame.origin.y - initialFrame.origin.y) < 0.001)
  }

  @Test func spaceDragOnPastedImageMovesPastedLayer() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    let sourceSession = AnnotationSession(image: try image(width: 100, height: 80))
    let archive = try sourceSession.archive()
    try session.pasteEditableObjects(from: archive)
    #expect(session.imageLayers.count == 2)
    let pastedID = try #require(session.selectedImageIDs.first)
    let initialFrame = try #require(session.imageLayers.first(where: { $0.id == pastedID })?.frame)

    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    session.isSpaceHeld = true
    let start = canvas.viewPoint(CGPoint(x: initialFrame.midX, y: initialFrame.midY))
    let end = canvas.viewPoint(CGPoint(x: initialFrame.midX + 25, y: initialFrame.midY + 35))
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    session.isSpaceHeld = false

    #expect(session.pan == .zero)
    let movedLayer = try #require(session.imageLayers.first(where: { $0.id == pastedID }))
    #expect(abs(movedLayer.frame.origin.x - (initialFrame.origin.x + 25)) < 0.001)
    #expect(abs(movedLayer.frame.origin.y - (initialFrame.origin.y + 35)) < 0.001)
  }

  @Test func spaceDragOnEmptyCanvasPansViewport() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    session.isSpaceHeld = true
    // Drag on the empty gray area of canvas outside the 200x200 image
    let start = CGPoint(x: 450, y: 450)
    let end = CGPoint(x: 480, y: 490)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    session.isSpaceHeld = false

    #expect(session.pan == CGSize(width: 30, height: 40))
    #expect(session.imageLayers[0].frame == CGRect(x: 0, y: 0, width: 200, height: 200))
  }
  @Test(arguments: [AnnotationTool.blur, .pixelate])
  func regionEffectRendersOnMouseUpAndRemainsEditableUntilEscape(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 240, height: 160))
    session.activateTool(tool)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 160), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    for (start, end) in [(CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 60)), (CGPoint(x: 140, y: 80), CGPoint(x: 210, y: 130))] {
      let before = session.document, count = session.marks.count
      canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
      #expect(session.document == before)
      canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
      let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
      #expect(session.marks.count == count + 1 && session.selectedRegionEffect?.rect == rect)
      #expect(session.selectionRegion == rect && session.tool == tool)
    }
    let applied = session.document
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    canvas.keyDown(with: escape)
    #expect(session.selectionRegion == nil && session.tool == .select && session.document == applied)
  }

  @Test(arguments: [AnnotationTool.blur, .pixelate, .erase])
  func effectRegionDragAndResizeMoveOnlyTheProcessingAreaWithOneUndo(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 240, height: 160))
    let region = CGRect(x: 30, y: 30, width: 60, height: 50)
    session.selectRegion(region); if tool == .erase { session.applyEraseToSelection(intensity: session.imageEffectIntensity) } else { session.activateTool(tool) }
    let before = session.document, layers = session.imageLayers, index = session.timelineIndex
    let id = try #require(session.marks.first?.id)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 160), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 60, y: 55), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 160, y: 95), canvas: canvas, window: window))
    #expect(session.document == before && session.selectionRegion == region)
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 160, y: 95), canvas: canvas, window: window))
    let moved = region.offsetBy(dx: 100, dy: 40)
    #expect(session.marks.count == 1 && session.marks[0].id == id && session.marks[0].rect == moved)
    #expect(session.selectionRegion == moved && session.imageLayers == layers && session.timelineIndex == index + 1)
    session.undoManager.undo(); #expect(session.document == before && session.selectionRegion == region)
    session.undoManager.redo(); #expect(session.selectionRegion == moved)
    let corner = CGPoint(x: moved.maxX, y: moved.maxY), end = CGPoint(x: corner.x + 20, y: corner.y + 10)
    let resizeIndex = session.timelineIndex, beforeResize = session.document
    canvas.mouseDown(with: try mouse(.leftMouseDown, corner, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    #expect(session.document == beforeResize)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.marks[0].rect == CGRect(x: moved.minX, y: moved.minY, width: 80, height: 60))
    #expect(session.timelineIndex == resizeIndex + 1 && session.imageLayers == layers)
    session.undoManager.undo(); #expect(session.document == beforeResize && session.selectionRegion == moved)
  }

  @Test(arguments: CanvasResizeHandle.allCases)
  func allRegionHandlesResizeOnlyTheRegion(_ handle: CanvasResizeHandle) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let rect = CGRect(x: 50, y: 50, width: 80, height: 80), document = session.document
    session.selectRegion(rect)
    let start = handle.position(in: rect), end = CGPoint(x: start.x + 10, y: start.y + 15)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.selectionRegion == handle.resized(rect, to: end))
    #expect(session.document == document && !session.undoManager.canUndo)
  }
  @Test(arguments: [CanvasResizeHandle.left, .right, .top, .bottom], [false, true])
  func sideHandlesChangeOnlySelectionBoundsWithoutStretchingObjects(_ handle: CanvasResizeHandle, _ region: Bool) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 80, y: 80), CGPoint(x: 180, y: 140)]))
    if region { session.selectRegion(CGRect(x: 60, y: 60, width: 140, height: 100)) }
    let rect = try #require(session.selectionWireframeBounds)
    let before = session.document, index = session.timelineIndex
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = handle.position(in: rect)
    // Deliberately move diagonally: the other dimension must stay fixed.
    let end = CGPoint(x: start.x + 20, y: start.y + 15)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    if region {
      let resized = try #require(session.selectionRegion)
      switch handle {
      case .left: #expect(resized == CGRect(x: rect.minX + 20, y: rect.minY, width: rect.width - 20, height: rect.height))
      case .right: #expect(resized == CGRect(x: rect.minX, y: rect.minY, width: rect.width + 20, height: rect.height))
      case .top: #expect(resized == CGRect(x: rect.minX, y: rect.minY + 15, width: rect.width, height: rect.height - 15))
      case .bottom: #expect(resized == CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + 15))
      default: Issue.record("Expected a side handle")
      }
      #expect(session.document == before && session.timelineIndex == index)
    } else {
      #expect(session.selectionRegion == nil)
      #expect(session.timelineIndex == index + 1)
      let mark = session.marks[0]
      #expect(mark.width == before.marks[0].width)
      let baseRect = before.marks[0].rect
      switch handle {
      case .left: #expect(mark.rect == CGRect(x: baseRect.minX + 20, y: baseRect.minY, width: baseRect.width - 20, height: baseRect.height))
      case .right: #expect(mark.rect == CGRect(x: baseRect.minX, y: baseRect.minY, width: baseRect.width + 20, height: baseRect.height))
      case .top: #expect(mark.rect == CGRect(x: baseRect.minX, y: baseRect.minY + 15, width: baseRect.width, height: baseRect.height - 15))
      case .bottom: #expect(mark.rect == CGRect(x: baseRect.minX, y: baseRect.minY, width: baseRect.width, height: baseRect.height + 15))
      default: Issue.record("Expected a side handle")
      }
    }
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle, .spotlight], [CanvasResizeHandle.left, .right, .top, .bottom])
  func outlineMarkSideHandlesAdjustDimensionsWithoutChangingStrokeWidth(_ tool: AnnotationTool, _ handle: CanvasResizeHandle) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    session.add(AnnotationMark(tool: tool, points: [CGPoint(x: 80, y: 80), CGPoint(x: 180, y: 140)], width: 4))
    let rect = try #require(session.selectionWireframeBounds)
    let before = session.document, index = session.timelineIndex
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = handle.position(in: rect)
    let end = CGPoint(x: start.x + 20, y: start.y + 15)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.selectionRegion == nil)
    #expect(session.timelineIndex == index + 1)
    let mark = session.marks[0]
    #expect(mark.width == 4)
    let baseRect = before.marks[0].rect
    switch handle {
    case .left: #expect(mark.rect == CGRect(x: baseRect.minX + 20, y: baseRect.minY, width: baseRect.width - 20, height: baseRect.height))
    case .right: #expect(mark.rect == CGRect(x: baseRect.minX, y: baseRect.minY, width: baseRect.width + 20, height: baseRect.height))
    case .top: #expect(mark.rect == CGRect(x: baseRect.minX, y: baseRect.minY + 15, width: baseRect.width, height: baseRect.height - 15))
    case .bottom: #expect(mark.rect == CGRect(x: baseRect.minX, y: baseRect.minY, width: baseRect.width, height: baseRect.height + 15))
    default: Issue.record("Expected a side handle")
    }
    session.undoManager.undo()
    #expect(session.document == before)
  }

  @Test func textSideHandleChangesTheSelectionWithoutChangingFontOrWrapping() throws {
    let session = AnnotationSession(image: try image(width: 400, height: 300))
    session.add(AnnotationMark(tool: .text, points: [CGPoint(x: 80, y: 80)], text: "Hello", fontSize: 30))
    let rect = try #require(session.selectionWireframeBounds), before = session.document
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = CGPoint(x: rect.maxX, y: rect.midY), end = CGPoint(x: rect.maxX + 40, y: rect.midY + 10)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    let region = try #require(session.selectionRegion)
    #expect(region.width == rect.width + 40 && region.height == rect.height)
    #expect(session.document == before)
    #expect(session.activeResizeHandles(for: region) == CanvasResizeHandle.allCases)
  }

  @Test func escapeCancelsSideHandleAdjustmentWithoutChangingObjects() throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 80, y: 80), CGPoint(x: 180, y: 140)]))
    let rect = try #require(session.selectionWireframeBounds), before = session.document
    let index = session.timelineIndex
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let start = CGPoint(x: rect.maxX, y: rect.midY), end = CGPoint(x: rect.maxX + 40, y: rect.midY)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.cancelOperation(nil)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index && session.selectionRegion == nil)
  }

  @Test func aggregateResizeScalesBothTextAndStrokesAndUndoesOnce() throws {
    let session = AnnotationSession(image: try image(width: 400, height: 400))
    session.add(AnnotationMark(tool: .text, points: [CGPoint(x: 80, y: 80)], width: 3, text: "Hi", fontSize: 24))
    session.add(AnnotationMark(tool: .line, points: [CGPoint(x: 100, y: 150), CGPoint(x: 160, y: 180)], width: 8))
    session.selectedIDs = Set(session.marks.map(\.id)); session.selectedID = nil
    let rect = try #require(session.selectedBounds), before = session.document, index = session.timelineIndex
    session.resizeSelection(from: rect, handle: .bottomRight, to: CGPoint(x: rect.minX + rect.width * 2, y: rect.minY + rect.height * 2))
    #expect(session.marks[0].fontSize == 48 && session.marks[0].width == 6 && session.marks[1].width == 16)
    #expect(session.timelineIndex == index + 1)
    session.undoManager.undo(); #expect(session.document == before)
  }
  @Test func optionClickCyclesAnnotationsWithoutSelectingImages() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 60, y: 60)]))
    let bottom = session.marks[0].id
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 60, y: 60)]))
    let top = session.marks[1].id
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let point = CGPoint(x: 60, y: 60)
    func click(_ flags: NSEvent.ModifierFlags, clicks: Int = 1) throws {
      canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window, flags: flags, clicks: clicks))
      canvas.mouseUp(with: try mouse(.leftMouseUp, point, canvas: canvas, window: window, flags: flags, clicks: clicks))
    }
    try click([]); #expect(session.selectedID == top)
    try click(.option); #expect(session.selectedID == bottom)
    try click(.option, clicks: 2); #expect(session.selectedID == top && session.selectedImageIDs.isEmpty)
    try click(.option, clicks: 3); #expect(session.selectedID == bottom && session.selectedImageIDs.isEmpty)
    try click([]); #expect(session.selectedID == top)
  }
  @Test(arguments: [false, true], [NSEvent.ModifierFlags(), .shift, .option, .command])
  func selectImageClickCannotSelectOrNudgeAnImage(_ appended: Bool, _ flags: NSEvent.ModifierFlags) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    if appended { try session.append(image(width: 200, height: 200)) }
    session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: appended ? 400 : 200, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let before = session.document, index = session.timelineIndex
    let point = CGPoint(x: appended ? 300 : 100, y: 100)
    canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window, flags: flags))
    canvas.mouseUp(with: try mouse(.leftMouseUp, point, canvas: canvas, window: window, flags: flags))
    if appended && flags != .command {
      #expect(session.selectedImageIDs == [session.imageLayers[1].id] && session.selectedMarkIDs.isEmpty)
    } else {
      #expect(session.selectedImageIDs.isEmpty && session.selectedMarkIDs.isEmpty)
    }
    #expect(session.selectionRegion == nil)
    let right = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124))
    canvas.keyDown(with: right)
    #expect(session.document == before && session.timelineIndex == index && session.pan == .zero)
  }

  @Test func selectAllIncludesOnlyAnnotations() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    try session.append(image(width: 100, height: 100))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 30, y: 30), CGPoint(x: 70, y: 70)]))
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 130, y: 130)]))
    session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
      windowNumber: 0, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    #expect(canvas.performKeyEquivalent(with: event))
    #expect(session.selectedMarkIDs == Set(session.marks.map(\.id)) && session.selectedImageIDs.isEmpty)
  }

  @Test func selectDragAtAPreviouslySelectedImageCornerRotatesImage() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    try session.append(image(.blue, width: 100, height: 100))
    session.moveSelection(by: CGSize(width: 40, height: 40))
    session.tool = .select
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(session.backingScaleFactor)
    let selectedBounds = try #require(session.selectedBounds)
    let corner = try #require(canvas.rotationHandlePoints(for: selectedBounds).first)
    let start = CGPoint(x: canvas.imageRect.minX + corner.x, y: canvas.imageRect.minY + corner.y)
    let end = CGPoint(x: start.x + 50, y: start.y + 60)
    let before = session.document, index = session.timelineIndex
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window))
    #expect(session.selectedImageIDs == [session.imageLayers[1].id])
    #expect(session.imageLayers[1].rotation != 0)
    #expect(session.timelineIndex == index + 1)
  }
  @Test func mixedStylesStayUntouchedUntilAnExplicitAttributeChange() throws {
    let session = AnnotationSession(image: try image())
    session.add(AnnotationMark(tool: .line, points: [.zero, CGPoint(x: 50, y: 30)], color: .red, width: 3))
    session.add(AnnotationMark(tool: .line, points: [.zero, CGPoint(x: 50, y: 30)], color: AnnotationColor(red: 0, green: 0, blue: 1), width: 9))
    session.selectedIDs = Set(session.marks.map(\.id)); session.selectedID = nil
    let before = session.document, index = session.timelineIndex
    #expect(session.hasMixedColors && session.hasMixedWidths)
    session.updateSelectedStyle()
    #expect(session.document == before && session.timelineIndex == index)
    session.setColor(.red)
    #expect(!session.hasMixedColors && session.hasMixedWidths)
    #expect(session.marks.map(\.width) == [3, 9])
    session.setStrokeWidth(12)
    #expect(!session.hasMixedWidths && session.marks.allSatisfy { $0.width == 12 })
    session.undoManager.undo(); session.undoManager.undo(); #expect(session.document == before)
  }
  @Test func legacyTextArchivesKeepSizeWhenWidthChangesAndNewSizeRoundTrips() throws {
    let mark = AnnotationMark(tool: .text, points: [.zero], width: 7, text: "a\nb")
    let data = try PropertyListEncoder().encode(mark)
    var dictionary = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    dictionary.removeValue(forKey: "textSize")
    let legacy = try PropertyListDecoder().decode(AnnotationMark.self, from: PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0))
    #expect(legacy.fontSize == 35)
    let session = AnnotationSession(image: try image()); session.add(legacy)
    session.setStrokeWidth(20); #expect(session.marks[0].fontSize == 35)
    session.setFontSize(48); #expect(session.marks[0].width == 20 && session.marks[0].fontSize == 48)
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.marks[0].fontSize == 48 && reopened.marks[0].text == "a\nb")
  }
  @Test(arguments: [false, true])
  func stepClicksContinueNumberingUntilCanvasOrWindowEscape(_ throughWindow: Bool) throws {
    let controller = AnnotationWindowController(image: try image(width: 200, height: 200), onClose: {})
    let session = controller.session, window = try #require(controller.window)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    window.contentView = canvas; window.setContentSize(CGSize(width: 200, height: 200))
    session.zoomToFit()
    defer { window.close() }
    var exits = 0; session.onEscape = { exits += 1 }
    session.tool = .step
    func click(_ point: CGPoint) throws {
      canvas.mouseDown(with: try mouse(.leftMouseDown, point, canvas: canvas, window: window))
      canvas.mouseUp(with: try mouse(.leftMouseUp, point, canvas: canvas, window: window))
    }
    for point in [CGPoint(x: 40, y: 40), CGPoint(x: 100, y: 60), CGPoint(x: 150, y: 100)] {
      try click(point)
      #expect(session.tool == .step)
      #expect(session.selectedID == session.marks.last?.id && session.selectedIDs == [session.marks.last!.id] && session.selectionRegion == nil)
      let outside = CGPoint(x: 20, y: 180)
      #expect(ColorSampling.hex(image: try renderedCanvas(canvas), point: outside) == ColorSampling.hex(image: session.image, point: outside))
    }
    #expect(session.marks.map(\.number) == [1, 2, 3])
    try recordPromptPreview(window: window, name: "step-created-with-tail-node")
    let beforeEscape = session.document
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false, keyCode: 53))
    if throughWindow { window.sendEvent(escape) } else { canvas.keyDown(with: escape) }
    #expect(session.tool == .select && exits == 0 && session.document == beforeEscape)
    try click(CGPoint(x: 180, y: 180))
    #expect(session.marks.map(\.number) == [1, 2, 3])
    session.tool = .step
    try click(CGPoint(x: 80, y: 140))
    #expect(session.marks.map(\.number) == [1, 2, 3, 4] && session.tool == .step)
    session.undoManager.undo()
    #expect(session.marks.map(\.number) == [1, 2, 3])
    session.undoManager.redo()
    #expect(session.marks.map(\.number) == [1, 2, 3, 4])
  }

  @Test(arguments: [0.0, 90.0], [AnnotationTool.select, .step])
  func stepTailHandleDragsIndependentlyWithOneUndo(_ rotation: Double, _ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.tool = .step
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 70, y: 70), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 70, y: 70), canvas: canvas, window: window))
    #expect(session.marks[0].points.count == 2 && session.tool == .step)
    session.tool = tool
    let body = session.marks[0].points[0]
    canvas.mouseDown(with: try mouse(.leftMouseDown, body, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, body, canvas: canvas, window: window))
    #expect(session.selectedID == session.marks[0].id)
    if rotation != 0 { session.transformSelection(rotation: rotation) }
    let before = session.document, mark = session.marks[0], tip = try #require(mark.stepTailTip)
    let index = session.timelineIndex, target = CGPoint(x: 140, y: 80)
    canvas.mouseDown(with: try mouse(.leftMouseDown, tip, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, target, canvas: canvas, window: window))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, target, canvas: canvas, window: window))
    let changed = session.marks[0], actual = try #require(changed.stepTailTip)
    #expect(changed.points.first == mark.points.first && changed.number == mark.number)
    let center = changed.rotationCenter
    let dx = actual.x - center.x, dy = actual.y - center.y
    let targetDX = target.x - center.x, targetDY = target.y - center.y
    #expect(abs(dx * targetDY - dy * targetDX) < 0.0001)
    #expect(hypot(actual.x - target.x, actual.y - target.y) > 1)
    let geometry = changed.stepTailGeometry(toward: changed.stepLocalTailTip)
    #expect(abs(hypot(geometry.tip.x - geometry.anchor.x, geometry.tip.y - geometry.anchor.y) - changed.stepTailLength) < 0.0001)
    #expect(session.timelineIndex == index + 1)
    session.undoManager.undo(); #expect(session.document == before)
    session.undoManager.redo()
    let restored = try AnnotationSession(archive: session.archive())
    #expect(restored.document == session.document)
    let previous = session.marks[0]
    session.moveSelection(by: CGSize(width: 10, height: 10))
    #expect(session.marks[0].points == previous.points.map { CGPoint(x: $0.x + 10, y: $0.y + 10) })
    session.duplicateSelection()
    #expect(session.marks.count == 2 && session.marks.last?.points.count == 2)
  }

  @Test(arguments: [0.0, 35.0, 90.0], ["light", "dark"])
  func stepSelectionShowsOnlyWhiteTailNodeWithoutResizeOrRotation(_ rotation: Double, _ appearance: String) throws {
    let session = AnnotationSession(image: try image(.red, width: 400, height: 300))
    var mark = AnnotationMark(tool: .step, points: [CGPoint(x: 180, y: 130), CGPoint(x: 210, y: 170)],
      color: AnnotationColor(red: 0.1, green: 0.3, blue: 0.8), width: 6, number: 8)
    mark.rotation = rotation
    session.add(mark); session.tool = .step
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let bounds = try #require(session.selectionWireframeBounds), tip = try #require(mark.editableTailTip)
    #expect(session.activeResizeHandles(for: bounds).isEmpty)
    for point in canvas.rotationHandlePoints(for: bounds) { #expect(canvas.rotationCursor(at: point) == nil) }
    let selected = try renderedCanvas(canvas)
    #expect(ColorSampling.hex(image: selected, point: tip) == "#FFFFFF")
    for handle in CanvasResizeHandle.allCases {
      let point = handle.position(in: bounds)
      if hypot(point.x - tip.x, point.y - tip.y) > 7 {
        #expect(ColorSampling.hex(image: selected, point: point) != "#FFFFFF")
      }
    }
    let exported = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: exported, point: tip) != "#FFFFFF")
    try recordPromptPreview(window: window, name: "step-tail-only-\(Int(rotation))-\(appearance)")
    let before = session.document, start = mark.points[0], end = CGPoint(x: start.x + 40, y: start.y + 30)
    canvas.mouseDown(with: try mouse(.leftMouseDown, start, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, canvas: canvas, window: window, timestamp: 0.6))
    #expect(session.document == before && session.marks.count == 1)
    canvas.mouseUp(with: try mouse(.leftMouseUp, end, canvas: canvas, window: window, timestamp: 0.7))
    #expect(session.marks.count == 1 && session.marks[0].rotation == rotation && session.marks[0].number == 8)
    #expect(session.marks[0].points == mark.points.map { CGPoint(x: $0.x + 40, y: $0.y + 30) })
    #expect(session.tool == .step)
    let blank = CGPoint(x: 320, y: 220)
    canvas.mouseDown(with: try mouse(.leftMouseDown, blank, canvas: canvas, window: window, timestamp: 1))
    canvas.mouseUp(with: try mouse(.leftMouseUp, blank, canvas: canvas, window: window, timestamp: 1.1))
    #expect(session.marks.count == 2 && session.marks.last?.number == 9)
    session.select(nil)
    #expect(ColorSampling.hex(image: try renderedCanvas(canvas), point: tip) != "#FFFFFF")
  }

  @Test func escapeCancelsAnUncommittedStepTailDrag() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 60, y: 60), CGPoint(x: 90, y: 90)]))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let before = session.document, index = session.timelineIndex
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 90, y: 90), canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 140, y: 120), canvas: canvas, window: window))
    canvas.cancelOperation(nil)
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 140, y: 120), canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index)
  }

  @Test(arguments: [false, true])
  func freeDrawCapturesCurvesOrAShiftConstrainedStraightLine(_ shift: Bool) throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.tool = .freeDraw
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let flags: NSEvent.ModifierFlags = shift ? .shift : []
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 30, y: 30), canvas: canvas, window: window))
    for point in [CGPoint(x: 50, y: 90), CGPoint(x: 90, y: 50)] {
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, point, canvas: canvas, window: window, flags: flags))
    }
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 110, y: 85), canvas: canvas, window: window, flags: flags))
    let mark = try #require(session.marks.first)
    #expect(mark.tool == .freeDraw)
    if shift {
      #expect(mark.points.count == 2)
      #expect(abs(mark.rect.width - mark.rect.height) < 0.0001)
    } else {
      #expect(mark.points.contains(CGPoint(x: 50, y: 90)) && mark.points.count > 2)
    }
    session.undoManager.undo(); #expect(session.marks.isEmpty)
  }

  @Test(arguments: [AnnotationTool.freeDraw, .highlighter], [CGFloat(0.5), CGFloat(2)])
  func smoothStrokeFiltersScreenSpaceJitterAndCommitsItsExactEndpoint(_ tool: AnnotationTool, _ zoom: CGFloat) throws {
    let session = AnnotationSession(image: try image(.white, width: 200, height: 200))
    session.tool = tool
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(Double(zoom * session.backingScaleFactor))
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * zoom, y: canvas.imageRect.minY + point.y * zoom)
    }
    let start = CGPoint(x: 20, y: 20), middle = CGPoint(x: 80, y: 100), end = CGPoint(x: 140, y: 30)
    canvas.mouseDown(with: try mouse(.leftMouseDown, local(start), canvas: canvas, window: window))
    for index in 1...20 {
      let point = CGPoint(x: start.x + CGFloat(index) * 0.01 / zoom, y: start.y)
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, local(point), canvas: canvas, window: window))
    }
    for point in [middle, end] {
      canvas.mouseDragged(with: try mouse(.leftMouseDragged, local(point), canvas: canvas, window: window))
    }
    #expect(session.marks.isEmpty)
    try recordPromptPreview(window: window, name: "stroke-live-\(tool.rawValue)-\(zoom)")
    let final = CGPoint(x: end.x + 0.25 / zoom, y: end.y + 0.1 / zoom)
    canvas.mouseUp(with: try mouse(.leftMouseUp, local(final), canvas: canvas, window: window))
    let mark = try #require(session.marks.first)
    #expect(mark.strokeSmoothing == true && mark.points.count == 4)
    for (actual, expected) in zip(mark.points, [start, middle, end, final]) {
      #expect(hypot(actual.x - expected.x, actual.y - expected.y) < 0.000001)
    }
    let restored = try AnnotationSession(archive: session.archive())
    #expect(restored.document == session.document && restored.marks.first?.strokeSmoothing == true)
    session.undoManager.undo(); #expect(session.marks.isEmpty)
    session.undoManager.redo(); #expect(session.marks == [mark])
  }

  @Test(arguments: [false, true])
  func rotationCornersUseACursorWithoutDrawingHandles(_ imageSelection: Bool) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 100, y: 100), CGPoint(x: 180, y: 150)]))
    if imageSelection {
      session.selectedIDs = []; session.selectedID = nil; session.selectedImageIDs = [session.primaryID]
    }
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let rect = try #require(session.selectedBounds)
    let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
    canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
    let selectedID = session.selectedID, selectedIDs = session.selectedIDs, selectedImageIDs = session.selectedImageIDs
    session.select(nil)
    let baseline = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
    canvas.cacheDisplay(in: canvas.bounds, to: baseline)
    session.selectedID = selectedID; session.selectedIDs = selectedIDs; session.selectedImageIDs = selectedImageIDs
    for point in canvas.rotationHandlePoints(for: rect) {
      if imageSelection { #expect(canvas.rotationCursor(at: point) == nil) }
      else {
        let cursor = try #require(canvas.rotationCursor(at: point))
        #expect(cursor !== NSCursor.crosshair && cursor !== NSCursor.arrow)
        #expect(cursor.hotSpot == NSPoint(x: 12, y: 12))
      }
      let x = Int(point.x * CGFloat(bitmap.pixelsWide) / canvas.bounds.width)
      let y = Int(point.y * CGFloat(bitmap.pixelsHigh) / canvas.bounds.height)
      let color = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
      // Object selections now dim the exterior. Rotation positions still match
      // the plain surrounding image rather than drawing an extra handle.
      let expected = try #require((imageSelection ? baseline.colorAt(x: x, y: y) : bitmap.colorAt(x: 10, y: 10))?.usingColorSpace(.deviceRGB))
      #expect(abs(color.redComponent - expected.redComponent) < 0.001)
      #expect(abs(color.greenComponent - expected.greenComponent) < 0.001)
      #expect(abs(color.blueComponent - expected.blueComponent) < 0.001)
    }
    #expect(canvas.rotationCursor(at: CGPoint(x: rect.midX, y: rect.midY)) == nil)
    let point = try #require(canvas.rotationHandlePoints(for: rect).first)
    session.isSpaceHeld = true
    #expect(canvas.rotationCursor(at: point) == nil)
    session.isSpaceHeld = false
    session.isEditingAnnotation = true
    #expect(canvas.rotationCursor(at: point) == nil)
    session.isEditingAnnotation = false
    session.selectRegion(CGRect(x: 100, y: 100, width: 80, height: 50))
    #expect(canvas.rotationCursor(at: point) == nil)
    session.select(nil)
    #expect(canvas.rotationCursor(at: point) == nil)
  }

  @Test(arguments: [0.75, 2.0])
  func rotationCursorFollowsZoomAndPanWithoutTakingResizeCorners(_ zoom: Double) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 100, y: 100), CGPoint(x: 180, y: 150)]))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    session.setExplicitZoom(zoom * session.backingScaleFactor)
    session.pan = CGSize(width: 10, height: -8)
    let rect = try #require(session.selectedBounds)
    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: canvas.imageRect.minX + point.x * zoom, y: canvas.imageRect.minY + point.y * zoom)
    }
    for point in canvas.rotationHandlePoints(for: rect) {
      #expect(canvas.rotationCursor(at: local(point)) != nil)
    }
    for handle in session.activeResizeHandles(for: rect) {
      #expect(canvas.rotationCursor(at: local(handle.position(in: rect))) == nil)
    }
  }

  @Test(arguments: [false, true], [false, true])
  func cornerRotationEditsMarksAndLeavesImagesUnchanged(_ imageSelection: Bool, _ shift: Bool) throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 100, y: 100), CGPoint(x: 180, y: 150)]))
    if imageSelection {
      session.selectedIDs = []; session.selectedID = nil; session.selectedImageIDs = [session.primaryID]
    }
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let rect = try #require(session.selectedBounds), handle = try #require(canvas.rotationHandlePoints(for: rect).first)
    let center = CGPoint(x: rect.midX, y: rect.midY), angle = 22.0 * Double.pi / 180
    let dx = Double(handle.x - center.x), dy = Double(handle.y - center.y)
    let target = CGPoint(x: center.x + dx * cos(angle) - dy * sin(angle), y: center.y + dx * sin(angle) + dy * cos(angle))
    let flags: NSEvent.ModifierFlags = shift ? .shift : []
    let before = session.document, index = session.timelineIndex
    canvas.mouseDown(with: try mouse(.leftMouseDown, handle, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, target, canvas: canvas, window: window, flags: flags))
    #expect(session.document == before)
    canvas.mouseUp(with: try mouse(.leftMouseUp, target, canvas: canvas, window: window, flags: flags))
    if imageSelection {
      #expect(session.document == before && session.timelineIndex == index && session.selectedImageIDs.isEmpty)
      return
    }
    let actual = session.marks[0].rotation
    #expect(abs(actual - (shift ? 15 : 22)) < 0.0001)
    #expect(session.timelineIndex == index + 1)
    session.undoManager.undo(); #expect(session.document == before)
    session.undoManager.redo()
    #expect(try AnnotationSession(archive: session.archive()).document == session.document)
  }

  @Test func escapeCancelsCornerRotationWithoutAnUndoEntry() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 60, y: 60), CGPoint(x: 120, y: 120)]))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let rect = try #require(session.selectedBounds)
    let handle = try #require(canvas.rotationHandlePoints(for: rect).first)
    let before = session.document, index = session.timelineIndex
    canvas.mouseDown(with: try mouse(.leftMouseDown, handle, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 150, y: 50), canvas: canvas, window: window))
    canvas.cancelOperation(nil)
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 150, y: 50), canvas: canvas, window: window))
    #expect(session.document == before && session.timelineIndex == index)
  }

  @Test func stepEditsAndDeletionPreserveOtherNumbersAndNextUsesMaximum() throws {
    let session = AnnotationSession(image: try image())
    for n in [1, 4, 8] { session.add(AnnotationMark(tool: .step, points: [CGPoint(x: n * 10, y: 30)], number: n)) }
    session.editStep(id: session.marks[1].id, number: 12)
    #expect(session.nextStepNumber == 13)
    session.select(session.marks[0].id); session.deleteSelection()
    #expect(session.marks.map(\.number) == [12, 8] && session.nextStepNumber == 13)
    session.undoManager.undo(); #expect(session.marks.map(\.number) == [1, 12, 8])
  }
  @Test(arguments: [false, true])
  func textEffectsNeverFallbackOnMissingTextOrErrors(_ failure: Bool) async throws {
    let session = AnnotationSession(image: try image())
    let region = CGRect(x: 10, y: 10, width: 60, height: 50); session.selectRegion(region)
    let before = session.document
    await session.applyTextEffect(.blur, intensity: 16) { _ in
      if failure { throw AnnotationRenderer.Failure.cannotRender }
      return []
    }
    #expect(session.document == before && session.selectionRegion == region)
    #expect(!session.message.isEmpty && !session.undoManager.canUndo)
  }
  @Test func successfulTextEffectGroupsOnlyDetectedBoxesInOneUndo() async throws {
    let session = AnnotationSession(image: try image()); session.selectRegion(CGRect(x: 10, y: 10, width: 100, height: 60))
    let before = session.document
    await session.applyTextEffect(.erase, intensity: 12) { _ in [CGRect(x: 5, y: 5, width: 10, height: 10), CGRect(x: 50, y: 5, width: 12, height: 10)] }
    #expect(session.marks.count == 1 && session.selectionRegion == CGRect(x: 10, y: 10, width: 100, height: 60))
    #expect(session.marks[0].textEffectRects?.count == 2)
    #expect(session.marks[0].textEffectRects?.first == CGRect(x: 0.03, y: 0.05, width: 0.14, height: 14.0 / 60))
    session.undoManager.undo(); #expect(session.document == before)
  }

  @Test func doubleClickStepEditsItsNumberWithoutRenumbering() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 50, y: 50)], number: 3))
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 120, y: 120)], number: 7))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 50, y: 50), canvas: canvas, window: window, clicks: 2))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try #require(field.currentEditor() as? NSTextView)
    field.stringValue = "11"; editor.string = "11"
    #expect(canvas.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(session.marks.map(\.number) == [11, 7] && session.nextStepNumber == 12)
    session.undoManager.undo(); #expect(session.marks.map(\.number) == [3, 7])
  }

  @Test(arguments: [CGFloat(1), CGFloat(2)])
  func actualZoomMapsImagePixelsToPhysicalPixels(_ backing: CGFloat) throws {
    let session = AnnotationSession(image: try image())
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
    session.updateViewport(size: canvas.bounds.size, backingScale: backing)
    session.pan = CGSize(width: 50, height: -20); session.zoomToActual()
    #expect(canvas.imageRect.width * backing == CGFloat(session.image.width))
    #expect(canvas.imageRect.height * backing == CGFloat(session.image.height))
    #expect(session.pan == .zero)
    #expect(try AnnotationRenderer().render(session: session).width == 120)
    session.pan = CGSize(width: 50, height: -20); session.zoomToFit(); #expect(session.pan == .zero)
  }
  @Test func cursorAndCenterZoomKeepTheirUnderlyingImagePointFixed() throws {
    let session = AnnotationSession(image: try image(width: 1000, height: 800))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
    session.updateViewport(size: canvas.bounds.size, backingScale: 2)
    session.pan = CGSize(width: 31, height: -19)
    let cursor = CGPoint(x: 120, y: 90)
    func pixel(_ point: CGPoint) -> CGPoint {
      let rect = canvas.imageRect, scale = rect.width / 1000
      return CGPoint(x: (point.x - rect.minX) / scale, y: (point.y - rect.minY) / scale)
    }
    let before = pixel(cursor)
    session.setExplicitZoom(session.currentZoom * 1.7, anchor: cursor)
    let after = pixel(cursor)
    #expect(abs(before.x - after.x) < 0.0001 && abs(before.y - after.y) < 0.0001)
    let center = CGPoint(x: 300, y: 200), centerPixel = pixel(center)
    session.zoomIn()
    #expect(abs(pixel(center).x - centerPixel.x) < 0.0001 && abs(pixel(center).y - centerPixel.y) < 0.0001)
    session.setExplicitZoom(100); #expect(session.zoom == 8)
    session.zoomIn(); #expect(session.zoom == 8)
    session.setExplicitZoom(0.001); #expect(session.zoom == 0.1)
    session.zoomOut(); #expect(session.zoom == 0.1)
  }
  @Test func imageDuplicationKeepsOriginalMarksPropertiesResourcesAndUndo() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.add(AnnotationMark(tool: .text, points: [CGPoint(x: 20, y: 20)], width: 3, text: "copy\nme", fontSize: 24))
    session.transformSelection(rotation: 15)
    let original = session.marks[0]
    session.selectedImageIDs = [session.primaryID]; session.selectedIDs = []; session.selectedID = nil
    let before = session.document, index = session.timelineIndex
    session.duplicateSelection()
    #expect(session.imageLayers.count == 2 && session.marks.count == 2)
    let copy = session.marks[1], copyImageID = session.imageLayers[1].id
    #expect(copy.id != original.id && copy.imageID == copyImageID && copyImageID != session.primaryID)
    #expect(copy.text == original.text && copy.fontSize == 24 && copy.width == 3 && copy.rotation == 15 && copy.color == original.color)
    #expect(copy.points[0] == CGPoint(x: original.points[0].x + 24, y: original.points[0].y + 24))
    #expect(session.marks[0] == original && session.timelineIndex == index + 1)
    #expect(session.sourceImages[copyImageID] === session.sourceImages[session.primaryID])
    session.undoManager.undo(); #expect(session.document == before)
    session.undoManager.redo()
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.imageLayers.count == 2 && reopened.marks.count == 2)
    reopened.editText(id: copy.id, text: "independent")
    #expect(reopened.marks[0].text == original.text && reopened.marks[1].text == "independent")
  }
  @Test func optionDraggingDuplicatesOnceWithoutMovingTheOriginal() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 30, y: 30), CGPoint(x: 70, y: 70)], width: 4))
    let original = session.marks[0], index = session.timelineIndex
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 50, y: 50), canvas: canvas, window: window, flags: .option))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 90, y: 80), canvas: canvas, window: window, flags: .option))
    #expect(session.marks == [original] && session.timelineIndex == index)
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 90, y: 80), canvas: canvas, window: window, flags: .option))
    #expect(session.marks.count == 2 && session.marks[0] == original)
    #expect(session.marks[1].points[0] == CGPoint(x: 70, y: 60) && session.marks[1].width == 4)
    #expect(session.timelineIndex == index + 1)
    session.undoManager.undo(); #expect(session.marks == [original])
  }
  @Test func regionAndObjectCopyKeepDifferentPNGExtentsAndVisibleTitles() throws {
    let session = AnnotationSession(image: try image())
    try session.append(image(.blue, width: 40, height: 40))
    let renderer = AnnotationRenderer(), id = session.imageLayers[1].id
    session.select(AnnotationSession.Hit.image(id))
    #expect(session.copyActionTitle == "Copy objects as PNG")
    let object = try renderer.render(session: session, selection: true)
    #expect(object.width == 40 && object.height == 40)
    session.selectRegion(CGRect(x: 130, y: 5, width: 10, height: 20))
    #expect(session.copyActionTitle == "Copy region as PNG")
    let region = try renderer.render(session: session, selection: true)
    #expect(region.width == 10 && region.height == 20)
    #expect(ColorSampling.hex(image: region, point: CGPoint(x: 5, y: 5)) == "#0000FF")
    session.select(nil); #expect(session.copyActionTitle == "Copy canvas as PNG")
  }
  @Test func disablingOCRCancelsTextDetectionAndKeepsBasicEditing() async throws {
    let session = AnnotationSession(image: try image())
    let region = CGRect(x: 10, y: 10, width: 70, height: 50); session.selectRegion(region)
    let (events, continuation) = AsyncStream<Bool>.makeStream()
    defer { continuation.finish() }
    var iterator = events.makeAsyncIterator()
    session.startTextEffect(.blur, intensity: 12) { _ in
      continuation.yield(true)
      do { try await Task.sleep(for: .seconds(60)) }
      catch { continuation.yield(false); throw error }
      return [CGRect(x: 1, y: 1, width: 10, height: 10)]
    }
    #expect(await iterator.next() == true)
    session.setOCRAvailability(false)
    #expect(await iterator.next() == false)
    #expect(session.marks.isEmpty && session.selectionRegion == region && !session.isDetectingText)
    var detectorCalled = false
    await session.applyTextEffect(.erase, intensity: 12) { _ in detectorCalled = true; return [] }
    #expect(!detectorCalled)
    session.add(AnnotationMark(tool: .line, points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 20)]))
    #expect(session.marks.count == 1)
    #expect(try AnnotationRenderer().render(session: session).width == 120)
  }
  @Test func cascadeRemembersClosedSizeClampsToScreenAndAvoidsIdenticalOrigins() {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let natural = CGRect(x: 200, y: 100, width: 720, height: 500)
    let saved = CGRect(x: 180, y: 240, width: 800, height: 600)
    let first = AnnotationWindowPlacement.frame(natural: natural, saved: saved, visible: visible, occupied: [])
    #expect(first == saved)
    let second = AnnotationWindowPlacement.frame(natural: natural, saved: saved, visible: visible, occupied: [first])
    #expect(second.size == saved.size && second.origin == CGPoint(x: 204, y: 216))
    let third = AnnotationWindowPlacement.frame(natural: natural, saved: saved, visible: visible, occupied: [second, first])
    #expect(third.origin != second.origin && third.origin != first.origin && visible.contains(third))
    let huge = AnnotationWindowPlacement.frame(natural: natural, saved: CGRect(x: -800, y: -800, width: 4000, height: 3000), visible: visible, occupied: [])
    #expect(visible.contains(huge) && huge.size == visible.size)
  }
  @Test func screenshotNotExceedingCanvasSizeUsesEditorPanelAnd100PercentZoom() throws {
    let key = AnnotationWindowController.savedWindowFrameKey
    let previous = Preferences[key]
    Preferences[key] = ""
    defer { Preferences[key] = previous }
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let savedFrame = NSWindow.frameRect(
      forContentRect: CGRect(x: 100, y: 100, width: 1000, height: 700),
      styleMask: [.titled, .closable, .resizable]
    )
    // Image 200x100 pixels on 2x screen has natural point size 100x50 <= canvas (1000x650)
    let sizingWithSaved = AnnotationWindowPlacement.resolveSizing(
      imagePixelSize: CGSize(width: 200, height: 100),
      scale: 2.0,
      savedWindowFrame: savedFrame,
      screenVisibleFrame: visible
    )
    #expect(sizingWithSaved.contentSize == CGSize(width: 1000, height: 700))
    #expect(sizingWithSaved.initialZoom == 1.0)
    #expect(sizingWithSaved.isMinimumSize == false)

    // Without saved frame, defaults to fixed defaultContentSize (720x409)
    let sizingDefault = AnnotationWindowPlacement.resolveSizing(
      imagePixelSize: CGSize(width: 200, height: 100),
      scale: 2.0,
      savedWindowFrame: .zero,
      screenVisibleFrame: visible
    )
    #expect(sizingDefault.contentSize == AnnotationWindowPlacement.defaultContentSize)
    #expect(sizingDefault.initialZoom == 1.0)
    #expect(sizingDefault.isMinimumSize == false)

    let testImage = try image(width: 200, height: 100)
    let session = AnnotationSession(image: testImage)
    var closed = false
    let controller = AnnotationWindowController(session: session) { closed = true }
    defer { controller.close() }
    #expect(session.zoom == 1.0)
    // Placement sizes exclude the title bar, even when the view extends underneath it.
    let window = try #require(controller.window)
    let contentRect = NSWindow.contentRect(forFrameRect: window.frame, styleMask: [.titled, .closable, .resizable])
    #expect(contentRect.size == AnnotationWindowPlacement.defaultContentSize)
  }
  @Test func screenshotExceedingCurrentCanvasAdaptsToCurrentPanelWithFitZoom() throws {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let savedFrame = NSWindow.frameRect(
      forContentRect: CGRect(x: 100, y: 100, width: 900, height: 600),
      styleMask: [.titled, .closable, .resizable]
    )
    // Image 2400x1600 pixels on 2x screen has natural size 1200x800 >= current canvas (900x550)
    let sizing = AnnotationWindowPlacement.resolveSizing(
      imagePixelSize: CGSize(width: 2400, height: 1600),
      scale: 2.0,
      savedWindowFrame: savedFrame,
      screenVisibleFrame: visible
    )
    #expect(sizing.contentSize == CGSize(width: 900, height: 600))
    #expect(sizing.initialZoom == 0.0)
    #expect(sizing.isMinimumSize == false)
  }
  @Test func screenshotBetweenMinCanvasAndCurrentPanelUsesCurrentPanelWith100PercentZoom() throws {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let savedFrame = NSWindow.frameRect(
      forContentRect: CGRect(x: 100, y: 100, width: 1100, height: 800),
      styleMask: [.titled, .closable, .resizable]
    )
    // Image 1400x800 pixels on 2x screen has natural size 700x400
    // 700x400 > minCanvas (516x210) AND < current canvas (1100x750)
    let sizing = AnnotationWindowPlacement.resolveSizing(
      imagePixelSize: CGSize(width: 1400, height: 800),
      scale: 2.0,
      savedWindowFrame: savedFrame,
      screenVisibleFrame: visible
    )
    #expect(sizing.contentSize == CGSize(width: 1100, height: 800))
    #expect(sizing.initialZoom == 1.0)
    #expect(sizing.isMinimumSize == false)
  }
  @Test func reopeningLargeSessionResetsExplicitZoomAndPanToFit() throws {
    let key = AnnotationWindowController.savedWindowFrameKey
    let previous = Preferences[key]
    Preferences[key] = NSStringFromRect(NSWindow.frameRect(forContentRect: CGRect(x: 100, y: 100, width: 900, height: 600),
      styleMask: [.titled, .closable, .resizable]))
    defer { Preferences[key] = previous }
    let session = AnnotationSession(image: try image(width: 2400, height: 1600))
    session.setExplicitZoom(2); session.pan = CGSize(width: 80, height: -40)
    let controller = AnnotationWindowController(session: session, onClose: {})
    defer { controller.window?.close() }
    #expect(session.zoom == 0 && session.pan == .zero)
    let window = try #require(controller.window)
    let contentRect = NSWindow.contentRect(forFrameRect: window.frame, styleMask: [.titled, .closable, .resizable])
    #expect(contentRect.size == CGSize(width: 900, height: 600))
  }

  @Test func constrainedScreenUsesFitEvenWhenImageFitsTheNormalMinimum() throws {
    let key = AnnotationWindowController.savedWindowFrameKey
    let previous = Preferences[key]
    Preferences[key] = ""
    defer { Preferences[key] = previous }
    let visible = CGRect(x: -500, y: 100, width: 500, height: 250)
    let session = AnnotationSession(image: try image(width: 1000, height: 400))
    let placement = AnnotationWindowController.initialWindowPlacement(for: session, visibleFrame: visible, backingScale: 2)
    #expect(visible.contains(placement.frame))
    #expect(placement.initialZoom == 0)
    let content = NSWindow.contentRect(forFrameRect: placement.frame, styleMask: [.titled, .closable, .resizable])
    #expect(content.width <= visible.width && content.height < visible.height)
  }

  @Test func invalidSavedOriginDoesNotPropagateIntoWindowPlacement() {
    let visible = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let natural = CGRect(x: -1100, y: 200, width: 800, height: 600)
    let saved = CGRect(x: CGFloat.nan, y: .infinity, width: 800, height: 600)
    let frame = AnnotationWindowPlacement.frame(natural: natural, saved: saved, visible: visible, occupied: [])
    #expect(frame.minX.isFinite && frame.minY.isFinite && visible.contains(frame))
  }

  @Test(.enabled(if: !_isDebugAssertConfiguration(), "Window placement timing runs in Release"))
  func releaseWindowPlacementPerformance() throws {
    let key = AnnotationWindowController.savedWindowFrameKey, previous = Preferences[AnnotationWindowController.savedWindowFrameKey]
    Preferences[key] = NSStringFromRect(NSWindow.frameRect(forContentRect: CGRect(x: 100, y: 100, width: 900, height: 600),
      styleMask: [.titled, .closable, .resizable]))
    defer { Preferences[key] = previous }
    var records = [[String: Any]]()
    for large in [false, true] {
      let session = AnnotationSession(image: try image(width: large ? 2400 : 200, height: large ? 1600 : 100))
      var times = [Double]()
      for sample in 0..<33 {
        let started = ContinuousClock.now
        let placement = AnnotationWindowController.initialWindowPlacement(for: session)
        let elapsed = (ContinuousClock.now - started).components
        #expect(placement.frame.width > 0 && placement.frame.height > 0)
        #expect(placement.initialZoom == (large ? 0 : 1))
        if sample >= 3 { times.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15) }
      }
      records.append(["image": large ? "large" : "small", "runs_ms": times, "p95_ms": times.sorted()[28],
        "scope": "window-placement calculation only; excludes window presentation"])
    }
    print("FIRR_WINDOW_PLACEMENT_BENCHMARK=" + String(data: try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys]), encoding: .utf8)!)
  }

  @Test func autoMinimumWindowClosingSavesItsFrame() throws {
    let key = AnnotationWindowController.savedWindowFrameKey
    let previous = Preferences[key]
    defer { Preferences[key] = previous }

    let testImage = try image(width: 100, height: 80)
    let session = AnnotationSession(image: testImage)
    var closed = false
    let controller = AnnotationWindowController(session: session) { closed = true }
    let frame = try #require(controller.window?.frame)
    controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))
    #expect(NSRectFromString(Preferences[key]).size == frame.size)
  }
  @Test func imageSelectionShowsWireframeBoundsAndNodes() throws {
    let session = AnnotationSession(image: try image(width: 200, height: 200))
    #expect(session.selectedBounds == nil)
    #expect(session.selectionWireframeBounds == nil)

    session.selectedImageIDs = [session.primaryID]
    #expect(session.selectedBounds == CGRect(x: 0, y: 0, width: 200, height: 200))
    #expect(session.selectionWireframeBounds == CGRect(x: 0, y: 0, width: 200, height: 200))

    try session.append(image(.blue, width: 60, height: 40))
    let secondaryID = session.imageLayers[1].id
    session.selectedImageIDs = [secondaryID]
    #expect(session.selectedBounds != nil)
    #expect(session.selectionWireframeBounds == session.imageLayers[1].displayBounds)

    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 40)]))
    let markID = session.marks[0].id
    session.select(markID)
    #expect(session.selectionWireframeBounds == session.marks[0].hitBounds)

    session.selectedImageIDs = [secondaryID]
    #expect(session.selectionWireframeBounds == session.marks[0].hitBounds.union(session.imageLayers[1].displayBounds))

    let region = CGRect(x: 5, y: 5, width: 30, height: 30)
    session.selectRegion(region)
    #expect(session.selectionWireframeBounds == region)
  }
  @Test func scrollWheelPansByDefaultAndZoomsWithCommandKey() throws {
    let session = AnnotationSession(image: try image(width: 400, height: 400))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    #expect(session.pan == .zero)
    let initialZoom = session.zoom

    let plainCG = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -12, wheel2: 0, wheel3: 0))
    let plainEvent = try #require(NSEvent(cgEvent: plainCG))
    canvas.scrollWheel(with: plainEvent)

    #expect(session.pan.height != 0)
    #expect(session.zoom == initialZoom)

    let cmdCG = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 15, wheel2: 0, wheel3: 0))
    cmdCG.flags.insert(.maskCommand)
    let cmdEvent = try #require(NSEvent(cgEvent: cmdCG))
    canvas.scrollWheel(with: cmdEvent)

    #expect(session.zoom != initialZoom)
    #expect(session.currentZoom > 0)
  }
  @Test func activeResizeHandlesSelectionStyles() throws {
    let session = AnnotationSession(image: try image(width: 400, height: 400))
    session.add(AnnotationMark(tool: .text, points: [CGPoint(x: 50, y: 50)], text: "Hello"))
    let textID = session.marks[0].id
    session.select(textID)
    let textHandles = session.activeResizeHandles(for: session.selectionWireframeBounds!)
    #expect(textHandles == [.left, .right])

    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 80)]))
    let rectID = session.marks[1].id
    session.select(rectID)
    let rectHandles = session.activeResizeHandles(for: session.selectionWireframeBounds!)
    #expect(rectHandles == CanvasResizeHandle.allCases)

    let smallHandles = session.activeResizeHandles(for: CGRect(x: 0, y: 0, width: 16, height: 16))
    #expect(smallHandles == [.topLeft, .topRight, .bottomLeft, .bottomRight])

    let bubble = session.makeTextBubble(text: "Bubble", at: CGPoint(x: 100, y: 100))
    session.add(bubble)
    session.select(bubble.id)
    let bubbleHandles = session.activeResizeHandles(for: session.selectionWireframeBounds!)
    #expect(bubbleHandles == [.left, .right])
  }

  @Test func textBubbleResizeHandleAdjustsWidthAndAdaptsHeight() throws {
    let session = AnnotationSession(image: try image(width: 800, height: 600))
    let mark = session.makeTextBubble(text: "这是一段用于测试宽度调整与自动折行自适应高度的较长文本内容，验证节点拖动交互", at: CGPoint(x: 200, y: 200), wrapWidth: 200)
    session.add(mark)
    session.tool = .select
    session.select(mark.id)

    let initialMark = session.marks[0]
    let initialBounds = initialMark.textBubbleRect
    let initialFontSize = initialMark.fontSize
    let initialHandles = session.activeResizeHandles(for: initialBounds)
    #expect(initialHandles == [.left, .right])

    let initialWireframe = try #require(session.selectionWireframeBounds)
    let initialLeftHandle = session.selectionHandlePosition(.left, in: initialWireframe)
    let initialRightHandle = session.selectionHandlePosition(.right, in: initialWireframe)

    // 1. Drag .right handle to widen bubble (+150 px)
    session.resizeSelection(from: initialWireframe, handle: .right, to: CGPoint(x: initialRightHandle.x + 150, y: initialRightHandle.y))
    let widenedMark = session.marks[0]
    #expect(widenedMark.fontSize == initialFontSize)
    #expect(widenedMark.textBubbleRect.width > initialBounds.width)
    #expect(widenedMark.textBubbleRect.height <= initialBounds.height)
    let widenedWireframe = try #require(session.selectionWireframeBounds)
    let widenedLeftHandle = session.selectionHandlePosition(.left, in: widenedWireframe)
    #expect(abs(widenedLeftHandle.x - initialLeftHandle.x) < 0.5)
    #expect(abs(widenedLeftHandle.y - initialLeftHandle.y) < 0.5)

    // 2. Drag .left handle inward (+100 px to the right, narrowing bubble)
    let widenedRightHandle = session.selectionHandlePosition(.right, in: widenedWireframe)
    session.resizeSelection(from: widenedWireframe, handle: .left, to: CGPoint(x: widenedLeftHandle.x + 100, y: widenedLeftHandle.y))
    let narrowedMark = session.marks[0]
    #expect(narrowedMark.fontSize == initialFontSize)
    #expect(narrowedMark.textBubbleRect.width < widenedMark.textBubbleRect.width)
    #expect(narrowedMark.textBubbleRect.height >= widenedMark.textBubbleRect.height)
    let narrowedWireframe = try #require(session.selectionWireframeBounds)
    let narrowedRightHandle = session.selectionHandlePosition(.right, in: narrowedWireframe)
    #expect(abs(narrowedRightHandle.x - widenedRightHandle.x) < 0.5)
    #expect(abs(narrowedRightHandle.y - widenedRightHandle.y) < 0.5)

    // 3. Test through Canvas interaction (mouse events)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    let currentWireframe = try #require(session.selectionWireframeBounds)
    let rightPos = session.selectionHandlePosition(.right, in: currentWireframe)
    let beforeCanvasDrag = session.document

    canvas.mouseDown(with: try mouse(.leftMouseDown, rightPos, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: rightPos.x + 80, y: rightPos.y), canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: rightPos.x + 80, y: rightPos.y), canvas: canvas, window: window))

    let finalMark = session.marks[0]
    #expect(finalMark.fontSize == initialFontSize)
    #expect(finalMark.textBubbleRect.width > narrowedMark.textBubbleRect.width)
    #expect(session.document != beforeCanvasDrag)

    // 4. Test undo
    session.undoManager.undo()
    #expect(session.marks[0].textBubbleRect == narrowedMark.textBubbleRect)
    session.undoManager.undo()
    #expect(session.marks[0].textBubbleRect == widenedMark.textBubbleRect)
    session.undoManager.undo()
    #expect(session.marks[0].textBubbleRect == initialBounds)
  }
  @Test func canvasClipsOverdrawAndKeepsToolbarUnoccludedWhenPannedUpward() throws {
    let session = AnnotationSession(image: try image(.red, width: 600, height: 400))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    #expect(canvas.clipsToBounds)
    canvas.clipsToBounds = false
    #expect(canvas.clipsToBounds)

    canvas.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
    session.updateViewport(size: canvas.bounds.size, backingScale: 1)
    session.setExplicitZoom(2.0)
    session.pan = CGSize(width: 0, height: -120)
    #expect(canvas.imageRect.minY < -80)

    let context = try #require(CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: 300)
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(NSColor.green.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
    context.translateBy(x: 0, y: 80)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    canvas.draw(CGRect(x: 0, y: -80, width: 300, height: 280))
    NSGraphicsContext.restoreGraphicsState()
    let rendered = try #require(context.makeImage())
    #expect(ColorSampling.hex(image: rendered, point: CGPoint(x: 150, y: 20)) == "#00FF00")
    #expect(ColorSampling.hex(image: rendered, point: CGPoint(x: 150, y: 120)) == "#FF0000")

    let controller = AnnotationWindowController(image: try image(.red, width: 600, height: 400), onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    let contentView = try #require(window.contentView)
    contentView.layoutSubtreeIfNeeded()
    func findCanvas(_ root: NSView) -> AnnotationCanvas? {
      if let found = root as? AnnotationCanvas { return found }
      for child in root.subviews {
        if let found = findCanvas(child) { return found }
      }
      return nil
    }
    let hostedCanvas = try #require(findCanvas(contentView))
    #expect(hostedCanvas.clipsToBounds)
    let canvasInContent = contentView.convert(hostedCanvas.bounds, from: hostedCanvas)
    let toolbarHeight = contentView.isFlipped ? canvasInContent.minY : (contentView.bounds.height - canvasInContent.maxY)
    #expect(toolbarHeight >= 48)
  }

  @Test func selectToolCanSelectResizeRotateAndDeleteImageWithoutDirectMovement() throws {
    let session = AnnotationSession(image: try image(width: 300, height: 300))
    try session.append(image(.blue, width: 100, height: 80), at: CGPoint(x: 100, y: 100))
    #expect(session.imageLayers.count == 2)
    let layerID = session.imageLayers[1].id
    session.select(nil)
    session.tool = .select

    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    // 1. Click on the image with select tool: selects image and reveals 8 resize nodes and rotation handles
    let insidePoint = CGPoint(x: 150, y: 140)
    canvas.mouseDown(with: try mouse(.leftMouseDown, insidePoint, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, insidePoint, canvas: canvas, window: window))
    #expect(session.selectedImageIDs == [layerID])
    #expect(canvas.shapeNodeCursorRects.count == 8)
    #expect(canvas.rotationCursor(at: canvas.viewPoint(CGPoint(x: 90, y: 90))) == AnnotationCanvas.cornerRotationCursor)

    // 2. Dragging image body directly without space does NOT move the image and selects a region
    let initialFrame = session.imageLayers[1].frame
    let dragDest = CGPoint(x: 200, y: 180)
    canvas.mouseDown(with: try mouse(.leftMouseDown, insidePoint, canvas: canvas, window: window))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, dragDest, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, dragDest, canvas: canvas, window: window))
    #expect(session.imageLayers[1].frame == initialFrame)
    #expect(session.selectionRegion != nil && session.selectedImageIDs.isEmpty)

    // Re-select the image layer with a click before handle resize / rotate / delete checks
    canvas.cancelOperation(nil)
    canvas.mouseDown(with: try mouse(.leftMouseDown, insidePoint, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, insidePoint, canvas: canvas, window: window))
    #expect(session.selectedImageIDs == [layerID] && session.selectionRegion == nil)

    // 3. Resizing via handle scales the image frame
    let handlePt = session.selectionHandlePosition(.bottomRight, in: initialFrame)
    let handleViewPt = canvas.viewPoint(handlePt)
    canvas.mouseDown(with: try mouse(.leftMouseDown, handleViewPt, canvas: canvas, window: window))
    let resizeDest = canvas.viewPoint(CGPoint(x: handlePt.x + 50, y: handlePt.y + 40))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, resizeDest, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, resizeDest, canvas: canvas, window: window))
    let resizedFrame = session.imageLayers[1].frame
    #expect(resizedFrame.width > initialFrame.width && resizedFrame.height > initialFrame.height)
    session.undoManager.undo()
    #expect(abs(session.imageLayers[1].frame.width - initialFrame.width) < 0.001)

    // 4. Rotating via corner rotates the image
    let cornerPt = canvas.viewPoint(CGPoint(x: initialFrame.minX - 10, y: initialFrame.minY - 10))
    canvas.mouseDown(with: try mouse(.leftMouseDown, cornerPt, canvas: canvas, window: window))
    let rotateDest = canvas.viewPoint(CGPoint(x: initialFrame.minX - 30, y: initialFrame.midY))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, rotateDest, canvas: canvas, window: window))
    canvas.mouseUp(with: try mouse(.leftMouseUp, rotateDest, canvas: canvas, window: window))
    #expect(session.imageLayers[1].rotation != 0)
    session.undoManager.undo()
    #expect(session.imageLayers[1].rotation == 0)

    // 5. Delete key removes the image
    let deleteEvent = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
      isARepeat: false, keyCode: 51))
    canvas.keyDown(with: deleteEvent)
    #expect(session.imageLayers.count == 1)
    #expect(session.selectedImageIDs.isEmpty)
    session.undoManager.undo()
    #expect(session.imageLayers.count == 2)
  }
}

}

import XCTest

@MainActor final class ShapeInteractionXCTests: XCTestCase {
  func testSpotlightBlankClickRevealsResizeNodesOnLatestDrawing() throws {
    let tests = NativeApplicationTests.CanvasInteractionTests()
    try tests.spotlightBlankClickRevealsResizeNodesOnLatestDrawing(.rectangle)
    try tests.spotlightBlankClickRevealsResizeNodesOnLatestDrawing(.circle)
  }

  func testShapeInteraction() throws {
    let tests = NativeApplicationTests.CanvasInteractionTests()
    try tests.clickingBlankAreaAfterDrawingShapeSelectsItAndShowsNodes(.rectangle)
    try tests.clickingBlankAreaAfterDrawingShapeSelectsItAndShowsNodes(.circle)
    try tests.clickingBlankAreaAfterDrawingShapeSelectsItAndShowsNodes(.arrow)
    try tests.clickingBlankAreaAfterDrawingShapeSelectsItAndShowsNodes(.freeDraw)
    try tests.trackpadClickBlankAreaAfterDrawingShapeSelectsIt(.rectangle)
    try tests.trackpadClickBlankAreaAfterDrawingShapeSelectsIt(.circle)
    try tests.trackpadClickBlankAreaAfterDrawingShapeSelectsIt(.arrow)
    try tests.trackpadClickBlankAreaAfterDrawingShapeSelectsIt(.freeDraw)
    try tests.freshlyDrawnStrokeCanBeMovedWithoutSwitchingTools(.rectangle)
    try tests.freshlyDrawnStrokeCanBeMovedWithoutSwitchingTools(.arrow)
    try tests.freshlyDrawnStrokeCanBeMovedWithoutSwitchingTools(.freeDraw)
  }

  func testRulerRepeatedInteraction() throws {
    let tests = NativeApplicationTests.CanvasInteractionTests()
    try tests.rulerAllowsRepeatedMeasurementsByDragAndClickWithoutCrashingNearEdges()
  }

  private func makeTestImage() throws -> CGImage {
    let c = try XCTUnwrap(CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.setFillColor(NSColor.red.cgColor); c.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
    return try XCTUnwrap(c.makeImage())
  }

  func testTextAnnotationPreservedOnCommitAndEscape() throws {
    let session = AnnotationSession(image: try makeTestImage())
    session.tool = .text
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    canvas.beginText(at: CGPoint(x: 50, y: 50))
    XCTAssertNotNil(canvas.textField)
    canvas.textField?.stringValue = "Test Annotation Text"

    let handled = session.cancelCurrentOperation?()
    XCTAssertEqual(handled, true)
    XCTAssertEqual(session.marks.count, 1)
    XCTAssertEqual(session.marks.first?.text, "Test Annotation Text")
    XCTAssertNil(session.selectedID)
    XCTAssertEqual(session.tool, .select)
    XCTAssertNil(canvas.textField)
  }

  func testTextAnnotationPreservedWhenFieldEditorIsDetached() throws {
    let session = AnnotationSession(image: try makeTestImage())
    session.tool = .text
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    canvas.beginText(at: CGPoint(x: 50, y: 50))
    let cell = canvas.textField?.cell as? AnnotationBubbleFieldCell
    cell?.editor.string = "Bubble Text Without Editor"

    canvas.commitText()
    XCTAssertEqual(session.marks.count, 1)
    XCTAssertEqual(session.marks.first?.text, "Bubble Text Without Editor")
  }

  func testTextAnnotationPreservedDuringIMEComposition() throws {
    let session = AnnotationSession(image: try makeTestImage())
    session.tool = .text
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    canvas.beginText(at: CGPoint(x: 50, y: 50))
    let cell = canvas.textField?.cell as? AnnotationBubbleFieldCell
    cell?.editor.setMarkedText("拼音文字", selectedRange: NSRange(location: 0, length: 4), replacementRange: NSRange(location: 0, length: 0))

    canvas.commitText()
    XCTAssertEqual(session.marks.count, 1)
    XCTAssertEqual(session.marks.first?.text, "拼音文字")
  }
}
