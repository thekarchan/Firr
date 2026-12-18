import AppKit
import os

@MainActor enum ColorSampling {
  private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

  static func hex(image: CGImage, point: CGPoint) -> String? {
    guard image.width > 0, image.height > 0 else { return nil }
    let x = max(0, min(image.width - 1, Int(floor(point.x))))
    let y = max(0, min(image.height - 1, Int(floor(point.y))))
    guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
      let context = CGContext.makeSRGB(width: 1, height: 1, bytesPerRow: 4, bigEndian: true),
      let data = context.data else { return nil }
    context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let rgba = data.assumingMemoryBound(to: UInt8.self)
    guard rgba[3] > 0 else { return nil }
    let alpha = Double(rgba[3]) / 255
    return String(format: "#%02X%02X%02X", Int((Double(rgba[0]) / alpha).rounded()), Int((Double(rgba[1]) / alpha).rounded()), Int((Double(rgba[2]) / alpha).rounded()))
  }

  static func edgeBackgroundColor(image: CGImage, edge: CanvasEdge) -> AnnotationColor? {
    guard image.width > 0, image.height > 0 else { return nil }
    let depthX = min(3, image.width), depthY = min(3, image.height)
    let strip: CGRect
    switch edge {
    case .top: strip = CGRect(x: 0, y: 0, width: image.width, height: depthY)
    case .bottom: strip = CGRect(x: 0, y: image.height - depthY, width: image.width, height: depthY)
    case .left: strip = CGRect(x: 0, y: 0, width: depthX, height: image.height)
    case .right: strip = CGRect(x: image.width - depthX, y: 0, width: depthX, height: image.height)
    }
    guard let edgeImage = image.cropping(to: strip) else { return nil }
    let width = edgeImage.width, height = edgeImage.height
    let pixelCount = width * height
    guard pixelCount > 0,
      let context = CGContext.makeSRGB(width: width, height: height, bytesPerRow: width * 4, bigEndian: true),
      let data = context.data else { return nil }
    context.interpolationQuality = .none
    context.draw(edgeImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    let rgba = data.assumingMemoryBound(to: UInt8.self)

    let hasOpaquePixels = (0..<pixelCount).contains { rgba[$0 * 4 + 3] >= 200 }
    let minAlpha: UInt8 = hasOpaquePixels ? 200 : 32

    var binCounts = [Int](repeating: 0, count: 32768)
    var activeBins: [Int] = []
    var samples: [(bin: Int, packed: Int, r: Int, g: Int, b: Int)] = []
    samples.reserveCapacity(pixelCount)

    for pixel in 0..<pixelCount {
      let index = pixel * 4
      let a = rgba[index + 3]
      guard a >= minAlpha else { continue }
      let r: Int, g: Int, b: Int
      if a == 255 {
        r = Int(rgba[index])
        g = Int(rgba[index + 1])
        b = Int(rgba[index + 2])
      } else {
        let alpha = Double(a) / 255
        r = min(255, max(0, Int((Double(rgba[index]) / alpha).rounded())))
        g = min(255, max(0, Int((Double(rgba[index + 1]) / alpha).rounded())))
        b = min(255, max(0, Int((Double(rgba[index + 2]) / alpha).rounded())))
      }
      let bin = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)
      if binCounts[bin] == 0 { activeBins.append(bin) }
      binCounts[bin] += 1
      samples.append((bin, (r << 16) | (g << 8) | b, r, g, b))
    }

    guard !activeBins.isEmpty else { return nil }

    var bestBin = activeBins[0]
    var bestScore = -1
    var bestDirectCount = -1
    for bin in activeBins {
      let br = (bin >> 10) & 31
      let bg = (bin >> 5) & 31
      let bb = bin & 31
      var neighborhood = 0
      for dr in max(0, br - 1)...min(31, br + 1) {
        for dg in max(0, bg - 1)...min(31, bg + 1) {
          for db in max(0, bb - 1)...min(31, bb + 1) {
            neighborhood += binCounts[(dr << 10) | (dg << 5) | db]
          }
        }
      }
      let direct = binCounts[bin]
      let score = direct + neighborhood
      if score > bestScore || (score == bestScore && direct > bestDirectCount) {
        bestBin = bin
        bestScore = score
        bestDirectCount = direct
      }
    }

    var exactCounts: [Int: Int] = [:]
    var sumR = 0, sumG = 0, sumB = 0, clusterCount = 0
    var modePacked = samples[0].packed
    var modeCount = 0
    for sample in samples where sample.bin == bestBin {
      let nextCount = (exactCounts[sample.packed] ?? 0) + 1
      exactCounts[sample.packed] = nextCount
      if nextCount > modeCount {
        modeCount = nextCount
        modePacked = sample.packed
      }
      sumR += sample.r
      sumG += sample.g
      sumB += sample.b
      clusterCount += 1
    }

    guard clusterCount > 0 else { return nil }
    if modeCount * 4 >= clusterCount {
      return AnnotationColor(
        red: Double((modePacked >> 16) & 255) / 255,
        green: Double((modePacked >> 8) & 255) / 255,
        blue: Double(modePacked & 255) / 255
      )
    }
    return AnnotationColor(
      red: (Double(sumR) / Double(clusterCount)).rounded() / 255,
      green: (Double(sumG) / Double(clusterCount)).rounded() / 255,
      blue: (Double(sumB) / Double(clusterCount)).rounded() / 255
    )
  }

