import AppKit
import ScreenCaptureKit

@MainActor enum CapturePermission {
  static var isGranted: Bool { CGPreflightScreenCaptureAccess() }
  @discardableResult static func requestAccess() -> Bool { CGRequestScreenCaptureAccess() }

  /// Permission is requested only after the user starts a capture, never at launch.
  static func ensureAccess() -> Bool {
    if isGranted { return true }
    OCRResultPresenter.shared.showNotice(
      NSLocalizedString("Firr needs Screen Recording access to capture a region for screenshots or on-device text recognition. Enable Firr in System Settings → Privacy & Security → Screen Recording, then try again.", comment: ""),
      isError: true
    )
    if !requestAccess() {
      openSettings()
    }
    return false
  }
  static func isPermissionError(_ error: Error) -> Bool {
    let error = error as NSError
    return !isGranted || (error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userDeclined.rawValue)
  }
  static func openSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
      NSWorkspace.shared.open(url)
    }
  }
}
