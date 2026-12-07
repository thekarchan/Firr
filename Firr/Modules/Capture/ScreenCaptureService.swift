import AppKit
import ScreenCaptureKit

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