  static func copy(_ hex: String) throws {
    let item = try History.shared.addText(hex, application: Bundle.main.bundleIdentifier).item
    guard Clipboard.shared.copy(item, recordCopy: false) else { throw Clipboard.Failure.cannotCopy }
  }
  static func drawLoupe(image: CGImage, point: CGPoint, at origin: CGPoint, context: CGContext, sampledText: String? = nil) {
    let rect = CGRect(x: floor(point.x) - 4, y: floor(point.y) - 4, width: 9, height: 9)
    let box = CGRect(origin: origin, size: CGSize(width: 144, height: 180))
    context.saveGState(); defer { context.restoreGState() }
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -2), blur: 10, color: NSColor.black.withAlphaComponent(0.25).cgColor)
    context.setFillColor(NSColor.windowBackgroundColor.cgColor)
    context.fill(box)
    context.restoreGState()
    context.interpolationQuality = .none
    let clipped = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    if let patch = image.cropping(to: clipped) {
      let target = CGRect(x: origin.x + (clipped.minX - rect.minX) * 16, y: origin.y + (clipped.minY - rect.minY) * 16,
        width: clipped.width * 16, height: clipped.height * 16)
      context.saveGState(); context.translateBy(x: target.minX, y: target.maxY); context.scaleBy(x: 1, y: -1)
      context.draw(patch, in: CGRect(origin: .zero, size: target.size)); context.restoreGState()
    }
    context.setStrokeColor(NSColor.gray.withAlphaComponent(0.6).cgColor); context.setLineWidth(0.5)
    for offset in stride(from: CGFloat(0), through: 144, by: 16) {
      context.move(to: CGPoint(x: origin.x + offset, y: origin.y)); context.addLine(to: CGPoint(x: origin.x + offset, y: origin.y + 144))
      context.move(to: CGPoint(x: origin.x, y: origin.y + offset)); context.addLine(to: CGPoint(x: origin.x + 144, y: origin.y + offset))
    }
    context.strokePath(); context.setStrokeColor(NSColor.white.cgColor); context.setLineWidth(2)
    context.stroke(CGRect(x: origin.x + 64, y: origin.y + 64, width: 16, height: 16))
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    let text = sampledText ?? hex(image: image, point: point) ?? "—"
    (text as NSString).draw(at: CGPoint(x: origin.x + 12, y: origin.y + 151), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 17, weight: .medium), .foregroundColor: NSColor.labelColor])
    NSGraphicsContext.restoreGraphicsState()
  }
}

