import AppKit
import SwiftUI
import ImageIO
import SwiftData
import Testing
@testable import Firr

extension NativeApplicationTests {

@MainActor @Suite(.serialized) struct AnnotationTests {
  @Test func inlinePropertiesReserveSpaceAndDirectlyDisplay() {
    var custom = AnnotationToolbarConfiguration.default
    custom.setResident(false, for: AnnotationToolbarItem.tool(.arrow).configurationID)
    custom.move(AnnotationToolbarEntry.trailingSeparator.id, before: AnnotationToolbarItem.shape.configurationID)
    for configuration in [AnnotationToolbarConfiguration.default, custom] {
      for busy in [false, true] {
        for width in stride(from: CGFloat(516), through: 1800, by: 40) {
          let properties = AnnotationToolbarLayout.resolve(width: width, fullStatusWidth: 240,
            activeTool: .arrow, isRecognizing: busy, configuration: configuration, inlinePropertiesWidth: 144)
          #expect(properties.showsInlineProperties)
          let activeItem: AnnotationToolbarItem = .tool(.arrow)
          if configuration == .default {
            #expect(properties.visibleItems.contains(activeItem))
          } else {
            #expect(properties.overflowItems.contains(activeItem))
          }
          let statusWidth: CGFloat = (properties.usesCompactStatus ? 84 : 240) + (busy ? 56 : 0)
          let occupied = AnnotationToolbarLayout.requiredWidth(items: properties.visibleItems,
            configuration: configuration, statusWidth: statusWidth)
          #expect(occupied + (144 - AnnotationToolbarLayout.spacing) <= width)
        }
      }
    }
    let tiny = AnnotationToolbarLayout.resolve(width: 200, fullStatusWidth: 240,
      activeTool: .arrow, inlinePropertiesWidth: 144)
    #expect(!tiny.showsInlineProperties)

    for invalid in [CGFloat.zero, -1, .nan, .infinity] {
      #expect(!AnnotationToolbarLayout.resolve(width: 2000, fullStatusWidth: nil, activeTool: .arrow,
        inlinePropertiesWidth: invalid).showsInlineProperties)
    }
  }

  @Test func selectToolTogglesImageCornerStyleNonDestructivelyAndPersistsDefault() throws {
    let savedStyle = Preferences[.captureCornerStyle]
    defer { Preferences[.captureCornerStyle] = savedStyle }
    Preferences.reset(.captureCornerStyle)
    #expect(Preferences[.captureCornerStyle] == .rounded)

    let width = 120, height = 80
    let context = try #require(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let rawImage = try #require(context.makeImage())

    let styleDefaults = AnnotationToolStyleDefaults(persistent: true)
    let session = AnnotationSession(image: rawImage, initialCornerRadius: 16, styleDefaults: styleDefaults)
    #expect(session.tool == .select)
    #expect(session.imageCornerStyle == .rounded)
    #expect(!session.hasUnsavedChanges)

    let renderer = AnnotationRenderer()
    func alpha(in image: CGImage, x: Int, y: Int) throws -> UInt8 {
      let rep = NSBitmapImageRep(cgImage: image)
      let color = try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
      return UInt8((color.alphaComponent * 255).rounded())
    }

    let roundedRendered = try renderer.render(session: session)
    #expect(try alpha(in: roundedRendered, x: 0, y: 0) == 0)
    #expect(try alpha(in: roundedRendered, x: width - 1, y: 0) == 0)
    #expect(try alpha(in: roundedRendered, x: 0, y: height - 1) == 0)
    #expect(try alpha(in: roundedRendered, x: width - 1, y: height - 1) == 0)
    #expect(try alpha(in: roundedRendered, x: width / 2, y: height / 2) == 255)

    // Switching via single-click toggle restores original corner pixels and updates preference for next capture.
    session.toggleImageCornerStyle()
    #expect(session.imageCornerStyle == .square)
    #expect(Preferences[.captureCornerStyle] == .square)
    #expect(session.hasUnsavedChanges)

    let squareRendered = try renderer.render(session: session)
    #expect(try alpha(in: squareRendered, x: 0, y: 0) == 255)
    #expect(try alpha(in: squareRendered, x: width - 1, y: height - 1) == 255)

    // Clicking again toggles back to rounded corners.
    session.toggleImageCornerStyle()
    #expect(session.imageCornerStyle == .rounded)
    #expect(Preferences[.captureCornerStyle] == .rounded)
    session.toggleImageCornerStyle()
    #expect(session.imageCornerStyle == .square)

    // Undo restores rounded corners in the current canvas.
    session.undoManager.undo()
    #expect(session.imageCornerStyle == .rounded)
    let undoneRendered = try renderer.render(session: session)
    #expect(try alpha(in: undoneRendered, x: 0, y: 0) == 0)

    // Archive round-trip preserves non-destructive corner radius.
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.imageCornerStyle == .rounded)
    reopened.setImageCornerStyle(.square)
    let reopenedSquare = try renderer.render(session: reopened)
    #expect(try alpha(in: reopenedSquare, x: 0, y: 0) == 255)
  }

  @Test func selectingToolDirectlyExposesConfigurableProperties() throws {
    let session = AnnotationSession(image: try fixture())

    // 1. Arrow tool
    session.tool = .arrow
    let arrowProfile = AnnotationInlinePropertyProfile.resolve(tool: .arrow, selectedMarks: [])
    #expect(arrowProfile.controls == [.arrowStyle, .color, .width])

    let arrowLayout = AnnotationToolbarLayout.resolve(width: 800, fullStatusWidth: 240, activeTool: .arrow,
      inlinePropertiesWidth: arrowProfile.estimatedWidth)
    #expect(arrowLayout.showsInlineProperties)
    #expect(arrowLayout.visibleItems.contains(.tool(.arrow)))

    let customBlue = AnnotationColor(red: 0.05, green: 0.4, blue: 0.95)
    session.setStrokeWidth(16, for: .arrow)
    session.setColor(customBlue, for: .arrow)
    session.setArrowStyle(.tapered)
    #expect(session.strokeWidth(for: .arrow) == 16)
    #expect(session.color(for: .arrow) == customBlue)
    #expect(session.arrowStyle == .tapered)

    // 2. Rectangle tool
    session.tool = .rectangle
    let rectProfile = AnnotationInlinePropertyProfile.resolve(tool: .rectangle, selectedMarks: [])
    #expect(rectProfile.controls == [.shape, .color, .fillColor, .width])

    let rectLayout = AnnotationToolbarLayout.resolve(width: 800, fullStatusWidth: 240, activeTool: .rectangle,
      inlinePropertiesWidth: rectProfile.estimatedWidth)
    #expect(rectLayout.showsInlineProperties)
    #expect(rectLayout.visibleItems.contains(.shape))

    let customGreen = AnnotationColor(red: 0.15, green: 0.7, blue: 0.25)
    let customYellow = AnnotationColor(red: 1, green: 0.85, blue: 0)
    session.setStrokeWidth(8, for: .rectangle)
    session.setColor(customGreen, for: .rectangle)
    session.setShapeFill(customYellow, for: .rectangle)
    #expect(session.strokeWidth(for: .rectangle) == 8)
    #expect(session.color(for: .rectangle) == customGreen)
    #expect(session.preferredShapeFill(for: .rectangle) == customYellow)

    // 3. Eyedropper tool (no properties)
    session.tool = .eyedropper
    let eyedropperProfile = AnnotationInlinePropertyProfile.resolve(tool: .eyedropper, selectedMarks: [])
    #expect(eyedropperProfile.controls.isEmpty)
    let eyedropperLayout = AnnotationToolbarLayout.resolve(width: 800, fullStatusWidth: 240, activeTool: .eyedropper,
      inlinePropertiesWidth: nil)
    #expect(!eyedropperLayout.showsInlineProperties)
  }

  @Test func inlinePropertyProfilesFollowToolAndSelectedObjectCapabilities() {
    typealias Profile = AnnotationInlinePropertyProfile
    #expect(Profile.resolve(tool: .arrow, selectedMarks: []).controls == [.arrowStyle, .color, .width])
    #expect(Profile.resolve(tool: .arrow, selectedMarks: []).estimatedWidth == 216)
    #expect(Profile.resolve(tool: .text, selectedMarks: []).controls == [.color, .fontSize])
    #expect(Profile.resolve(tool: .text, selectedMarks: []).estimatedWidth == 164)
    #expect(Profile.resolve(tool: .step, selectedMarks: []).controls == [.color, .stepSize])
    #expect(Profile.resolve(tool: .step, selectedMarks: []).estimatedWidth == 144)
    #expect(Profile.resolve(tool: .rectangle, selectedMarks: []).controls == [.shape, .color, .fillColor, .width])
    #expect(Profile.resolve(tool: .rectangle, selectedMarks: []).estimatedWidth == 256)
    #expect(Profile.resolve(tool: .circle, selectedMarks: []).controls == [.shape, .color, .fillColor, .width])
    #expect(Profile.resolve(tool: .circle, selectedMarks: []).estimatedWidth == 256)
    let spotlightControls: [Profile.Control] = [.spotlightShape, .spotlightMagnifier, .spotlightMagnification, .color, .width]
    #expect(Profile.resolve(tool: .spotlight, selectedMarks: []).controls == spotlightControls)
    #expect(Profile.resolve(tool: .spotlight, selectedMarks: []).estimatedWidth == 368)
    let spotlight = AnnotationMark(tool: .spotlight, points: [.zero, CGPoint(x: 80, y: 60)])
    #expect(Profile.resolve(tool: .select, selectedMarks: [spotlight]).controls == spotlightControls)
    #expect(Profile.resolve(tool: .select, selectedMarks: []).controls == [.imageCornerStyle])
    #expect(Profile.resolve(tool: .select, selectedMarks: []).estimatedWidth == 32)
    for tool in [AnnotationTool.ocr, .eyedropper, .crop, .ruler] {
      #expect(Profile.resolve(tool: tool, selectedMarks: []).controls.isEmpty)
      #expect(Profile.resolve(tool: tool, selectedMarks: []).estimatedWidth == 0)
    }
    for tool in [AnnotationTool.blur, .pixelate] {
      #expect(Profile.resolve(tool: tool, selectedMarks: []).controls == [.effectIntensity])
    }
    var shape = AnnotationMark(tool: .rectangle, points: [.zero, CGPoint(x: 80, y: 60)])
    #expect(Profile.resolve(tool: .select, selectedMarks: [shape]).controls == [.color, .fillColor, .width])
    #expect(Profile.resolve(tool: .select, selectedMarks: [shape], showsMagnifier: true).controls == [.magnifier, .color, .fillColor, .width])
    #expect(Profile.resolve(tool: .select, selectedMarks: [shape, shape]).controls == [.color, .fillColor, .width])
    let arrow = AnnotationMark(tool: .arrow, points: shape.points)
    #expect(Profile.resolve(tool: .select, selectedMarks: [arrow]).controls == [.arrowStyle, .color, .width])
    #expect(Profile.resolve(tool: .select, selectedMarks: [arrow, shape]).controls == [.color, .fillColor, .width])
    shape.magnification = 2
    #expect(Profile.resolve(tool: .select, selectedMarks: [shape]).controls == [.color, .width])
    #expect(Profile.resolve(tool: .select, selectedMarks: [shape], showsMagnifier: true).controls == [.magnifier, .magnification, .color, .width])
    #expect(Profile.resolve(tool: .select, selectedMarks: [shape, shape]).controls == [.color, .width])
    shape.solidRedaction = true
    #expect(Profile.resolve(tool: .select, selectedMarks: [shape]).controls == [.color, .width])
    let erase = AnnotationMark(tool: .erase, points: [.zero, CGPoint(x: 80, y: 60)])
    #expect(Profile.resolve(tool: .select, selectedMarks: [erase]).controls == [.effectIntensity])
  }

  @Test func inlineNativeSliderPreservesFractionalKeyboardAndAccessibilitySteps() throws {
    var value: CGFloat = 2
    let sliderView = AnnotationWedgeSlider(value: Binding(get: { value }, set: { value = $0 }),
      range: 1.5...4, step: 0.1, label: "Magnification", valueDescription: "2.0×", identifier: "test.magnification")
    let host = NSHostingView(rootView: sliderView.frame(width: 104, height: 32))
    host.setFrameSize(CGSize(width: 104, height: 32)); host.layoutSubtreeIfNeeded()
    func findSlider(_ view: NSView) -> AnnotationWedgeSliderView? {
      (view as? AnnotationWedgeSliderView) ?? view.subviews.lazy.compactMap(findSlider).first
    }
    let slider = try #require(findSlider(host))
    let knob = try #require(slider.cell as? AnnotationWedgeSliderCell).knobRect(flipped: false)
    #expect(knob.width == 20 && knob.height == 20)
    #expect(slider.accessibilityPerformIncrement())
    #expect(abs(value - 2.1) < 0.001)
    let left = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, characters: "\u{f702}", charactersIgnoringModifiers: "\u{f702}",
      isARepeat: false, keyCode: 123))
    slider.keyDown(with: left)
    #expect(abs(value - 2) < 0.001)
    slider.doubleValue = 1.5
    #expect(slider.accessibilityPerformDecrement())
    #expect(value == 1.5)
    slider.doubleValue = 4
    #expect(slider.accessibilityPerformIncrement())
    #expect(value == 4)
    slider.isEnabled = false
    #expect(!slider.accessibilityPerformIncrement() && value == 4)
  }

  @Test func focusedInlineSliderConsumesArrowsBeforeCanvasNudging() throws {
    let session = AnnotationSession(image: try fixture())
    let mark = AnnotationMark(tool: .arrow, points: [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 60)])
    session.add(mark); session.select(mark.id); session.tool = .select
    let controller = AnnotationWindowController(session: session, onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    let slider = AnnotationWedgeSliderView(frame: CGRect(x: 0, y: 0, width: 104, height: 32))
    slider.minValue = 1; slider.maxValue = 40; slider.doubleValue = 3
    window.contentViewController = nil; window.contentView = slider
    #expect(window.makeFirstResponder(slider))
    let right = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{f703}", charactersIgnoringModifiers: "\u{f703}",
      isARepeat: false, keyCode: 124))
    window.sendEvent(right)
    #expect(slider.doubleValue == 4 && session.marks.first?.points == mark.points)
  }

  @Test(arguments: [false, true])
  func inlinePropertiesRenderAndSynchronizeWithoutWritingStyles(_ dark: Bool) async throws {
    let session = AnnotationSession(image: try fixture())
    var commands = 0
    let editor = AnnotationEditorView(session: session, renderer: AnnotationRenderer(), copy: { commands += 1 },
      save: { commands += 1 }, copyText: { commands += 1 }, close: { commands += 1 })
    let host = NSHostingView(rootView: editor.environment(\.colorScheme, dark ? .dark : .light))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    host.setFrameSize(CGSize(width: 1600, height: 400))
    let document = session.document
    for tool in AnnotationTool.availableTools {
      session.tool = tool
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(30))
      let expectedWidth = session.defaultStrokeWidth(for: tool)
      #expect(session.document == document && session.color == .red && session.strokeWidth == expectedWidth && commands == 0)
    }
    // Equal-width profiles must be remeasured too when the tool changes.
    session.tool = .freeDraw
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(60))
    session.tool = .arrow
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(60))
    func sliders(_ view: NSView) -> [AnnotationWedgeSliderView] {
      (view as? AnnotationWedgeSliderView).map { [$0] } ?? view.subviews.flatMap(sliders)
    }
    let width = try #require(sliders(host).first { $0.accessibilityIdentifier() == "annotation.inline.width" })
    #expect(width.isEnabled)
    width.doubleValue = 12
    width.sendAction(width.action, to: width.target)
    #expect(session.strokeWidth == 12 && session.document == document)
    session.setStrokeWidth(7)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(30))
    #expect(width.doubleValue == 7)
    for size: CGFloat in [480, 720, 1600] {
      host.setFrameSize(CGSize(width: size, height: 400)); host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(30))
      #expect(width.isEnabled == (size >= 720))
    }
  }

  @Test func legacyTextEffectBoxesAreDetectedAgainBeforeSwitchingEffects() async throws {
    let session = AnnotationSession(image: try fixture())
    let region = CGRect(x: 20, y: 20, width: 160, height: 110)
    var old = AnnotationMark(tool: .blur, points: [region.origin, CGPoint(x: region.maxX, y: region.maxY)], intensity: 10)
    old.textEffectRects = [CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1)]
    session.add(old); session.selectionRegion = region
    var detections = 0
    session.startTextEffect(.erase, intensity: 10) { _ in
      detections += 1
      return [CGRect(x: 10, y: 10, width: 120, height: 50)]
    }
    for _ in 0..<50 {
      if session.marks.first?.textEffectDetectionRevision == AnnotationMark.currentTextEffectDetectionRevision { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(detections == 1 && session.marks.count == 1 && session.marks.first?.id == old.id)
    #expect(session.marks.first?.tool == .erase && session.marks.first?.textEffectRects != old.textEffectRects)
    #expect(session.marks.first?.textEffectDetectionRevision == AnnotationMark.currentTextEffectDetectionRevision)
    session.startTextEffect(.blur, intensity: 10) { _ in
      Issue.record("Current multilingual masks should be reused"); return []
    }
    #expect(session.marks.first?.tool == .blur && detections == 1)
    let restored = try AnnotationSession(archive: session.archive())
    #expect(restored.document == session.document)
  }
  @Test func annotationPinUpdatesAllOpenWindowsAndStopsObservingAfterClose() async throws {
    let previous = Preferences[.annotationAlwaysOnTop]
    defer { Preferences[.annotationAlwaysOnTop] = previous }
    Preferences[.annotationAlwaysOnTop] = false
    var first: AnnotationWindowController? = AnnotationWindowController(image: try fixture(), onClose: {})
    let second = AnnotationWindowController(image: try fixture(), onClose: {})
    defer { first?.window?.close(); second.window?.close() }
    let a = try #require(first?.window), b = try #require(second.window)
    let behavior = a.collectionBehavior
    for pinned in [false, true] {
      Preferences[.annotationAlwaysOnTop] = pinned
      for active in [false, true] {
        first?.updateWindowLevel(applicationIsActive: active)
        second.updateWindowLevel(applicationIsActive: active)
        #expect(a.level == (pinned || active ? .floating : .normal))
        #expect(b.level == a.level && a.collectionBehavior == behavior)
        #expect(!a.collectionBehavior.contains(.canJoinAllSpaces) && !a.hidesOnDeactivate)
      }
    }
    Preferences[.annotationAlwaysOnTop] = false
    first?.updateWindowLevel(applicationIsActive: false)
    second.updateWindowLevel(applicationIsActive: false)
    Preferences[.annotationAlwaysOnTop] = true
    for _ in 0..<50 {
      if a.level == .floating && b.level == .floating { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(a.level == .floating && b.level == .floating)
    a.close()
    let closedLevel = a.level
    Preferences[.annotationAlwaysOnTop] = false
    try await Task.sleep(for: .milliseconds(40))
    #expect(a.level == closedLevel && a.contentViewController == nil)
    weak var released = first
    first = nil
    #expect(released == nil)
  }
  @Test func effectToolsKeepSeparatePersistentDefaultsWithoutChangingOtherObjects() throws {
    let kinds = AnnotationEffectDefaults.Kind.allCases
    let old = kinds.map { Preferences[AnnotationEffectDefaults.key($0)] }
    defer { for (kind, value) in zip(kinds, old) { Preferences[AnnotationEffectDefaults.key(kind)] = value } }
    for kind in kinds { Preferences[AnnotationEffectDefaults.key(kind)] = 10 }
    let session = AnnotationSession(image: try fixture(), effectDefaults: AnnotationEffectDefaults(persistent: true))
    let tools: [(AnnotationTool, Bool, CGFloat)] = [(.blur, false, 7), (.erase, false, 12),
      (.blur, true, 18), (.erase, true, 25), (.pixelate, false, 33)]
    for (tool, textOnly, value) in tools {
      var mark = AnnotationMark(tool: tool, points: [CGPoint(x: 20, y: 20), CGPoint(x: 100, y: 100)], intensity: 10)
      if textOnly { mark.textEffectRects = [CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.4)] }
      session.add(mark); session.selectionRegion = mark.rect; session.tool = tool
      session.beginImageEffectAdjustment(); session.setImageEffectIntensity(value)
      #expect(session.marks.last?.resolvedEffectIntensity == 10)
      session.endImageEffectAdjustment()
      #expect(session.marks.last?.resolvedEffectIntensity == value)
    }
    let saved = session.document
    let fresh = AnnotationSession(image: try fixture(), effectDefaults: AnnotationEffectDefaults(persistent: true))
    for (tool, textOnly, value) in tools { #expect(fresh.preferredEffectIntensity(tool, textOnly: textOnly) == value) }
    fresh.selectRegion(CGRect(x: 20, y: 20, width: 100, height: 80))
    for tool in [AnnotationTool.blur, .pixelate, .erase, .blur] {
      fresh.activateTool(tool)
      #expect(fresh.imageEffectIntensity == fresh.preferredEffectIntensity(tool))
    }
    #expect(session.document == saved)
  }

  @Test func cancellingIntensityPreviewDoesNotOverwriteTheToolsDefault() throws {
    let defaults = AnnotationEffectDefaults(persistent: false)
    let session = AnnotationSession(image: try fixture(), effectDefaults: defaults)
    session.selectRegion(CGRect(x: 20, y: 20, width: 100, height: 80)); session.activateTool(.blur)
    session.setImageEffectIntensity(14)
    session.beginImageEffectAdjustment(); session.setImageEffectIntensity(30); session.cancelImageEffectAdjustment()
    #expect(session.imageEffectIntensity == 14 && defaults.value(.blur) == 14)
    session.activateTool(.pixelate)
    #expect(session.imageEffectIntensity == 10)
    session.activateTool(.blur)
    #expect(session.imageEffectIntensity == 14)
  }
  @Test(arguments: [false, true])
  func containedArrowSelectionRequiresEveryDisplayedNodeIncludingBoundaryNodes(_ rotated: Bool) throws {
    let session = AnnotationSession(image: try fixture())
    var mark = AnnotationMark(tool: .arrow,
      points: [CGPoint(x: 80, y: 100), CGPoint(x: 140, y: 40), CGPoint(x: 200, y: 100)], width: 12)
    mark.rotation = rotated ? 90 : 0
    session.add(mark)
    let before = session.document, index = session.timelineIndex
    // Both endpoints are inside; only the middle node is outside.
    let partial = rotated ? CGRect(x: 100, y: 0, width: 20, height: 150)
      : CGRect(x: 70, y: 80, width: 140, height: 40)
    session.selectRegion(partial)
    #expect(session.selectedIDs.contains(mark.id))
    session.selectRegion(partial, fullyContained: true)
    #expect(session.selectedIDs.isEmpty && session.selectedID == nil)
    let complete = rotated ? CGRect(x: 110, y: 10, width: 60, height: 120)
      : CGRect(x: 80, y: 40, width: 120, height: 60)
    session.selectRegion(complete, fullyContained: true)
    #expect(session.selectedIDs == [mark.id])
    #expect(session.selectionRegion == complete)
    #expect(session.document == before && session.timelineIndex == index)
  }

  @Test func containedSelectionRequiresWholeAnnotationsAndExcludesImages() throws {
    let session = AnnotationSession(image: try fixture())
    var rectangle = AnnotationMark(tool: .rectangle,
      points: [CGPoint(x: 30, y: 30), CGPoint(x: 90, y: 70)], width: 4)
    rectangle.rotation = 35
    session.add(rectangle)
    session.add(AnnotationMark(tool: .text, points: [CGPoint(x: 100, y: 40)], text: "Text"))
    session.add(AnnotationMark(tool: .erase, points: [CGPoint(x: 60, y: 100), CGPoint(x: 160, y: 120)], width: 12))
    for mark in session.marks {
      let bounds = mark.hitBounds
      let partial = CGRect(x: bounds.midX, y: bounds.midY, width: bounds.width, height: bounds.height)
      session.selectRegion(partial)
      #expect(session.selectedIDs.contains(mark.id))
      session.selectRegion(partial, fullyContained: true)
      #expect(!session.selectedIDs.contains(mark.id))
      session.selectRegion(bounds, fullyContained: true)
      #expect(session.selectedIDs.contains(mark.id))
    }
    try session.append(fixture())
    let layer = try #require(session.imageLayers.last)
    let partial = CGRect(x: layer.frame.midX, y: layer.frame.minY, width: layer.frame.width / 2, height: layer.frame.height)
    session.selectRegion(partial)
    #expect(session.selectedImageIDs.isEmpty)
    session.selectRegion(partial, fullyContained: true)
    #expect(session.selectedImageIDs.isEmpty)
    session.selectRegion(layer.displayBounds, fullyContained: true)
    #expect(session.selectedImageIDs.isEmpty)
    session.selectRegion(session.bounds, fullyContained: true)
    #expect(!session.selectedImageIDs.contains(session.primaryID))
  }

  @Test func selectionEraseArchivesRestoreAndEraseDoesNotActivateWithoutSelection() throws {
    let session = AnnotationSession(image: try fixture())
    session.add(AnnotationMark(tool: .erase, points: [CGPoint(x: 30, y: 30), CGPoint(x: 80, y: 80)], width: 12))
    #expect(try AnnotationSession(archive: session.archive()).marks[0].tool == .erase)
    session.select(nil)
    session.activateTool(.erase)
    #expect(session.tool == .select && session.selectionRegion == nil)
    session.selectRegion(CGRect(x: 20, y: 20, width: 60, height: 60))
    let before = session.document
    session.activateTool(.erase)
    #expect(session.document != before && session.selectionRegion == CGRect(x: 20, y: 20, width: 60, height: 60))
    #expect(session.selectedRegionEffect?.tool == .erase && session.tool == .erase)
    session.undoManager.undo(); #expect(session.document == before)
  }

  @Test func curvedArrowInterpolatesKnotsAndUsesTerminalTangent() throws {
    let points = [CGPoint(x: 40, y: 80), CGPoint(x: 90, y: 35), CGPoint(x: 150, y: 120), CGPoint(x: 200, y: 80)]
    let mark = AnnotationMark(tool: .arrow, points: points, color: AnnotationColor(red: 0, green: 0, blue: 0), width: 4)
    let geometry = mark.arrowGeometry
    #expect(geometry.segments.count == 3)
    for (i, segment) in geometry.segments.enumerated() {
      #expect(segment.start == points[i] && segment.end == points[i + 1])
      for point in segment.flattened(tolerance: 0.1) {
        #expect(mark.hitBounds.insetBy(dx: -0.001, dy: -0.001).contains(point))
      }
    }
    for (left, right) in zip(geometry.segments, geometry.segments.dropFirst()) {
      let a = CGPoint(x: left.end.x - left.control2.x, y: left.end.y - left.control2.y)
      let b = CGPoint(x: right.control1.x - right.start.x, y: right.control1.y - right.start.y)
      #expect((a.x * b.x + a.y * b.y) / (hypot(a.x, a.y) * hypot(b.x, b.y)) > 0.999999)
    }
    let last = try #require(geometry.segments.last)
    let angle = atan2(last.end.y - last.control2.y, last.end.x - last.control2.x)
    let wing = CGPoint(x: last.end.x - 8 * cos(angle - .pi / 6), y: last.end.y - 8 * sin(angle - .pi / 6))
    #expect(mark.containsArrow(wing, tolerance: 0))
    #expect(!mark.containsArrow(CGPoint(x: 65, y: 80), tolerance: 1))
    let image = try AnnotationRenderer().render(image: fixture(), document: AnnotationDocument(marks: [mark]))
    for point in points { #expect(ColorSampling.hex(image: image, point: point) == "#000000") }
    #expect(ColorSampling.hex(image: image, point: CGPoint(x: 65, y: 80)) == "#FFFFFF")
    let png = try AnnotationRenderer.pngData(for: image)
    #expect(png.range(of: Data("points".utf8)) == nil)
  }

  @Test(arguments: [false, true])
  func arrowCoincidentNodesRemainFiniteAndKeepOriginalInsertionIndices(_ allCoincident: Bool) throws {
    let a = CGPoint(x: 40, y: 40), b = CGPoint(x: 100, y: 100)
    let points = allCoincident ? [a, a, a] : [a, a, b, b, CGPoint(x: 180, y: 40)]
    let geometry = ArrowGeometry(points: points, width: 4)
    #expect(geometry.segments.count == (allCoincident ? 0 : 2))
    for segment in geometry.segments {
      for point in [segment.start, segment.control1, segment.control2, segment.end] { #expect(point.x.isFinite && point.y.isFinite) }
    }
    if !allCoincident {
      let location = try #require(geometry.nearestLocation(to: CGPoint(x: 60, y: 60), tolerance: 0.1))
      #expect(location.insertionIndex == 2)
    }
  }

  @Test func arrowNodeEditingClampsCancelsNoopsAndPreservesRotatedAppearance() throws {
    let session = AnnotationSession(image: try fixture())
    var mark = AnnotationMark(tool: .arrow, points: [CGPoint(x: 50, y: 65), CGPoint(x: 110, y: 45), CGPoint(x: 180, y: 90)])
    mark.rotation = 25
    session.add(mark)
    let original = session.document, index = session.timelineIndex
    let displayed = session.marks[0].arrowEditingMark
    session.moveArrowNode(id: mark.id, index: 1, to: displayed.points[1])
    #expect(session.document == original && session.timelineIndex == index)
    let preview = session.arrowNodeDocument(id: mark.id, index: 1, to: CGPoint(x: -20, y: 200))
    #expect(session.document == original)
    #expect(preview.marks[0].points[0] == displayed.points[0] && preview.marks[0].points[2] == displayed.points[2])
    #expect(preview.marks[0].points[1] == CGPoint(x: 0, y: 160) && preview.marks[0].rotation == 0)
    session.moveArrowNode(id: mark.id, index: 1, to: CGPoint(x: 110, y: 100))
    #expect(session.timelineIndex == index + 1)
    session.undoManager.undo()
    #expect(session.document == original)
    session.deleteArrowNode(id: mark.id, index: 0); session.deleteArrowNode(id: mark.id, index: 2)
    #expect(session.document == original)
    session.deleteArrowNode(id: mark.id, index: 1)
    #expect(session.marks[0].points == [displayed.points[0], displayed.points[2]])
  }

  @Test func curvedArrowSurvivesTransformsImageMovementClipboardAndArchives() throws {
    let session = AnnotationSession(image: try fixture())
    let points = [CGPoint(x: 40, y: 70), CGPoint(x: 85, y: 45), CGPoint(x: 130, y: 100), CGPoint(x: 185, y: 70)]
    let mark = AnnotationMark(tool: .arrow, points: points, width: 3)
    session.add(mark)
    session.moveSelection(by: CGSize(width: 5, height: 5))
    #expect(session.marks[0].points == points.map { CGPoint(x: $0.x + 5, y: $0.y + 5) })
    let moved = session.marks[0].points
    session.transformSelection(rotation: 30)
    #expect(session.marks[0].points.count == moved.count)
    for i in 0..<moved.count - 1 {
      let a = moved[i], b = moved[i + 1], c = session.marks[0].points[i], d = session.marks[0].points[i + 1]
      #expect(abs(hypot(a.x - b.x, a.y - b.y) - hypot(c.x - d.x, c.y - d.y)) < 0.000001)
    }
    let beforeScale = session.marks[0]
    session.transformSelection(scale: 0.8)
    #expect(session.marks[0].width == beforeScale.width * 0.8 && session.marks[0].points.count == points.count)
    let renderer = AnnotationRenderer(), archive = try session.archive()
    let clipboard = CanvasArchive(primaryID: archive.primaryID, resources: archive.resources,
      timeline: [renderer.selectionDocument(session: session, objectsOnly: true)], index: 0)
    let pasted = AnnotationSession(image: try fixture())
    try pasted.pasteEditableObjects(from: clipboard)
    #expect(pasted.marks[0].points.count == points.count && pasted.marks[0].id != mark.id)
    let restored = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self, from: PropertyListEncoder().encode(session.archive())))
    #expect(restored.document == session.document)
    session.selectedIDs = []; session.selectedID = nil; session.selectedImageIDs = [session.primaryID]
    let beforeImageMove = session.marks[0].points
    session.moveSelection(by: CGSize(width: 10, height: 10))
    #expect(session.marks[0].points == beforeImageMove.map { CGPoint(x: $0.x + 10, y: $0.y + 10) })
    let legacy = AnnotationMark(tool: .arrow, points: [CGPoint(x: 40, y: 80), CGPoint(x: 180, y: 80)])
    let decoded = try PropertyListDecoder().decode(AnnotationMark.self, from: PropertyListEncoder().encode(legacy))
    #expect(decoded.points == legacy.points && decoded.arrowGeometry.segments.count == 1)
  }

  @Test(arguments: [false, true])
  func rulerEditingHidesCaptionWithoutHidingLineInBothRenderingPaths(_ layered: Bool) throws {
    let session = AnnotationSession(image: try fixture())
    var mark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 120, y: 20), CGPoint(x: 120, y: 140)])
    mark.imageID = layered ? session.primaryID : nil
    session.add(mark)
    let context = try #require(CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: 160); context.scaleBy(x: 1, y: -1)
    let renderer = AnnotationRenderer()
    try renderer.drawOutput(image: session.image, document: session.document, in: context,
      images: layered ? session.sourceImages : nil, hiddenMeasurementLabelID: mark.id)
    let editing = try #require(context.makeImage())
    #expect(ColorSampling.hex(image: editing, point: CGPoint(x: 120, y: 80)) == mark.color.hexString)
    #expect(ColorSampling.hex(image: editing, point: CGPoint(x: 127, y: 80)) == "#FFFFFF")
    let exported = try renderer.render(image: session.image, marks: [mark])
    #expect(ColorSampling.hex(image: exported, point: CGPoint(x: 127, y: 80)) == mark.color.hexString)
  }

  @Test func rulerUsesTwoPixelDefaultAndKeepsCompactFontIndependentOfStroke() throws {
    let session = AnnotationSession(image: try fixture(width: 1000, height: 1000))
    session.tool = .ruler
    #expect(session.strokeWidth == AnnotationScaleMetrics.baseRulerWidth)
    session.setStrokeWidth(7)
    session.tool = .arrow
    #expect(session.strokeWidth == AnnotationScaleMetrics.baseStrokeWidth)
    session.tool = .ruler
    #expect(session.strokeWidth == 7)
    for width in [CGFloat(2), 6, 16] {
      let mark = AnnotationMark(tool: .ruler, points: [.zero, CGPoint(x: 30, y: 40)], width: width)
      #expect(mark.measurementFont.pointSize == 12)
      #expect(NSFontManager.shared.weight(of: mark.measurementFont) == NSFontManager.shared.weight(of: NSFont.systemFont(ofSize: 12, weight: .regular)))
    }
    #expect(AnnotationMark(tool: .ruler, points: [.zero, .zero]).width == 2)
    #expect(AnnotationMark(tool: .arrow, points: [.zero, .zero]).width == 3)
  }

  @Test(arguments: [false, true], [false, true])
  func rulerCaptionFollowsLineAndRendersVerticalText(_ vertical: Bool, _ reversed: Bool) throws {
    let context = try #require(CGContext(data: nil, width: 240, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(NSColor.black.cgColor); context.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
    let source = try #require(context.makeImage())
    var points = vertical ? [CGPoint(x: 120, y: 40), CGPoint(x: 120, y: 200)] : [CGPoint(x: 40, y: 120), CGPoint(x: 200, y: 120)]
    if reversed { points.reverse() }
    var mark = AnnotationMark(tool: .ruler, points: points)
    mark.measurementOverride = 12.5; mark.measurementUnit = "cm"
    let output = try AnnotationRenderer().render(image: source, marks: [mark])
    let bounds = mark.measurementLabelRect.integral
    #expect(vertical ? bounds.height > bounds.width : bounds.width > bounds.height)
    let cropped = try #require(output.cropping(to: bounds)), bytes = try pixels(cropped)
    var xs: [Int] = [], ys: [Int] = []
    for y in 0..<cropped.height {
      for x in 0..<cropped.width {
        let i = (y * cropped.width + x) * 4
        if bytes[i] > 200 && bytes[i + 1] > 200 && bytes[i + 2] > 200 {
          xs.append(x); ys.append(y)
        }
      }
    }
    let inkWidth = try #require(xs.max()) - #require(xs.min())
    let inkHeight = try #require(ys.max()) - #require(ys.min())
    #expect(vertical ? inkHeight > inkWidth * 2 : inkWidth > inkHeight * 2)
    let env = ProcessInfo.processInfo.environment
    if let folder = env["FIRR_TEST_EVIDENCE_DIR"] ?? env["TEST_RUNNER_FIRR_TEST_EVIDENCE_DIR"] {
      let directory = URL(fileURLWithPath: folder, isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try AnnotationRenderer.pngData(for: output).write(to: directory.appendingPathComponent("ruler-\(vertical ? "vertical" : "horizontal")-\(reversed).png"))
    }
  }

  @Test(arguments: [CGPoint(x: 30, y: 40), CGPoint(x: 100, y: 0), CGPoint(x: 0, y: 80), CGPoint.zero])
  func rulerUsesEuclideanPixelDistanceAndPreciseHitTesting(_ end: CGPoint) {
    let mark = AnnotationMark(tool: .ruler, points: [.zero, end])
    #expect(mark.measuredDistance == hypot(Double(end.x), Double(end.y)))
    #expect(mark.measurementText == "\(AnnotationMark.formattedDistance(mark.measuredDistance)) px")
    #expect(mark.containsMeasurement(CGPoint(x: end.x / 2, y: end.y / 2), tolerance: 4))
    #expect(!mark.containsMeasurement(CGPoint(x: 200, y: 180), tolerance: 4))
    #expect(AnnotationMark.formattedDistance(100) == "100")
    #expect(AnnotationMark.formattedDistance(0) == "0")
    #expect(AnnotationMark.formattedDistance(12.346) == "12.35")
    #expect(AnnotationMark.formattedDistance(1.2) == "1.2")
  }

  @Test(arguments: [AnnotationColor(red: 1, green: 0, blue: 0), AnnotationColor(red: 0, green: 0, blue: 1), AnnotationColor(red: 0, green: 0, blue: 0)])
  func rulerCaptionRendersSameColorRoundedBackgroundAndWhiteText(_ color: AnnotationColor) throws {
    let mark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 45, y: 80), CGPoint(x: 195, y: 80)], color: color, width: 4)
    let output = try AnnotationRenderer().render(image: fixture(), marks: [mark])
    let label = mark.measurementLabelRect
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: label.minX + 2, y: label.midY)) == color.hexString)
    #expect(ColorSampling.hex(image: output, point: label.origin) == "#FFFFFF")
    let textPixels = try pixels(#require(output.cropping(to: label.insetBy(dx: 5, dy: 3).integral)))
    let whitePixels = stride(from: 0, to: textPixels.count, by: 4).filter { index in
      let channels = textPixels[index..<(index + 3)]
      let isWhite = channels.allSatisfy { $0 > 245 }
      return isWhite && textPixels[index + 3] == 255
    }.count
    #expect(whitePixels > 5)
  }

  @Test func rulerEditsValueAndUnitAtomicallyAndRestoresPixelsAfterGeometryChanges() throws {
    let session = AnnotationSession(image: try fixture())
    let mark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 60, y: 60), CGPoint(x: 90, y: 100)])
    session.add(mark)
    let original = session.document
    session.editMeasurement(id: mark.id, value: 12.5, unit: "cm")
    #expect(session.marks[0].measurementText == "12.5 cm" && session.marks[0].points == mark.points)
    let edited = session.document
    session.undoManager.undo()
    #expect(session.document == original)
    session.undoManager.redo()
    #expect(session.document == edited)
    let restored = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self,
      from: PropertyListEncoder().encode(session.archive())))
    #expect(restored.marks[0].measurementText == "12.5 cm")
    session.select(mark.id); session.duplicateSelection()
    #expect(session.marks.last?.measurementText == "12.5 cm")
    session.moveMeasurementEndpoint(id: mark.id, index: 1, to: CGPoint(x: 120, y: 140))
    #expect(session.marks[0].measurementText == "100 px" && session.marks[0].measurementUnit == nil)
    session.transformSelection(scale: 2)
    #expect(session.marks.last?.resolvedMeasurementUnit == "px" && session.marks.last?.measurementOverride == nil)
    let legacy = try PropertyListDecoder().decode(AnnotationMark.self, from: PropertyListEncoder().encode(mark))
    #expect(legacy.measurementUnit == nil && legacy.measurementText == "50 px")
  }

  @Test func rulerShortDistanceOffsetsLabelToPreventObscuringMeasurement() throws {
    // 1. Short distance ruler (20 px) in standard space: label must offset away from the line
    let shortMark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 50, y: 50), CGPoint(x: 70, y: 50)], width: 2)
    #expect(shortMark.measurementLength == 20)
    #expect(shortMark.measurementLabelYOffset != 0)
    let labelRect = shortMark.measurementLabelRect
    let lineSegmentRect = CGRect(x: 50, y: 50 - shortMark.width / 2, width: 20, height: shortMark.width)
    // The label capsule must not intersect the 20 px measurement line segment
    #expect(!labelRect.intersects(lineSegmentRect))
    // Clicking either the offset label or the line itself must be hit-tested successfully
    #expect(shortMark.containsMeasurementLabel(CGPoint(x: 60, y: labelRect.midY)))
    #expect(shortMark.containsMeasurement(CGPoint(x: 60, y: 50), tolerance: 4))
    // Editor rect must align with the offset label position
    #expect(abs(shortMark.measurementEditorRect.midY - labelRect.midY) < 0.001)

    // 2. Long distance ruler (200 px): label remains centered on the line
    let longMark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 50, y: 50), CGPoint(x: 250, y: 50)], width: 2)
    #expect(longMark.measurementLength == 200)
    #expect(longMark.measurementLabelYOffset == 0)
    #expect(abs(longMark.measurementLabelRect.midY - 50) < 0.001)

    // 3. Ruler drawn near the very top of the canvas (y = 2): negative offset would clip out of bounds,
    // so it must flip offset downwards into the canvas
    let topMark = AnnotationMark(tool: .ruler, points: [CGPoint(x: 50, y: 2), CGPoint(x: 70, y: 2)], width: 2)
    #expect(topMark.measurementLabelYOffset > 0)
    #expect(topMark.measurementLabelRect.minY >= 2)
  }

  @Test func rulerLabelParsingAcceptsCustomUnitsAndRejectsInvalidNumbers() {
    for (input, value, unit) in [("12.5 cm", 12.5, "cm"), ("0 mm", 0, "mm"), (".5 英寸", 0.5, "英寸"),
                                  (" 3 m/s ", 3, "m/s"), ("1.", 1, "px")] {
      let parsed = AnnotationMark.parsedMeasurement(input, defaultUnit: "px")
      #expect(parsed?.value == value && parsed?.unit == unit)
    }
    #expect(AnnotationMark.parsedMeasurement("20", defaultUnit: "cm")?.unit == "cm")
    for invalid in ["", "-1 cm", "NaN cm", "inf px", "12abc", "1,000,000 px", "1e999 cm", "12 cm\nmm", "12 " + String(repeating: "x", count: 33)] {
      #expect(AnnotationMark.parsedMeasurement(invalid, defaultUnit: "px") == nil)
    }
  }

  @Test func rulerOverrideIsLocalAndSurvivesMovesCopiesAndArchiveRestoration() throws {
    let session = AnnotationSession(image: try fixture())
    let first = AnnotationMark(tool: .ruler, points: [CGPoint(x: 15, y: 20), CGPoint(x: 75, y: 20)], width: 2)
    let second = AnnotationMark(tool: .ruler, points: [CGPoint(x: 15, y: 70), CGPoint(x: 75, y: 70)], width: 2)
    session.add(first); session.add(second)
    session.editMeasurement(id: first.id, value: 200)
    #expect(session.marks[0].points == first.points && session.marks[0].measurementText == "200 px")
    #expect(session.marks[1] == second || session.marks[1].measurementOverride == nil)
    session.select(first.id)
    session.moveSelection(by: CGSize(width: 5, height: 5))
    #expect(session.marks[0].measurementOverride == 200)
    session.transformSelection(rotation: 15)
    #expect(session.marks[0].measurementOverride == 200)
    session.duplicateSelection(by: CGSize(width: 5, height: 5))
    #expect(session.marks.last?.measurementOverride == 200)
    let archive = try session.archive()
    let data = try PropertyListEncoder().encode(archive)
    let restored = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self, from: data))
    #expect(restored.document == session.document)
    session.transformSelection(scale: 1.5)
    #expect(session.marks.last?.measurementOverride == nil && session.marks[0].measurementOverride == 200)
    let movedStart = session.marks[0].points[0]
    session.moveMeasurementEndpoint(id: first.id, index: 1, to: CGPoint(x: 85, y: 25))
    #expect(session.marks[0].points[0] == movedStart && session.marks[0].measurementOverride == nil)
    #expect(session.marks[1].measurementOverride == nil)
  }

  @Test func rulerClipboardPreservesOverrideAndPNGContainsOnlyRenderedPixels() throws {
    let source = AnnotationSession(image: try fixture())
    let ruler = AnnotationMark(tool: .ruler, points: [CGPoint(x: 15, y: 20), CGPoint(x: 105, y: 20)], color: AnnotationColor(red: 0, green: 0, blue: 0), width: 2)
    source.add(ruler); source.editMeasurement(id: ruler.id, value: 200, unit: "mm")
    let fullArchive = try source.archive()
    let archive = CanvasArchive(primaryID: fullArchive.primaryID, resources: fullArchive.resources,
      timeline: [AnnotationRenderer().selectionDocument(session: source)], index: 0)
    let pasted = AnnotationSession(image: try fixture())
    try pasted.pasteEditableObjects(from: archive)
    #expect(pasted.marks.count == 1 && pasted.marks[0].measurementOverride == 200)
    #expect(pasted.marks[0].measurementText == "200 mm")
    #expect(pasted.marks[0].id != ruler.id && pasted.marks[0].measuredDistance == 90)
    let renderer = AnnotationRenderer()
    let flat = try renderer.render(image: source.image, document: source.document, images: source.sourceImages)
    let png = try AnnotationRenderer.pngData(for: flat)
    let decoded = try AnnotationEditorCoordinator.decode(png)
    #expect(decoded.width == source.image.width && decoded.height == source.image.height)
    #expect(ColorSampling.hex(image: decoded, point: CGPoint(x: 20, y: 20)) == "#000000")
    #expect(png.range(of: Data("measurementOverride".utf8)) == nil)
  }

  @Test func rulerArchivesValidateGeometryAndOptionalOverride() throws {
    let session = AnnotationSession(image: try fixture())
    session.add(AnnotationMark(tool: .ruler, points: [.zero, CGPoint(x: 30, y: 40)]))
    let archive = try session.archive()
    var document = session.document
    for invalid in [Double.nan, .infinity, -1] {
      document.marks[0].measurementOverride = invalid
      let invalidArchive = CanvasArchive(primaryID: archive.primaryID, resources: archive.resources, timeline: [document], index: 0)
      #expect(throws: CanvasDocumentStore.Failure.self) { try invalidArchive.validated() }
    }
    for unit in ["", "cm\nmm", String(repeating: "x", count: 33)] {
      document.marks[0].measurementOverride = 12
      document.marks[0].measurementUnit = unit
      let invalidArchive = CanvasArchive(primaryID: archive.primaryID, resources: archive.resources, timeline: [document], index: 0)
      #expect(throws: CanvasDocumentStore.Failure.self) { try invalidArchive.validated() }
    }
    document.marks[0].measurementUnit = nil
    document.marks[0].measurementOverride = nil
    document.marks[0].points.removeLast()
    let invalidArchive = CanvasArchive(primaryID: archive.primaryID, resources: archive.resources, timeline: [document], index: 0)
    #expect(throws: CanvasDocumentStore.Failure.self) { try invalidArchive.validated() }
    let legacy = AnnotationMark(tool: .arrow, points: [.zero, CGPoint(x: 30, y: 40)])
    #expect(try PropertyListDecoder().decode(AnnotationMark.self, from: PropertyListEncoder().encode(legacy)).measurementOverride == nil)
    #expect(AnnotationTool.ruler.shortcut == "L" && AnnotationTool.ruler.tooltip == "\(NSLocalizedString("Ruler", comment: ""))(L)")
    let ordered = AnnotationToolbarLayout.orderedItems
    #expect(ordered.firstIndex(of: .tool(.crop)) == ordered.firstIndex(of: .tool(.ruler)).map { $0 + 1 })
    #expect(NSImage(systemSymbolName: AnnotationTool.ruler.symbol, accessibilityDescription: nil) != nil)
  }

  @Test func rulerSnapsToColorBlockEdgesAndCanvasBorders() throws {
    let width = 100, height = 100
    var raw = [UInt8](repeating: 255, count: width * height * 4)
    for y in 20..<60 {
      for x in 20..<60 {
        let idx = (y * width + x) * 4
        raw[idx] = 0; raw[idx + 1] = 0; raw[idx + 2] = 255; raw[idx + 3] = 255
      }
    }
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = try #require(CGContext(data: &raw, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    let image = try #require(ctx.makeImage())

    // 1. Direct ColorEdgeDetector verification
    let cornerSnap = ColorEdgeDetector.snapPoint(CGPoint(x: 18.5, y: 21.0), in: image, scale: 1)
    #expect(cornerSnap.point == CGPoint(x: 20, y: 20) && cornerSnap.snappedX && cornerSnap.snappedY)
    #expect(cornerSnap.guides.count == 2)

    let shiftSnap = ColorEdgeDetector.snapPoint(CGPoint(x: 58.5, y: 40.0), in: image, scale: 1, shiftConstrainedFrom: CGPoint(x: 20, y: 40))
    #expect(shiftSnap.point == CGPoint(x: 60, y: 40) && shiftSnap.snappedX && !shiftSnap.snappedY)

    let borderSnap = ColorEdgeDetector.snapPoint(CGPoint(x: 1.0, y: 50.0), in: image, scale: 1)
    #expect(borderSnap.point.x == 0 && borderSnap.snappedX)

    let interior = ColorEdgeDetector.snapPoint(CGPoint(x: 40.0, y: 40.0), in: image, scale: 1)
    #expect(interior.point == CGPoint(x: 40, y: 40) && !interior.snappedX && !interior.snappedY)

    // 2. Canvas interaction verification
    let session = AnnotationSession(image: image)
    session.tool = .ruler
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    func windowPoint(_ p: CGPoint) -> CGPoint {
      canvas.convert(canvas.viewPoint(p), to: nil)
    }

    // First click near top-left of the blue block (18.5, 21.0) -> snaps to (20, 20)
    let p1 = CGPoint(x: 18.5, y: 21.0)
    canvas.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: windowPoint(p1), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    canvas.mouseUp(with: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: windowPoint(p1), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    #expect(canvas.rulerPreview?.points[0] == CGPoint(x: 20, y: 20))

    // Move to near right edge (58.5, 20.0) with Shift -> snaps to (60, 20)
    let p2 = CGPoint(x: 58.5, y: 20.0)
    canvas.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: windowPoint(p2), modifierFlags: [.shift], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
    #expect(canvas.rulerPreview?.points[1] == CGPoint(x: 60, y: 20))
    #expect(canvas.rulerPreview?.measurementText == "40 px")
    #expect(!canvas.alignmentGuides.isEmpty)

    // Option bypass: Option held cancels snapping and returns raw point
    canvas.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: windowPoint(p2), modifierFlags: [.option], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
    #expect(canvas.rulerPreview?.points[1] == p2)
    #expect(canvas.alignmentGuides.isEmpty)

    // Dynamic flagsChanged without mouse movement: releasing Option immediately re-snaps
    canvas.flagsChanged(with: try #require(NSEvent.keyEvent(with: .flagsChanged, location: windowPoint(p2), modifierFlags: [.shift], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)))
    #expect(canvas.rulerPreview?.points[1] == CGPoint(x: 60, y: 20))
    #expect(!canvas.alignmentGuides.isEmpty)

    // Pressing Option immediately unsnaps via flagsChanged
    canvas.flagsChanged(with: try #require(NSEvent.keyEvent(with: .flagsChanged, location: windowPoint(p2), modifierFlags: [.option], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)))
    #expect(canvas.rulerPreview?.points[1] == p2)
    #expect(canvas.alignmentGuides.isEmpty)

    // Second click finishes ruler with snapping
    canvas.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: windowPoint(p2), modifierFlags: [.shift], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    canvas.mouseUp(with: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: windowPoint(p2), modifierFlags: [.shift], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    #expect(session.marks.count == 1)
    #expect(session.marks[0].points == [CGPoint(x: 20, y: 20), CGPoint(x: 60, y: 20)])
    #expect(session.marks[0].measurementText == "40 px")
    #expect(canvas.alignmentGuides.isEmpty)
  }

  @Test func rulerSnappingPerformanceBenchmark() throws {
    let width = 2880, height = 1800
    var raw = [UInt8](repeating: 245, count: width * height * 4)
    for cardY in stride(from: 100, to: 1600, by: 400) {
      for cardX in stride(from: 100, to: 2600, by: 600) {
        for y in cardY..<(cardY + 300) {
          for x in cardX..<(cardX + 500) {
            let idx = (y * width + x) * 4
            raw[idx] = 255; raw[idx + 1] = 255; raw[idx + 2] = 255; raw[idx + 3] = 255
          }
        }
        for y in (cardY + 220)..<(cardY + 270) {
          for x in (cardX + 300)..<(cardX + 460) {
            let idx = (y * width + x) * 4
            raw[idx] = 0; raw[idx + 1] = 122; raw[idx + 2] = 255; raw[idx + 3] = 255
          }
        }
      }
    }
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = try #require(CGContext(data: &raw, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    let image = try #require(ctx.makeImage())

    let scale: CGFloat = 1.0
    var queryPoints: [CGPoint] = []
    for i in 0..<500 {
      let cardX = 100 + (i % 4) * 600
      let cardY = 100 + ((i / 4) % 4) * 400
      let btnX = Double(cardX + 300)
      let btnY = Double(cardY + 220)
      let jitterX = Double(i % 5) - 2.0
      let jitterY = Double((i * 3) % 5) - 2.0
      queryPoints.append(CGPoint(x: btnX + jitterX, y: btnY + jitterY))
    }

    let clock = ContinuousClock()
    for _ in 0..<5 { _ = ColorEdgeDetector.snapPoint(queryPoints[0], in: image, scale: scale) }

    var times: [Double] = []
    for pt in queryPoints {
      let t0 = clock.now
      let res = ColorEdgeDetector.snapPoint(pt, in: image, scale: scale)
      let elapsed = clock.now - t0
      #expect(res.snappedX || res.snappedY)
      times.append(Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15)
    }
    times.sort()
    let p50 = times[times.count / 2]
    let p95 = times[Int(Double(times.count) * 0.95)]
    #expect(p95 < 2.0, "P95 latency should be well under 2ms (was \(p95)ms, P50 was \(p50)ms)")
  }

  @Test func rulerContinuousDragStressAndNoLeak() throws {
    let width = 400, height = 300
    var raw = [UInt8](repeating: 255, count: width * height * 4)
    for y in 50..<250 {
      for x in 50..<350 {
        let idx = (y * width + x) * 4
        raw[idx] = 200; raw[idx + 1] = 50; raw[idx + 2] = 50; raw[idx + 3] = 255
      }
    }
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = try #require(CGContext(data: &raw, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    let image = try #require(ctx.makeImage())

    let session = AnnotationSession(image: image)
    session.tool = .ruler
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }

    func winPt(_ p: CGPoint) -> CGPoint { canvas.convert(canvas.viewPoint(p), to: nil) }

    // Start ruler
    let start = CGPoint(x: 48, y: 150)
    canvas.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: winPt(start), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    canvas.mouseUp(with: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: winPt(start), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    #expect(canvas.rulerPreview?.points[0] == CGPoint(x: 50, y: 150))

    // Sweep 200 points back and forth
    for step in 0..<200 {
      let x = 40.0 + Double(step) * 1.5
      let y = 150.0 + sin(Double(step) * 0.1) * 20.0
      let p = CGPoint(x: x, y: y)
      let opt = step % 40 > 30
      let mods: NSEvent.ModifierFlags = opt ? [.option] : []
      canvas.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: winPt(p), modifierFlags: mods, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
      if opt {
        #expect(canvas.alignmentGuides.isEmpty)
      }
    }
    #expect(canvas.rulerPreview != nil)
    canvas.cancelOperation(nil)
    #expect(canvas.rulerPreview == nil && canvas.alignmentGuides.isEmpty)
  }

  @Test func spotlightChronologicalZOrderRenderingPerformance() throws {
    let width = 2880, height = 1800
    var raw = [UInt8](repeating: 240, count: width * height * 4)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = try #require(CGContext(data: &raw, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    let image = try #require(ctx.makeImage())

    var doc = AnnotationDocument()

    // Add 10 marks before spotlight
    for i in 0..<10 {
      let p = CGPoint(x: 100 + i * 100, y: 200 + i * 50)
      doc.marks.append(AnnotationMark(tool: .rectangle, points: [p, CGPoint(x: p.x + 80, y: p.y + 60)], color: AnnotationColor.red, width: 3))
    }
    // Add 2 spotlights
    var s1 = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 300, y: 300), CGPoint(x: 800, y: 800)])
    s1.spotlightShape = .rectangle
    var s2 = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 1200, y: 500), CGPoint(x: 1800, y: 1100)])
    s2.spotlightShape = .circle
    doc.marks.append(s1)
    doc.marks.append(s2)

    // Add 20 marks after spotlight (should render on top)
    for i in 0..<20 {
      let p = CGPoint(x: 200 + i * 80, y: 400 + i * 40)
      doc.marks.append(AnnotationMark(tool: .arrow, points: [p, CGPoint(x: p.x + 120, y: p.y + 80)], color: AnnotationColor(red: 0, green: 0.48, blue: 1), width: 4))
    }

    let renderer = AnnotationRenderer()
    let renderCtx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))

    let clock = ContinuousClock()
    for _ in 0..<3 { try renderer.drawOutput(image: image, document: doc, in: renderCtx, images: [:]) }

    var times: [Double] = []
    for _ in 0..<30 {
      let t0 = clock.now
      try renderer.drawOutput(image: image, document: doc, in: renderCtx, images: [:])
      let elapsed = clock.now - t0
      times.append(Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15)
    }
    times.sort()
    let p50 = times[times.count / 2]
    let p95 = times[Int(Double(times.count) * 0.95)]
    #expect(p95 < 80.0, "P95 render time should be under 80ms on 5K/Retina canvas in Debug builds (was \(p95)ms, P50 was \(p50)ms)")
  }

  @Test func bubbleUsesTextColorForOutlineAndSeventyPercentFill() throws {
    let context = try #require(CGContext(data: nil, width: 240, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    var mark = AnnotationMark(tool: .text, points: [CGPoint(x: 40, y: 50), CGPoint(x: 100, y: 130)],
      color: AnnotationColor(red: 1, green: 0, blue: 0), text: "Bubble", fontSize: 30)
    mark.textBubble = true
    AnnotationRenderer().drawTextBubble(mark, in: context)
    let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    let inside = (context.height - 1 - 60) * context.bytesPerRow + 60 * 4
    #expect(abs(Int(data[inside + 3]) - 179) <= 1, "RGBA: \(Array(UnsafeBufferPointer(start: data + inside, count: 4)))")
    #expect(data[inside] == data[inside + 3] && data[inside + 1] == 0 && data[inside + 2] == 0)
    #expect(data[0] == 0 && data[3] == 0)
    let bounds = mark.textBubblePath.boundingBoxOfPath
    #expect(bounds.contains(CGPoint(x: 100, y: 120))) // The rounded tip stops before the mathematical vertex.
    // Tail editing must not change the text's rotation pivot.
    let center = mark.rotationCenter
    mark.points[1] = CGPoint(x: 220, y: 150)
    #expect(mark.rotationCenter == center)
    mark.rotation = 90
    #expect(mark.editableTailTip != mark.points[1])
  }

  @Test(arguments: [CGFloat(14), CGFloat(30)])
  func bubbleRoundedOutlinePreservesBodyCornersAtFractionalCoordinates(_ size: CGFloat) {
    var mark = AnnotationMark(tool: .text, points: [CGPoint(x: 80.37, y: 60.13), CGPoint(x: 160, y: 230)], text: "文字气泡圆角", fontSize: size)
    mark.textBubble = true; mark.textWrapWidth = 400
    let rect = mark.textBubbleRect, path = mark.textBubblePath
    for x in [rect.minX + 1, rect.maxX - 1] {
      for y in [rect.minY + 1, rect.maxY - 1] { #expect(!path.contains(CGPoint(x: x, y: y))) }
    }
    #expect(path.contains(CGPoint(x: rect.midX, y: rect.midY)))
  }

  @Test func bubbleDragKeepsOneContinuousBodyAroundCorners() {
    var mark = AnnotationMark(tool: .text, points: [CGPoint(x: 100.35, y: 120.7), .zero], text: "备注", fontSize: 24)
    mark.textBubble = true
    let body = mark.textBubbleRect
    for distance in [0.01, 1, 10, 60, 180] as [CGFloat] {
      for degree in 0..<360 {
        let angle = CGFloat(degree) * .pi / 180
        let tip = CGPoint(x: body.midX + (body.width / 2 + distance) * cos(angle),
                          y: body.midY + (body.height / 2 + distance) * sin(angle))
        mark.points[1] = tip
        let path = mark.textBubblePath
        var contours = 0
        path.applyWithBlock { if $0.pointee.type == .moveToPoint { contours += 1 } }
        guard contours == 1, path.contains(CGPoint(x: body.midX, y: body.midY)),
              body.union(CGRect(origin: tip, size: .zero)).insetBy(dx: -1, dy: -1).contains(path.boundingBoxOfPath) else {
          Issue.record("Invalid outline for \(body), \(tip), \(path.boundingBoxOfPath), \(contours) contours")
          return
        }
      }
    }
  }

  @Test func bubbleTailConnectionIsWiderWhileKeepingItsAttachment() {
    var mark = AnnotationMark(tool: .text, points: [CGPoint(x: 60, y: 60), CGPoint(x: 180, y: 200)], text: "更宽的连接处", fontSize: 30)
    mark.textBubble = true; mark.textBubbleTailAnchor = TextBubbleTailAnchor(edge: .bottom, fraction: 0.5)
    let base = mark.textBubbleTailBase()
    mark.points[1] = CGPoint(x: base.x, y: base.y + 70)
    #expect(mark.textBubblePath.contains(CGPoint(x: base.x + 9, y: base.y + 2)))
    #expect(mark.textBubbleTailBase() == base)
    mark.points[1] = CGPoint(x: base.x, y: base.y + 200)
    #expect(mark.textBubblePath.boundingBoxOfPath.maxY > mark.points[1].y - 4)
  }

  @Test(arguments: [TextBubbleTailAnchor.Edge.top, .bottom, .left, .right], [CGFloat(-1), 1])
  func bubbleShallowTailKeepsVisibleWidthOnEveryEdge(_ edge: TextBubbleTailAnchor.Edge, _ sign: CGFloat) throws {
    var mark = AnnotationMark(tool: .text, points: [CGPoint(x: 100, y: 100), .zero], text: "你说呢", fontSize: 30)
    mark.textBubble = true; mark.textBubbleTailAnchor = TextBubbleTailAnchor(edge: edge, fraction: 0.5)
    let body = mark.textBubbleRect, base = mark.textBubbleTailBase()
    let vertical = edge == .left || edge == .right
    let outward: CGFloat = edge == .top || edge == .left ? -1 : 1
    let delta = vertical ? CGVector(dx: outward * 35, dy: sign * 700) : CGVector(dx: sign * 700, dy: outward * 35)
    mark.points[1] = CGPoint(x: base.x + delta.dx, y: base.y + delta.dy)
    let length = hypot(delta.dx, delta.dy), normal = CGVector(dx: -delta.dy / length, dy: delta.dx / length)
    let midpoint = CGPoint(x: base.x + delta.dx * 0.5, y: base.y + delta.dy * 0.5)
    let path = mark.textBubblePath
    for side: CGFloat in [-1, 1] {
      #expect(path.contains(CGPoint(x: midpoint.x + normal.dx * side * 4, y: midpoint.y + normal.dy * side * 4)))
    }
    #expect(mark.textBubbleTailBase() == base && mark.textBubbleRect == body)
    #expect(path.boundingBoxOfPath.insetBy(dx: -4, dy: -4).contains(mark.points[1]))
    let restored = try JSONDecoder().decode(AnnotationMark.self, from: JSONEncoder().encode(mark))
    #expect(restored.textBubblePath == path)
  }

  @Test func bubbleTailWidthChangesContinuouslyAndGrowsWithLength() throws {
    var mark = AnnotationMark(tool: .text, points: [CGPoint(x: 60, y: 40), .zero],
      color: AnnotationColor(red: 1, green: 0.2, blue: 0.3), text: "你说呢", fontSize: 30)
    mark.textBubble = true; mark.textBubbleTailAnchor = TextBubbleTailAnchor(edge: .bottom, fraction: 0.5)
    let base = mark.textBubbleTailBase()
    func midpointWidth(_ mark: AnnotationMark) -> CGFloat {
      let delta = CGVector(dx: mark.points[1].x - base.x, dy: mark.points[1].y - base.y)
      let length = hypot(delta.dx, delta.dy), path = mark.textBubblePath
      let middle = CGPoint(x: base.x + delta.dx / 2, y: base.y + delta.dy / 2)
      var lower: CGFloat = 0, upper: CGFloat = 40
      for _ in 0..<14 {
        let half = (lower + upper) / 2
        let point = CGPoint(x: middle.x - delta.dy / length * half, y: middle.y + delta.dx / length * half)
        if path.contains(point) { lower = half } else { upper = half }
      }
      return lower * 2
    }
    mark.points[1] = CGPoint(x: base.x, y: base.y + 12)
    let veryShortWidth = midpointWidth(mark)
    mark.points[1] = CGPoint(x: base.x, y: base.y + 60)
    let shortWidth = midpointWidth(mark)
    mark.points[1].y = base.y + 700
    let longWidth = midpointWidth(mark)
    #expect(veryShortWidth < shortWidth)
    #expect(longWidth > shortWidth * 1.15)
    var previous: CGFloat?
    for x in stride(from: CGFloat(500), through: 800, by: 1) {
      mark.points[1] = CGPoint(x: base.x + x, y: base.y + 35)
      let width = midpointWidth(mark)
      if let previous { #expect(abs(width - previous) < 0.1) }
      previous = width
    }
    previous = nil
    for y in stride(from: CGFloat(-35), through: 35, by: 0.5) {
      mark.points[1] = CGPoint(x: base.x + 700, y: base.y + y)
      let width = midpointWidth(mark)
      if let previous { #expect(abs(width - previous) < 0.1) }
      previous = width
    }
    let environment = ProcessInfo.processInfo.environment
    if let folder = environment["FIRR_TEST_EVIDENCE_DIR"] ?? environment["TEST_RUNNER_FIRR_TEST_EVIDENCE_DIR"] {
      let context = try #require(CGContext(data: nil, width: 1040, height: 520, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(x: 0, y: 0, width: 1040, height: 520))
      context.translateBy(x: 0, y: 520); context.scaleBy(x: 1, y: -1)
      for (index, delta) in [CGVector(dx: 800, dy: 180), CGVector(dx: 800, dy: 35), CGVector(dx: 80, dy: 100)].enumerated() {
        var sample = mark
        sample.points[0].y = 35 + CGFloat(index) * 155
        let root = sample.textBubbleTailBase()
        sample.points[1] = CGPoint(x: root.x + delta.dx, y: root.y + delta.dy)
        AnnotationRenderer().drawTextBubble(sample, in: context)
        AnnotationRenderer().drawBubbleText(sample, in: context)
      }
      let image = try #require(context.makeImage())
      let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("bubble-tail-width.png"))
    }
  }

  @Test func bubbleAutomaticAnchorFollowsTipPositionAndAdaptsRootWidthByLength() {
    var mark = AnnotationMark(tool: .text, points: [CGPoint(x: 100, y: 100), .zero], text: "自动连接点与宽度适配", fontSize: 24)
    mark.textBubble = true
    let rect = mark.textBubbleRect

    // Directly outside each edge.
    mark.points[1] = CGPoint(x: rect.minX + rect.width * 0.25, y: rect.maxY + 60)
    #expect(mark.resolvedTextBubbleTailAnchor.edge == .bottom)
    #expect(abs(mark.textBubbleTailBase().x - mark.points[1].x) < 1)

    mark.points[1] = CGPoint(x: rect.minX + rect.width * 0.75, y: rect.minY - 60)
    #expect(mark.resolvedTextBubbleTailAnchor.edge == .top)
    #expect(abs(mark.textBubbleTailBase().x - mark.points[1].x) < 1)

    mark.points[1] = CGPoint(x: rect.minX - 60, y: rect.midY)
    #expect(mark.resolvedTextBubbleTailAnchor.edge == .left)

    mark.points[1] = CGPoint(x: rect.maxX + 60, y: rect.midY)
    #expect(mark.resolvedTextBubbleTailAnchor.edge == .right)

    // Near corner: outward horizontal > outward vertical -> right edge (not shallow bottom edge).
    mark.points[1] = CGPoint(x: rect.maxX + 40, y: rect.maxY + 10)
    #expect(mark.resolvedTextBubbleTailAnchor.edge == .right)

    // Near corner: outward vertical > outward horizontal -> bottom edge.
    mark.points[1] = CGPoint(x: rect.maxX + 10, y: rect.maxY + 40)
    #expect(mark.resolvedTextBubbleTailAnchor.edge == .bottom)

    // Root half-width strictly grows with tail length.
    let shortHalf = mark.textBubbleTailHalfWidth(for: 12, in: rect)
    let mediumHalf = mark.textBubbleTailHalfWidth(for: 60, in: rect)
    let longHalf = mark.textBubbleTailHalfWidth(for: 300, in: rect)
    #expect(shortHalf > 0 && shortHalf < mediumHalf && mediumHalf < longHalf)
  }

  @Test func customToolbarSanitizesSavedOrderAndPreservesDefaultLayout() {
    let defaults = AnnotationToolbarConfiguration.default
    #expect(defaults.entries.prefix(3).compactMap(\.item) == [.action(.save), .action(.saveToPhotos), .action(.copy)])
    #expect(defaults.entries[3] == .leadingSeparator && defaults.entries.last == .trailingSeparator)
    #expect(defaults.residentItems == AnnotationToolbarLayout.orderedItems && !defaults.isCustomized)
    var malformed = defaults
    malformed.order = ["unknown", "tool.arrow", "tool.arrow", "separator.trailing"]
    malformed.hidden = ["unknown", "separator.leading", "tool.text"]
    let restored = malformed.normalized
    #expect(Set(restored.order) == Set(defaults.order) && restored.order.count == defaults.order.count)
    #expect(restored.order.dropFirst(3).first == "tool.arrow" && restored.hidden == ["tool.text"])
    #expect(restored.entries.last == .trailingSeparator)
    for width: CGFloat in [480, 720, 926, 1046, 1600] {
      let layout = AnnotationToolbarLayout.resolve(width: width, fullStatusWidth: 240, activeTool: .crop)
      #expect(layout.entries.compactMap(\.item) == layout.visibleItems)
      #expect(layout.entries.first?.item == .action(.save) && layout.hasStatusSeparator)
      #expect(AnnotationToolbarLayout.requiredWidth(items: layout.visibleItems, configuration: defaults, statusWidth: 84)
        == AnnotationToolbarLayout.requiredWidth(itemCount: layout.visibleItems.count, statusWidth: 84))
    }
  }

  @Test func toolbarActionsMigrateLegacyOrderAndSupportHidingAndReordering() {
    let actionIDs = AnnotationToolbarAction.allCases.map { AnnotationToolbarItem.action($0).configurationID }
    var legacy = AnnotationToolbarConfiguration.default
    legacy.order.removeAll { actionIDs.contains($0) }
    legacy.move("tool.capture", before: "tool.ocr")
    legacy.setResident(false, for: "tool.arrow")
    let migrated = legacy.normalized
    #expect(Array(migrated.order.prefix(3)) == actionIDs)
    #expect(Array(migrated.order.dropFirst(3)) == legacy.order)
    #expect(migrated.hidden == legacy.hidden)
    var changed = migrated
    changed.move("action.copy", before: "tool.text")
    changed.setResident(false, for: "action.save")
    changed.setResident(false, for: "action.saveToPhotos")
    let layout = AnnotationToolbarLayout.resolve(width: 1800, fullStatusWidth: 240,
      activeTool: .select, configuration: changed)
    #expect(!layout.visibleItems.contains(.action(.save)) && !layout.visibleItems.contains(.action(.saveToPhotos)))
    #expect(layout.overflowItems.contains(.action(.save)) && layout.overflowItems.contains(.action(.saveToPhotos)))
    let copyIndex = changed.entries.firstIndex { $0.item == .action(.copy) }
    let textIndex = changed.entries.firstIndex { $0.item == .tool(.text) }
    #expect(copyIndex.map { $0 + 1 } == textIndex)
    #expect(layout.entries.compactMap(\.item) == changed.residentItems)
    #expect(changed.normalized == changed)
  }

  @Test func toolbarEditorStartsWithCurrentVisibleOrderAndPreservesAllEntries() {
    var configuration = AnnotationToolbarConfiguration.default
    configuration.move("tool.capture", before: "tool.ocr")
    configuration.setResident(false, for: "tool.arrow")
    let before = configuration
    let layout = AnnotationToolbarLayout.resolve(width: 516, fullStatusWidth: 240,
      activeTool: .crop, configuration: configuration)
    let draft = configuration.editingConfiguration(visibleEntries: layout.entries)
    #expect(Array(draft.entries.prefix(layout.entries.count)) == layout.entries)
    #expect(Set(draft.order) == Set(configuration.order) && draft.order.count == configuration.order.count)
    #expect(draft.hidden == configuration.hidden && configuration == before)
    var edited = draft
    edited.move("action.copy", before: "action.save")
    let updated = AnnotationToolbarLayout.resolve(width: 1800, fullStatusWidth: 240,
      activeTool: .select, configuration: edited)
    let reopened = edited.editingConfiguration(visibleEntries: updated.entries)
    #expect(reopened.entries.compactMap(\.item).first == .action(.copy))
    #expect(reopened.hidden == edited.hidden)
  }

  @Test func customToolbarKeepsHiddenActiveAndPrivacyToolsInMoreAtEveryWidth() {
    var configuration = AnnotationToolbarConfiguration.default
    for item in [AnnotationToolbarItem.tool(.crop), .shape, .privacy(.faces)] {
      configuration.setResident(false, for: item.configurationID)
    }
    for width: CGFloat in [480, 720, 1046, 1600] {
      for active in [AnnotationTool.crop, .rectangle, .circle] {
        let layout = AnnotationToolbarLayout.resolve(width: width, fullStatusWidth: 240, activeTool: active,
          isRecognizing: true, configuration: configuration)
        #expect(!layout.visibleItems.contains(.tool(.crop)) && !layout.visibleItems.contains(.shape))
        #expect(!layout.visibleItems.contains(.privacy(.faces)))
        #expect(Set(layout.visibleItems + layout.overflowItems) == Set(AnnotationToolbarLayout.orderedItems))
        #expect(layout.visibleItems.count + layout.overflowItems.count == AnnotationToolbarLayout.orderedItems.count)
        let statusWidth = (layout.usesCompactStatus ? AnnotationToolbarLayout.compactStatusWidth : 240)
          + AnnotationToolbarLayout.recognitionActivityWidth
        #expect(AnnotationToolbarLayout.requiredWidth(items: layout.visibleItems, configuration: configuration, statusWidth: statusWidth) <= width)
      }
    }
  }

  @Test func customToolbarMovesBothSeparatorsAndSupportsNoResidentTools() {
    var configuration = AnnotationToolbarConfiguration.default
    configuration.move("tool.crop", before: "tool.ocr")
    configuration.move("separator.leading", before: "tool.arrow")
    configuration.move("separator.trailing", before: "tool.freeDraw")
    let layout = AnnotationToolbarLayout.resolve(width: 1600, fullStatusWidth: 240, activeTool: .select, configuration: configuration)
    #expect(layout.entries == configuration.entries && !layout.hasStatusSeparator)
    #expect(layout.visibleItems.dropFirst(3).first == .tool(.crop))
    #expect(layout.entries.filter(\.isSeparator).count == 2)
    for item in AnnotationToolbarLayout.orderedItems { configuration.setResident(false, for: item.configurationID) }
    let empty = AnnotationToolbarLayout.resolve(width: 480, fullStatusWidth: 240, activeTool: .select, configuration: configuration)
    #expect(empty.visibleItems.isEmpty && empty.entries.isEmpty && empty.hasStatusSeparator)
    #expect(empty.overflowItems == configuration.entries.compactMap(\.item))
    configuration = .default
    #expect(AnnotationToolbarLayout.resolve(width: 1200, fullStatusWidth: 240, activeTool: .select, configuration: configuration).overflowItems.isEmpty)
  }

  @Test func customToolbarPreferencesRoundTripOrderAndHiddenToolsAcrossStores() throws {
    let suite = "local.Firr.ToolbarTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = Preferences.Key<AnnotationToolbarConfiguration>("toolbar", default: .default, store: PreferenceStore(defaults))
    var configuration = AnnotationToolbarConfiguration.default
    configuration.setResident(false, for: "shape")
    configuration.move("separator.trailing", before: "tool.arrow")
    configuration.move(fromOffsets: IndexSet(integer: 1), toOffset: configuration.order.count)
    Preferences[key] = configuration
    let reopenedDefaults = try #require(UserDefaults(suiteName: suite))
    let reopened = Preferences.Key<AnnotationToolbarConfiguration>("toolbar", default: .default, store: PreferenceStore(reopenedDefaults))
    #expect(Preferences[reopened] == configuration)
    defaults.set("corrupt", forKey: "toolbar")
    #expect(Preferences[reopened] == .default)
  }

  @Test(arguments: [false, true])
  func customToolbarEditorAndHoverHierarchyRenderWithoutInvokingCommands(_ dark: Bool) throws {
    var configuration = AnnotationToolbarConfiguration.default
    let binding = Binding(get: { configuration }, set: { configuration = $0 })
    let editor = NSHostingView(rootView: AnnotationToolbarCustomizationView(configuration: binding)
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, dark ? .dark : .light))
    editor.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    editor.setFrameSize(CGSize(width: 540, height: 620)); editor.layoutSubtreeIfNeeded()
    #expect(configuration == .default)
    var commands = 0
    let session = AnnotationSession(image: try fixture())
    session.tool = .arrow
    let document = session.document
    let editorView = AnnotationEditorView(session: session, renderer: AnnotationRenderer(), copy: { commands += 1 },
      save: { commands += 1 }, copyText: { commands += 1 }, close: { commands += 1 })
    let menu = NSHostingView(rootView: AnnotationMoreToolsContent(path: .constant(.shapes(.circle)),
      items: AnnotationToolbarLayout.orderedItems, activeTool: .arrow,
      hasProperties: editorView.hasConfigurableProperties, isEnabled: { _ in true },
      selectTool: { _ in commands += 1 }, selectPrivacy: { _ in commands += 1 },
      customize: { commands += 1 }, dismiss: { },
      properties: { tool in editorView.toolPropertiesPopover(for: tool, showsShapePicker: false) },
      actions: { Text("Canvas") })
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, dark ? .dark : .light))
    menu.appearance = editor.appearance
    let size = menu.fittingSize
    #expect(size.width >= 736 && size.width <= 752 && size.height <= 560)
    menu.setFrameSize(size); menu.layoutSubtreeIfNeeded()
    #expect(commands == 0 && configuration == .default)
    #expect(session.tool == .arrow && session.document == document && session.color == .red && session.strokeWidth == session.defaultStrokeWidth(for: .arrow))
    let environment = ProcessInfo.processInfo.environment
    if let folder = environment["FIRR_TEST_EVIDENCE_DIR"] ?? environment["TEST_RUNNER_FIRR_TEST_EVIDENCE_DIR"] {
      for (name, view) in [("editor", editor as NSView), ("hierarchy", menu as NSView)] {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("toolbar-\(name)-\(dark ? "dark" : "light").png"))
      }
    }
  }

  @Test(arguments: [CGFloat(516), 600, 720, 1200])
  func workingOCRStaysVisibleAlongsideSelectAndPrivacyTools(_ width: CGFloat) {
    let layout = AnnotationToolbarLayout.resolve(width: width, fullStatusWidth: 240, activeTool: .select,
      isRecognizing: true, isOCRRecognizing: true)
    #expect(layout.visibleItems.contains(.tool(.ocr)) && layout.visibleItems.contains(.tool(.select)))
    for kind in PrivacyRedactionKind.allCases { #expect(layout.visibleItems.contains(.privacy(kind))) }
    #expect(Set(layout.visibleItems + layout.overflowItems) == Set(AnnotationToolbarLayout.orderedItems))
  }

  @Test func toolbarExpandsEveryToolBeforeRestoringFullStatus() {
    let compact = AnnotationToolbarLayout.resolve(width: 926, fullStatusWidth: 240, activeTool: .select)
    #expect(compact.visibleItems.count == 21 && compact.overflowItems.isEmpty)
    #expect(compact.usesCompactStatus)
    let justBelow = AnnotationToolbarLayout.resolve(width: 1081.99, fullStatusWidth: 240, activeTool: .select)
    #expect(justBelow.visibleItems == compact.visibleItems && justBelow.usesCompactStatus)
    let full = AnnotationToolbarLayout.resolve(width: 1082, fullStatusWidth: 240, activeTool: .select)
    #expect(full.visibleItems == compact.visibleItems && !full.usesCompactStatus)
    // A longer translated label must reduce status detail, never the tool count.
    let longerLabel = AnnotationToolbarLayout.resolve(width: 1082, fullStatusWidth: 360, activeTool: .select)
    #expect(longerLabel.visibleItems == full.visibleItems && longerLabel.usesCompactStatus)
  }

  @Test func recognitionActivityKeepsStatusDetailAndAllPrivacyButtonsVisible() {
    for width: CGFloat in [516, 720, 1082, 1280] {
      let idle = AnnotationToolbarLayout.resolve(width: width, fullStatusWidth: 240, activeTool: .crop)
      let busy = AnnotationToolbarLayout.resolve(width: width, fullStatusWidth: 240, activeTool: .crop, isRecognizing: true)
      #expect(busy.usesCompactStatus == idle.usesCompactStatus)
      #expect(busy.visibleItems.count <= idle.visibleItems.count)
      #expect(busy.visibleItems.contains(.tool(.crop)))
      for kind in PrivacyRedactionKind.allCases { #expect(busy.visibleItems.contains(.privacy(kind))) }
      let statusWidth: CGFloat = busy.usesCompactStatus ? AnnotationToolbarLayout.compactStatusWidth : 240
      #expect(AnnotationToolbarLayout.requiredWidth(itemCount: busy.visibleItems.count,
        statusWidth: statusWidth + AnnotationToolbarLayout.recognitionActivityWidth) <= width)
    }
  }

  @Test func toolbarUsesEveryAdditionalSlotAtItsExactWidthBoundary() {
    for count in 8...21 {
      let threshold = AnnotationToolbarLayout.requiredWidth(itemCount: count, statusWidth: 84)
      let before = AnnotationToolbarLayout.resolve(width: threshold - 0.01, fullStatusWidth: nil, activeTool: .select)
      let at = AnnotationToolbarLayout.resolve(width: threshold, fullStatusWidth: nil, activeTool: .select)
      let after = AnnotationToolbarLayout.resolve(width: threshold + 0.01, fullStatusWidth: nil, activeTool: .select)
      #expect(before.visibleItems.count == count - 1)
      #expect(at.visibleItems.count == count && after.visibleItems == at.visibleItems)
      #expect(at.overflowItems.count == 21 - count)
    }
    #expect(AnnotationToolbarLayout.resolve(width: 516, fullStatusWidth: nil, activeTool: .select).visibleItems.count == 9)
    #expect(AnnotationToolbarLayout.resolve(width: 756, fullStatusWidth: nil, activeTool: .select).visibleItems.count == 16)
  }

  @Test func selectedOverflowToolReplacesLastSlotWithoutDuplication() {
    let narrow = AnnotationToolbarLayout.resolve(width: 516, fullStatusWidth: nil, activeTool: .crop)
    #expect(narrow.visibleItems == [.action(.save), .action(.saveToPhotos), .action(.copy),
      .tool(.ocr), .tool(.select), .privacy(.faces), .privacy(.avatars), .privacy(.sensitiveText), .tool(.crop)])
    #expect(narrow.overflowItems.contains(.tool(.spotlight)))
    #expect(!narrow.overflowItems.contains(.tool(.crop)))
    let expanded = AnnotationToolbarLayout.resolve(width: 1200, fullStatusWidth: 240, activeTool: .crop)
    #expect(expanded.visibleItems.last == .tool(.capture) && expanded.overflowItems.isEmpty)
    let shrunk = AnnotationToolbarLayout.resolve(width: 516, fullStatusWidth: 240, activeTool: .crop)
    #expect(shrunk == narrow)
  }

  @Test(arguments: AnnotationTool.availableTools)
  func toolbarResizeKeepsActiveToolAndPartitionsEveryCommand(_ activeTool: AnnotationTool) {
    let ordered = AnnotationToolbarLayout.orderedItems
    let tools = ordered.compactMap { item -> AnnotationTool? in
      if case .tool(let tool) = item { return tool }; return nil
    }
    let privacyKinds = ordered.compactMap { item -> PrivacyRedactionKind? in
      if case .privacy(let kind) = item { return kind }; return nil
    }
    #expect(Set(tools).union([.rectangle, .circle]) == Set(AnnotationTool.availableTools))
    #expect(tools.count == AnnotationTool.availableTools.count - 2 && ordered.filter { $0 == .shape }.count == 1)
    #expect(privacyKinds == [.faces, .avatars, .sensitiveText])
    if let pixelateIndex = ordered.firstIndex(of: .tool(.pixelate)) {
      #expect(Array(ordered[(pixelateIndex + 1)...(pixelateIndex + 3)]) == [.privacy(.faces), .privacy(.avatars), .privacy(.sensitiveText)])
    }
    #expect(!ordered.contains(.tool(.line)) && !ordered.contains(.tool(.erase)) && ordered.contains(.tool(.freeDraw)))
    var previousCount = 0
    for width in stride(from: CGFloat(480), through: 1200, by: 1) {
      let layout = AnnotationToolbarLayout.resolve(width: width, fullStatusWidth: 240, activeTool: activeTool)
      let visible = Set(layout.visibleItems), overflow = Set(layout.overflowItems)
      #expect(privacyKinds.allSatisfy { visible.contains(.privacy($0)) })
      #expect(visible.contains(activeTool.isShape ? .shape : .tool(activeTool)))
      #expect(visible.isDisjoint(with: overflow) && visible.union(overflow) == Set(ordered))
      #expect(layout.visibleItems.count == visible.count && layout.overflowItems.count == overflow.count)
      #expect(layout.visibleItems == ordered.filter { visible.contains($0) })
      #expect(layout.overflowItems == ordered.filter { overflow.contains($0) })
      #expect(layout.visibleItems.count >= previousCount)
      let statusWidth: CGFloat = layout.usesCompactStatus ? 84 : 240
      #expect(AnnotationToolbarLayout.requiredWidth(itemCount: visible.count, statusWidth: statusWidth) <= width)
      if !overflow.isEmpty {
        #expect(AnnotationToolbarLayout.requiredWidth(itemCount: visible.count + 1, statusWidth: 84) > width)
      }
      previousCount = layout.visibleItems.count
    }
  }

  @Test func shapePreferenceAndIconsFollowTheSelectedVariant() throws {
    let session = AnnotationSession(image: try fixture())
    #expect(session.shapeTool == .rectangle)
    #expect(session.shapeTool.symbol == "rectangle")
    #expect(NSImage(systemSymbolName: session.shapeTool.symbol, accessibilityDescription: nil) != nil)
    #expect(AnnotationTool.pixelate.symbol == "app.background.dotted")
    #expect(PrivacyRedactionKind.faces.symbol == "face.dashed")
    #expect(PrivacyRedactionKind.avatars.symbol == "person.crop.square")
    #expect(PrivacyRedactionKind.sensitiveText.symbol == "lock.app.dashed")
    for kind in PrivacyRedactionKind.allCases {
      #expect(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil) != nil)
    }
    #expect(NSImage(systemSymbolName: AnnotationTool.circle.symbol, accessibilityDescription: nil) != nil)
    session.tool = .circle
    session.tool = .select
    #expect(session.shapeTool == .circle && session.shapeTool.symbol == "circle")
    session.tool = .rectangle
    #expect(session.shapeTool == .rectangle)
    #expect(AnnotationSession(image: try fixture()).shapeTool == .rectangle)
    let rectangle = AnnotationToolbarLayout.resolve(width: 480, fullStatusWidth: nil, activeTool: .rectangle)
    let ellipse = AnnotationToolbarLayout.resolve(width: 480, fullStatusWidth: nil, activeTool: .circle)
    #expect(rectangle == ellipse && rectangle.visibleItems.filter { $0 == .shape }.count == 1)
  }

  @Test func shapeShortcutsRouteThroughTheWindowAndCanvas() throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    let canvas = AnnotationCanvas(session: controller.session, renderer: AnnotationRenderer())
    for (character, keyCode, tool) in [("r", UInt16(15), AnnotationTool.rectangle), ("c", UInt16(8), .circle), ("s", UInt16(1), .spotlight), ("e", UInt16(14), .step), ("d", UInt16(2), .freeDraw), ("l", UInt16(37), .ruler)] {
      let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: character,
        charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode))
      window.sendEvent(event)
      #expect(controller.session.tool == tool && (!tool.isShape || controller.session.shapeTool == tool))
      controller.session.tool = .select
      canvas.keyDown(with: event)
      #expect(controller.session.tool == tool && (!tool.isShape || controller.session.shapeTool == tool))
    }
  }

  @Test func duplicationUndoAndRecoveryPreserveRectangleCornerStyle() throws {
    for corners: Bool? in [nil, false, true] {
      let session = AnnotationSession(image: try fixture())
      var mark = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 50, y: 40), CGPoint(x: 150, y: 100)])
      mark.roundedCorners = corners
      session.add(mark)
      let before = session.document
      session.duplicateSelection()
      #expect(session.marks.count == 2 && session.marks.last?.roundedCorners == corners)
      session.undoManager.undo()
      #expect(session.document == before)
      session.undoManager.redo()
      let reopened = try AnnotationSession(archive: session.archive())
      #expect(reopened.marks.count == 2 && reopened.marks.allSatisfy { $0.roundedCorners == corners })
    }
  }

  @Test func roundedRectangleArchivePreservesNewCornersAndLegacyGeometry() throws {
    let mark = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 60, y: 40), CGPoint(x: 180, y: 120)], width: 4)
    #expect(mark.roundedCorners == true && mark.rectangleCornerRadius == 16)
    let data = try JSONEncoder().encode(mark)
    #expect(try JSONDecoder().decode(AnnotationMark.self, from: data) == mark)
    var legacyJSON = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    legacyJSON.removeValue(forKey: "roundedCorners")
    let legacy = try JSONDecoder().decode(AnnotationMark.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
    #expect(legacy.roundedCorners == nil && legacy.rectangleCornerRadius == 0)
    let renderer = AnnotationRenderer(), image = try fixture()
    let rounded = try renderer.render(image: image, marks: [mark])
    let sharp = try renderer.render(image: image, marks: [legacy])
    // Compare symmetric corners, independent of the renderer's vertical coordinate conversion.
    #expect(ColorSampling.hex(image: rounded, point: CGPoint(x: 60, y: 40)) == "#FFFFFF")
    #expect(ColorSampling.hex(image: sharp, point: CGPoint(x: 60, y: 40)) != "#FFFFFF")
    #expect(ColorSampling.hex(image: rounded, point: CGPoint(x: 120, y: 40)) != "#FFFFFF")
    #expect(try pixels(rounded) != pixels(sharp))
  }

  @Test(arguments: AnnotationSpotlightShape.allCases)
  func spotlightPreservesInteriorAndDimsExteriorExactlyOnce(_ shape: AnnotationSpotlightShape) throws {
    let source = try fixture(), renderer = AnnotationRenderer()
    var mark = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 60, y: 40), CGPoint(x: 180, y: 120)])
    mark.spotlightShape = shape
    #expect(NSImage(systemSymbolName: AnnotationTool.spotlight.symbol, accessibilityDescription: nil) != nil)
    let output = try renderer.render(image: source, marks: [mark])
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 120, y: 80)) == "#FFFFFF")
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 60, y: 40)) != "#FFFFFF")
    let dark = try #require(ColorSampling.hex(image: output, point: CGPoint(x: 200, y: 80)))
    #expect(["#C6C6C6", "#C7C7C7"].contains(dark))
    let twice = try renderer.render(image: source, marks: [mark, mark])
    #expect(try pixels(output) == pixels(twice))
    let png = try renderer.png(image: source, marks: [mark])
    #expect(try pixels(output) == pixels(AnnotationEditorCoordinator.decode(png)))
    // The source has fully transparent pixels here; dimming must preserve alpha.
    let bytes = try pixels(output)
    let originalBytes = try pixels(source)
    #expect(stride(from: 3, to: bytes.count, by: 4).allSatisfy { bytes[$0] == originalBytes[$0] })
    var coloredFocus = mark
    coloredFocus.points = [CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 160)]
    coloredFocus.spotlightShape = .rectangle
    let colors = try renderer.render(image: source, marks: [coloredFocus])
    for y in [15, 145] {
      #expect(ColorSampling.hex(image: colors, point: CGPoint(x: 15, y: y)) == ColorSampling.hex(image: source, point: CGPoint(x: 15, y: y)))
    }
  }

  @Test func spotlightsRevealTheirUnionAcrossLayersAndRespectCrop() throws {
    let session = AnnotationSession(image: try fixture())
    try session.append(fixture())
    var first = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 50, y: 40), CGPoint(x: 140, y: 120)])
    first.spotlightShape = .rectangle
    session.add(first)
    var second = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 110, y: 40), CGPoint(x: 190, y: 120)])
    second.spotlightShape = .circle
    session.add(second)
    let renderer = AnnotationRenderer(), output = try renderer.render(session: session)
    #expect(["#C6C6C6", "#C7C7C7"].contains(ColorSampling.hex(image: output, point: CGPoint(x: 440, y: 80)) ?? ""))
    for x in [80, 120, 160] {
      #expect(ColorSampling.hex(image: output, point: CGPoint(x: x, y: 80)) == "#FFFFFF")
    }
    #expect(["#C6C6C6", "#C7C7C7"].contains(ColorSampling.hex(image: output, point: CGPoint(x: 200, y: 80)) ?? ""))
    session.setCrop(CGRect(x: 40, y: 20, width: 180, height: 120))
    let cropped = try renderer.render(session: session)
    #expect(cropped.width == 180 && cropped.height == 120)
    #expect(ColorSampling.hex(image: cropped, point: CGPoint(x: 80, y: 60)) == "#FFFFFF")
  }

  @Test(arguments: AnnotationSpotlightShape.allCases)
  func spotlightOutlineUsesShapeColorWidthAndRotatesWithTheOpening(_ shape: AnnotationSpotlightShape) throws {
    let session = AnnotationSession(image: try fixture())
    var mark = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 60, y: 40), CGPoint(x: 180, y: 120)],
      color: AnnotationColor(red: 0, green: 0, blue: 1), width: 8)
    mark.spotlightShape = shape
    session.add(mark)
    let renderer = AnnotationRenderer(), output = try renderer.render(session: session)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 120, y: 40)) == "#0000FF")
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 120, y: 42)) == "#0000FF")
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 120, y: 80)) == "#FFFFFF")
    #expect(mark.hitBounds.contains(CGPoint(x: 120, y: 38)))
    let before = session.document
    session.setStrokeWidth(2)
    #expect(ColorSampling.hex(image: try renderer.render(session: session), point: CGPoint(x: 120, y: 42)) == "#FFFFFF")
    session.undoManager.undo(); #expect(session.document == before)
    session.setColor(AnnotationColor(red: 0, green: 1, blue: 0))
    #expect(ColorSampling.hex(image: try renderer.render(session: session), point: CGPoint(x: 120, y: 40)) == "#00FF00")
    session.undoManager.undo(); #expect(session.document == before)
    mark.rotation = 90
    let rotated = try renderer.render(image: session.image, marks: [mark])
    #expect(ColorSampling.hex(image: rotated, point: CGPoint(x: 160, y: 80)) == "#0000FF")
    let restored = try AnnotationSession(archive: session.archive())
    #expect(try pixels(renderer.render(session: restored)) == pixels(output))
  }

  @Test func spotlightRespectsChronologicalZOrderForOtherAnnotations() throws {
    let source = try fixture(), renderer = AnnotationRenderer()
    let blue = AnnotationColor(red: 0, green: 0, blue: 1)
    let spot = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200)])

    // Mark created BEFORE spotlight, outside spotlight opening: dimmed by the 22% mask
    let beforeMark = AnnotationMark(tool: .line, points: [CGPoint(x: 10, y: 20), CGPoint(x: 50, y: 20)], color: blue, width: 6)
    let beforeOutput = try renderer.render(image: source, marks: [beforeMark, spot])
    let beforeColor = try #require(ColorSampling.hex(image: beforeOutput, point: CGPoint(x: 30, y: 20)))
    #expect(beforeColor != "#0000FF")

    // Mark created AFTER spotlight, outside spotlight opening: on top of mask, stays full vibrant blue
    let afterMark = AnnotationMark(tool: .line, points: [CGPoint(x: 10, y: 20), CGPoint(x: 50, y: 20)], color: blue, width: 6)
    let afterOutput = try renderer.render(image: source, marks: [spot, afterMark])
    let afterColor = try #require(ColorSampling.hex(image: afterOutput, point: CGPoint(x: 30, y: 20)))
    #expect(afterColor == "#0000FF")
  }

  @Test(arguments: AnnotationSpotlightShape.allCases, [false, true])
  func spotlightMagnificationEnlargesSourceAndOpening(_ shape: AnnotationSpotlightShape, _ layered: Bool) throws {
    let source = try addingForeground(to: fixture(), rect: CGRect(x: 78, y: 65, width: 15, height: 30))
    var spotlight = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 60, y: 50), CGPoint(x: 160, y: 110)], width: 2)
    spotlight.spotlightShape = shape
    spotlight.spotlightMagnificationPercent = 100
    var redaction = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 85, y: 70), CGPoint(x: 93, y: 90)])
    redaction.solidRedaction = true
    let blue = AnnotationMark(tool: .line, points: [CGPoint(x: 135, y: 70), CGPoint(x: 135, y: 90)],
      color: AnnotationColor(red: 0, green: 0, blue: 1), width: 6)
    var document = AnnotationDocument(marks: [spotlight, blue, redaction])
    var images: [UUID: CGImage]?
    if layered {
      let id = UUID()
      let size = CGSize(width: source.width, height: source.height)
      document.canvasSize = size
      document.layers = [CanvasImageLayer(id: id, frame: CGRect(origin: .zero, size: size))]
      images = [id: source]
    }
    let renderer = AnnotationRenderer()
    let result = try renderer.render(image: source, document: document, images: images)
    let magenta = ColorSampling.hex(image: source, point: CGPoint(x: 82, y: 80))
    #expect(magenta == "#FF00FF")
    #expect(ColorSampling.hex(image: result, point: CGPoint(x: 55, y: 80)) == magenta)
    #expect(ColorSampling.hex(image: result, point: CGPoint(x: 68, y: 80)) == "#000000")
    #expect(ColorSampling.hex(image: result, point: CGPoint(x: 135, y: 80)) == "#0000FF")
    #expect(ColorSampling.hex(image: result, point: CGPoint(x: 160, y: 80)) == "#FFFFFF")
    #expect(["#C6C6C6", "#C7C7C7"].contains(ColorSampling.hex(image: result, point: CGPoint(x: 225, y: 80)) ?? ""))
    document.crop = CGRect(x: 35, y: 25, width: 170, height: 110)
    let cropped = try renderer.render(image: source, document: document, images: images)
    #expect(cropped.width == 170 && cropped.height == 110)
    #expect(ColorSampling.hex(image: cropped, point: CGPoint(x: 20, y: 55)) == magenta)
  }

  @Test func spotlightRotationShapeEditingDuplicationAndRecoveryAreUndoable() throws {
    let session = AnnotationSession(image: try fixture())
    var mark = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 60, y: 40), CGPoint(x: 180, y: 100)])
    mark.spotlightShape = .rectangle; mark.rotation = 90
    session.add(mark)
    let output = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 120, y: 20)) == "#FFFFFF")
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 70, y: 70)) != "#FFFFFF")
    session.setSpotlightShape(.circle, for: mark.id)
    #expect(session.marks[0].spotlightShape == .circle)
    session.undoManager.undo(); #expect(session.marks[0].spotlightShape == .rectangle)
    session.undoManager.redo(); session.duplicateSelection()
    #expect(session.marks.count == 2 && session.marks.allSatisfy { $0.spotlightShape == .circle })
    let restored = try AnnotationSession(archive: session.archive())
    #expect(restored.document == session.document)
    #expect(try pixels(AnnotationRenderer().render(session: restored)) == pixels(AnnotationRenderer().render(session: session)))
  }

  @Test func stepTailRendersInTheMarkerColorAndLegacyMarkersStayRound() throws {
    let source = try fixture(), renderer = AnnotationRenderer()
    let mark = AnnotationMark(tool: .step, points: [CGPoint(x: 100, y: 80), CGPoint(x: 145, y: 80)], width: 6, number: 1)
    let original = AnnotationMark(tool: .step, points: [CGPoint(x: 100, y: 80)], width: 6, number: 1)
    var legacyJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
    legacyJSON.removeValue(forKey: "stepRoundedRectangle")
    legacyJSON.removeValue(forKey: "stepCircularBody")
    let legacy = try JSONDecoder().decode(AnnotationMark.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
    let tailed = try renderer.render(image: source, marks: [mark])
    let round = try renderer.render(image: source, marks: [legacy])
    #expect(ColorSampling.hex(image: tailed, point: CGPoint(x: 122, y: 80)) == mark.color.hexString)
    #expect(ColorSampling.hex(image: round, point: CGPoint(x: 130, y: 80)) == "#FFFFFF")
    #expect(ColorSampling.hex(image: tailed, point: CGPoint(x: 114, y: 94)) == "#FFFFFF")
    #expect(ColorSampling.hex(image: round, point: CGPoint(x: 114, y: 94)) == "#FFFFFF")
    #expect(mark.hitBounds.contains(CGPoint(x: mark.stepLocalTailTip.x - 0.1, y: 80)))
    #expect(mark.usesFixedStepTail && !legacy.usesFixedStepTail)
    #expect(mark.isCircularStep && mark.stepBodyRect.width > mark.stepBodyRect.height)
    var oldRectangle = mark
    oldRectangle.stepCircularBody = nil; oldRectangle.stepRoundedRectangle = true
    let restoredRectangle = try JSONDecoder().decode(AnnotationMark.self, from: JSONEncoder().encode(oldRectangle))
    #expect(!restoredRectangle.isCircularStep && restoredRectangle.usesFixedStepTail)
    #expect(restoredRectangle.stepBodyRect.width > restoredRectangle.stepBodyRect.height)
    #expect(ColorSampling.hex(image: try renderer.render(image: source, marks: [restoredRectangle]),
      point: CGPoint(x: 114, y: 94)) == mark.color.hexString)
    #expect(try JSONDecoder().decode(AnnotationMark.self, from: JSONEncoder().encode(mark)) == mark)
    #expect(try JSONDecoder().decode(AnnotationMark.self, from: JSONEncoder().encode(legacy)).points.count == 1)
    let png = try renderer.png(image: source, marks: [mark])
    #expect(try pixels(tailed) == pixels(AnnotationEditorCoordinator.decode(png)))
    let environment = ProcessInfo.processInfo.environment
    if let folder = environment["FIRR_TEST_EVIDENCE_DIR"] ?? environment["TEST_RUNNER_FIRR_TEST_EVIDENCE_DIR"] {
      let directory = URL(fileURLWithPath: folder, isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try png.write(to: directory.appendingPathComponent("step-rounded-tail.png"))
      let session = AnnotationSession(image: source)
      session.add(mark); session.select(nil); session.tool = .step
      let controller = AnnotationWindowController(session: session, onClose: {})
      controller.window?.setContentSize(CGSize(width: 1200, height: 400))
      defer { controller.window?.close() }
      try recordPromptPreview(window: controller.window, name: "circular-step-toolbar")
    }
  }

  @Test(arguments: [1, 12, 123])
  func stepDigitsAreVisuallyCentered(_ number: Int) throws {
    let mark = AnnotationMark(tool: .step, points: [CGPoint(x: 100, y: 80), CGPoint(x: 150, y: 110)],
      width: 6, number: number)
    let output = try AnnotationRenderer().render(image: fixture(), marks: [mark])
    let bytes = try pixels(output), body = mark.stepBodyRect
    var ink = CGRect.null
    for y in Int(body.minY)..<Int(body.maxY) {
      for x in Int(body.minX)..<Int(body.maxX) {
        guard pow((CGFloat(x) + 0.5 - 100) / (body.width * 0.4), 2)
          + pow((CGFloat(y) + 0.5 - 80) / (body.height * 0.4), 2) < 1 else { continue }
        let offset = (y * output.width + x) * 4
        if bytes[offset] > 230 && bytes[offset + 1] > 230 && bytes[offset + 2] > 230 {
          ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
        }
      }
    }
    #expect(!ink.isNull)
    #expect(abs(ink.midX - 100) <= 0.75 && abs(ink.midY - 80) <= 0.75)
  }

  @Test func stepTailKeepsItsProportionAsTheBubbleGrows() {
    for number in [1, 123, 123456] {
      var previous: CGFloat = 0
      for width: CGFloat in [3, 6, 12, 24] {
        let mark = AnnotationMark(tool: .step, points: [CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 300)],
          width: width, number: number)
        let ratio = mark.stepTailLength / mark.stepBodyRect.height
        #expect(mark.stepTailLength >= 4 && ratio >= 0.20 && ratio <= 0.30)
        #expect(mark.stepTailLength >= previous)
        previous = mark.stepTailLength
      }
    }
  }

  @Test(arguments: [1, 12, 123], [0.0, Double.pi / 4, Double.pi / 2, Double.pi, -Double.pi / 4])
  func stepTailLengthStaysFixedForNearAndFarDragsAroundTheRoundedBody(_ number: Int, _ angle: Double) {
    let mark = AnnotationMark(tool: .step, points: [CGPoint(x: 100, y: 80), CGPoint(x: 150, y: 80)], number: number)
    let center = mark.rotationCenter, dx = CGFloat(cos(angle)), dy = CGFloat(sin(angle))
    let near = mark.constrainedStepTail(to: CGPoint(x: center.x + dx * 2, y: center.y + dy * 2))
    let far = mark.constrainedStepTail(to: CGPoint(x: center.x + dx * 500, y: center.y + dy * 500))
    #expect(hypot(near.x - far.x, near.y - far.y) < 0.0001)
    let geometry = mark.stepTailGeometry(toward: far)
    #expect(abs(hypot(far.x - geometry.anchor.x, far.y - geometry.anchor.y) - mark.stepTailLength) < 0.0001)
    var hasRoundedTip = false
    var directed = mark; directed.points[1] = far
    let tip = directed.stepLocalTailTip
    #expect(directed.stepPath.contains(CGPoint(x: geometry.anchor.x + dx * 0.3 - dy * 1.5,
      y: geometry.anchor.y + dy * 0.3 + dx * 1.5)))
    directed.stepPath.applyWithBlock { element in
      if element.pointee.type == .addCurveToPoint {
        let end = element.pointee.points[2]
        if hypot(end.x - tip.x, end.y - tip.y) < 4 { hasRoundedTip = true }
      }
    }
    #expect(hasRoundedTip)
    let body = CGPath(ellipseIn: mark.stepBodyRect, transform: nil)
    #expect(body.contains(CGPoint(x: geometry.anchor.x - dx * 0.01, y: geometry.anchor.y - dy * 0.01)))
    #expect(!body.contains(CGPoint(x: geometry.anchor.x + dx * 0.01, y: geometry.anchor.y + dy * 0.01)))
    let textWidth = (String(number) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: mark.stepRadius * 1.15, weight: .regular)]).width
    #expect(mark.stepBodyRect.width > mark.stepBodyRect.height && mark.stepBodyRect.width > textWidth)
  }

  @Test func stepFixedTailAndShapeSurviveScalingDuplicationPasteAndRestore() throws {
    let session = AnnotationSession(image: try fixture())
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 100, y: 80), CGPoint(x: 150, y: 110)], number: 123))
    session.transformSelection(scale: 1.5, rotation: 30)
    session.duplicateSelection()
    let mark = try #require(session.selectedMarks.first)
    #expect(mark.isCircularStep && mark.usesFixedStepTail && mark.number == 123 && mark.rotation == 30)
    let geometry = mark.stepTailGeometry(toward: mark.stepLocalTailTip)
    #expect(abs(hypot(geometry.tip.x - geometry.anchor.x, geometry.tip.y - geometry.anchor.y) - mark.stepTailLength) < 0.0001)
    let full = try session.archive()
    let copied = CanvasArchive(primaryID: full.primaryID, resources: full.resources,
      timeline: [AnnotationRenderer().selectionDocument(session: session, objectsOnly: true)], index: 0)
    let target = AnnotationSession(image: try fixture())
    try target.pasteEditableObjects(from: copied)
    #expect(target.marks.count == 1 && target.marks[0].isCircularStep)
    let restored = try AnnotationSession(archive: target.archive())
    #expect(restored.document == target.document)
    #expect(try pixels(AnnotationRenderer().render(session: restored)) == pixels(AnnotationRenderer().render(session: target)))
  }

  @Test func nontransparentBackgroundAddsAnExteriorShadowWithoutResizing() throws {
    let source = try fixture(), renderer = AnnotationRenderer()
    let document = AnnotationDocument(padding: 32, background: .init(red: 1, green: 1, blue: 1))
    #expect(document.hasBackgroundImageShadow && !document.shadow)
    let output = try renderer.render(image: source, document: document), bytes = try pixels(output)
    #expect(output.width == 304 && output.height == 224)
    let edge = (112 * output.width + 28) * 4
    #expect(bytes[edge] < 255 && bytes[edge] > 210 && bytes[edge + 3] == 255)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 152, y: 112)) == "#FFFFFF")
    let png = try AnnotationRenderer.pngData(for: output)
    #expect(try pixels(output) == pixels(AnnotationEditorCoordinator.decode(png)))
    let transparent = AnnotationDocument(padding: 32, transparentPadding: true)
    #expect(!transparent.hasBackgroundImageShadow)
    let clear = try pixels(renderer.render(image: source, document: transparent))
    #expect(clear[edge + 3] == 0)
    #expect(!AnnotationDocument(background: .init(red: 1, green: 1, blue: 1, alpha: 0)).hasBackgroundImageShadow)
    #expect(AnnotationDocument(padding: 16).hasBackgroundImageShadow)
  }

  @Test func backgroundShadowFollowsInsetImageLayersInsteadOfTheCanvasEdge() throws {
    let source = try fixture(), id = UUID(), renderer = AnnotationRenderer()
    let layer = CanvasImageLayer(id: id, frame: CGRect(x: 40, y: 40, width: 80, height: 60))
    let document = AnnotationDocument(background: .init(red: 1, green: 1, blue: 1), layers: [layer], canvasSize: CGSize(width: 200, height: 160))
    let output = try renderer.render(image: source, document: document, images: [id: source])
    let bytes = try pixels(output), near = (80 * output.width + 37) * 4
    #expect(bytes[near] < 255 && bytes[near] > 210)
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 10, y: 80)) == "#FFFFFF")
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 80, y: 70)) == "#FFFFFF")
  }

  @Test func backgroundShadowTracksUndoAndArchiveWithoutAddingStoredFlags() throws {
    let session = AnnotationSession(image: try fixture())
    let initial = session.document
    session.setBackground(.init(red: 0.9, green: 0.9, blue: 0.9))
    #expect(session.document.hasBackgroundImageShadow && !session.document.shadow)
    #expect(session.document.geometry(for: session.bounds.size).size == initial.geometry(for: session.bounds.size).size)
    session.undoManager.undo(); #expect(session.document == initial)
    session.undoManager.redo()
    let restored = try AnnotationSession(archive: session.archive())
    #expect(restored.document.hasBackgroundImageShadow && restored.document == session.document)
    session.setBackground(nil); #expect(!session.document.hasBackgroundImageShadow)
  }

  @Test func freeDrawRendersItsPathAndLegacyLineArchivesRemainReadable() throws {
    let source = try fixture(), renderer = AnnotationRenderer()
    let free = AnnotationMark(tool: .freeDraw, points: [CGPoint(x: 60, y: 50), CGPoint(x: 100, y: 110), CGPoint(x: 160, y: 50)], width: 6)
    let straight = AnnotationMark(tool: .line, points: [CGPoint(x: 60, y: 50), CGPoint(x: 160, y: 50)], width: 6)
    #expect(try pixels(renderer.render(image: source, marks: [free])) != pixels(renderer.render(image: source, marks: [straight])))
    #expect(try JSONDecoder().decode(AnnotationMark.self, from: JSONEncoder().encode(straight)) == straight)
    #expect(try JSONDecoder().decode(AnnotationMark.self, from: JSONEncoder().encode(free)) == free)
    #expect(AnnotationTool.freeDraw.shortcut == "D" && !AnnotationTool.availableTools.contains(.line) && !AnnotationTool.availableTools.contains(.erase))
    #expect(NSImage(systemSymbolName: AnnotationTool.text.symbol, accessibilityDescription: nil) != nil)
    #expect(AnnotationTool.text.symbol == "character.cursor.ibeam")
  }

  @Test func toolCursorMappingsMatchExpectedVisualStyles() {
    #expect(AnnotationCanvas.cursor(for: .select) == NSCursor.arrow)
    #expect(AnnotationCanvas.cursor(for: .arrow) == NSCursor.crosshair)
    #expect(AnnotationCanvas.cursor(for: .crop) == NSCursor.crosshair)
    #expect(AnnotationCanvas.cursor(for: .ruler) == NSCursor.crosshair)
    #expect(AnnotationCanvas.cursor(for: .text) == NSCursor.iBeam)
    #expect(AnnotationCanvas.cursor(for: .eyedropper) == NSCursor.eyedropper)
    #expect(AnnotationCanvas.cursor(for: .freeDraw) == NSCursor.freeDraw)
    #expect(AnnotationCanvas.cursor(for: .spotlight) == NSCursor.crosshair)
    #expect(AnnotationCanvas.cursor(for: .step) == NSCursor.arrow)
    #expect(AnnotationCanvas.cursor(for: .erase) == NSCursor.arrow)
    #expect(AnnotationCanvas.cursor(for: .rectangle) == NSCursor.crosshair)
    #expect(AnnotationCanvas.cursor(for: .circle) == NSCursor.crosshair)
  }

  @Test(arguments: [AnnotationTool.freeDraw, .highlighter])
  func smoothStrokesRoundCornersKeepEndpointsAndPreserveLegacyArchives(_ tool: AnnotationTool) throws {
    let source = try fixture(), renderer = AnnotationRenderer()
    let points = [CGPoint(x: 40, y: 40), CGPoint(x: 100, y: 140), CGPoint(x: 160, y: 40)]
    let mark = AnnotationMark(tool: tool, points: points, width: 3)
    #expect(mark.strokeSmoothing == true && mark.strokePath.currentPoint == points.last)
    #expect(mark.rect.insetBy(dx: -0.001, dy: -0.001).contains(mark.strokePath.boundingBoxOfPath))
    var curves = 0
    mark.strokePath.applyWithBlock { if $0.pointee.type == .addQuadCurveToPoint { curves += 1 } }
    #expect(curves > 0)
    var legacy = mark; legacy.strokeSmoothing = nil
    let smoothImage = try renderer.render(image: source, marks: [mark])
    let legacyImage = try renderer.render(image: source, marks: [legacy])
    // The old sharp corner is rounded toward the curve, rather than painted as a kink.
    let corner = CGPoint(x: 100, y: 140), rounded = CGPoint(x: 100, y: 115)
    #expect(ColorSampling.hex(image: smoothImage, point: corner) == "#FFFFFF")
    #expect(ColorSampling.hex(image: legacyImage, point: corner) != "#FFFFFF")
    #expect(ColorSampling.hex(image: smoothImage, point: rounded) != "#FFFFFF")
    #expect(ColorSampling.hex(image: legacyImage, point: rounded) == "#FFFFFF")
    let decoded = try JSONDecoder().decode(AnnotationMark.self, from: JSONEncoder().encode(mark))
    #expect(decoded == mark)
    #expect(try pixels(renderer.render(image: source, marks: [decoded])) == pixels(smoothImage))
    var oldJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(mark)) as? [String: Any])
    oldJSON.removeValue(forKey: "strokeSmoothing")
    let oldMark = try JSONDecoder().decode(AnnotationMark.self, from: JSONSerialization.data(withJSONObject: oldJSON))
    #expect(oldMark.strokeSmoothing == nil)
    #expect(try pixels(renderer.render(image: source, marks: [oldMark])) == pixels(legacyImage))
    if tool == .highlighter {
      let hex = try #require(ColorSampling.hex(image: smoothImage, point: rounded))
      let green = try #require(Int(hex.dropFirst(3).prefix(2), radix: 16))
      #expect(abs(green - 190) <= 2) // Existing 30% opacity, with no darker segment joins.
    }
    let environment = ProcessInfo.processInfo.environment
    if let folder = environment["FIRR_TEST_EVIDENCE_DIR"] ?? environment["TEST_RUNNER_FIRR_TEST_EVIDENCE_DIR"] {
      let directory = URL(fileURLWithPath: folder, isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      for (name, image) in [("smooth", smoothImage), ("legacy", legacyImage)] {
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: directory.appendingPathComponent("\(tool.rawValue)-\(name).png"))
      }
    }
  }

  @Test(arguments: [AnnotationTool.freeDraw, .highlighter])
  func smoothStrokeHandlesRepeatedPointsStraightLinesAndBacktracking(_ tool: AnnotationTool) {
    let start = CGPoint(x: 20, y: 40), end = CGPoint(x: 180, y: 40)
    for points in [[start], [start, start], [start, end], [start, start, end, end],
                   [start, CGPoint(x: 100, y: 40), end], [start, end, start]] {
      let mark = AnnotationMark(tool: tool, points: points)
      #expect(mark.strokePath.currentPoint == points.last)
      let bounds = mark.strokePath.boundingBoxOfPath
      #expect(bounds.origin.x.isFinite && bounds.origin.y.isFinite)
      #expect(bounds.minX >= start.x && bounds.maxX <= end.x && bounds.minY == start.y && bounds.maxY == start.y)
    }
  }

  private final class Probe<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value) { self.value = value }
  }
  private final class MouseEventView: NSView {
    var received: [NSEvent.EventType] = []
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { received.append(event.type) }
    override func mouseDragged(with event: NSEvent) { received.append(event.type) }
    override func mouseUp(with event: NSEvent) { received.append(event.type) }
  }

  @Test func pixelSizeLabelTracksExportGeometryRatherThanViewZoom() throws {
    let session = AnnotationSession(image: try fixture())
    #expect(session.outputPixelSizeText == "240×160px")
    session.setCrop(CGRect(x: 10, y: 10, width: 100, height: 50))
    session.setFrame(padding: 16)
    session.setExplicitZoom(2)
    let output = try AnnotationRenderer().render(session: session)
    #expect(session.outputPixelSizeText == "132×82px")
    #expect(output.width == 132 && output.height == 82)
  }

  @Test func unavailableSampleCannotCopyThroughTheWindowTabShortcut() throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    #expect(controller.session.colorHexToCopy == controller.session.color.hexString)
    controller.session.hoveredHex = "#123456"
    #expect(controller.session.colorHexLabel == "#123456")
    controller.session.hoveredHex = ""
    let board = Clipboard.defaultPasteboard, changeCount = board.changeCount
    #expect(controller.session.colorHexLabel == "—" && controller.session.colorHexToCopy == nil)
    #expect(!controller.session.copyDisplayedColor())
    let tab = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: window.windowNumber, context: nil,
      characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
    window.sendEvent(tab)
    #expect(board.changeCount == changeCount)
  }

  @Test func recoveryDoesNotPromptWithoutDraftsAndDiscardDoesNotOpenCanvases() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.P0Recovery.\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CanvasDocumentStore(root: root), coordinator = AnnotationEditorCoordinator()
    var prompts = 0
    coordinator.offerRecovery(store: store) { prompts += 1; return false }
    #expect(prompts == 0 && coordinator.openEditorCount == 0)
    let session = AnnotationSession(image: try fixture())
    for _ in 0..<2 { try store.write(session.archive(), key: UUID().uuidString, draft: true) }
    let changeCount = Clipboard.defaultPasteboard.changeCount
    coordinator.offerRecovery(store: store) { prompts += 1; return false }
    #expect(prompts == 1 && coordinator.openEditorCount == 0)
    #expect(store.draftIDs().isEmpty)
    #expect(Clipboard.defaultPasteboard.changeCount == changeCount)
  }

  @Test func acceptingRecoveryRestoresEditableCanvasAndUndoWithoutCopying() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.P0Restore.\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CanvasDocumentStore(root: root), coordinator = AnnotationEditorCoordinator()
    let session = AnnotationSession(image: try fixture()), id = UUID()
    session.add(AnnotationMark(tool: .text, points: [CGPoint(x: 20, y: 20)], text: "P0 restored draft"))
    try store.write(session.archive(), key: id.uuidString, draft: true)
    let changeCount = Clipboard.defaultPasteboard.changeCount
    coordinator.offerRecovery(store: store)
    let restored = try #require(coordinator.captureTarget)
    defer { restored.window?.close() }
    #expect(coordinator.openEditorCount == 1 && restored.draftID == id)
    #expect(restored.session.document == session.document && restored.session.undoManager.canUndo)
    #expect(Clipboard.defaultPasteboard.changeCount == changeCount)
  }

  @Test func defaultRecoveryRestoresValidDraftsAndDiscardsCorruptDraftsSilently() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.AutoRestore.\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CanvasDocumentStore(root: root), coordinator = AnnotationEditorCoordinator()
    let validSession = AnnotationSession(image: try fixture()), validID = UUID(), corruptID = UUID()
    try store.write(validSession.archive(), key: validID.uuidString, draft: true)
    let corruptURL = root.appending(path: "Drafts/\(corruptID.uuidString).canvas")
    try "corrupted content".write(to: corruptURL, atomically: true, encoding: .utf8)
    #expect(store.draftIDs().count == 2)

    coordinator.offerRecovery(store: store)
    let restored = try #require(coordinator.captureTarget)
    defer { restored.window?.close() }
    #expect(coordinator.openEditorCount == 1 && restored.draftID == validID)
    #expect(!store.draftIDs().contains(corruptID))
  }

  @Test func editorWindowDeliversMouseEventsToNativeViews() throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    let view = MouseEventView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
    window.contentViewController = nil
    window.contentView = view
    window.orderFront(nil)
    let point = view.convert(CGPoint(x: 100, y: 100), to: nil)
    let types: [NSEvent.EventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
    for type in types {
      let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1))
      window.sendEvent(event)
    }
    #expect(view.received == types)
    #expect(!controller.session.isSpaceHeld)
  }

  @Test func editorWindowSpaceKeyRoutingStillEnablesAndEndsPanning() throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
      window.sendEvent(event)
      #expect(controller.session.isSpaceHeld == (type == .keyDown))
    }
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle])
  func shapeFillRendersInsideTheStrokeAndSurvivesArchiveAndDuplicate(_ tool: AnnotationTool) throws {
    let image = try fixture()
    let session = AnnotationSession(image: image)
    let renderer = AnnotationRenderer()
    let shape = AnnotationMark(tool: tool, points: [CGPoint(x: 60, y: 40), CGPoint(x: 160, y: 120)], width: 4)
    session.add(shape)
    let original = try pixels(renderer.render(session: session))
    let fill = AnnotationColor(red: 0, green: 0, blue: 1)
    session.setShapeFill(fill, for: .select)
    let rendered = try renderer.render(session: session)
    let filled = try pixels(rendered)
    func rgba(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
      let offset = (y * image.width + x) * 4
      return Array(bytes[offset..<offset + 4])
    }
    #expect(rgba(original, 110, 80) == [255, 255, 255, 255])
    #expect(rgba(filled, 110, 80) == [0, 0, 255, 255])
    #expect(rgba(filled, 60, 80) == rgba(original, 60, 80))
    #expect(rgba(filled, 61, 41) == rgba(original, 61, 41))

    session.setMagnification(2, for: shape.id)
    #expect(try rgba(pixels(renderer.render(session: session)), 110, 80) == [255, 255, 255, 255])
    session.setMagnification(nil, for: shape.id)
    #expect(try pixels(renderer.render(session: session)) == filled)

    session.duplicateSelection(by: CGSize(width: 10, height: 10))
    let restored = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self,
      from: PropertyListEncoder().encode(session.archive())))
    #expect(restored.marks.map(\.fillColor) == [fill, fill])
    let legacy = try JSONDecoder().decode(AnnotationMark.self, from: JSONEncoder().encode(shape))
    #expect(legacy.fillColor == nil)
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle])
  func rainbowShapeFillRendersHorizontalStripesAndSurvivesArchiveAndDuplicate(_ tool: AnnotationTool) throws {
    let image = try fixture()
    let session = AnnotationSession(image: image)
    let renderer = AnnotationRenderer()
    let shape = AnnotationMark(tool: tool, points: [CGPoint(x: 60, y: 30), CGPoint(x: 160, y: 114)], width: 4)
    session.add(shape)
    let original = try pixels(renderer.render(session: session))
    session.setShapeFill(.rainbow, for: .select)
    let rendered = try renderer.render(session: session)
    let filled = try pixels(rendered)
    func rgba(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
      let offset = (y * image.width + x) * 4
      return Array(bytes[offset..<offset + 4])
    }
    let bands = AnnotationColor.rainbowBands
    #expect(bands.count == 7)
    var sampledColors: [String] = []
    for index in bands.indices {
      let sampleY = 30 + index * 12 + 6
      let hex = try #require(ColorSampling.hex(image: rendered, point: CGPoint(x: 110, y: sampleY)))
      #expect(hex == bands[index].hexString)
      sampledColors.append(hex)
    }
    #expect(Set(sampledColors).count == bands.count)
    #expect(rgba(filled, 60, 72) == rgba(original, 60, 72))
    #expect(rgba(filled, 61, 31) == rgba(original, 61, 31))

    session.setMagnification(2, for: shape.id)
    #expect(try rgba(pixels(renderer.render(session: session)), 110, 72) == [255, 255, 255, 255])
    session.setMagnification(nil, for: shape.id)
    #expect(try pixels(renderer.render(session: session)) == filled)

    session.duplicateSelection(by: CGSize(width: 10, height: 10))
    let restored = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self,
      from: PropertyListEncoder().encode(session.archive())))
    #expect(restored.marks.map(\.fillColor) == [.rainbow, .rainbow])
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle])
  func shapeSupportsZeroStrokeWidthWithoutDrawingBorder(_ tool: AnnotationTool) throws {
    let image = try fixture()
    let session = AnnotationSession(image: image)
    let renderer = AnnotationRenderer()
    let fill = AnnotationColor(red: 0, green: 0, blue: 1)
    let shape = AnnotationMark(
      tool: tool,
      points: [CGPoint(x: 60, y: 40), CGPoint(x: 160, y: 120)],
      color: .red,
      width: 6,
      fillColor: fill
    )
    session.add(shape)
    let withBorder = try renderer.render(session: session)
    #expect(ColorSampling.hex(image: withBorder, point: CGPoint(x: 110, y: 40)) == AnnotationColor.red.hexString)

    session.setStrokeWidth(0, for: tool)
    #expect(session.marks.first?.width == 0)
    #expect(session.strokeWidth(for: tool) == 0)
    let withoutBorder = try renderer.render(session: session)
    #expect(ColorSampling.hex(image: withoutBorder, point: CGPoint(x: 110, y: 80)) == fill.hexString)
    #expect(ColorSampling.hex(image: withoutBorder, point: CGPoint(x: 110, y: 40)) != AnnotationColor.red.hexString)
    #expect(ColorSampling.hex(image: withoutBorder, point: CGPoint(x: 110, y: 38)) == "#FFFFFF")

    let restored = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self,
      from: PropertyListEncoder().encode(session.archive())))
    #expect(restored.marks.first?.width == 0)
  }

  @Test func magnifierRetainsEditableShapeAcrossArchiveCopyAndDisable() throws {
    let session = AnnotationSession(image: try fixture())
    let shape = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 60, y: 40), CGPoint(x: 160, y: 120)])
    session.add(shape)
    session.setMagnification(2, for: shape.id)
    session.select(shape.id)
    session.duplicateSelection(by: CGSize(width: 10, height: 10))
    #expect(session.marks.count == 2)
    #expect(session.marks.allSatisfy { $0.resolvedMagnification == 2 })
    let restored = try AnnotationSession(archive: PropertyListDecoder().decode(CanvasArchive.self,
      from: PropertyListEncoder().encode(session.archive())))
    #expect(restored.marks.map(\.magnification) == session.marks.map(\.magnification))
    session.setMagnification(nil, for: shape.id)
    #expect(session.marks.first?.resolvedMagnification == nil)
    #expect(session.marks.first?.points == shape.points)
    let legacy = try JSONDecoder().decode(AnnotationMark.self, from: JSONEncoder().encode(shape))
    #expect(legacy.magnification == nil)
  }

  @Test func magnifierScaleBoundsAndTransformedShapeRemainIndependent() throws {
    let session = AnnotationSession(image: try fixture())
    let shape = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 60, y: 40), CGPoint(x: 160, y: 120)])
    session.add(shape); session.select(shape.id)
    session.setMagnification(10, for: shape.id)
    #expect(session.marks[0].magnification == 4)
    session.setMagnification(0, for: shape.id)
    #expect(session.marks[0].magnification == 1.5)
    session.setMagnification(.nan, for: shape.id)
    #expect(session.marks[0].magnification == 1.5)
    session.setMagnification(2.3, for: shape.id)
    session.transformSelection(scale: 1.2, rotation: 30)
    #expect(session.marks[0].magnification == 2.3)
    #expect(session.marks[0].rotation == 30)
    #expect(abs(session.marks[0].rect.width - 120) < 0.01)
    let archive = try session.archive()
    var invalid = session.document
    invalid.marks[0].magnification = 8
    #expect(throws: (any Error).self) {
      try CanvasArchive(primaryID: archive.primaryID, resources: archive.resources, timeline: [invalid], index: 0).validated()
    }
  }

  @Test(arguments: [AnnotationTool.rectangle, .circle])
  func magnifierSamplesLaterRedactionsAndInvalidatesCachedComposition(tool: AnnotationTool) throws {
    let image = try fixture(), renderer = AnnotationRenderer()
    var lens = AnnotationMark(tool: tool, points: [CGPoint(x: 60, y: 40), CGPoint(x: 160, y: 120)], width: 2)
    lens.magnification = 2
    var redaction = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 100, y: 70), CGPoint(x: 110, y: 90)])
    redaction.solidRedaction = true
    func red(_ image: CGImage, _ x: Int, _ y: Int) throws -> UInt8 { try pixels(image)[(y * image.width + x) * 4] }
    let baseline = try renderer.render(image: image, marks: [redaction])
    let result = try renderer.render(image: image, marks: [lens, redaction])
    #expect(try red(baseline, 95, 80) == 255)
    #expect(try red(result, 95, 80) == 0, "Later redaction must be magnified, never its original text")
    #expect(try red(result, 40, 80) == red(baseline, 40, 80))
    if tool == .circle { #expect(try red(result, 62, 42) == red(baseline, 62, 42)) }
    let changed = try renderer.render(image: image, marks: [lens])
    #expect(try red(changed, 95, 80) == 255)
    lens.points = [CGPoint(x: 80, y: 40), CGPoint(x: 180, y: 120)]
    let moved = try renderer.render(image: image, marks: [lens, redaction])
    #expect(try red(moved, 95, 80) == 255)
  }

  @Test func overlappingMagnifiersDoNotSampleEachOtherAndExportMatchesPreview() throws {
    let image = try fixture(checker: true)
    var first = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 50, y: 40), CGPoint(x: 150, y: 120)])
    first.magnification = 2; first.rotation = 25
    var second = AnnotationMark(tool: .circle, points: [CGPoint(x: 80, y: 45), CGPoint(x: 180, y: 115)])
    second.magnification = 3
    let renderer = AnnotationRenderer()
    let both = try renderer.render(image: image, marks: [first, second])
    let alone = try renderer.render(image: image, marks: [second])
    let a = try pixels(both), b = try pixels(alone)
    for y in 65..<95 { for x in 110..<150 {
      let offset = (y * both.width + x) * 4
      #expect(Array(a[offset..<offset + 4]) == Array(b[offset..<offset + 4]))
    } }
    let session = AnnotationSession(image: image)
    session.add(first); session.add(second)
    let label = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 110, y: 65), CGPoint(x: 140, y: 95)])
    session.add(label)
    #expect(Array(session.annotationHits(at: CGPoint(x: 125, y: 80)).prefix(2)) == [.mark(second.id), .mark(first.id)])
    session.select(label.id); session.deleteSelection()
    let exported = try renderer.render(session: session)
    #expect(try pixels(exported) == pixels(both))
    let decoded = try AnnotationEditorCoordinator.decode(AnnotationRenderer.pngData(for: exported))
    #expect(try pixels(decoded) == pixels(exported))
    var document = session.document
    document.crop = CGRect(x: 30, y: 20, width: 160, height: 120)
    document.padding = 10
    let cropped = try renderer.render(image: image, document: document)
    #expect(cropped.width == 180 && cropped.height == 140)
  }

  private func fixture(checker: Bool = false, width: Int = 240, height: Int = 160) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    if checker {
      for y in stride(from: 0, to: height, by: 4) {
        for x in stride(from: 0, to: width, by: 4) {
          context.setFillColor((x / 4 + y / 4) % 2 == 0 ? NSColor.white.cgColor : NSColor.black.cgColor)
          context.fill(CGRect(x: x, y: y, width: 4, height: 4))
        }
      }
    } else {
      context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      context.setFillColor(NSColor.blue.cgColor); context.fill(CGRect(x: 0, y: 0, width: min(30, width), height: min(30, height)))
      context.setFillColor(NSColor.red.cgColor); context.fill(CGRect(x: 0, y: max(0, height - 30), width: min(30, width), height: min(30, height)))
      context.clear(CGRect(x: max(0, width - 30), y: 0, width: min(30, width), height: min(30, height)))
    }
    return try #require(context.makeImage())
  }
  private func addingForeground(to source: CGImage, rect: CGRect) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
    context.translateBy(x: 0, y: CGFloat(source.height)); context.scaleBy(x: 1, y: -1)
    context.setFillColor(NSColor.magenta.cgColor); context.fill(rect)
    return try #require(context.makeImage())
  }
  private func pixels(_ image: CGImage) throws -> [UInt8] {
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = try #require(context.data)
    return Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
  }

  @Test func preservesSourceOrientationDimensionsAlphaAndPNGDecode() throws {
    let image = try fixture(), renderer = AnnotationRenderer()
    let result = try renderer.render(image: image, marks: [])
    let reusesSource = result === image
    #expect(reusesSource, "An unchanged sRGB image should not allocate another full-size bitmap")
    #expect(result.width == 240 && result.height == 160)
    #expect(try pixels(result) == pixels(image))
    let data = try renderer.png(image: image, marks: [])
    let decoded = try AnnotationEditorCoordinator.decode(data)
    #expect(try pixels(decoded) == pixels(image))
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    #expect(CGImageSourceGetCount(source) == 1)
  }

  @Test func drawingExpansionPreservesOriginalPixelsAndSurvivesUndoAndArchive() throws {
    let source = try fixture(width: 120, height: 80)
    let session = AnnotationSession(image: source)
    let renderer = AnnotationRenderer()
    let original = AnnotationMark(tool: .line, points: [CGPoint(x: 55, y: 20), CGPoint(x: 70, y: 20)])
    session.add(original)
    let before = session.document
    let added = AnnotationMark(tool: .rectangle, points: [CGPoint(x: -14, y: -11), CGPoint(x: 30, y: 25)], width: 4)
    session.add(added)

    #expect(session.bounds.size == CGSize(width: 136, height: 93))
    #expect(session.imageLayers.first?.frame.origin == CGPoint(x: 16, y: 13))
    #expect(session.marks.first?.points.first == CGPoint(x: 71, y: 33))
    #expect(session.bounds.contains(try #require(session.marks.last).hitBounds))

    let output = try renderer.render(session: session)
    let bytes = try pixels(output)
    let topExtension = (1 * output.width + 60) * 4
    let leftExtension = (60 * output.width + 1) * 4
    let sourceTopLeft = (14 * output.width + 17) * 4
    let clear = (83 * output.width + 126) * 4
    #expect(Array(bytes[topExtension..<(topExtension + 4)]) == [255, 255, 255, 255])
    #expect(Array(bytes[leftExtension..<(leftExtension + 4)]) == Array(bytes[sourceTopLeft..<(sourceTopLeft + 4)]))
    #expect(bytes[clear + 3] == 0)

    let archive = try JSONEncoder().encode(session.archive())
    let reopened = try AnnotationSession(archive: JSONDecoder().decode(CanvasArchive.self, from: archive))
    #expect(try pixels(renderer.render(session: reopened)) == bytes)

    session.undoManager.undo()
    #expect(session.document == before && session.bounds.size == CGSize(width: 120, height: 80))
    session.undoManager.redo()
    #expect(try pixels(renderer.render(session: session)) == bytes)
  }

  @Test func textExpansionUsesTheBubbleIncludingItsTailAndRejectsOversizedDrawing() throws {
    let session = AnnotationSession(image: try fixture(width: 120, height: 80))
    session.updateViewport(size: session.bounds.size, backingScale: 1)
    session.applyInitialZoom(1)
    let bubble = session.makeTextBubble(text: "First line\nSecond line", at: CGPoint(x: 100, y: 65), wrapWidth: 90)
    session.add(bubble)
    let initialHeight = session.bounds.height
    #expect(initialHeight > 80 && session.bounds.width > 120)
    #expect(session.zoom == 0)
    #expect(session.bounds.contains(try #require(session.marks.first).hitBounds))
    session.editText(id: bubble.id, text: "First line\nSecond line\nThird line\nFourth line")
    #expect(session.bounds.height > initialHeight)
    #expect(session.bounds.contains(try #require(session.marks.first).hitBounds))

    let before = session.document
    session.add(AnnotationMark(tool: .line, points: [.zero, CGPoint(x: 32_768, y: 80)]))
    #expect(session.document == before && !session.message.isEmpty)
  }

  @Test func uneditedWideGamutImageStillUsesSRGBExportConversion() throws {
    let context = try #require(CGContext(data: nil, width: 24, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: [1, 0.3, 0.1, 1])!)
    context.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
    let image = try #require(context.makeImage())
    let output = try AnnotationRenderer().render(image: image, document: AnnotationDocument())
    let converted = output !== image
    #expect(converted)
    #expect(output.colorSpace?.name == CGColorSpace.sRGB)
  }

  @Test(arguments: [AnnotationTool.arrow, .rectangle, .circle, .line, .text, .highlighter, .step])
  func coreToolsChangePixelsWithoutChangingOriginal(_ tool: AnnotationTool) throws {
    let image = try fixture(), before = try pixels(image)
    let mark = AnnotationMark(tool: tool, points: [CGPoint(x: 60, y: 50), CGPoint(x: 170, y: 100)],
                              width: 6, text: "备注 NOTE", number: 12)
    let output = try AnnotationRenderer().render(image: image, marks: [mark])
    let after = try pixels(output)
    #expect(after != before)
    #expect(try pixels(image) == before)
    // Two distinct orientation landmarks and transparency lie outside all marks.
    for offset in [0, (159 * 240) * 4, (159 * 240 + 239) * 4] {
      #expect(Array(after[offset..<offset + 4]) == Array(before[offset..<offset + 4]))
    }
  }

  @Test(arguments: [AnnotationTool.blur, .pixelate, .erase])
  func redactionIsFlattenedAndConfinedToSelectedPixels(_ tool: AnnotationTool) throws {
    let background = try fixture(checker: true), renderer = AnnotationRenderer()
    let image = tool == .erase ? try addingForeground(to: background, rect: CGRect(x: 60, y: 55, width: 100, height: 40)) : background
    let mark = AnnotationMark(tool: tool, points: [CGPoint(x: 40, y: 40), CGPoint(x: 190, y: 120)], width: 6)
    let before = try pixels(image)
    let output = try renderer.render(image: image, marks: [mark]), after = try pixels(output)
    var changed = 0
    for y in 0..<160 {
      for x in 0..<240 {
        let offset = (y * 240 + x) * 4
        let equal = Array(before[offset..<offset + 4]) == Array(after[offset..<offset + 4])
        if x < 40 || x >= 190 || y < 40 || y >= 120 { #expect(equal) }
        else if !equal { changed += 1 }
      }
    }
    #expect(changed > 1000)
    let decoded = try AnnotationEditorCoordinator.decode(renderer.png(image: image, marks: [mark]))
    #expect(try pixels(decoded) == after)
    #expect(try pixels(image) == before)
  }

  @Test func undoRedoMoveDeleteAndExportCheckpoint() throws {
    let session = AnnotationSession(image: try fixture())
    var first = AnnotationMark(tool: .arrow, points: [CGPoint(x: 40, y: 40), CGPoint(x: 90, y: 80)])
    first.imageID = session.primaryID
    session.add(first)
    #expect(session.hasUnsavedChanges && session.undoManager.canUndo)
    session.markExported()
    session.move(first.id, by: CGSize(width: 1000, height: -1000))
    let imageOrigin = session.imageLayers[0].frame.origin
    #expect(session.marks[0].rect == first.rect.offsetBy(dx: 1000 + imageOrigin.x, dy: -1000 + imageOrigin.y))
    #expect(session.bounds.contains(session.marks[0].drawingHitBounds))
    #expect(session.bounds.width > 240 && imageOrigin.y > 0)
    session.undoManager.undo()
    #expect(session.marks == [first] && !session.hasUnsavedChanges)
    session.undoManager.redo()
    #expect(session.marks != [first] && session.hasUnsavedChanges)
    session.selectedID = first.id
    session.deleteSelection()
    #expect(session.marks.isEmpty)
    session.undoManager.undo()
    #expect(session.marks.count == 1)
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 100, y: 80)], number: session.nextStepNumber))
    #expect(session.nextStepNumber == 2)
    session.undoManager.undo()
    #expect(session.nextStepNumber == 1)
  }

  @Test func rejectsEmptyGesturesAndText() throws {
    let session = AnnotationSession(image: try fixture())
    session.add(AnnotationMark(tool: .arrow, points: [.zero, .zero]))
    session.add(AnnotationMark(tool: .pixelate, points: [.zero, CGPoint(x: 30, y: 0)]))
    session.add(AnnotationMark(tool: .text, points: [.zero], text: "  \n"))
    #expect(session.marks.isEmpty && !session.undoManager.canUndo)
    #expect(session.clamped(CGPoint(x: -2, y: 300)) == CGPoint(x: 0, y: 160))
  }

  @Test func inlineTextCommandReturnAddsLineAndEscapeCommitsOnce() throws {
    let session = AnnotationSession(image: try fixture()); session.tool = .text
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let point = canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
    let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseDown(with: event)
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.string = "first"; editor.setSelectedRange(NSRange(location: 5, length: 0)); field.stringValue = "first"
    // ⌘Return is routed to the session's newline hook by the editor window.
    #expect(session.insertNewlineInPendingText?() == true)
    #expect(editor.string == "first\n" && session.marks.isEmpty)
    editor.insertText("second", replacementRange: editor.selectedRange())
    field.stringValue = editor.string
    #expect(canvas.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    #expect(canvas.subviews.isEmpty && session.marks.count == 1)
    #expect(session.marks[0].text == "first\nsecond" && session.marks[0].fontSize == session.scaleMetrics.defaultFontSize())
    canvas.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
    session.commitPendingText?()
    #expect(session.marks.count == 1)
    session.undoManager.undo(); #expect(session.marks.isEmpty)
  }

  @Test func inlineTextPlainReturnCommitsAndSwitchesToSelect() throws {
    let session = AnnotationSession(image: try fixture()); session.tool = .text
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { window.close() }
    let point = canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
    canvas.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.string = "done"; field.stringValue = "done"
    #expect(canvas.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(session.marks.count == 1 && session.marks[0].text == "done")
    #expect(!session.isEditingAnnotation && session.tool == .select && canvas.subviews.isEmpty)
  }

  @Test func windowCommandReturnInsertsNewlineAndEscapeDismissesStylePanelFirst() throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let session = controller.session, window = try #require(controller.window)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    window.contentViewController = nil; window.contentView = canvas
    defer { window.close() }
    #expect(window.windowController === controller)
    session.tool = .text
    let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    canvas.mouseDown(with: click)
    let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.string = "COMMAND"; editor.setSelectedRange(NSRange(location: 7, length: 0)); field.stringValue = "COMMAND"
    let newline = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
      context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    #expect(session.isEditingAnnotation)
    window.sendEvent(newline)
    #expect(session.marks.isEmpty && session.isEditingAnnotation && editor.string == "COMMAND\n")
    editor.insertText("RETURN", replacementRange: editor.selectedRange()); field.stringValue = editor.string
    #expect(canvas.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(session.marks.count == 1 && session.marks[0].text == "COMMAND\nRETURN" && !session.isEditingAnnotation && session.tool == .select)
    var dismissals = 0, closes = 0
    session.dismissStylePanel = { dismissals += 1; return true }; session.onEscape = { closes += 1 }
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    window.sendEvent(escape)
    #expect(dismissals == 1 && closes == 0 && session.selectedID != nil)
  }

  @Test func tabOutsideEyedropperMovesNativeFocusWithoutCopying() throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let session = controller.session, window = try #require(controller.window)
    window.contentViewController = nil
    let root = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.frame = CGRect(x: 0, y: 50, width: 600, height: 350)
    let field = NSTextField(frame: CGRect(x: 10, y: 10, width: 200, height: 26))
    root.addSubview(canvas); root.addSubview(field); window.contentView = root
    window.autorecalculatesKeyViewLoop = false; canvas.nextKeyView = field; field.nextKeyView = canvas
    defer { window.close() }
    session.hoveredHex = "#123456"
    window.makeFirstResponder(canvas)
    let before = Clipboard.defaultPasteboard.changeCount
    let tab = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
      windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
    window.sendEvent(tab)
    #expect(field.currentEditor() != nil)
    #expect(Clipboard.defaultPasteboard.changeCount == before)
  }

  @Test func editorDisablesTabbingAndMinimizingAndCommandDCopiesThenPastes() throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let oldOCR = Preferences[.ocrModuleEnabled]
    Preferences[.ocrModuleEnabled] = false
    defer { Preferences[.ocrModuleEnabled] = oldOCR }
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let session = controller.session, window = try #require(controller.window)
    defer { window.close() }
    #expect(window.tabbingMode == .disallowed)
    #expect(window.standardWindowButton(.miniaturizeButton)?.isEnabled != true)
    let minimize = NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    #expect(!window.validateMenuItem(minimize))
    window.performMiniaturize(nil)
    #expect(!window.isMiniaturized)
    window.miniaturize(nil)
    #expect(!window.isMiniaturized)
    session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 50, y: 50)], number: 6))
    let before = session.marks[0], changeCount = board.changeCount
    window.makeFirstResponder(window.contentView)
    let duplicate = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1,
      windowNumber: window.windowNumber, context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2))
    window.sendEvent(duplicate)
    #expect(session.marks.count == 2 && session.marks[0] == before && session.marks[1].number == 6)
    #expect(board.changeCount > changeCount)
    #expect(board.data(forType: .png) != nil)
    let key = try #require(board.string(forType: AnnotationExport.editableObjectsType))
    defer {
      if let copied = History.shared.items.first(where: { $0.item.imageAsset?.fingerprint == key }) { History.shared.delete(copied) }
    }
    let archive = try #require(try CanvasDocumentStore.shared.read(key: key))
    #expect(archive.timeline[archive.index].marks.map(\.id) == [before.id])
    session.undoManager.undo(); #expect(session.marks == [before])
  }

  @Test func closingPersistsWindowSizeForTheNextIndependentEditor() throws {
    let key = AnnotationWindowController.savedWindowFrameKey, previous = Preferences[AnnotationWindowController.savedWindowFrameKey]
    defer { Preferences[key] = previous }
    let first = AnnotationWindowController(image: try fixture(width: 1200, height: 800), onClose: {})
    let window = try #require(first.window)
    let size = window.frame.size
    let minimum = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).size
    window.setFrame(CGRect(origin: window.frame.origin, size: CGSize(width: max(minimum.width + 100, size.width - 20), height: max(minimum.height + 80, size.height - 10))), display: false)
    let remembered = window.frame.size
    window.close()
    #expect(NSRectFromString(Preferences[key]).size == remembered)
    let next = AnnotationWindowController(image: try fixture(width: 1200, height: 800), onClose: {})
    defer { next.window?.close() }
    #expect(next.window?.frame.size == remembered)
    #expect(next.window?.tabbingMode == .disallowed)
  }

  @Test func selectedColorAndWidthApplyWithUndo() throws {
    let session = AnnotationSession(image: try fixture())
    var mark = AnnotationMark(tool: .line, points: [CGPoint(x: 60, y: 60), CGPoint(x: 180, y: 60)])
    mark.imageID = session.primaryID
    session.add(mark)
    session.tool = .select
    session.select(mark.id)
    session.color = AnnotationColor(red: 0, green: 0, blue: 1)
    session.strokeWidth = 12
    session.updateSelectedStyle(color: session.color, width: session.strokeWidth)
    let output = try AnnotationRenderer().render(image: session.image, marks: session.marks)
    let bytes = try pixels(output)
    // The exported pixel buffer uses a top-left origin, just like annotation coordinates.
    let offset = (60 * 240 + 100) * 4
    #expect(bytes[offset] == 0 && bytes[offset + 1] == 0 && bytes[offset + 2] == 255)
    #expect(session.marks[0].width == 12)
    session.undoManager.undo()
    #expect(session.marks == [mark])
    #expect(session.color == mark.color && session.strokeWidth == mark.width)
    session.undoManager.redo()
    #expect(session.color == session.marks[0].color && session.strokeWidth == session.marks[0].width)
    #expect(session.strokeWidth == 12)
  }

  @Test func currentToolPropertyAdjustmentsUpdateMatchingDrawnAnnotation() throws {
    let session = AnnotationSession(image: try fixture())

    // 1. Rectangle: drawing and immediately adjusting tool color/width while tool is active
    session.tool = .rectangle
    let rectMark = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 20, y: 20), CGPoint(x: 100, y: 80)], color: .red, width: 3)
    session.add(rectMark)
    #expect(session.selectedID == rectMark.id)
    #expect(session.marks[0].color == .red && session.marks[0].width == 3)

    let green = AnnotationColor(red: 0, green: 1, blue: 0)
    session.setColor(green)
    #expect(session.marks[0].color == green)

    session.setStrokeWidth(8)
    #expect(session.marks[0].width == 8)

    // 2. Text: drawing and adjusting font size / color while text tool is active
    session.tool = .text
    let textMark = AnnotationMark(tool: .text, points: [CGPoint(x: 30, y: 30)], text: "Sample", fontSize: 20)
    session.add(textMark)
    #expect(session.selectedID == textMark.id)

    session.setFontSize(48)
    #expect(session.marks[1].fontSize == 48)

    let blue = AnnotationColor(red: 0, green: 0, blue: 1)
    session.setColor(blue)
    #expect(session.marks[1].color == blue)

    // 3. Spotlight: adjusting shape while spotlight tool is active
    session.tool = .spotlight
    let spotMark = AnnotationMark(tool: .spotlight, points: [CGPoint(x: 40, y: 40), CGPoint(x: 90, y: 90)])
    session.add(spotMark)
    #expect(session.selectedID == spotMark.id)
    #expect(session.marks[2].spotlightShape == .rectangle)

    session.spotlightShape = .circle
    #expect(session.marks[2].spotlightShape == .circle)

    // 4. Tool isolation: switching to arrow tool and modifying arrow stroke width does NOT affect rectangle
    session.tool = .arrow
    session.setStrokeWidth(25, for: .arrow)
    #expect(session.marks[0].width == 8)
  }

  @Test func photosExportUnavailablePreservesEditsWithoutClosingOrCopying() throws {
    let session = AnnotationSession(image: try fixture())
    session.add(AnnotationMark(tool: .arrow, points: [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 80)]))
    var closed = false
    let controller = AnnotationWindowController(session: session, onClose: { closed = true })
    defer { controller.window?.close() }
    let clipboardCount = Clipboard.defaultPasteboard.changeCount
    controller.makePhotosService = { nil }
    controller.saveToPhotos()
    #expect(!closed && !session.isSavingToPhotos && session.hasUnsavedChanges)
    #expect(Clipboard.defaultPasteboard.changeCount == clipboardCount)
    #expect(session.message == NSLocalizedString("Photos is unavailable. Save the image to a file instead.", comment: ""))
    #expect(NSImage(systemSymbolName: "photo.badge.arrow.down", accessibilityDescription: nil) != nil)
  }

  @Test func photosExportCopiesToClipboardClosesCanvasAndCleansUpDetachedExport() throws {
    let session = AnnotationSession(image: try fixture())
    session.add(AnnotationMark(tool: .arrow, points: [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 80)]))
    var closed = false
    let controller = AnnotationWindowController(session: session, onClose: { closed = true })
    let manager = PhotosExportManager()
    controller.photosExportManager = manager
    var performed = false
    let service = NSSharingService(title: "Test Photos", image: NSImage(), alternateImage: nil) {
      performed = true
    }
    controller.makePhotosService = { service }
    let clipboardCount = Clipboard.defaultPasteboard.changeCount
    controller.saveToPhotos()
    #expect(closed)
    #expect(performed)
    #expect(!session.hasUnsavedChanges)
    #expect(Clipboard.defaultPasteboard.changeCount > clipboardCount)
    #expect(manager.activeCount == 1)
    manager.sharingService(service, didShareItems: [])
    #expect(manager.activeCount == 0)
  }

  @Test func photosExportManagerCleansUpOnFailureAndTimeout() async throws {
    let manager = PhotosExportManager()
    let file1 = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-Photos-Test-\(UUID().uuidString).png")
    try Data([1, 2, 3]).write(to: file1)
    let service1 = NSSharingService(title: "Test Photos 1", image: NSImage(), alternateImage: nil) {}
    manager.export(file: file1, using: service1)
    #expect(manager.activeCount == 1)
    manager.sharingService(service1, didFailToShareItems: [], error: CocoaError(.userCancelled))
    #expect(manager.activeCount == 0)
    #expect(!FileManager.default.fileExists(atPath: file1.path))

    let file2 = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-Photos-Test-\(UUID().uuidString).png")
    try Data([1, 2, 3]).write(to: file2)
    let service2 = NSSharingService(title: "Test Photos 2", image: NSImage(), alternateImage: nil) {}
    manager.export(file: file2, using: service2, timeout: .milliseconds(30))
    #expect(manager.activeCount == 1)
    try await Task.sleep(for: .milliseconds(80))
    #expect(manager.activeCount == 0)
    #expect(!FileManager.default.fileExists(atPath: file2.path))
  }

  @Test func failedSaveKeepsEditsAndRetryCopiesAndClosesCanvas() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.SaveRetry.\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var closed = false
    let controller = AnnotationWindowController(image: try fixture(), onClose: { closed = true })
    let board = Clipboard.defaultPasteboard
    let initialChangeCount = board.changeCount
    controller.session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 90, y: 80)]))
    controller.session.setCrop(CGRect(x: 20, y: 20, width: 180, height: 120))
    controller.session.setFrame(padding: 16)
    let document = controller.session.document
    #expect(!controller.completeSaveToFolder(to: root))
    #expect(!closed)
    #expect(controller.session.document == document && controller.session.hasUnsavedChanges)
    #expect(board.changeCount == initialChangeCount)

    let output = root.appending(path: "retry.png")
    let item = try controller.writePNG(to: output)
    defer { History.shared.delete(History.shared.items.first(where: { $0.item.persistentModelID == item.persistentModelID })) }
    #expect(!controller.session.hasUnsavedChanges)
    #expect(FileManager.default.fileExists(atPath: output.path))
    let decoded = try AnnotationEditorCoordinator.decode(Data(contentsOf: output))
    #expect(decoded.width == 212 && decoded.height == 152)
    #expect(item.imageAsset != nil)
    #expect(item.numberOfCopies == 1)
    #expect(board.changeCount > initialChangeCount)

    let output2 = root.appending(path: "retry-close.png")
    let countBeforeCloseSave = board.changeCount
    #expect(controller.completeSaveToFolder(to: output2))
    #expect(closed)
    #expect(FileManager.default.fileExists(atPath: output2.path))
    #expect(board.changeCount > countBeforeCloseSave)
  }

  @Test func sharedHistoryCopyShortcutTargetsOnlyTheForegroundEditor() throws {
    let first = AnnotationWindowController(image: try fixture(), onClose: {})
    let second = AnnotationWindowController(image: try fixture(checker: true), onClose: {})
    let settings = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    settings.isReleasedWhenClosed = false
    defer { first.window?.close(); second.window?.close(); settings.close() }
    let shortcut = HotKeys.Shortcut(.c, modifiers: [.command, .shift])
    #expect(AnnotationWindowController.editorForHistoryShortcut(shortcut,
      keyWindow: first.window, applicationIsActive: true) === first)
    #expect(AnnotationWindowController.editorForHistoryShortcut(shortcut,
      keyWindow: second.window, applicationIsActive: true) === second)
    #expect(AnnotationWindowController.editorForHistoryShortcut(shortcut,
      keyWindow: first.window, applicationIsActive: false) == nil)
    #expect(AnnotationWindowController.editorForHistoryShortcut(shortcut,
      keyWindow: settings, applicationIsActive: true) == nil)
    #expect(AnnotationWindowController.editorForHistoryShortcut(shortcut,
      keyWindow: nil, applicationIsActive: true) == nil)
  }

  @Test func customizedOrClearedHistoryShortcutsKeepTheirExistingAction() throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    defer { controller.window?.close() }
    let shortcuts: [HotKeys.Shortcut?] = [nil,
      .init(.a, modifiers: [.command, .shift]),
      .init(.c, modifiers: .command),
      .init(.c, modifiers: [.command, .shift, .option]),
      .init(.c, modifiers: [.command, .control, .shift])]
    for shortcut in shortcuts {
      #expect(AnnotationWindowController.editorForHistoryShortcut(shortcut,
        keyWindow: controller.window, applicationIsActive: true) == nil)
    }
  }

  @Test func cropPreservesTopLeftCoordinatesAndTransformsMarks() throws {
    let image = try fixture(), renderer = AnnotationRenderer()
    let top = try renderer.render(image: image, document: AnnotationDocument(crop: CGRect(x: 0, y: 0, width: 30, height: 30)))
    let bottom = try renderer.render(image: image, document: AnnotationDocument(crop: CGRect(x: 0, y: 130, width: 30, height: 30)))
    #expect(top.width == 30 && top.height == 30)
    #expect(Array(try pixels(top).prefix(4)) == [255, 0, 0, 255])
    #expect(Array(try pixels(bottom).prefix(4)) == [0, 0, 255, 255])
    let mark = AnnotationMark(tool: .line, points: [CGPoint(x: 40, y: 40), CGPoint(x: 120, y: 40)])
    let document = AnnotationDocument(marks: [mark], crop: CGRect(x: 40, y: 30, width: 80, height: 60))
    let output = try renderer.render(image: image, document: document), bytes = try pixels(output)
    #expect(output.width == 80 && output.height == 60)
    let lineOffset = (10 * 80 + 30) * 4
    #expect(bytes[lineOffset] > 200 && bytes[lineOffset + 1] < 80 && bytes[lineOffset + 2] < 80)
    let plainOffset = (30 * 80 + 30) * 4
    #expect(Array(bytes[plainOffset..<plainOffset + 4]) == [255, 255, 255, 255])
  }

  @Test func paddingBorderShadowAndUndoUseOneDocumentSnapshot() throws {
    let image = try fixture(), renderer = AnnotationRenderer(), session = AnnotationSession(image: try fixture())
    let crop = CGRect(x: 40, y: 30, width: 80, height: 60)
    session.setCrop(crop)
    session.setFrame(padding: 32, border: true, shadow: true)
    let framed = session.document
    let output = try renderer.render(image: image, document: framed)
    #expect(output.width == 208 && output.height == 188)
    #expect(Array(try pixels(output).prefix(4)) == [255, 255, 255, 255])
    let borderOnly = AnnotationDocument(crop: crop, padding: 32, border: true)
    let plainPadding = AnnotationDocument(crop: crop, padding: 32)
    #expect(try pixels(renderer.render(image: image, document: borderOnly)) != pixels(renderer.render(image: image, document: plainPadding)))
    let shadowOnly = try renderer.render(image: image, document: AnnotationDocument(crop: crop, shadow: true))
    let shadowBytes = try pixels(shadowOnly)
    #expect(shadowOnly.width == 144 && shadowOnly.height == 124)
    #expect(stride(from: 3, to: shadowBytes.count, by: 4).contains { shadowBytes[$0] > 0 && shadowBytes[$0] < 255 })
    session.undoManager.undo()
    #expect(session.document.crop == crop && session.document.padding == 0 && !session.document.shadow)
    session.undoManager.undo()
    #expect(session.document == AnnotationDocument())
    session.undoManager.redo(); session.undoManager.redo()
    #expect(session.document == framed)
    session.markExported()
    session.setCrop(nil)
    #expect(session.hasUnsavedChanges)
    session.undoManager.undo()
    #expect(!session.hasUnsavedChanges)
  }

  @Test func closingReleasesSessionRendererAndUndoState() async throws {
    let probes = try autoreleasepool {
      let controller = AnnotationWindowController(image: try fixture(), onClose: {})
      let probes = (Probe(controller.session), Probe(controller.renderer))
      controller.session.add(AnnotationMark(tool: .step, points: [CGPoint(x: 80, y: 60)]))
      controller.session.add(AnnotationMark(tool: .blur, points: [CGPoint(x: 40, y: 40), CGPoint(x: 150, y: 110)]))
      _ = try controller.renderer.render(image: controller.session.image, marks: controller.session.marks)
      controller.session.markExported()
      let colors = NSColorPanel.shared
      colors.orderFront(nil)
      controller.window?.close()
      #expect(!colors.isVisible)
      return probes
    }
    // AppKit/SwiftUI finish invalidated view graphs at a run-loop boundary.
    for _ in 0..<20 {
      if probes.0.value == nil && probes.1.value == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(probes.0.value == nil)
    #expect(probes.1.value == nil)
  }

  @Test func publishesNewImageAndNamedClipboardWithoutReplacingOriginal() throws {
    let history = History(), image = try fixture()
    let board = NSPasteboard(name: .init("local.Firr.annotation.tests.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(pasteboard: board)
    clipboard.stop()
    let original = try AnnotationExport.publish(image: image, copy: false, history: history, clipboard: clipboard)
    defer { for item in Array(history.items) { history.delete(item) } }
    let originalAsset = try #require(original.imageAsset)
    let sourceBytes = try Storage.shared.assets.data(for: originalAsset.originalPath)
    let mark = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 40, y: 40), CGPoint(x: 180, y: 120)])
    let annotated = try AnnotationRenderer().render(image: image, marks: [mark])
    let saved = try AnnotationExport.publish(image: annotated, copy: true, history: history, clipboard: clipboard)
    #expect(saved.persistentModelID != original.persistentModelID)
    #expect(saved.imageAsset?.fingerprint != originalAsset.fingerprint)
    #expect(original.imageAsset == originalAsset)
    #expect(try Storage.shared.assets.data(for: originalAsset.originalPath) == sourceBytes)
    #expect(saved.contents.first?.value == nil)
    #expect(history.items.count == 2 && !clipboard.isMonitoring)
    let copied = try #require(board.data(forType: .png))
    #expect(try pixels(AnnotationEditorCoordinator.decode(copied)) == pixels(annotated))
    #expect(clipboard.changeCount == board.changeCount)
    let savedAgain = try AnnotationExport.publish(image: annotated, copy: false, history: history, clipboard: clipboard)
    #expect(savedAgain.numberOfCopies == 1)
    #expect(history.items.count == 2)
  }

  @Test func circleToolRendersAndDetectsHits() throws {
    let image = try fixture()
    let mark = AnnotationMark(tool: .circle, points: [CGPoint(x: 40, y: 30), CGPoint(x: 160, y: 120)], width: 4)
    let output = try AnnotationRenderer().render(image: image, marks: [mark])
    #expect(try pixels(output) != pixels(image))
    #expect(mark.hitBounds.contains(CGPoint(x: 40, y: 75)))
    #expect(!mark.hitBounds.contains(CGPoint(x: 10, y: 10)))
  }

  @Test func eraseToolRendersPatchAcrossSelection() throws {
    let background = try fixture(checker: true)
    let image = try addingForeground(to: background, rect: CGRect(x: 30, y: 30, width: 40, height: 40))
    let mark = AnnotationMark(tool: .erase, points: [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 80)], width: 16)
    let output = try AnnotationRenderer().render(image: image, marks: [mark])
    #expect(try pixels(output) != pixels(image))
  }

  @Test func flipAndRotateImageWithUndo() throws {
    let image = try fixture()
    let session = AnnotationSession(image: image)
    let initialW = session.image.width
    let initialH = session.image.height

    session.flipImage(horizontal: true)
    #expect(session.image.width == initialW && session.image.height == initialH)
    session.undoManager.undo()
    #expect(session.image.width == initialW)

    session.rotateImage(clockwise: true)
    #expect(session.image.width == initialH && session.image.height == initialW)
    session.undoManager.undo()
    #expect(session.image.width == initialW && session.image.height == initialH)
  }

  @Test(arguments: [AnnotationTool.blur, .pixelate])
  func imageEffectIntensityUpdatesPixelsAndCommitsOncePerGesture(_ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try fixture(checker: true)), renderer = AnnotationRenderer()
    let region = CGRect(x: 20, y: 20, width: 160, height: 110)
    session.tool = tool; session.selectRegion(region); session.setImageEffectIntensity(2); session.activateTool(tool)
    let mark = try #require(session.marks.first), index = session.timelineIndex
    let before = session.document, low = try pixels(renderer.render(session: session))
    #expect(session.selectionRegion == region && mark.resolvedEffectIntensity == 2 && session.tool == tool)
    session.beginImageEffectAdjustment()
    session.setImageEffectIntensity(3)
    let next = try pixels(renderer.render(session: session))
    #expect(next != low)
    session.setImageEffectIntensity(30)
    let high = try pixels(renderer.render(session: session))
    #expect(high != low && high != next)
    #expect(session.document == before && session.timelineIndex == index && session.imageEffectIntensity == 30)
    session.endImageEffectAdjustment()
    #expect(session.marks.count == 1 && session.marks[0].id == mark.id && session.marks[0].resolvedEffectIntensity == 30)
    #expect(session.timelineIndex == index + 1 && session.selectionRegion == region)
    #expect(try pixels(renderer.render(session: session)) == high)
    session.undoManager.undo(); #expect(session.document == before && session.imageEffectIntensity == 2)
    session.undoManager.redo(); #expect(session.marks[0].resolvedEffectIntensity == 30)
    let committed = session.document
    session.beginImageEffectAdjustment(); session.setImageEffectIntensity(40); session.cancelImageEffectAdjustment()
    #expect(session.document == committed && session.imageEffectIntensity == 30)
    #expect(try pixels(renderer.render(session: session)) == high)
    let restored = try AnnotationSession(archive: session.archive())
    #expect(restored.document == session.document)
    #expect(try pixels(renderer.render(session: restored)) == high)
  }

  @Test(arguments: [AnnotationTool.blur, .pixelate, .erase])
  func movingAndRemovingEffectRestoresSourcePixelsAndPreservesOtherObjects(_ tool: AnnotationTool) throws {
    let background = try fixture(checker: true), renderer = AnnotationRenderer()
    let source = tool == .erase ? try addingForeground(to: background, rect: CGRect(x: 30, y: 30, width: 40, height: 30)) : background
    let session = AnnotationSession(image: source)
    let other = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 190, y: 100), CGPoint(x: 230, y: 145)])
    session.add(other)
    let baseline = session.document, layers = session.imageLayers
    let baselinePixels = try pixels(renderer.render(session: session))
    let oldRect = CGRect(x: 20, y: 20, width: 60, height: 50)
    session.selectRegion(oldRect); if tool == .erase { session.applyEraseToSelection(intensity: session.imageEffectIntensity) } else { session.activateTool(tool) }
    let effect = try #require(session.selectedRegionEffect), applied = session.document
    let oldPixels = try pixels(renderer.render(session: session))
    #expect(oldPixels != baselinePixels)
    session.moveSelectionRegion(to: oldRect.offsetBy(dx: 100, dy: 0))
    let output = try renderer.render(session: session)
    // The source and result crops use the same CGImage coordinates.
    let crop = CGRect(x: 20, y: 90, width: 60, height: 50)
    let restoredCrop = try #require(output.cropping(to: crop))
    let sourceCrop = try #require(source.cropping(to: crop))
    #expect(try pixels(restoredCrop) == pixels(sourceCrop))
    #expect(session.imageLayers == layers && session.marks.first == baseline.marks.first)
    let moved = session.document, index = session.timelineIndex
    session.deleteSelectedImageEffect()
    #expect(session.document == baseline && session.selectionRegion == nil)
    #expect(session.timelineIndex == index + 1)
    #expect(try pixels(renderer.render(session: session)) == baselinePixels)
    #expect(try pixels(session.sourceImages[session.primaryID]!) == pixels(source))
    session.undoManager.undo(); #expect(session.document == moved && session.marks.last?.id == effect.id)
    session.undoManager.undo(); #expect(session.document == applied)
  }

  @Test func fractionalEffectRegionKeepsBindingAfterRepeatedMovesAndResizes() throws {
    let session = AnnotationSession(image: try fixture(checker: true))
    session.selectRegion(CGRect(x: 58, y: 280.0 / 3, width: 470.0 / 3, height: 50))
    session.activateTool(.blur)
    let id = try #require(session.selectedRegionEffect?.id)
    for offset in 1...5 {
      let rect = CGRect(x: 40 + Double(offset) / 7, y: 10 + Double(offset) / 3,
                        width: 120 + Double(offset) / 11, height: 60 + Double(offset) / 13)
      session.moveSelectionRegion(to: rect)
      #expect(session.selectedRegionEffect?.id == id)
      #expect(session.selectionRegion == session.marks.last?.rect)
      session.beginImageEffectAdjustment(); session.setImageEffectIntensity(CGFloat(10 + offset)); session.endImageEffectAdjustment()
      #expect(session.selectedRegionEffect?.resolvedEffectIntensity == CGFloat(10 + offset) && session.marks.count == 1)
    }
  }

  @Test(arguments: [false, true])
  func canvasUndoAndRedoAreAvailableInBothToolbars(_ hasRegion: Bool) throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let session = controller.session, window = try #require(controller.window)
    defer { window.close() }
    session.selectRegion(CGRect(x: 20, y: 20, width: 100, height: 80)); session.applyEraseToSelection(intensity: 16)
    session.setImageEffectIntensity(30)
    if !hasRegion { session.selectionRegion = nil }
    let applied = session.document
    func send(_ flags: NSEvent.ModifierFlags) throws {
      window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)))
    }
    try send(.command); #expect(session.document != applied && session.marks[0].resolvedEffectIntensity == 16)
    #expect(window.undoManager === session.undoManager)
    #expect(AnnotationCanvas(session: session, renderer: AnnotationRenderer()).undoManager === session.undoManager)
    try send([.command, .shift]); #expect(session.document == applied)
  }

  @Test(arguments: [CGFloat(480), CGFloat(900), CGFloat(1200), CGFloat(1600)], [false, true])
  func selectionToolbarKeepsNamedActionsAtEveryWindowWidth(_ width: CGFloat, _ dark: Bool) async throws {
    let session = AnnotationSession(image: try fixture(checker: true))
    session.selectRegion(CGRect(x: 20, y: 20, width: 160, height: 110)); session.activateTool(.blur)
    let controller = AnnotationWindowController(session: session, onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.setContentSize(CGSize(width: width, height: 400))
    for _ in 0..<8 {
      window.contentView?.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(10))
    }
    try recordPromptPreview(window: window, name: "selection-toolbar-\(Int(width))-\(dark ? "dark" : "light")")
    session.isRecognizing = true
    for _ in 0..<8 {
      window.contentView?.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(10))
    }
    try recordPromptPreview(window: window, name: "selection-toolbar-busy-\(Int(width))-\(dark ? "dark" : "light")")
    session.isRecognizing = false
    #expect(session.selectedRegionEffect?.tool == .blur && session.imageEffectIntensity == 10)
  }

  @Test func switchingAwayDuringTextDetectionDiscardsTheLateEffect() async throws {
    let session = AnnotationSession(image: try fixture(checker: true))
    session.selectRegion(CGRect(x: 20, y: 20, width: 160, height: 110)); session.activateTool(.blur)
    await session.applyTextEffect(.erase, intensity: 10) { _ in
      session.activateTool(.pixelate)
      return [CGRect(x: 10, y: 10, width: 30, height: 20)]
    }
    #expect(session.marks.count == 1 && session.selectedRegionEffect?.tool == .pixelate)
    #expect(session.selectedRegionEffect?.textEffectRects == nil && !session.isDetectingText)
  }

  @Test func editorDefaultsKeepStrokeAndEffectIntensityIndependentAcrossReopen() throws {
    let session = AnnotationSession(image: try fixture())
    let defaultStroke = session.defaultStrokeWidth(for: .select)
    #expect(session.strokeWidth == defaultStroke && session.imageEffectIntensity == 10)
    for tool in [AnnotationTool.arrow, .line, .rectangle, .circle, .freeDraw, .highlighter, .ruler, .spotlight] {
      let expectedWidth: CGFloat = tool == .ruler ? 2 : 3
      #expect(AnnotationMark(tool: tool, points: [.zero, CGPoint(x: 20, y: 20)]).width == expectedWidth)
    }
    session.tool = .blur
    session.setStrokeWidth(7)
    #expect(session.imageEffectIntensity == 10)
    session.selectRegion(CGRect(x: 20, y: 20, width: 100, height: 80)); session.activateTool(.blur)
    #expect(session.selectedRegionEffect?.resolvedEffectIntensity == 10 && session.strokeWidth == 7)
    session.beginImageEffectAdjustment(); session.setImageEffectIntensity(23); session.endImageEffectAdjustment()
    session.tool = .select; session.select(session.marks[0].id)
    #expect(session.strokeWidth == 7 && session.imageEffectIntensity == 23)
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.strokeWidth == defaultStroke && reopened.imageEffectIntensity == 10 && reopened.marks[0].resolvedEffectIntensity == 23)
    let fresh = AnnotationSession(image: try fixture())
    #expect(fresh.strokeWidth == defaultStroke && fresh.imageEffectIntensity == 10)
  }

  @Test func unusedToolsDoNotInheritTheSelectToolsColorOrWidth() throws {
    let session = AnnotationSession(image: try fixture())
    session.tool = .select
    session.setColor(AnnotationColor(red: 0, green: 0, blue: 1))
    session.setStrokeWidth(18)
    for tool in AnnotationTool.availableTools where tool != .select {
      #expect(session.color(for: tool) == .red)
      #expect(session.strokeWidth(for: tool) == session.defaultStrokeWidth(for: tool))
    }
    session.tool = .arrow
    session.setColor(AnnotationColor(red: 0, green: 1, blue: 0))
    session.setStrokeWidth(9)
    session.tool = .rectangle
    #expect(session.color == .red && session.strokeWidth == session.defaultStrokeWidth(for: .rectangle))
    session.tool = .arrow
    #expect(session.color == AnnotationColor(red: 0, green: 1, blue: 0) && session.strokeWidth == 9)
  }

  @Test func annotationToolsMaintainIndependentColorsAndStrokeWidths() throws {
    let session = AnnotationSession(image: try fixture())
    #expect(session.color(for: .arrow) == .red && session.strokeWidth(for: .arrow) == session.defaultStrokeWidth(for: .arrow))
    #expect(session.color(for: .rectangle) == .red && session.strokeWidth(for: .rectangle) == session.defaultStrokeWidth(for: .rectangle))
    #expect(session.color(for: .step) == .red && session.strokeWidth(for: .step) == session.defaultStrokeWidth(for: .step))

    let blue = AnnotationColor(red: 0, green: 0, blue: 1)
    let green = AnnotationColor(red: 0, green: 1, blue: 0)
    let orange = AnnotationColor(red: 1, green: 0.5, blue: 0)
    let white = AnnotationColor(red: 1, green: 1, blue: 1)

    // Configure Arrow
    session.tool = .arrow
    session.setColor(blue)
    session.setStrokeWidth(6)
    #expect(session.color == blue && session.strokeWidth == 6)

    // Rectangle remains default
    session.tool = .rectangle
    #expect(session.color == .red && session.strokeWidth == session.defaultStrokeWidth(for: .rectangle))
    session.setColor(green)
    session.setStrokeWidth(12)
    #expect(session.color == green && session.strokeWidth == 12)

    // Step remains default
    session.tool = .step
    #expect(session.color == .red && session.strokeWidth == session.defaultStrokeWidth(for: .step))
    session.setColor(orange)
    session.setStrokeWidth(8)
    let step = session.makeStep(at: CGPoint(x: 40, y: 40))
    #expect(step.color == orange && step.width == 8)

    // Switching back retains tool-specific settings
    session.tool = .arrow
    #expect(session.color == blue && session.strokeWidth == 6)
    session.tool = .rectangle
    #expect(session.color == green && session.strokeWidth == 12)
    session.tool = .step
    #expect(session.color == orange && session.strokeWidth == 8)

    // Add rectangle and inspect/modify in select tool
    let rectMark = AnnotationMark(tool: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 60)], color: session.color(for: .rectangle), width: session.strokeWidth(for: .rectangle))
    session.add(rectMark)
    session.tool = .select
    session.select(rectMark.id)
    #expect(session.color == green && session.strokeWidth == 12)

    session.setColor(white)
    session.setStrokeWidth(20)
    #expect(session.marks[0].color == white && session.marks[0].width == 20)
    #expect(session.color(for: .rectangle) == white && session.strokeWidth(for: .rectangle) == 20)
    #expect(session.color(for: .arrow) == blue && session.strokeWidth(for: .arrow) == 6)
  }

  @Test func annotationToolsPersistIndependentDefaultsAcrossSessionsAndRestarts() throws {
    let oldColors = Preferences[.annotationToolColors]
    let oldFills = Preferences[.annotationShapeFillColors]
    let oldWidths = Preferences[.annotationToolStrokeWidths]
    let oldFontSize = Preferences[.annotationFontSize]
    let oldSpotlightShape = Preferences[.annotationSpotlightShape]
    let oldArrowStyle = Preferences[.annotationArrowStyle]
    let oldShapeTool = Preferences[.annotationShapeTool]
    defer {
      Preferences[.annotationToolColors] = oldColors
      Preferences[.annotationShapeFillColors] = oldFills
      Preferences[.annotationToolStrokeWidths] = oldWidths
      Preferences[.annotationFontSize] = oldFontSize
      Preferences[.annotationSpotlightShape] = oldSpotlightShape
      Preferences[.annotationArrowStyle] = oldArrowStyle
      Preferences[.annotationShapeTool] = oldShapeTool
    }

    Preferences[.annotationToolColors] = [:]
    Preferences[.annotationShapeFillColors] = [:]
    Preferences[.annotationToolStrokeWidths] = [:]
    Preferences[.annotationFontSize] = 30
    Preferences[.annotationSpotlightShape] = .rectangle
    Preferences[.annotationArrowStyle] = .line
    Preferences[.annotationShapeTool] = AnnotationTool.rectangle.rawValue

    let blue = AnnotationColor(red: 0, green: 0, blue: 1)
    let green = AnnotationColor(red: 0, green: 1, blue: 0)
    let purple = AnnotationColor(red: 0.6, green: 0.2, blue: 0.9)
    let yellow = AnnotationColor(red: 1, green: 0.9, blue: 0.1)

    let first = AnnotationSession(
      image: try fixture(width: 1000, height: 1000),
      styleDefaults: AnnotationToolStyleDefaults(persistent: true)
    )
    first.tool = .arrow
    first.setColor(blue)
    first.setStrokeWidth(9)
    first.setArrowStyle(.tapered)

    first.tool = .circle
    first.setColor(green)
    first.setStrokeWidth(15)
    first.setShapeFill(yellow, for: .circle)

    first.tool = .text
    first.setColor(purple)
    first.setFontSize(44)

    first.tool = .spotlight
    first.spotlightShape = .circle
    first.setStrokeWidth(7)

    first.tool = .step
    first.setStrokeWidth(12)

    // Reopen / new canvas picks up every tool's persisted settings independently.
    let reopened = AnnotationSession(
      image: try fixture(width: 1000, height: 1000),
      styleDefaults: AnnotationToolStyleDefaults(persistent: true)
    )
    #expect(reopened.shapeTool == .circle)
    #expect(reopened.spotlightShape == .circle)
    #expect(reopened.arrowStyle == .tapered)
    #expect(reopened.fontSize == 44)
    #expect(reopened.color(for: .arrow) == blue && reopened.strokeWidth(for: .arrow) == 9)
    #expect(reopened.color(for: .circle) == green && reopened.strokeWidth(for: .circle) == 15)
    #expect(reopened.preferredShapeFill(for: .circle) == yellow)
    #expect(reopened.preferredShapeFill(for: .rectangle) == nil)
    #expect(reopened.color(for: .text) == purple)
    #expect(reopened.strokeWidth(for: .spotlight) == 7)
    #expect(reopened.strokeWidth(for: .step) == 12)
    // Unconfigured tools retain baseline defaults.
    #expect(reopened.color(for: .freeDraw) == .red && reopened.strokeWidth(for: .freeDraw) == AnnotationScaleMetrics.baseStrokeWidth)
    #expect(reopened.strokeWidth(for: .ruler) == AnnotationScaleMetrics.baseRulerWidth)

    // Selecting an older mark with different styles updates UI locally without overwriting persisted defaults.
    let oldArrow = AnnotationMark(
      tool: .arrow,
      points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 60)],
      color: .red,
      width: 2
    )
    reopened.add(oldArrow)
    reopened.tool = .select
    reopened.select(oldArrow.id)
    #expect(reopened.color == .red && reopened.strokeWidth == 2 && reopened.arrowStyle == .line)

    let nextCanvas = AnnotationSession(
      image: try fixture(width: 1000, height: 1000),
      styleDefaults: AnnotationToolStyleDefaults(persistent: true)
    )
    #expect(nextCanvas.color(for: .arrow) == blue && nextCanvas.strokeWidth(for: .arrow) == 9 && nextCanvas.arrowStyle == .tapered)

    // Clearing shape fill persists removal across new sessions.
    nextCanvas.setShapeFill(nil, for: .circle)
    let afterFillClear = AnnotationSession(
      image: try fixture(width: 1000, height: 1000),
      styleDefaults: AnnotationToolStyleDefaults(persistent: true)
    )
    #expect(afterFillClear.preferredShapeFill(for: .circle) == nil)
  }

  @Test func persistedToolStyleDefaultsSanitizeInvalidValues() throws {
    let oldColors = Preferences[.annotationToolColors]
    let oldFills = Preferences[.annotationShapeFillColors]
    let oldWidths = Preferences[.annotationToolStrokeWidths]
    let oldFontSize = Preferences[.annotationFontSize]
    let oldShapeTool = Preferences[.annotationShapeTool]
    defer {
      Preferences[.annotationToolColors] = oldColors
      Preferences[.annotationShapeFillColors] = oldFills
      Preferences[.annotationToolStrokeWidths] = oldWidths
      Preferences[.annotationFontSize] = oldFontSize
      Preferences[.annotationShapeTool] = oldShapeTool
    }

    Preferences[.annotationToolColors] = [
      AnnotationTool.arrow.rawValue: AnnotationColor(red: 2, green: 0, blue: 0),
      AnnotationTool.select.rawValue: AnnotationColor(red: 0, green: 1, blue: 0)
    ]
    Preferences[.annotationShapeFillColors] = [
      AnnotationTool.arrow.rawValue: AnnotationColor(red: 0, green: 0, blue: 1)
    ]
    Preferences[.annotationToolStrokeWidths] = [
      AnnotationTool.arrow.rawValue: 999,
      AnnotationTool.line.rawValue: 0,
      AnnotationTool.blur.rawValue: 18
    ]
    Preferences[.annotationFontSize] = 400
    Preferences[.annotationShapeTool] = AnnotationTool.arrow.rawValue

    let session = AnnotationSession(
      image: try fixture(width: 1000, height: 1000),
      styleDefaults: AnnotationToolStyleDefaults(persistent: true)
    )
    #expect(session.color(for: .arrow) == .red)
    #expect(session.preferredShapeFill(for: .arrow) == nil)
    #expect(session.strokeWidth(for: .arrow) == 40)
    #expect(session.strokeWidth(for: .line) == 1)
    #expect(session.strokeWidth(for: .blur) == AnnotationScaleMetrics.baseStrokeWidth)
    #expect(session.fontSize == 144)
    #expect(session.shapeTool == .rectangle)
  }

  @Test(arguments: [AnnotationTool.blur, .pixelate, .erase])
  func switchingEveryRegionEffectInvalidatesPreviewAndExportsSamePixels(_ initial: AnnotationTool) throws {
    let session = AnnotationSession(image: try fixture(checker: true)), renderer = AnnotationRenderer()
    let region = CGRect(x: 20, y: 20, width: 160, height: 110)
    session.selectRegion(region); session.activateTool(initial)
    let id = try #require(session.selectedRegionEffect?.id)
    var previous = try pixels(renderer.render(session: session))
    for next in [AnnotationTool.blur, .pixelate, .erase].filter({ $0 != initial }) {
      let before = session.document
      session.activateTool(next)
      #expect(session.marks.count == 1 && session.selectedRegionEffect?.id == id && session.selectedRegionEffect?.tool == next)
      #expect(session.tool == next && session.selectionRegion == region && session.strokeWidth == session.defaultStrokeWidth(for: next))
      let output = try renderer.render(session: session), live = try pixels(output)
      #expect(live != previous)
      #expect(live == (try pixels(AnnotationRenderer().render(image: session.image, document: session.renderingDocument, images: session.sourceImages))))
      let png = try AnnotationRenderer.pngData(for: output)
      #expect(try pixels(AnnotationEditorCoordinator.decode(png)) == live)
      session.undoManager.undo(); #expect(session.document == before)
      session.undoManager.redo(); #expect(try pixels(renderer.render(session: session)) == live)
      previous = live
    }
  }

  @Test func textAndRegionEffectSwitchesReplaceOneEditableObjectAndRoundTrip() async throws {
    let session = AnnotationSession(image: try fixture(checker: true)), renderer = AnnotationRenderer()
    let region = CGRect(x: 20, y: 20, width: 160, height: 110)
    session.selectRegion(region); session.activateTool(.pixelate)
    let before = session.document, id = try #require(session.marks.first?.id)
    let pixelated = try pixels(renderer.render(session: session))
    await session.applyTextEffect(.blur, intensity: 10) { _ in
      [CGRect(x: 10, y: 10, width: 30, height: 20), CGRect(x: 70, y: 50, width: 40, height: 20)]
    }
    #expect(session.marks.count == 1 && session.selectedRegionEffect?.id == id && session.selectedRegionEffect?.textEffectRects?.count == 2)
    #expect(session.tool == .blur && session.selectionRegion == region)
    let blurredText = try pixels(renderer.render(session: session))
    #expect(blurredText != pixelated)
    let archived = try AnnotationSession(archive: session.archive())
    #expect(archived.document == session.document)
    #expect(try pixels(renderer.render(session: archived)) == blurredText)
    session.undoManager.undo(); #expect(session.document == before)
    session.undoManager.redo(); #expect(try pixels(renderer.render(session: session)) == blurredText)
    session.startTextEffect(.erase, intensity: 10) { _ in
      Issue.record("Changing a known text mask must not run OCR again"); return []
    }
    #expect(session.selectedRegionEffect?.tool == .erase && session.selectedRegionEffect?.textEffectRects?.count == 2)
    session.undoManager.undo()
    session.activateTool(.erase)
    #expect(session.marks.count == 1 && session.selectedRegionEffect?.id == id && session.selectedRegionEffect?.textEffectRects == nil)
    #expect(try pixels(renderer.render(session: session)) != blurredText)
    session.undoManager.undo()
    let rects = session.marks[0].textEffectRects
    session.moveSelectionRegion(to: region.offsetBy(dx: 10, dy: 10))
    #expect(session.marks[0].textEffectRects == rects)
    session.duplicateSelection()
    #expect(session.marks.count == 2 && session.marks[1].textEffectRects == rects)
  }

  @Test func switchingRegionBetweenBlurAndPixelateReusesOneEffect() throws {
    let session = AnnotationSession(image: try fixture(checker: true))
    session.selectRegion(CGRect(x: 20, y: 20, width: 100, height: 90))
    session.activateTool(.blur)
    let id = try #require(session.marks.first?.id), region = session.selectionRegion
    // A drawing-tool shortcut must not sever the selected effect's identity.
    session.tool = .arrow
    session.activateTool(.pixelate)
    #expect(session.marks.count == 1 && session.marks[0].id == id && session.marks[0].tool == .pixelate)
    #expect(session.selectionRegion == region && session.tool == .pixelate)
    session.undoManager.undo(); #expect(session.selectedRegionEffect?.tool == .blur)
    session.undoManager.redo(); #expect(session.selectedRegionEffect?.tool == .pixelate)
    session.selectionRegion = nil
    session.setImageEffectIntensity(7)
    #expect(session.marks[0].resolvedEffectIntensity == 7 && session.marks.count == 1)
  }

  @Test func selectionBlurAndEraseApplyMarks() throws {
    let image = try fixture()
    let session = AnnotationSession(image: image)
    session.selectRegion(CGRect(x: 10, y: 10, width: 50, height: 50))
    #expect(session.selectionRegion != nil)

    session.applyBlurToSelection(intensity: 12)
    #expect(session.selectionRegion == CGRect(x: 10, y: 10, width: 50, height: 50))
    #expect(session.marks.count == 1)
    #expect(session.marks.first?.tool == .blur)

    session.selectRegion(CGRect(x: 20, y: 20, width: 40, height: 40))
    session.applyEraseToSelection(intensity: 16)
    #expect(session.selectionRegion == CGRect(x: 20, y: 20, width: 40, height: 40))
    #expect(session.marks.count == 2)
    #expect(session.marks.last?.tool == .erase)

    session.undoManager.undo()
    #expect(session.marks.count == 1)
    session.undoManager.undo()
    #expect(session.marks.isEmpty)
  }

  @Test func annotationToolTooltipsFormat() {
    #expect(AnnotationTool.select.tooltip == "\(NSLocalizedString("Select", comment: ""))(V)")
    #expect(AnnotationTool.arrow.tooltip == "\(NSLocalizedString("Arrow", comment: ""))(A)")
    #expect(AnnotationTool.text.tooltip == "\(NSLocalizedString("Text", comment: ""))(T)")
    #expect(AnnotationTool.rectangle.tooltip == "\(NSLocalizedString("Rounded rectangle", comment: ""))(R)")
    #expect(AnnotationTool.circle.tooltip == "\(NSLocalizedString("Ellipse", comment: ""))(C)")
    #expect(AnnotationTool.step.tooltip == "\(NSLocalizedString("Step", comment: ""))(E)")
    #expect(AnnotationTool.spotlight.tooltip == "\(NSLocalizedString("Spotlight", comment: ""))(S)")
    #expect(AnnotationTool.line.tooltip == NSLocalizedString("Line", comment: ""))
    #expect(AnnotationTool.highlighter.tooltip == "\(NSLocalizedString("Highlighter", comment: ""))(H)")
    #expect(AnnotationTool.blur.tooltip == "\(NSLocalizedString("Blur", comment: ""))(B)")
    #expect(AnnotationTool.pixelate.tooltip == "\(NSLocalizedString("Pixelate", comment: ""))(M)")
    #expect(AnnotationTool.erase.tooltip == NSLocalizedString("Erase", comment: ""))
    #expect(AnnotationTool.ruler.tooltip == "\(NSLocalizedString("Ruler", comment: ""))(L)")
    #expect(AnnotationTool.crop.tooltip == "\(NSLocalizedString("Crop", comment: ""))(K)")
    #expect(AnnotationTool.ocr.tooltip == "\(NSLocalizedString("OCR", comment: ""))(O)")
    #expect(AnnotationTool.eyedropper.tooltip == "\(NSLocalizedString("Eyedropper", comment: ""))(I)")

    #expect(AnnotationTool.text.shortTitle == "Text")
    #expect(AnnotationTool.select.shortTitle == "Select")
    #expect(AnnotationTool.step.shortTitle == "Step")
    #expect(AnnotationTool.ruler.shortTitle == "Ruler")
    #expect(AnnotationTool.crop.shortTitle == "Crop")
    #expect(AnnotationTool.ocr.shortTitle == "OCR")
    #expect(AnnotationTool.eyedropper.shortTitle == "Eyedropper")

    for tool in AnnotationTool.allCases {
      #expect(tool.shortcut.isEmpty ? tool.tooltip == NSLocalizedString(tool.shortTitle, comment: "") : tool.tooltip.hasSuffix("(\(tool.shortcut))"))
      #expect(!tool.tooltip.contains(" — "))
    }
  }

  @Test func colorSamplingLoupeRendersSubtleShadowDistinguishingEdges() throws {
    let source = try fixture()
    let width = 240, height = 240
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)

    let origin = CGPoint(x: 40, y: 20)
    ColorSampling.drawLoupe(image: source, point: CGPoint(x: 10, y: 10), at: origin, context: context)

    guard let output = context.makeImage() else {
      Issue.record("Failed to make image from context")
      return
    }
    let data = try pixels(output)
    // Box bounds in flipped user coords: x: 40..184, y: 20..200.
    // In CGImage row 0 is top (which corresponds to y=0 in flipped coords).
    let bottomShadowAlpha = data[(204 * width + 112) * 4 + 3]
    #expect(bottomShadowAlpha > 10, "Shadow should extend past the bottom edge of the loupe box")
    let rightShadowAlpha = data[(100 * width + 188) * 4 + 3]
    #expect(rightShadowAlpha > 10, "Shadow should extend past the right edge of the loupe box")
    let leftShadowAlpha = data[(100 * width + 36) * 4 + 3]
    #expect(leftShadowAlpha > 10, "Shadow should extend past the left edge of the loupe box")
  }

  @Test func desktopColorPickerMovesLoupeCopiesHexAndClosesOnLeftClick() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let source = try fixture()
    let display = CaptureDisplay(id: 1, frame: CGRect(x: 100, y: 100, width: 240, height: 160), scale: 1)
    let picker = DesktopColorPicker(
      ensureAccess: { true },
      sleepBeforeCapture: {},
      captureDisplays: { [(display, source)] }
    )
    defer { picker.finish() }

    picker.toggle()
    for _ in 0..<20 where picker.panels.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    let panel = try #require(picker.panels.first)
    let view = try #require(panel.contentView as? DesktopSamplingView)
    #expect(picker.isActive && panel.isVisible)
    #expect(!panel.isOpaque && panel.backgroundColor == .clear)
    #expect(panel.animationBehavior == .none)
    #expect(panel.collectionBehavior.contains(.stationary))
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(panel.canBecomeKey && !panel.canBecomeMain)
    #expect(!view.isOpaque)
    #expect(view.acceptsFirstMouse(for: nil))

    // Move mouse over the top-left red region (10, 10) in flipped view coordinates -> window y is 160 - 10 = 150.
    let moveRed = try #require(NSEvent.mouseEvent(
      with: .mouseMoved,
      location: CGPoint(x: 10, y: 150),
      modifierFlags: [],
      timestamp: 0,
      windowNumber: panel.windowNumber,
      context: nil,
      eventNumber: 0,
      clickCount: 0,
      pressure: 0
    ))
    view.mouseMoved(with: moveRed)
    #expect(view.pointer == CGPoint(x: 10, y: 10))
    #expect(view.currentHex == "#FF0000")

    // Move mouse over the bottom-left blue region (10, 140) in flipped view coordinates -> window y is 160 - 140 = 20.
    let moveBlue = try #require(NSEvent.mouseEvent(
      with: .mouseMoved,
      location: CGPoint(x: 10, y: 20),
      modifierFlags: [],
      timestamp: 1,
      windowNumber: panel.windowNumber,
      context: nil,
      eventNumber: 1,
      clickCount: 0,
      pressure: 0
    ))
    view.mouseMoved(with: moveBlue)
    #expect(view.pointer == CGPoint(x: 10, y: 140))
    #expect(view.currentHex == "#0000FF")

    // Left-click copies the hexadecimal color value (#0000FF) to the clipboard and closes the color picker tool.
    let beforeCount = board.changeCount
    let clickBlue = try #require(NSEvent.mouseEvent(
      with: .leftMouseDown,
      location: CGPoint(x: 10, y: 20),
      modifierFlags: [],
      timestamp: 2,
      windowNumber: panel.windowNumber,
      context: nil,
      eventNumber: 2,
      clickCount: 1,
      pressure: 1
    ))
    view.mouseDown(with: clickBlue)
    defer {
      if let copied = History.shared.items.first(where: { $0.title == "#0000FF" }) {
        History.shared.delete(copied)
      }
    }
    #expect(board.changeCount > beforeCount)
    #expect(board.string(forType: .string) == "#0000FF")
    #expect(!picker.isActive && picker.panels.isEmpty && !panel.isVisible)
  }

  @Test func canvasEyedropperShortcutAndLeftClickCopyHexAndCloseTool() throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let session = controller.session, window = try #require(controller.window)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    window.contentViewController = nil; window.contentView = canvas
    canvas.frame = CGRect(x: 0, y: 0, width: 240, height: 160)
    defer { window.close() }

    let key = "KeyboardShortcuts_" + HotKeys.Name.pickColor.rawValue
    let previous = UserDefaults.standard.object(forKey: key)
    defer {
      if let previous { UserDefaults.standard.set(previous, forKey: key) }
      else { UserDefaults.standard.removeObject(forKey: key) }
      NotificationCenter.default.post(name: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"), object: nil, userInfo: ["name": HotKeys.Name.pickColor])
    }
    HotKeys.set(.init(.k, modifiers: [.command, .option]), for: .pickColor)
    let shortcutEvent = try #require(NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [.command, .option],
      timestamp: 0,
      windowNumber: window.windowNumber,
      context: nil,
      characters: "k",
      charactersIgnoringModifiers: "k",
      isARepeat: false,
      keyCode: UInt16(KeyboardMap.shared.keyCode(for: .k))
    ))
    window.sendEvent(shortcutEvent)
    #expect(session.tool == .eyedropper)

    let target = CGPoint(x: canvas.imageRect.minX + 10, y: canvas.imageRect.minY + 10)
    let moveEvent = try #require(NSEvent.mouseEvent(
      with: .mouseMoved,
      location: canvas.convert(target, to: nil),
      modifierFlags: [],
      timestamp: 1,
      windowNumber: window.windowNumber,
      context: nil,
      eventNumber: 1,
      clickCount: 0,
      pressure: 0
    ))
    canvas.mouseMoved(with: moveEvent)
    #expect(session.hoveredHex == "#FF0000")

    let beforeCount = board.changeCount
    let clickEvent = try #require(NSEvent.mouseEvent(
      with: .leftMouseDown,
      location: canvas.convert(target, to: nil),
      modifierFlags: [],
      timestamp: 2,
      windowNumber: window.windowNumber,
      context: nil,
      eventNumber: 2,
      clickCount: 1,
      pressure: 1
    ))
    canvas.mouseDown(with: clickEvent)
    defer {
      if let copied = History.shared.items.first(where: { $0.title == "#FF0000" }) {
        History.shared.delete(copied)
      }
    }
    #expect(board.changeCount > beforeCount)
    #expect(board.string(forType: .string) == "#FF0000")
    #expect(session.tool == .select)
  }

  @Test func addScreenshotToolPropertiesAndOrdering() {
    #expect(AnnotationTool.capture.title == "Add screenshot")
    #expect(AnnotationTool.capture.symbol == "square.split.2x1")
    #expect(AnnotationTool.capture.shortTitle == "Add screenshot")
    #expect(AnnotationTool.capture.shortcut == "N")
    #expect(AnnotationTool.capture.tooltip == "\(NSLocalizedString("Add screenshot", comment: ""))(N)")
    #expect(AnnotationToolbarLayout.orderedItems.contains(.tool(.capture)))
    #expect(AnnotationToolbarItem.tool(.capture).configurationID == "tool.capture")
    #expect(AnnotationToolbarConfiguration.default.residentItems.contains(.tool(.capture)))
  }

  @Test func addScreenshotShortcutTriggersAppendCapture() throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let window = try #require(controller.window)
    defer { window.close() }
    var triggered = false
    controller.session.onAppendScreenshot = { triggered = true }
    let nEvent = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "n",
      charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45))
    window.sendEvent(nEvent)
    #expect(triggered)
  }

  @Test func closeAndCopyExportsToClipboardAndClosesWindow() throws {
    let width = 50, height = 50
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    let testImage = try #require(context.makeImage())
    let session = AnnotationSession(image: testImage)
    var closed = false
    let controller = AnnotationWindowController(session: session, onClose: { closed = true })
    let beforeChangeCount = Clipboard.defaultPasteboard.changeCount
    #expect(controller.closeAndCopy())
    #expect(closed)
    #expect(Clipboard.defaultPasteboard.changeCount > beforeChangeCount)
  }

  @Test func desktopColorPickerEscapeCancelsSamplingAndClearsPanels() async throws {
    let source = try fixture()
    let display = CaptureDisplay(id: 1, frame: CGRect(x: 100, y: 100, width: 240, height: 160), scale: 1)
    let picker = DesktopColorPicker(
      ensureAccess: { true },
      sleepBeforeCapture: {},
      captureDisplays: { [(display, source)] }
    )
    defer { picker.finish() }

    picker.toggle()
    for _ in 0..<20 where picker.panels.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    let panel = try #require(picker.panels.first)
    let view = try #require(panel.contentView as? DesktopSamplingView)
    #expect(picker.isActive)
    #expect(panel.isVisible)

    // Pressing Escape (keyCode 53) cancels color sampling
    let escEvent = try #require(NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: panel.windowNumber,
      context: nil,
      characters: "\u{1b}",
      charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false,
      keyCode: 53
    ))
    view.keyDown(with: escEvent)

    #expect(!picker.isActive)
    #expect(picker.panels.isEmpty)
    #expect(!panel.isVisible)
  }

  @Test func desktopColorPickerCancelOperationAndMouseDrag() async throws {
    let source = try fixture()
    let display = CaptureDisplay(id: 1, frame: CGRect(x: 100, y: 100, width: 240, height: 160), scale: 1)
    let picker = DesktopColorPicker(
      ensureAccess: { true },
      sleepBeforeCapture: {},
      captureDisplays: { [(display, source)] }
    )
    defer { picker.finish() }

    picker.toggle()
    for _ in 0..<20 where picker.panels.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    let panel = try #require(picker.panels.first)
    let view = try #require(panel.contentView as? DesktopSamplingView)

    let dragEvent = try #require(NSEvent.mouseEvent(
      with: .leftMouseDragged,
      location: CGPoint(x: 15, y: 145),
      modifierFlags: [],
      timestamp: 0,
      windowNumber: panel.windowNumber,
      context: nil,
      eventNumber: 0,
      clickCount: 0,
      pressure: 0
    ))
    view.mouseDragged(with: dragEvent)
    #expect(view.pointer == CGPoint(x: 15, y: 15))

    view.cancelOperation(nil)
    #expect(!picker.isActive)
    #expect(picker.panels.isEmpty)
  }

  @Test func desktopColorSamplingUsesWhiteCrosshairCursor() async throws {
    let source = try fixture()
    let display = CaptureDisplay(id: 1, frame: CGRect(x: 100, y: 100, width: 240, height: 160), scale: 1)
    let picker = DesktopColorPicker(
      ensureAccess: { true },
      sleepBeforeCapture: {},
      captureDisplays: { [(display, source)] }
    )
    defer { picker.finish() }

    picker.toggle()
    for _ in 0..<20 where picker.panels.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    let panel = try #require(picker.panels.first)
    let view = try #require(panel.contentView as? DesktopSamplingView)
    #expect(picker.isActive)

    view.resetCursorRects()
    #expect(panel.isVisible)

    picker.finish()
    #expect(!picker.isActive)
  }
  @Test func mouseMoveSamplesColorOnlyInEyedropperAndWindowCommandASelectsAllMarks() throws {
    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    let session = controller.session
    let window = try #require(controller.window)
    defer { window.close() }

    session.add(AnnotationMark(tool: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 40)]))
    session.add(AnnotationMark(tool: .circle, points: [CGPoint(x: 50, y: 50), CGPoint(x: 80, y: 80)]))
    session.select(nil)

    let button = NSButton(frame: CGRect(x: 0, y: 0, width: 40, height: 24))
    window.contentView?.addSubview(button)
    window.makeFirstResponder(button)

    let selectAllEvent = try #require(NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [.command],
      timestamp: 0,
      windowNumber: window.windowNumber,
      context: nil,
      characters: "a",
      charactersIgnoringModifiers: "a",
      isARepeat: false,
      keyCode: 0
    ))
    window.sendEvent(selectAllEvent)
    #expect(session.selectedIDs.count == 2)

    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.frame = CGRect(x: 0, y: 0, width: 240, height: 160)
    window.contentView = canvas
    session.tool = .select
    session.hoveredHex = nil

    let target = CGPoint(x: canvas.imageRect.minX + 10, y: canvas.imageRect.minY + 10)
    let moveSelect = try #require(NSEvent.mouseEvent(
      with: .mouseMoved,
      location: canvas.convert(target, to: nil),
      modifierFlags: [],
      timestamp: 1,
      windowNumber: window.windowNumber,
      context: nil,
      eventNumber: 1,
      clickCount: 0,
      pressure: 0
    ))
    canvas.mouseMoved(with: moveSelect)
    #expect(session.hoveredHex == nil)

    session.tool = .eyedropper
    #expect(session.hoveredHex?.isEmpty == false)
  }

  @Test func taperedArrowGeometryRendersWideningShaftAndSolidFilledHead() throws {
    let base = try fixture(width: 240, height: 140)
    let renderer = AnnotationRenderer()
    let thinTapered = AnnotationMark(
      tool: .arrow,
      points: [CGPoint(x: 40, y: 70), CGPoint(x: 200, y: 70)],
      color: .red,
      width: 6,
      arrowStyle: .tapered
    )
    let thickTapered = AnnotationMark(
      tool: .arrow,
      points: [CGPoint(x: 40, y: 70), CGPoint(x: 200, y: 70)],
      color: .red,
      width: 12,
      arrowStyle: .tapered
    )
    let lineArrow = AnnotationMark(
      tool: .arrow,
      points: [CGPoint(x: 40, y: 70), CGPoint(x: 200, y: 70)],
      color: .red,
      width: 6,
      arrowStyle: .line
    )

    let thinImage = try renderer.render(image: base, marks: [thinTapered])
    let thickImage = try renderer.render(image: base, marks: [thickTapered])
    let lineImage = try renderer.render(image: base, marks: [lineArrow])
    let thinPixels = try pixels(thinImage)
    let thickPixels = try pixels(thickImage)
    let linePixels = try pixels(lineImage)
    #expect(thinPixels != linePixels)

    func redSpanAtX(_ x: Int, in data: [UInt8]) -> Int {
      var count = 0
      for y in 0..<140 {
        let idx = (y * 240 + x) * 4
        if data[idx] > 200 && data[idx + 1] < 100 && data[idx + 2] < 100 {
          count += 1
        }
      }
      return count
    }

    // Tail is thin, mid-shaft is wider, neck is wider still, and arrowhead wing span is widest.
    let tailSpan = redSpanAtX(45, in: thinPixels)
    let midSpan = redSpanAtX(110, in: thinPixels)
    let neckSpan = redSpanAtX(170, in: thinPixels)
    let thinMaxHeadSpan = (150..<200).map { redSpanAtX($0, in: thinPixels) }.max() ?? 0
    let thickMaxHeadSpan = (150..<200).map { redSpanAtX($0, in: thickPixels) }.max() ?? 0
    #expect(tailSpan >= 1 && tailSpan < midSpan)
    #expect(midSpan < neckSpan)
    #expect(neckSpan < thinMaxHeadSpan)

    // Thicker stroke scales up both shaft and head.
    #expect(redSpanAtX(110, in: thickPixels) > midSpan)
    #expect(thickMaxHeadSpan > thinMaxHeadSpan)

    // Hit testing covers the filled head and tapered shaft, and archive round-trips arrowStyle.
    #expect(thinTapered.containsArrow(CGPoint(x: 182, y: 70), tolerance: 0))
    #expect(thinTapered.containsMovableStroke(CGPoint(x: 182, y: 63), tolerance: 1))
    let session = AnnotationSession(image: base)
    session.add(thinTapered)
    session.duplicateSelection()
    #expect(session.marks.count == 2 && session.marks.allSatisfy { $0.resolvedArrowStyle == .tapered })
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.marks.map(\.resolvedArrowStyle) == [.tapered, .tapered])
  }

  @Test func toolbarToolTooltipsShowOnlyNameAndShortcutWithoutConfigureHint() throws {
    let session = AnnotationSession(image: try fixture())
    let editor = AnnotationEditorView(session: session, renderer: AnnotationRenderer(),
      copy: {}, save: {}, copyText: {}, close: {})
    let host = NSHostingView(rootView: editor)
    host.setFrameSize(CGSize(width: 1600, height: 400))
    host.layoutSubtreeIfNeeded()

    func helpViews(_ view: NSView) -> [AnnotationHelpView] {
      (view as? AnnotationHelpView).map { [$0] } ?? view.subviews.flatMap(helpViews)
    }
    let texts = Set(helpViews(host).map(\.text).filter { !$0.isEmpty })
    let forbiddenHint = NSLocalizedString("⌘-click or hold to configure", comment: "")
    for text in texts {
      #expect(!text.contains(forbiddenHint))
      #expect(!text.contains("hold to configure"))
      #expect(!text.contains("⌘-click"))
    }
    for tool in [AnnotationTool.select, .arrow, .text, .rectangle, .step, .highlighter, .blur, .pixelate, .crop, .ocr] {
      #expect(texts.contains(tool.tooltip))
    }
  }

  @Test(arguments: [false, true])
  func minimalistColorPopoverRendersCompactSingleRowAndRelayUpdatesSafely(_ dark: Bool) throws {
    let session = AnnotationSession(image: try fixture())
    let editor = AnnotationEditorView(session: session, renderer: AnnotationRenderer(),
      copy: {}, save: {}, copyText: {}, close: {})
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)

    for (name, tool, isFill) in [("arrow-stroke", AnnotationTool.arrow, false), ("shape-stroke", .rectangle, false), ("shape-fill", .rectangle, true)] {
      let host = NSHostingView(rootView: editor.toolColorPopover(for: tool, isFill: isFill)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, dark ? .dark : .light))
      host.appearance = appearance
      let size = host.fittingSize
      #expect(size.height >= 36 && size.height <= 46)
      #expect(size.width >= 200 && size.width <= 360)
      host.setFrameSize(size)
      host.layoutSubtreeIfNeeded()
      let environment = ProcessInfo.processInfo.environment
      if let folder = environment["FIRR_TEST_EVIDENCE_DIR"] ?? environment["TEST_RUNNER_FIRR_TEST_EVIDENCE_DIR"] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("color-popover-\(name)-\(dark ? "dark" : "light").png"))
      }
    }

    var received: [AnnotationColor] = []
    AnnotationColorPanelRelay.shared.present(initialColor: NSColor.systemRed, session: session) { color in
      received.append(color)
    }
    defer {
      AnnotationColorPanelRelay.shared.detach(for: session)
      if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }
    }
    #expect(received.isEmpty)

    AnnotationColorPanelRelay.shared.syncColor(.systemBlue, for: session)
    #expect(received.isEmpty)

    let panel = NSColorPanel.shared
    panel.color = NSColor(srgbRed: 0.2, green: 0.6, blue: 0.8, alpha: 0.4)
    #expect(received.count == 1)
    #expect(received.first?.alpha == 1)
    #expect(abs((received.first?.green ?? 0) - 0.6) < 0.02)

    AnnotationColorPanelRelay.shared.detach(for: session)
    panel.color = NSColor(srgbRed: 0.9, green: 0.1, blue: 0.3, alpha: 1)
    #expect(received.count == 1)
  }

  @Test func repeatedRegionSelectionAndDeletionSucceedsWithoutSelectingImageLayer() async throws {
    let session = AnnotationSession(image: try fixture())
    session.tool = .select

    // 1. First region selection & deletion
    let region1 = CGRect(x: 10, y: 10, width: 50, height: 50)
    session.selectRegion(region1)
    #expect(session.selectionRegion == region1)
    session.requestDeleteSelection()
    let task1 = try #require(session.imageRepairTask)
    await task1.value

    #expect(session.selectionRegion == nil)
    #expect(session.selectedImageIDs.isEmpty)

    // After deleting region 1, the base canvas image layer must NOT be selectable as a floating image object.
    let hitsAfterFirstDelete = session.selectableHits(at: CGPoint(x: 20, y: 20))
    #expect(hitsAfterFirstDelete.isEmpty)

    // 2. Second region selection & deletion
    let region2 = CGRect(x: 70, y: 70, width: 40, height: 40)
    session.selectRegion(region2)
    #expect(session.selectionRegion == region2)
    session.requestDeleteSelection()
    let task2 = try #require(session.imageRepairTask)
    await task2.value

    #expect(session.selectionRegion == nil)
    #expect(session.selectedImageIDs.isEmpty)

    // After deleting region 2, base image remains unselectable as a floating object.
    let hitsAfterSecondDelete = session.selectableHits(at: CGPoint(x: 80, y: 80))
    #expect(hitsAfterSecondDelete.isEmpty)

    // 3. Undo and Redo maintain correct primary layer state
    session.undoManager.undo()
    #expect(session.selectableHits(at: CGPoint(x: 80, y: 80)).isEmpty)
    session.undoManager.undo()
    #expect(session.selectableHits(at: CGPoint(x: 20, y: 20)).isEmpty)
    #expect(session.document == AnnotationDocument())

    session.undoManager.redo()
    #expect(session.selectableHits(at: CGPoint(x: 20, y: 20)).isEmpty)
    session.undoManager.redo()
    #expect(session.selectableHits(at: CGPoint(x: 80, y: 80)).isEmpty)
  }

  @Test func originalScreenshotCanBeSelectedAndDeletedWhenScreenshotsAreAppended() throws {
    let session = AnnotationSession(image: try fixture(width: 300, height: 300))
    session.tool = .select

    // When there is only 1 image, clicking it does not select it as a floating object
    #expect(session.imageLayers.count == 1)
    #expect(session.selectableHits(at: CGPoint(x: 100, y: 100)).isEmpty)

    // Add a new screenshot
    let secondaryImage = try fixture(width: 150, height: 120)
    try session.append(secondaryImage, at: CGPoint(x: 300, y: 0))
    #expect(session.imageLayers.count == 2)
    let originalID = session.primaryID
    let appendedID = session.imageLayers[1].id

    // Both images can now be hit-tested and selected
    let hits1 = session.selectableHits(at: CGPoint(x: 100, y: 100))
    #expect(hits1 == [.image(originalID)])
    let hits2 = session.selectableHits(at: CGPoint(x: 350, y: 50))
    #expect(hits2 == [.image(appendedID)])

    // Select the original screenshot and delete it
    session.select(hits1[0])
    #expect(session.selectedImageIDs == [originalID])
    session.deleteSelection()
    #expect(session.imageLayers.count == 1)
    #expect(session.imageLayers[0].id == appendedID)
    #expect(session.primaryID == appendedID)

    // Undo restores the original screenshot
    session.undoManager.undo()
    #expect(session.imageLayers.count == 2)
    #expect(session.imageLayers[0].id == originalID)
    #expect(session.primaryID == originalID)

    // Enclosing the original screenshot via marquee delete also deletes it while keeping the appended screenshot
    session.selectRegion(CGRect(x: 0, y: 0, width: 300, height: 300))
    session.deleteSelection()
    #expect(session.imageLayers.count == 1)
    #expect(session.imageLayers[0].id == appendedID)

    // Undo restores it again
    session.undoManager.undo()
    #expect(session.imageLayers.count == 2)
    #expect(session.imageLayers[0].id == originalID)
  }

  @Test func adaptiveSizingScalesAnnotationsProportionallyAcrossImageDimensions() throws {
    let small = AnnotationSession(image: try fixture(width: 240, height: 160))
    let standard = AnnotationSession(image: try fixture(width: 1200, height: 800))
    let uhd = AnnotationSession(image: try fixture(width: 3840, height: 2160))
    let scrolling = AnnotationSession(image: try fixture(width: 1200, height: 8000))
    let banner = AnnotationSession(image: try fixture(width: 2400, height: 200))

    // Stroke widths grow with image dimensions and keep a crisp minimum on small images.
    #expect(small.strokeWidth(for: .arrow) < standard.strokeWidth(for: .arrow))
    #expect(standard.strokeWidth(for: .arrow) < uhd.strokeWidth(for: .arrow))
    #expect(small.strokeWidth(for: .rectangle) == 3)
    #expect(standard.strokeWidth(for: .rectangle) == 5)
    #expect(uhd.strokeWidth(for: .rectangle) >= 14)

    // Font sizes and text bubble geometry scale with image dimensions.
    #expect(small.fontSize < standard.fontSize)
    #expect(standard.fontSize < uhd.fontSize)
    #expect(small.fontSize >= 18 && small.fontSize <= 22)
    #expect(standard.fontSize >= 34 && standard.fontSize <= 37)
    #expect(uhd.fontSize >= 100)

    let smallBubble = small.makeTextBubble(text: "Note", at: CGPoint(x: 40, y: 40))
    let uhdBubble = uhd.makeTextBubble(text: "Note", at: CGPoint(x: 400, y: 400))
    #expect(smallBubble.textBubbleRect.height < uhdBubble.textBubbleRect.height * 0.35)
    #expect((smallBubble.textWrapWidth ?? 0) < (uhdBubble.textWrapWidth ?? 0))

    // Step markers scale cleanly without being stuck at a large floor on small images.
    let smallStep = small.makeStep(at: CGPoint(x: 80, y: 80))
    let standardStep = standard.makeStep(at: CGPoint(x: 400, y: 300))
    let uhdStep = uhd.makeStep(at: CGPoint(x: 1000, y: 800))
    #expect(smallStep.stepRadius < standardStep.stepRadius)
    #expect(standardStep.stepRadius < uhdStep.stepRadius)
    #expect(smallStep.stepBodyRect.height < 24)
    #expect(uhdStep.stepBodyRect.height >= 90)

    // Ruler font size scales with image dimensions.
    #expect(small.scaleMetrics.defaultMeasurementFontSize < standard.scaleMetrics.defaultMeasurementFontSize)
    #expect(standard.scaleMetrics.defaultMeasurementFontSize < uhd.scaleMetrics.defaultMeasurementFontSize)

    // Extreme aspect ratios cap the long side so scrolling captures & narrow banners stay readable.
    #expect(scrolling.scaleMetrics.scale < uhd.scaleMetrics.scale)
    #expect(scrolling.fontSize < uhd.fontSize)
    #expect(banner.fontSize < standard.fontSize)

    // Slider ranges and presets expand for large images and stay strictly ascending.
    #expect(uhd.strokeWidthRange(for: .arrow).upperBound > standard.strokeWidthRange(for: .arrow).upperBound)
    #expect(uhd.fontSizeRange.upperBound > standard.fontSizeRange.upperBound)
    for metrics in [small.scaleMetrics, standard.scaleMetrics, uhd.scaleMetrics] {
      let fonts = metrics.fontSizePresets
      #expect(fonts.count == 5 && zip(fonts, fonts.dropFirst()).allSatisfy(<))
      let strokes = metrics.strokeWidthPresets.map(\.pixelWidth)
      #expect(strokes.count == 4 && zip(strokes, strokes.dropFirst()).allSatisfy(<))
      let steps = metrics.stepWidthPresets.map(\.pixelWidth)
      #expect(steps.count == 4 && zip(steps, steps.dropFirst()).allSatisfy(<))
    }
  }

  @Test func adaptiveSizingPersistsNormalizedPreferencesProportionallyAcrossImageSizes() throws {
    let defaults = AnnotationToolStyleDefaults(persistent: false)
    let baseline = AnnotationSession(image: try fixture(width: 1000, height: 1000), styleDefaults: defaults)
    baseline.setStrokeWidth(6, for: .arrow)
    baseline.setStrokeWidth(0, for: .rectangle)
    baseline.setFontSize(40)

    let large = AnnotationSession(image: try fixture(width: 3000, height: 3000), styleDefaults: defaults)
    #expect(large.strokeWidth(for: .arrow) == 18)
    #expect(large.strokeWidth(for: .rectangle) == 0)
    #expect(large.fontSize == 120)

    let small = AnnotationSession(image: try fixture(width: 400, height: 400), styleDefaults: defaults)
    #expect(small.strokeWidth(for: .arrow) == 3)
    #expect(small.strokeWidth(for: .rectangle) == 0)
    #expect(small.fontSize == 22)
  }

  @Test func adaptiveSizingRespondsToImageCrop() throws {
    let session = AnnotationSession(image: try fixture(width: 3840, height: 2160))
    let fullStroke = session.defaultStrokeWidth(for: .arrow)
    let fullFont = session.scaleMetrics.defaultFontSize()

    session.setCrop(CGRect(x: 100, y: 100, width: 320, height: 240))
    #expect(session.defaultStrokeWidth(for: .arrow) < fullStroke)
    #expect(session.scaleMetrics.defaultFontSize() < fullFont)
  }

  @Test func translucentPanelBackgroundDefaultsOnAndUpdatesWindowSurfaceLive() async throws {
    let previous = Preferences[.translucentPanelBackground]
    defer { Preferences[.translucentPanelBackground] = previous }
    Preferences.reset(.translucentPanelBackground)
    #expect(Preferences[.translucentPanelBackground] == true)
    #expect(SettingsPreferenceCatalog.entries().contains(where: { $0.name == Preferences.Keys.translucentPanelBackground.name }))

    let controller = AnnotationWindowController(image: try fixture(), onClose: {})
    defer { controller.window?.close() }
    let window = try #require(controller.window)
    #expect(!window.isOpaque)
    #expect(window.backgroundColor == .clear)
    #expect(window.titlebarAppearsTransparent)

    Preferences[.translucentPanelBackground] = false
    for _ in 0..<20 where !window.isOpaque {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(window.isOpaque)
    #expect(window.backgroundColor == .windowBackgroundColor)
    #expect(!window.titlebarAppearsTransparent)

    Preferences[.translucentPanelBackground] = true
    for _ in 0..<20 where window.isOpaque {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!window.isOpaque)
    #expect(window.backgroundColor == .clear)
    #expect(window.titlebarAppearsTransparent)
  }
}

}
