import AppKit
import Foundation
import SwiftUI

/// Worker-side entry point that runs inside the isolated settings helper process.
@MainActor enum SettingsWorkerMain {
  private static var windowController: NativeSettingsWindowController?
  private static var connection: SettingsPipe?
  private static var parentSource: (any DispatchSourceProcess)?
  private static var closing = false
  private static var presentation: UInt64 = 0
  private static var wasVisibleBeforeCapture = false
  private static var initialFrame: CGRect?
  private static var resourceTask: Task<Void, Never>?
  private static var appearanceTask: Task<Void, Never>?

  static func start() {
    let ppid = getppid()
    guard ppid > 1 else { _exit(0) }

    // Parent exit monitor
    let source = DispatchSource.makeProcessSource(identifier: ppid, eventMask: .exit, queue: .global())
    source.setEventHandler { _exit(0) }
    source.resume()
    parentSource = source

    // Parse session UUID from command line
    let args = CommandLine.arguments
    guard let idx = args.firstIndex(of: "--session"), idx + 1 < args.count,
          let session = UUID(uuidString: args[idx + 1]) else { _exit(1) }

    let pipe = SettingsPipe(
      input: FileHandle.standardInput,
      output: FileHandle.standardOutput,
      session: session,
      onReadEnd: { _ in _exit(0) }
    )
    connection = pipe
    SettingsWorkerOutbox.shared.connect(pipe)
    pipe.start()

    Task {
      do {
        for try await envelope in pipe.messages {
          guard envelope.session == session else { continue }
          switch envelope.payload {
          case .hello(let parentPID, let snapshot):
            guard parentPID == ppid, windowController == nil, !closing else { _exit(1) }
            SettingsWorkerMirror.shared.apply(snapshot, acknowledged: 0, revision: 0)
            Preferences[.appAppearance].apply()
            appearanceTask?.cancel()
            appearanceTask = Task {
              for await value in Preferences.updates(.appAppearance) {
                value.apply()
              }
            }
            showSettingsWindow()
          case .update(let revision, let acknowledged, let snapshot, let rejection):
            SettingsWorkerMirror.shared.apply(snapshot, acknowledged: acknowledged, revision: revision)
            SettingsWorkerMirror.shared.finishAcknowledgements(acknowledged, rejection: rejection)
          case .show(let request):
            show(request: request)
          case .visibility(let token, let hidden):
            if hidden {
              wasVisibleBeforeCapture = windowController?.window?.isVisible == true
              windowController?.window?.orderOut(nil)
            } else if wasVisibleBeforeCapture, !closing {
              wasVisibleBeforeCapture = false
              windowController?.window?.orderFront(nil)
            }
            pipe.send(.visibilityChanged(token: token))
          case .goodbye, .shutdown:
            _exit(0)
          default:
            break
          }
        }
      } catch {
        _exit(0)
      }
    }

    NSApp.setActivationPolicy(.accessory)
    resourceTask = Task {
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
        guard !closing else { return }
        reportResources()
      }
    }
  }

  static func show(request: UInt64? = nil) {
    guard !closing, let windowController else { return }
    if let request { presentation = request }
    guard presentation > 0 else { return }
    windowController.show()
    windowController.window?.contentView?.layoutSubtreeIfNeeded()
    if let frame = initialFrame {
      windowController.restoreFrame(frame)
      initialFrame = nil
    }
    windowController.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    connection?.send(.shown(request: presentation))
    reportResources()
  }

  private static func reportResources() {
    if let usage = DiagnosticResourceUsage.read() {
      SettingsWorkerOutbox.shared.send(.resourceUsage(usage))
    }
  }

  private static func showSettingsWindow() {
    guard windowController == nil else {
      show()
      return
    }

    let controller = NativeSettingsWindowController(panes: SettingsUI.standardPanes())

    controller.onClose = {
      reportResources()
      resourceTask?.cancel()
      resourceTask = nil
      appearanceTask?.cancel()
      appearanceTask = nil
      if let frame = windowController?.closingFrame ?? windowController?.window?.frame {
        SettingsWorkerOutbox.shared.send(.windowFrame(.init(frame)))
      }
      closing = true
      windowController = nil
      // Never guess how long preference commits take. Wait for the parent's ordered goodbye.
      guard SettingsWorkerOutbox.shared.send(.close) != nil else { _exit(1) }
    }

    windowController = controller
    if let frame = SettingsWorkerMirror.shared.windowFrame?.rect {
      initialFrame = frame
      controller.restoreFrame(frame)
    }
    else if let screen = SettingsWorkerMirror.shared.presentationScreen?.rect, let size = controller.window?.frame.size {
      let frame = CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
      initialFrame = frame
      controller.restoreFrame(frame)
    }
    updateRecoveryNotice(SettingsWorkerMirror.shared.recoveredFromError)
  }

  static func updateRecoveryNotice(_ recovered: Bool) {
    windowController?.window?.subtitle = recovered ? NSLocalizedString("Settings recovered after a window error.", comment: "") : ""
  }
}
