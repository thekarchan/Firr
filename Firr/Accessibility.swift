import AppKit

struct Accessibility {
  static var isGranted: Bool { AXIsProcessTrustedWithOptions(nil) }

  static func requestAccess() {
    // Public Accessibility option key; the SDK imports its C constant as mutable.
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    if !AXIsProcessTrustedWithOptions(options) {
      openSettings()
    }
  }
  static func openSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
      NSWorkspace.shared.open(url)
    }
  }
  @discardableResult static func check() -> Bool {
    isGranted
  }
}
