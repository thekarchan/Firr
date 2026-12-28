import AppKit
import ServiceManagement
import SwiftUI

@MainActor final class StartupHome: NSWindowController, NSWindowDelegate {
  static private(set) var current: StartupHome?

  /// Decides whether the startup home screen should be presented at launch.
  /// If launch-at-login is enabled, the startup screen is automatically skipped.
  static func shouldPresentAtLaunch(status: SMAppService.Status = SMAppService.mainApp.status) -> Bool {
    status != .enabled
  }

  static func show(initialLaunchAtLogin: Bool? = nil, onFinish: ((Bool) -> Void)? = nil) {
    if current == nil {
      current = StartupHome(initialLaunchAtLogin: initialLaunchAtLogin, onFinish: onFinish)
    }
    current?.showWindow(nil)
    current?.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  static func dismiss() {
    current?.window?.close()
  }

  private var onFinish: ((Bool) -> Void)?
  private var surfaceStyleObservation: Preferences.Observation?

  private init(initialLaunchAtLogin: Bool? = nil, onFinish: ((Bool) -> Void)? = nil) {
    self.onFinish = onFinish
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 460, height: 410),
      styleMask: [.titled, .closable, .fullSizeContentView],
      backing: .buffered,
      defer: true
    )
    window.title = "Firr"
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.applyFirrPanelSurfaceStyle(transparentTitlebar: false)
    window.center()

    super.init(window: window)
    window.delegate = self
    surfaceStyleObservation = Preferences.observe(.translucentPanelBackground) { [weak self] change in
      self?.window?.applyFirrPanelSurfaceStyle(translucent: change.newValue, transparentTitlebar: false)
    }

    let initialStatus = initialLaunchAtLogin ?? (SMAppService.mainApp.status == .enabled)
    window.contentViewController = NSHostingController(
      rootView: StartupHomeView(
        initialLaunchAtLogin: initialStatus,
        onLaunchAtLoginToggled: { enabled in
          if enabled {
            try? SMAppService.mainApp.register()
          } else {
            Task { try? await SMAppService.mainApp.unregister() }
          }
        },
        onFinish: { [weak self] reveal in
          self?.finish(reveal: reveal)
        }
      )
    )
  }

  required init?(coder: NSCoder) { nil }

  private func finish(reveal: Bool) {
    Preferences[.setupGuideSeen] = true
    window?.close()
    onFinish?(reveal)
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