extension AnnotationSession {
  func samplingSource(at point: CGPoint) -> (CGImage, CGPoint)? {
    for layer in imageLayers.reversed() {
      guard let image = sourceImages[layer.id] else { continue }
      let angle = -CGFloat(layer.rotation * .pi / 180)
      let x = point.x - layer.frame.midX, y = point.y - layer.frame.midY
      let local = CGPoint(x: (x * cos(angle) - y * sin(angle) + layer.frame.width / 2) * CGFloat(image.width) / layer.frame.width,
        y: (x * sin(angle) + y * cos(angle) + layer.frame.height / 2) * CGFloat(image.height) / layer.frame.height)
      if local.x >= 0, local.y >= 0, local.x < CGFloat(image.width), local.y < CGFloat(image.height) { return (image, local) }
    }
    return nil
  }

  func snapRulerPoint(
    _ point: CGPoint,
    scale: CGFloat = 1,
    tolerance: CGFloat? = nil,
    shiftConstrainedFrom start: CGPoint? = nil
  ) -> ColorEdgeDetector.SnapResult {
    ColorEdgeDetector.snapPoint(point, in: image, scale: scale, tolerance: tolerance, shiftConstrainedFrom: start)
  }
}

nonisolated enum ColorEdgeDetector {
  private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

  struct SnapResult: Equatable, Sendable {
    var point: CGPoint
    var snappedX: Bool
    var snappedY: Bool
    var guides: [CanvasAlignmentGuide]
  }

  static func snapPoint(
    _ point: CGPoint,
    in image: CGImage,
    scale: CGFloat = 1,
    tolerance: CGFloat? = nil,
    shiftConstrainedFrom start: CGPoint? = nil
  ) -> SnapResult {
    guard point.x.isFinite, point.y.isFinite else {
      return SnapResult(point: point, snappedX: false, snappedY: false, guides: [])
    }
    let imgW = image.width, imgH = image.height
    guard imgW > 1, imgH > 1 else {
      return SnapResult(point: point, snappedX: false, snappedY: false, guides: [])
    }

    let tol = tolerance ?? min(12.0, max(3.0, 8.0 / scale))
    guard tol.isFinite, tol > 0 else {
      return SnapResult(point: point, snappedX: false, snappedY: false, guides: [])
    }
    let R = Int(ceil(tol))
    let x0 = Double(point.x), y0 = Double(point.y)

    let xMin = max(0, Int(floor(x0)) - R - 1)
    let xMax = min(imgW, Int(ceil(x0)) + R + 1)
    let yMin = max(0, Int(floor(y0)) - R - 1)
    let yMax = min(imgH, Int(ceil(y0)) + R + 1)
    let patchW = xMax - xMin, patchH = yMax - yMin

    guard patchW > 1, patchH > 1,
          let cropped = image.cropping(to: CGRect(x: xMin, y: yMin, width: patchW, height: patchH)) else {
      return SnapResult(point: point, snappedX: false, snappedY: false, guides: [])
    }

    var bytes = [UInt8](repeating: 0, count: patchW * patchH * 4)
    guard let ctx = CGContext(
      data: &bytes,
      width: patchW,
      height: patchH,
      bitsPerComponent: 8,
      bytesPerRow: patchW * 4,
      space: sRGBColorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
      return SnapResult(point: point, snappedX: false, snappedY: false, guides: [])
    }
    ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: patchW, height: patchH))

    let cx = x0 - Double(xMin), cy = y0 - Double(yMin)

    var allowX = true
    var allowY = true
    if let start {
      let dx = point.x - start.x, dy = point.y - start.y
      if abs(dy) < 0.001 && abs(dx) > 0.001 {
        allowY = false
      } else if abs(dx) < 0.001 && abs(dy) > 0.001 {
        allowX = false
      }
    }

    var snappedX = point.x
    var didSnapX = false
    var snappedY = point.y
    var didSnapY = false

    if allowX {
      if abs(point.x - 0) <= tol {
        snappedX = 0; didSnapX = true
      } else if abs(point.x - CGFloat(imgW)) <= tol {
        snappedX = CGFloat(imgW); didSnapX = true
      }
    }
    if allowY {
      if abs(point.y - 0) <= tol {
        snappedY = 0; didSnapY = true
      } else if abs(point.y - CGFloat(imgH)) <= tol {
        snappedY = CGFloat(imgH); didSnapY = true
      }
    }

    @inline(__always)
    func colorDist(_ p1: Int, _ p2: Int) -> Double {
      let dr = Double(bytes[p1]) - Double(bytes[p2])
      let dg = Double(bytes[p1 + 1]) - Double(bytes[p2 + 1])
      let db = Double(bytes[p1 + 2]) - Double(bytes[p2 + 2])
      let da = Double(bytes[p1 + 3]) - Double(bytes[p2 + 3])
      return sqrt(dr * dr + dg * dg + db * db + da * da)
    }

    let gradientThreshold = 20.0

    func bestAxisSnap(
      length: Int,
      center: Double,
      origin: Int,
      orthogonalCenter: Double,
      orthogonalLength: Int,
      pairIndices: (Int, Int) -> (Int, Int)
    ) -> CGFloat? {
      var bestDist = Double.infinity
      var bestGrad = 0.0
      var bestPos: CGFloat?
      let orthoStart = max(0, Int(orthogonalCenter) - 3)
      let orthoEnd = min(orthogonalLength - 1, Int(orthogonalCenter) + 3)
      guard orthoStart <= orthoEnd else { return nil }
      for pos in 0..<(length - 1) {
        let boundary = Double(pos + 1)
        let dist = abs(boundary - center)
        guard dist <= Double(tol) else { continue }
        var totalD = 0.0
        var cnt = 0
        for ortho in orthoStart...orthoEnd {
          let (idx1, idx2) = pairIndices(pos, ortho)
          totalD += colorDist(idx1, idx2)
          cnt += 1
        }
        let grad = cnt > 0 ? totalD / Double(cnt) : 0
        if grad >= gradientThreshold,
           dist < bestDist || (abs(dist - bestDist) < 0.75 && grad > bestGrad) {
          bestDist = dist
          bestPos = CGFloat(Double(origin) + boundary)
          bestGrad = grad
        }
      }
      return bestPos
    }

    if allowX && !didSnapX,
       let bestX = bestAxisSnap(length: patchW, center: cx, origin: xMin, orthogonalCenter: cy, orthogonalLength: patchH,
                                pairIndices: { x, y in ((y * patchW + x) * 4, (y * patchW + x + 1) * 4) }) {
      snappedX = bestX
      didSnapX = true
    }

    if allowY && !didSnapY,
       let bestY = bestAxisSnap(length: patchH, center: cy, origin: yMin, orthogonalCenter: cx, orthogonalLength: patchW,
                                pairIndices: { y, x in ((y * patchW + x) * 4, ((y + 1) * patchW + x) * 4) }) {
      snappedY = bestY
      didSnapY = true
    }

    var guides: [CanvasAlignmentGuide] = []
    let guideHalfSpan = max(10.0, 16.0 / scale)
    if didSnapX {
      guides.append(CanvasAlignmentGuide(
        start: CGPoint(x: snappedX, y: max(0, snappedY - guideHalfSpan)),
        end: CGPoint(x: snappedX, y: min(CGFloat(imgH), snappedY + guideHalfSpan))
      ))
    }
    if didSnapY {
      guides.append(CanvasAlignmentGuide(
        start: CGPoint(x: max(0, snappedX - guideHalfSpan), y: snappedY),
        end: CGPoint(x: min(CGFloat(imgW), snappedX + guideHalfSpan), y: snappedY)
      ))
    }

    return SnapResult(point: CGPoint(x: snappedX, y: snappedY), snappedX: didSnapX, snappedY: didSnapY, guides: guides)
  }
}

