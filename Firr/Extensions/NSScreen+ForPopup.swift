import AppKit

extension NSScreen {
  static let fallbackVisibleFrame = CGRect(x: 0, y: 0, width: 1024, height: 768)

  static func visibleFrame(for anchor: CGRect?) -> CGRect {
    if let anchor, let screen = screens.max(by: {
      let a = $0.frame.intersection(anchor), b = $1.frame.intersection(anchor)
      return (a.isNull ? 0 : a.width * a.height) < (b.isNull ? 0 : b.width * b.height)
    }) { return screen.visibleFrame }
    return main?.visibleFrame ?? fallbackVisibleFrame
  }

  /// The source selects the display; hint positions never depend on window/selection geometry.
  static func hintScreenFrame(for anchor: CGRect?) -> CGRect {
    if let anchor, let screen = screens.max(by: {
      let a = $0.frame.intersection(anchor), b = $1.frame.intersection(anchor)
      return (a.isNull ? 0 : a.width * a.height) < (b.isNull ? 0 : b.width * b.height)
    }), screen.frame.intersects(anchor) { return screen.frame }
    return (screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main)?.frame ?? fallbackVisibleFrame
  }

  static var forPopup: NSScreen? {
    let desiredScreen = Preferences[.popupScreen]
    if desiredScreen == 0 || desiredScreen > NSScreen.screens.count {
      return NSScreen.main
    } else {
      return NSScreen.screens[desiredScreen - 1]
    }
  }
}
