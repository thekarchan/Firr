import AppKit
import SwiftUI

@MainActor final class SetupGuide: NSWindowController, NSWindowDelegate {
  static private var current: SetupGuide?
  private var surfaceStyleObservation: Preferences.Observation?

  static func show() {
    if current == nil { current = SetupGuide() }
    current?.showWindow(nil)
    current?.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private init() {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 650, height: 580),
                          styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
    window.title = NSLocalizedString("Set up Firr", comment: "")
    window.isReleasedWhenClosed = false
    window.applyFirrPanelSurfaceStyle()
    window.center()
    super.init(window: window)
    window.delegate = self
    surfaceStyleObservation = Preferences.observe(.translucentPanelBackground) { [weak self] change in
      self?.window?.applyFirrPanelSurfaceStyle(translucent: change.newValue)
    }
    window.contentViewController = NSHostingController(rootView: SetupGuideView { [weak self] reveal in
      self?.finishGuide(reveal: reveal)
    })
  }
  required init?(coder: NSCoder) { nil }

  private func finishGuide(reveal: Bool) {
    Preferences[.setupGuideSeen] = true
    window?.close()
    if reveal && !AppEnvironment.current.isTesting {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        (NSApp.delegate as? AppDelegate)?.openPopup(at: .statusItem)
      }
    }
  }
  func windowWillClose(_ notification: Notification) {
    Preferences[.setupGuideSeen] = true
    surfaceStyleObservation?.invalidate(); surfaceStyleObservation = nil
    window?.contentViewController = nil
    window?.delegate = nil
    Self.current = nil
  }
}
