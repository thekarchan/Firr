import CoreGraphics
import Foundation

nonisolated struct CaptureDisplay: Equatable, Sendable {
  let id: UInt32
  /// AppKit global points: origin at bottom left of primary display, Y upwards.
  let frame: CGRect
  let scale: CGFloat
}

nonisolated struct CapturePlan: Sendable {
  struct Tile: Sendable {
    let displayID: UInt32
    /// ScreenCaptureKit points relative to this display's top left.
    let source: CGRect
    /// Pixels relative to the output's bottom left, for CGContext drawing.
    let destination: CGRect
  }
  let region: CGRect
  let displays: [CaptureDisplay]
  let scale: CGFloat
  let width: Int
  let height: Int
  let tiles: [Tile]

  static func screen(at point: CGPoint, displays: [CaptureDisplay]) -> CapturePlan? {
    guard let display = displays.first(where: { $0.frame.contains(point) }) ?? displays.first else { return nil }
    return CapturePlan(region: display.frame, displays: displays)
  }

  init?(region: CGRect, displays: [CaptureDisplay]) {
    let region = region.standardized
    guard [region.minX, region.minY, region.maxX, region.maxY, region.width, region.height].allSatisfy({ $0.isFinite }),
          region.width >= 1, region.height >= 1 else { return nil }
    let intersected = displays.filter {
      let frame = $0.frame.standardized
      guard [frame.minX, frame.minY, frame.maxX, frame.maxY, frame.width, frame.height].allSatisfy({ $0.isFinite }),
            $0.scale.isFinite, $0.scale > 0 else { return false }
      let part = frame.intersection(region)
      return !part.isNull && part.width > 0 && part.height > 0
    }
    guard let scale = intersected.map(\.scale).max() else { return nil }
    // No policy size limit: reject only unrepresentable output dimensions.
    let w = ceil(region.width * scale), h = ceil(region.height * scale)
    guard w > 0, h > 0, w < CGFloat(Int.max / 4), h < CGFloat(Int.max / 4), w * h < CGFloat(Int.max / 4) else { return nil }
    let tiles = intersected.compactMap { display -> Tile? in
      let part = display.frame.intersection(region)
      let left = ((part.minX - region.minX) * scale).rounded()
      let right = ((part.maxX - region.minX) * scale).rounded()
      let bottom = ((part.minY - region.minY) * scale).rounded()
      let top = ((part.maxY - region.minY) * scale).rounded()
      guard right > left, top > bottom else { return nil }
      return Tile(displayID: display.id,
                  source: CGRect(x: part.minX - display.frame.minX, y: display.frame.maxY - part.maxY,
                                 width: part.width, height: part.height),
                  destination: CGRect(x: left, y: bottom, width: right - left, height: top - bottom))
    }
    guard !tiles.isEmpty else { return nil }
    self.region = region; self.displays = displays; self.scale = scale; width = Int(w); height = Int(h)
    self.tiles = tiles
  }
}