/// A short-lived frozen desktop sampling session. No polling or screen images survive Escape.
@MainActor final class DesktopColorPicker {
  static let shared = DesktopColorPicker()
  private(set) var panels: [NSPanel] = []
  private var hidden: [NSWindow] = []
  private var previousApplication: NSRunningApplication?
  private var task: Task<Void, Never>?
  private var cursorPushed = false
  private var localKeyMonitor: Any?
  private var globalKeyMonitor: Any?
  private var screenChangeObserver: NSObjectProtocol?
  private let ensureAccess: @MainActor () -> Bool
  private let sleepBeforeCapture: @MainActor () async throws -> Void
  private let captureDisplays: @MainActor () async throws -> [(CaptureDisplay, CGImage)]

  var isActive: Bool { !panels.isEmpty || task != nil }

  init(
    ensureAccess: @escaping @MainActor () -> Bool = { CapturePermission.ensureAccess() },
    sleepBeforeCapture: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(100)) },
    captureDisplays: @escaping @MainActor () async throws -> [(CaptureDisplay, CGImage)] = DesktopColorPicker.defaultCaptureDisplays
  ) {
    self.ensureAccess = ensureAccess
    self.sleepBeforeCapture = sleepBeforeCapture
    self.captureDisplays = captureDisplays
  }

  private static func defaultCaptureDisplays() async throws -> [(CaptureDisplay, CGImage)] {
    try await ScreenCaptureService.captureDisplays()
  }

  func toggle() {
    if isActive { finish(); return }
    if let editor = NSApp.keyWindow?.windowController as? AnnotationWindowController {
      editor.session.commitPendingText?()
      editor.session.tool = editor.session.tool == .eyedropper ? .select : .eyedropper
      return
    }
    AppState.shared.popup.close()
    guard ensureAccess() else { return }
    OCRResultPresenter.shared.dismiss()
    previousApplication = NSWorkspace.shared.frontmostApplication
    let popupPanel = AppState.shared.appDelegate?.panel
    let hadPopup = popupPanel?.isVisible == true
    if hadPopup {
      popupPanel?.orderOut(nil)
    }
    hidden = NSApp.windows.filter { $0.isVisible && !$0.isMiniaturized && $0 !== popupPanel }
    hidden.forEach { $0.orderOut(nil) }
    SettingsHostClient.shared.hideForCapture()

    if !cursorPushed {
      NSCursor.eyedropper.push()
      cursorPushed = true
    }

    if localKeyMonitor == nil {
      localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        if event.keyCode == 53 || KeyChord(event) == .pickColor {
          self?.finish(copied: false)
          return nil
        }
        return event
      }
    }
    if globalKeyMonitor == nil {
      globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
        if event.keyCode == 53 || KeyChord(event) == .pickColor {
          self?.finish(copied: false)
        }
      }
    }
    if screenChangeObserver == nil {
      screenChangeObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.finish(copied: false) }
      }
    }

    task = Task { [weak self] in
      guard let self else { return }
      do {
        try await SettingsHostClient.shared.waitUntilHiddenForCapture()
        if hadPopup || !self.hidden.isEmpty {
          try await self.sleepBeforeCapture()
        } else {
          try await Task.sleep(for: .milliseconds(25))
        }
        let captured = try await self.captureDisplays()
        try Task.checkCancellation()
        guard !captured.isEmpty else {
          self.finish()
          return
        }
        let mouseLocation = NSEvent.mouseLocation
        for (display, image) in captured {
          let panel = SamplingPanel(contentRect: display.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
          panel.level = .screenSaver; panel.isReleasedWhenClosed = false
          panel.hidesOnDeactivate = false; panel.hasShadow = false; panel.acceptsMouseMovedEvents = true
          panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
          panel.animationBehavior = .none
          panel.isOpaque = false
          panel.backgroundColor = .clear
          panel.sharingType = .none
          let samplingView = DesktopSamplingView(image: image, displayScale: display.scale, finish: { [weak self] copied in self?.finish(copied: copied) })
          panel.contentView = samplingView
          samplingView.updatePointer(screenPoint: mouseLocation)
          panel.makeFirstResponder(samplingView); self.panels.append(panel)
        }
        await NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          context.allowsImplicitAnimation = false
          CATransaction.begin()
          CATransaction.setDisableActions(true)
          for panel in self.panels {
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            panel.orderFrontRegardless()
            panel.displayIfNeeded()
          }
          let underPointer = self.panels.first { $0.frame.contains(mouseLocation) } ?? self.panels.first
          underPointer?.makeKey()
          CATransaction.commit()
        }
        CATransaction.flush()
        self.task = nil
      } catch is CancellationError { }
      catch {
        LocalDiagnostics.shared.error(error, component: .capture)
        self.finish()
        os.Logger(subsystem: "com.thekarchan.Firr", category: "ColorSampling").error("Desktop color sampling failed to start: \(error.localizedDescription)")
        if CapturePermission.isPermissionError(error) {
          CapturePermission.openSettings()
        }
      }
    }
  }
  func finish(copied: Bool = false) {
    task?.cancel(); task = nil
    if let localKeyMonitor {
      NSEvent.removeMonitor(localKeyMonitor)
      self.localKeyMonitor = nil
    }
    if let globalKeyMonitor {
      NSEvent.removeMonitor(globalKeyMonitor)
      self.globalKeyMonitor = nil
    }
    if let screenChangeObserver {
      NotificationCenter.default.removeObserver(screenChangeObserver)
      self.screenChangeObserver = nil
    }
    if cursorPushed {
      NSCursor.pop()
      cursorPushed = false
    }
    for panel in panels { panel.orderOut(nil); panel.close(); panel.contentView = nil }
    panels = []
    hidden.forEach { $0.orderFront(nil) }; hidden = []
    SettingsHostClient.shared.restoreAfterCapture(focus: !copied)
    previousApplication?.activate(options: []); previousApplication = nil
  }
}
final class SamplingPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}
private final class PassThroughView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class LoupeOverlayView: NSView {
  let image: CGImage
  var pointer = CGPoint.zero
  var pixel = CGPoint.zero

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { false }

