import AppKit
import ScreenCaptureKit
import Vision

@MainActor enum ScreenCaptureService {
  enum Failure: LocalizedError {
    case displayChanged, cannotCreateImage
    var errorDescription: String? {
      switch self {
      case .displayChanged: return NSLocalizedString("The display arrangement changed. Select the region again.", comment: "")
      case .cannotCreateImage: return NSLocalizedString("Unable to create the screenshot.", comment: "")
      }
    }
  }
  static var displays: [CaptureDisplay] {
    NSScreen.screens.compactMap { screen in
      guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return nil }
      return CaptureDisplay(id: id, frame: screen.frame, scale: screen.backingScaleFactor)
    }
  }

  /// Returns front-to-back on-screen application window frames in AppKit global
  /// points, clipped to the displays they intersect.
  static func onScreenWindowFrames(for displays: [CaptureDisplay]) -> [CGRect] {
    guard let list = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return []
    }
    return windowFrames(from: list, displays: displays)
  }

  nonisolated static func windowFrames(
    from windowInfoList: [[String: Any]],
    displays: [CaptureDisplay],
    excludingPID: pid_t? = nil
  ) -> [CGRect] {
    guard let primaryHeight = displays.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? displays.first?.frame.height else {
      return []
    }
    let ignoredOwners: Set<String> = [
      "WindowManager", "Window Server", "Dock", "Control Center", "Notification Center"
    ]
    var result: [CGRect] = []
    for info in windowInfoList {
      guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0 else { continue }
      if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0 { continue }
      if let excludingPID,
         let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
         pid == excludingPID {
        continue
      }
      if let owner = info[kCGWindowOwnerName as String] as? String, ignoredOwners.contains(owner) { continue }
      guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
            let cgRect = CGRect(dictionaryRepresentation: boundsDict),
            cgRect.width >= 16, cgRect.height >= 16 else { continue }
      let appKitRect = CGRect(
        x: cgRect.origin.x,
        y: primaryHeight - cgRect.maxY,
        width: cgRect.width,
        height: cgRect.height
      )
      let intersecting = displays.filter {
        let part = $0.frame.intersection(appKitRect)
        return !part.isNull && !part.isEmpty
      }
      guard !intersecting.isEmpty else { continue }
      let clipBounds = intersecting.reduce(CGRect.null) { $0.union($1.frame) }
      let clipped = appKitRect.intersection(clipBounds)
      guard !clipped.isNull, clipped.width >= 16, clipped.height >= 16 else { continue }
      result.append(clipped)
    }
    return result
  }

  /// Detects prominent axis-aligned UI rectangles (such as web modals, dialogs,
  /// and cards) inside frozen display images in AppKit global coordinates.
  nonisolated static func detectSubRegions(
    in frozenImages: [UInt32: CGImage],
    displays: [CaptureDisplay]
  ) -> [CGRect] {
    var regions: [CGRect] = []
    for display in displays {
      guard let image = frozenImages[display.id] else { continue }
      let request = VNDetectRectanglesRequest()
      request.maximumObservations = 20
      request.minimumSize = 0.08
      request.minimumAspectRatio = 0.2
      request.quadratureTolerance = 5
      request.minimumConfidence = 0.55
      let handler = VNImageRequestHandler(cgImage: image, options: [:])
      try? handler.perform([request])
      for obs in request.results ?? [] {
        // Keep strictly horizontal/vertical UI rectangles.
        guard abs(obs.topLeft.y - obs.topRight.y) < 0.01,
              abs(obs.bottomLeft.y - obs.bottomRight.y) < 0.01,
              abs(obs.topLeft.x - obs.bottomLeft.x) < 0.01,
              abs(obs.topRight.x - obs.bottomRight.x) < 0.01 else {
          continue
        }
        let box = obs.boundingBox
        let rect = CGRect(
          x: display.frame.minX + box.minX * display.frame.width,
          y: display.frame.minY + box.minY * display.frame.height,
          width: box.width * display.frame.width,
          height: box.height * display.frame.height
        ).integral
        guard rect.width >= 80, rect.height >= 80 else { continue }
        regions.append(rect)
      }
    }
    return regions
  }

  /// Estimates a window or modal's corner radius (in points) by sampling the
  /// 45° corner diagonals in the frozen display image.
  nonisolated static func estimateCornerRadius(
    for rect: CGRect,
    in frozenImages: [UInt32: CGImage],
    displays: [CaptureDisplay]
  ) -> CGFloat? {
    guard let display = displays.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) })
            ?? displays.first(where: { !$0.frame.intersection(rect).isEmpty }),
          let image = frozenImages[display.id] else {
      return nil
    }
    let scaleX = CGFloat(image.width) / max(1, display.frame.width)
    let scaleY = CGFloat(image.height) / max(1, display.frame.height)
    let scale = (scaleX + scaleY) / 2
    let pxRect = CGRect(
      x: (rect.minX - display.frame.minX) * scaleX,
      y: (display.frame.maxY - rect.maxY) * scaleY,
      width: rect.width * scaleX,
      height: rect.height * scaleY
    ).integral
    let maxD = min(Int(ceil(28 * scale * 0.30)), Int(min(pxRect.width, pxRect.height) / 4))
    guard maxD >= 2 else { return nil }
    let pad = 2
    let patchSize = maxD + 4 + pad
    let corners: [(CGPoint, CGPoint)] = [
      (CGPoint(x: pxRect.minX, y: pxRect.minY), CGPoint(x: 1, y: 1)),
      (CGPoint(x: pxRect.maxX - 1, y: pxRect.minY), CGPoint(x: -1, y: 1)),
      (CGPoint(x: pxRect.minX, y: pxRect.maxY - 1), CGPoint(x: 1, y: -1)),
      (CGPoint(x: pxRect.maxX - 1, y: pxRect.maxY - 1), CGPoint(x: -1, y: -1))
    ]
    var estimates: [CGFloat] = []
    let space = CGColorSpaceCreateDeviceRGB()
    for (origin, dir) in corners {
      let startX = origin.x - dir.x * CGFloat(pad)
      let startY = origin.y - dir.y * CGFloat(pad)
      let cropX = dir.x > 0 ? startX : startX - CGFloat(patchSize - 1)
      let cropY = dir.y > 0 ? startY : startY - CGFloat(patchSize - 1)
      let cropRect = CGRect(x: cropX, y: cropY, width: CGFloat(patchSize), height: CGFloat(patchSize))
      guard cropRect.minX >= 0, cropRect.minY >= 0,
            cropRect.maxX <= CGFloat(image.width), cropRect.maxY <= CGFloat(image.height),
            let cropped = image.cropping(to: cropRect) else { continue }
      var pixels = [UInt8](repeating: 0, count: patchSize * patchSize * 4)
      guard let ctx = CGContext(data: &pixels, width: patchSize, height: patchSize, bitsPerComponent: 8,
                                bytesPerRow: patchSize * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
      ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: patchSize, height: patchSize))
      func rgb(_ offset: Int) -> (Int, Int, Int) {
        let step = pad + offset
        let lx = dir.x > 0 ? step : (patchSize - 1 - step)
        let ly = dir.y > 0 ? step : (patchSize - 1 - step)
        let idx = (ly * patchSize + lx) * 4
        return (Int(pixels[idx]), Int(pixels[idx + 1]), Int(pixels[idx + 2]))
      }
      func dist(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
      }
      let cornerColor = rgb(0)
      let inColor = rgb(maxD + 2)
      if dist(cornerColor, inColor) < 24 {
        let outsideColor = rgb(-pad)
        if dist(outsideColor, inColor) >= 24 {
          estimates.append(0)
        }
        continue
      }
      for d in 0...maxD {
        let c = rgb(d)
        if dist(c, inColor) < dist(c, cornerColor) {
          let radiusPt = (CGFloat(d) / (1.0 - sqrt(0.5))) / scale
          estimates.append(radiusPt)
          break
        }
      }
    }
    guard !estimates.isEmpty else { return nil }
    estimates.sort()
    return estimates[estimates.count / 2].rounded()
  }

  static func capture(window filter: SCContentFilter) async throws -> CGImage {
    guard let pixels = CapturePixelSize(size: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale)) else {
      throw Failure.cannotCreateImage
    }
    try AnnotationRenderer.validateSize(CGSize(width: pixels.width, height: pixels.height))
    let configuration = SCStreamConfiguration()
    configuration.width = pixels.width
    configuration.height = pixels.height
    configuration.showsCursor = false
    configuration.captureResolution = .best
    try Task.checkCancellation()
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    try Task.checkCancellation()
    return image
  }

  static func capture(plan: CapturePlan, excluding windowIDs: Set<UInt32>) async throws -> CGImage {
    try AnnotationRenderer.validateSize(CGSize(width: plan.width, height: plan.height))
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    guard let context = CGContext(data: nil, width: plan.width, height: plan.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.cannotCreateImage }
    let excluded = content.windows.filter { windowIDs.contains($0.windowID) }
    context.interpolationQuality = .high
    for tile in plan.tiles {
      try Task.checkCancellation()
      guard displays == plan.displays else { throw Failure.displayChanged }
      guard let display = content.displays.first(where: { $0.displayID == tile.displayID }) else { throw Failure.displayChanged }
      let filter = SCContentFilter(display: display, excludingWindows: excluded)
      let configuration = SCStreamConfiguration()
      configuration.sourceRect = tile.source
      configuration.width = Int(tile.destination.width)
      configuration.height = Int(tile.destination.height)
      configuration.showsCursor = false
      configuration.scalesToFit = true
      configuration.preservesAspectRatio = false
      configuration.captureResolution = .best
      let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
      try Task.checkCancellation()
      guard displays == plan.displays else { throw Failure.displayChanged }
      context.draw(image, in: tile.destination)
    }
    guard let image = context.makeImage() else { throw Failure.cannotCreateImage }
    return image
  }

  static func captureDisplays(
    captureFrame: (@MainActor (CaptureDisplay) async throws -> CGImage)? = nil
  ) async throws -> [(CaptureDisplay, CGImage)] {
    let displays = self.displays
    guard !displays.isEmpty else { return [] }
    var captured: [(CaptureDisplay, CGImage)] = []
    for display in displays {
      try Task.checkCancellation()
      guard self.displays == displays else { throw Failure.displayChanged }
      let image: CGImage
      if let captureFrame { image = try await captureFrame(display) }
      else { image = try await captureDisplayFrame(display) }
      try Task.checkCancellation()
      guard self.displays == displays else { throw Failure.displayChanged }
      captured.append((display, image))
    }
    return captured
  }

  private static func captureDisplayFrame(_ display: CaptureDisplay) async throws -> CGImage {
    guard let pixels = CapturePixelSize(size: display.frame.size, scale: display.scale) else {
      throw Failure.cannotCreateImage
    }
    try AnnotationRenderer.validateSize(CGSize(width: pixels.width, height: pixels.height))
    // A freeze frame is presented back on the same display. Keep the native
    // screenshot's pixels and color space instead of passing through the
    // cropped/export compositor and its sRGB conversion.
    if #available(macOS 26.0, *) {
      let configuration = SCScreenshotConfiguration()
      configuration.showsCursor = false
      configuration.displayIntent = .local
      configuration.dynamicRange = .sdr
      configuration.ignoreShadows = false
      let output = try await SCScreenshotManager.captureScreenshot(
        rect: CGDisplayBounds(display.id), configuration: configuration)
      guard let image = output.sdrImage else { throw Failure.cannotCreateImage }
      return image
    }
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let screen = content.displays.first(where: { $0.displayID == display.id }) else {
      throw Failure.displayChanged
    }
    let configuration = SCStreamConfiguration()
    configuration.width = pixels.width
    configuration.height = pixels.height
    configuration.showsCursor = false
    configuration.captureResolution = .best
    return try await SCScreenshotManager.captureImage(
      contentFilter: SCContentFilter(display: screen, excludingWindows: []), configuration: configuration)
  }

  static func compose(plan: CapturePlan, from frozenImages: [UInt32: CGImage]) -> CGImage? {
    do { try AnnotationRenderer.validateSize(CGSize(width: plan.width, height: plan.height)) }
    catch { return nil }
    guard let context = CGContext(data: nil, width: plan.width, height: plan.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    for tile in plan.tiles {
      guard let displayImage = frozenImages[tile.displayID],
            let display = plan.displays.first(where: { $0.id == tile.displayID }) else { return nil }
      let scaleX = CGFloat(displayImage.width) / max(1, display.frame.width)
      let scaleY = CGFloat(displayImage.height) / max(1, display.frame.height)
      // A mixed-scale output tile can be narrower than one source pixel.
      let pixelSource = CGRect(x: tile.source.minX * scaleX, y: tile.source.minY * scaleY,
                               width: tile.source.width * scaleX, height: tile.source.height * scaleY).integral
      guard let cropped = displayImage.cropping(to: pixelSource) else { return nil }
      context.draw(cropped, in: tile.destination)
    }
    return context.makeImage()
  }
}
