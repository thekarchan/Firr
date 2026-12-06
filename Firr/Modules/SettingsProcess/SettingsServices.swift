import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers

/// Views use the same service surface in-process and in the isolated settings UI.
/// Worker getters read snapshots only; they never initialize history or feature services.
@MainActor @Observable final class SettingsServices {
  static let shared = SettingsServices()
  private var localLoginEnabled = false
  private var localLoginError: String?
  private var localStorageSize = ""
  private var localFolderError = ""
  private var localRecordingAllowed = false
  private var localPasteAllowed = false
  private var localDiagnosticsExporting = false
  private var localDiagnosticsStatus = ""
  private init() {
    if !SettingsProcessRole.isWorker {
      localRecordingAllowed = CapturePermission.isGranted
      localPasteAllowed = Accessibility.isGranted
      refreshLoginStatusAsync()
    }
  }

  private func refreshLoginStatusAsync() {
    Task.detached(priority: .utility) {
      let enabled = SMAppService.mainApp.status == .enabled
      await MainActor.run {
        SettingsServices.shared.localLoginEnabled = enabled
      }
    }
  }

  var isSelecting: Bool { SettingsProcessRole.isWorker ? remote.isSelecting : ModuleCoordinator.shared.isSelecting }
  var isCapturing: Bool { SettingsProcessRole.isWorker ? remote.isCapturing : ModuleCoordinator.shared.isCapturing }
  var isRecognizing: Bool { SettingsProcessRole.isWorker ? remote.isRecognizing : ModuleCoordinator.shared.isRecognizing }
  var message: String { SettingsProcessRole.isWorker ? remote.message : ModuleCoordinator.shared.message }
  var recordingAllowed: Bool { SettingsProcessRole.isWorker ? remote.recordingAllowed : localRecordingAllowed }
  var pasteAllowed: Bool { SettingsProcessRole.isWorker ? remote.pasteAllowed : localPasteAllowed }
  var loginEnabled: Bool { SettingsProcessRole.isWorker ? remote.loginEnabled : localLoginEnabled }
  var loginError: String? { SettingsProcessRole.isWorker ? remote.loginError : localLoginError }
  var storageSize: String { SettingsProcessRole.isWorker ? remote.storageSize : localStorageSize }
  var captureFolderPath: String { SettingsProcessRole.isWorker ? remote.captureFolderPath : CaptureFolder.configuredURL?.path ?? "" }
  var captureFolderError: String { SettingsProcessRole.isWorker ? remote.captureFolderError : localFolderError }
  var hasPendingScreenshot: Bool { SettingsProcessRole.isWorker ? remote.hasPendingScreenshot : ModuleCoordinator.shared.hasPendingScreenshot }
  var diagnosticsExporting: Bool { SettingsProcessRole.isWorker ? remote.diagnosticsExporting ?? false : localDiagnosticsExporting }
  var diagnosticsStatus: String { SettingsProcessRole.isWorker ? remote.diagnosticsStatus ?? "" : localDiagnosticsStatus }
  private var remote: SettingsWire.Services { SettingsWorkerMirror.shared.services }

  func begin(_ kind: ModuleCoordinator.CaptureKind, mode: CaptureMode = .region) {
    let action: SettingsWire.Action
    if kind == .text { action = .recognizeRegion }
    else if kind == .translation { action = .translateRegion }
    else {
      switch mode {
      case .region: action = .captureRegion
      case .screen: action = .captureScreen
      case .window: action = .captureWindow
      case .scrolling: action = .captureScroll
      case .repeatLast: action = .captureRepeat
      }
    }
    perform(action)
  }
  func cancelOCR() { perform(.cancelRecognition) }
  func openScreenRecordingSettings() { perform(.openScreenRecordingSettings) }
  func openAccessibilitySettings() { perform(.openAccessibilitySettings) }
  func openNotificationsSettings() { perform(.openNotificationsSettings) }
  func showSetup() { perform(.showSetup) }
  func setLoginEnabled(_ enabled: Bool) { perform(enabled ? .enableLogin : .disableLogin) }
  func refreshStatus() { perform(.refreshStatus) }
  func refreshStorage() { perform(.refreshStorage) }
  func chooseCaptureFolder() { perform(.chooseCaptureFolder) }
  func retryPendingScreenshot() { perform(.retryScreenshot) }
  func openPendingScreenshot() { perform(.openPendingScreenshot) }
  func pickColor() { perform(.pickColor) }

  func popupShortcutChanged(_ shortcut: HotKeys.Shortcut?) {
    guard !SettingsProcessRole.isWorker else { return }
    if shortcut == nil { AppState.shared.popup.deinitEventsMonitor() }
    else { AppState.shared.popup.initEventsMonitor() }
  }