  init(image: CGImage) {
    self.image = image
    super.init(frame: .zero)
    wantsLayer = true
  }
  required init?(coder: NSCoder) { nil }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private var lastLoupeRect: CGRect?

  private func loupeRect(for point: CGPoint) -> CGRect? {
    guard bounds.contains(point) else { return nil }
    let origin = CGPoint(x: max(0, min(bounds.maxX - 144, point.x + 20)), y: max(0, min(bounds.maxY - 180, point.y + 20)))
    return CGRect(origin: origin, size: CGSize(width: 144, height: 180))
  }

  func update(pointer: CGPoint, pixel: CGPoint) {
    self.pointer = pointer
    self.pixel = pixel
    let nextRect = loupeRect(for: pointer)?.insetBy(dx: -24, dy: -24)
    let dirty: CGRect?
    switch (lastLoupeRect, nextRect) {
    case let (old?, new?): dirty = old.union(new)
    case let (old?, nil): dirty = old
    case let (nil, new?): dirty = new
    case (nil, nil): dirty = nil
    }
    lastLoupeRect = nextRect
    if let dirty { setNeedsDisplay(dirty) }
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let rect = loupeRect(for: pointer), let context = NSGraphicsContext.current?.cgContext else { return }
    ColorSampling.drawLoupe(image: image, point: pixel, at: rect.origin, context: context)
  }
}

@MainActor final class DesktopSamplingView: NSView {
  let image: CGImage
  let finish: (Bool) -> Void
  private(set) var pointer = CGPoint.zero
  private var tracking: NSTrackingArea?
  private let backgroundView: PassThroughView
  private let loupeOverlay: LoupeOverlayView

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { false }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  init(image: CGImage, displayScale: CGFloat = 2.0, finish: @escaping (Bool) -> Void) {
    self.image = image
    self.finish = finish
    self.backgroundView = PassThroughView(frame: .zero)
    self.loupeOverlay = LoupeOverlayView(image: image)
    super.init(frame: .zero)
    wantsLayer = true

    backgroundView.autoresizingMask = [.width, .height]
    backgroundView.wantsLayer = true
    backgroundView.layer?.contentsGravity = .resize
    backgroundView.layer?.contentsScale = displayScale
    backgroundView.layer?.contents = image
    addSubview(backgroundView)

    loupeOverlay.autoresizingMask = [.width, .height]
    addSubview(loupeOverlay)
  }

  convenience init(image: CGImage, finish: @escaping (Bool) -> Void) {
    self.init(image: image, displayScale: 2.0, finish: finish)
  }

  convenience init(image: CGImage, finish: @escaping () -> Void) {
    self.init(image: image, displayScale: 2.0, finish: { _ in finish() })
  }

  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    backgroundView.frame = bounds
    loupeOverlay.frame = bounds
  }

  override func resetCursorRects() {
    discardCursorRects()
    addCursorRect(bounds, cursor: .eyedropper)
  }
  override func updateTrackingAreas() {
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate], owner: self)
    tracking = area; addTrackingArea(area); super.updateTrackingAreas()
  }
  override func cursorUpdate(with event: NSEvent) {
    NSCursor.eyedropper.set()
  }
  var pixel: CGPoint { CGPoint(x: pointer.x * CGFloat(image.width) / max(1, bounds.width), y: pointer.y * CGFloat(image.height) / max(1, bounds.height)) }
  var currentHex: String? {
    guard bounds.contains(pointer) else { return nil }
    return ColorSampling.hex(image: image, point: pixel)
  }
  func updatePointer(screenPoint: CGPoint = NSEvent.mouseLocation) {
    guard let window else { return }
    pointer = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
    loupeOverlay.update(pointer: pointer, pixel: pixel)
    if backgroundView.superview == nil { needsDisplay = true }
  }
  override func mouseMoved(with event: NSEvent) {
    if window?.isKeyWindow == false { window?.makeKey() }
    NSCursor.eyedropper.set()
    pointer = convert(event.locationInWindow, from: nil)
    loupeOverlay.update(pointer: pointer, pixel: pixel)
    if backgroundView.superview == nil { needsDisplay = true }
  }
  override func mouseDragged(with event: NSEvent) {
    mouseMoved(with: event)
  }
  override func mouseEntered(with event: NSEvent) {
    window?.makeKey()
    NSCursor.eyedropper.set()
    mouseMoved(with: event)
  }
  override func mouseExited(with event: NSEvent) {
    pointer = CGPoint(x: -1, y: -1)
    loupeOverlay.update(pointer: pointer, pixel: CGPoint(x: -1, y: -1))
    if backgroundView.superview == nil { needsDisplay = true }
  }
  override func mouseDown(with event: NSEvent) {
    NSCursor.eyedropper.set()
    pointer = convert(event.locationInWindow, from: nil)
    if let hex = ColorSampling.hex(image: image, point: pixel) {
      do {
        try ColorSampling.copy(hex)
        finish(true)
        return
      } catch {
        LocalDiagnostics.shared.error(error, component: .annotation)
        os.Logger(subsystem: "com.thekarchan.Firr", category: "ColorSampling").error("Color copy failed: \(error.localizedDescription)")
        NSSound.beep()
      }
    }
    finish(false)
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 || KeyChord(event) == .pickColor { finish(false) } else { super.keyDown(with: event) }
  }
  override func cancelOperation(_ sender: Any?) { finish(false) }
  override func rightMouseDown(with event: NSEvent) { finish(false) }
  override func draw(_ dirtyRect: NSRect) {
    if backgroundView.superview == nil {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      context.saveGState()
      context.translateBy(x: 0, y: bounds.height)
      context.scaleBy(x: 1, y: -1)
      context.draw(image, in: bounds)
      context.restoreGState()
      guard bounds.contains(pointer) else { return }
      ColorSampling.drawLoupe(image: image, point: pixel, at: CGPoint(x: max(0, min(bounds.maxX - 144, pointer.x + 20)), y: max(0, min(bounds.maxY - 180, pointer.y + 20))), context: context)
    }
  }
}