  func perform(_ action: SettingsWire.Action) {
    if SettingsProcessRole.isWorker { SettingsWorkerOutbox.shared.send(.action(action)); return }
    switch action {
    case .captureRegion: ModuleCoordinator.shared.begin(.image)
    case .captureScreen: ModuleCoordinator.shared.begin(.image, mode: .screen)
    case .captureWindow: ModuleCoordinator.shared.begin(.image, mode: .window)
    case .captureScroll: ModuleCoordinator.shared.begin(.image, mode: .scrolling)
    case .captureRepeat: ModuleCoordinator.shared.begin(.image, mode: .repeatLast)
    case .pickColor: DesktopColorPicker.shared.toggle()
    case .recognizeRegion: ModuleCoordinator.shared.begin(.text)
    case .translateRegion: ModuleCoordinator.shared.begin(.translation)
    case .cancelRecognition: ModuleCoordinator.shared.cancelOCR()
    case .openScreenRecordingSettings: CapturePermission.openSettings()
    case .openAccessibilitySettings: Accessibility.openSettings()
    case .openNotificationsSettings:
      guard let identifier = Bundle.main.bundleIdentifier,
            let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications?id=\(identifier)") else { return }
      NSWorkspace.shared.open(url)
    case .showSetup: SetupGuide.show()
    case .enableLogin, .disableLogin:
      Task { @MainActor in
        let result: Result<Bool, Error> = await Task.detached(priority: .userInitiated) {
          do {
            if action == .enableLogin { try SMAppService.mainApp.register() }
            else { try await SMAppService.mainApp.unregister() }
            return .success(SMAppService.mainApp.status == .enabled)
          } catch {
            return .failure(error)
          }
        }.value
        switch result {
        case .success(let enabled):
          localLoginError = nil
          localLoginEnabled = enabled
        case .failure(let error):
          localLoginError = error.localizedDescription
          refreshLoginStatusAsync()
        }
      }
    case .refreshStatus:
      localRecordingAllowed = CapturePermission.isGranted
      localPasteAllowed = Accessibility.isGranted
      refreshLoginStatusAsync()
    case .refreshStorage: localStorageSize = Storage.shared.size
    case .chooseCaptureFolder:
      let focusLease = SettingsHostClient.shared.focusRestorationLease()
      Task { @MainActor in
        defer { SettingsHostClient.shared.restoreFocus(lease: focusLease) }
        do { _ = try await CaptureFolder.choose(); localFolderError = "" }
        catch { localFolderError = error.localizedDescription }
      }
    case .retryScreenshot: ModuleCoordinator.shared.retryPendingScreenshot()
    case .openPendingScreenshot: ModuleCoordinator.shared.openPendingScreenshot()
    case .quitAfterHold: break // Only the live child connection may forward a completed hold.
    case .exportDiagnostics:
      guard !localDiagnosticsExporting else { return }
      localDiagnosticsExporting = true; localDiagnosticsStatus = ""
      let lease = SettingsHostClient.shared.focusRestorationLease()
      Task { @MainActor in
        defer {
          localDiagnosticsExporting = false
          SettingsHostClient.shared.restoreFocus(lease: lease)
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        let format = ISO8601DateFormatter(); format.formatOptions = [.withFullDate]
        panel.nameFieldStringValue = "Firr-Diagnostics-" + format.string(from: Date()) + ".zip"
        NSApp.activate(ignoringOtherApps: true)
        let result = await withCheckedContinuation { continuation in
          panel.begin { continuation.resume(returning: $0) }
        }
        guard result == .OK, let url = panel.url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
          try await LocalDiagnostics.shared.export(to: url)
          localDiagnosticsStatus = NSLocalizedString("Diagnostics exported.", comment: "")
        } catch {
          LocalDiagnostics.shared.error(error, component: .diagnostics)
          localDiagnosticsStatus = NSLocalizedString("Unable to export diagnostics. Try another location.", comment: "")
        }
      }
    }
  }

  func parentSnapshot() -> SettingsWire.Services {
    precondition(!SettingsProcessRole.isWorker)
    var snapshot = SettingsWire.Services()
    snapshot.parentBundleID = Bundle.main.bundleIdentifier ?? ""
    snapshot.isSelecting = isSelecting; snapshot.isCapturing = isCapturing
    snapshot.isRecognizing = isRecognizing; snapshot.message = message
    snapshot.recordingAllowed = CapturePermission.isGranted; snapshot.pasteAllowed = Accessibility.isGranted
    snapshot.loginEnabled = loginEnabled; snapshot.loginError = loginError; snapshot.storageSize = storageSize
    snapshot.captureFolderPath = captureFolderPath; snapshot.captureFolderError = captureFolderError
    snapshot.hasPendingScreenshot = hasPendingScreenshot
    snapshot.diagnosticsExporting = localDiagnosticsExporting
    snapshot.diagnosticsStatus = localDiagnosticsStatus
    return snapshot
  }
}