extension NSCursor {
  static func symbolCursor(name: String, pointSize: CGFloat = 18, hotSpot: NSPoint) -> NSCursor {
    let size = NSSize(width: 24, height: 24)
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
    let baseSymbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    let foreground = baseSymbol?.withSymbolConfiguration(.init(paletteColors: [.black]))
    let outline = baseSymbol?.withSymbolConfiguration(.init(paletteColors: [.white]))

    let image = NSImage(size: size, flipped: true) { rect in
      let frame = rect.insetBy(dx: 2, dy: 2)
      for offset in [
        NSPoint(x: -1, y: 0), NSPoint(x: 1, y: 0), NSPoint(x: 0, y: -1), NSPoint(x: 0, y: 1),
        NSPoint(x: -1, y: -1), NSPoint(x: 1, y: 1), NSPoint(x: -1, y: 1), NSPoint(x: 1, y: -1)
      ] {
        outline?.draw(in: frame.offsetBy(dx: offset.x, dy: offset.y))
      }
      foreground?.draw(in: frame)
      return true
    }
    return NSCursor(image: image, hotSpot: hotSpot)
  }

  static let eyedropper: NSCursor = symbolCursor(name: "eyedropper", hotSpot: NSPoint(x: 4, y: 20))
  static let freeDraw: NSCursor = symbolCursor(name: "pencil", hotSpot: NSPoint(x: 5, y: 19))
  static let spotlight: NSCursor = symbolCursor(name: "wand.and.rays", hotSpot: NSPoint(x: 11, y: 11))
  static let stepMarker: NSCursor = symbolCursor(name: "ellipsis.message", hotSpot: NSPoint(x: 12, y: 12))
  static let moveCross: NSCursor = symbolCursor(name: "arrow.up.and.down.and.arrow.left.and.right", pointSize: 15, hotSpot: NSPoint(x: 12, y: 12))

  static let whiteCrosshair: NSCursor = {
    let size = NSSize(width: 21, height: 21)
    let image = NSImage(size: size, flipped: true) { _ in
      guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
      let path = CGMutablePath()
      path.move(to: CGPoint(x: 2.0, y: 10.0))
      path.addLine(to: CGPoint(x: 18.0, y: 10.0))
      path.move(to: CGPoint(x: 10.0, y: 2.0))
      path.addLine(to: CGPoint(x: 10.0, y: 18.0))

      ctx.saveGState()
      ctx.setShadow(offset: .zero, blur: 1.5, color: NSColor.black.withAlphaComponent(0.85).cgColor)
      ctx.addPath(path)
      ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.7).cgColor)
      ctx.setLineWidth(2.5)
      ctx.setLineCap(.round)
      ctx.strokePath()
      ctx.restoreGState()

      ctx.saveGState()
      ctx.addPath(path)
      ctx.setStrokeColor(NSColor.white.cgColor)
      ctx.setLineWidth(1.5)
      ctx.setLineCap(.square)
      ctx.strokePath()
      ctx.restoreGState()

      return true
    }
    return NSCursor(image: image, hotSpot: NSPoint(x: 10, y: 10))
  }()
}
