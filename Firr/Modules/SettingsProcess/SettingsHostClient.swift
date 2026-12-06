import AppKit
import Foundation
import os
import Observation
import Darwin

nonisolated struct SettingsWorkerRecovery {
  enum Action: Equatable { case restart, fallback }
  private(set) var retries = 0
  private(set) var usesFallback = false
  private(set) var recovered = false
  mutating func beginOpen() { retries = 0 }
  mutating func failed() -> Action {
    recovered = true
    if !usesFallback, retries == 0 { retries = 1; return .restart }
    usesFallback = true
    return .fallback
  }
  mutating func closed() { retries = 0; recovered = false }
}

/// Host-side manager that spawns, synchronizes, and cleans up the isolated settings UI process.
@MainActor final class SettingsHostClient {
  static let shared = SettingsHostClient()

  private var process: Process?
  private var pipe: SettingsPipe?
  private var session: UUID?
  private var revision: UInt64 = 0
  private var requestOrder = SettingsWire.RequestOrder()
  private var suspendedHotKeys = false
  private var recordingStartedAt: ContinuousClock.Instant?
  private var entries: [SettingsPreferenceCatalog.Entry] = []
  private var messageTask: Task<Void, Never>?
  private var closing = false
  private var presentation = SettingsWire.PresentationOrder()
  private var presentationTiming: (request: UInt64, start: ContinuousClock.Instant, action: String)?
  private var reopenAfterClose = false
  private var observers: [any NSObjectProtocol] = []
  private var lastSnapshot: SettingsWire.Snapshot?
  @Observable fileprivate final class ObservationLifetime { var active = true }
  private var observationLifetime: ObservationLifetime?
  private var captureVisibilityToken: UUID?
  private var captureHidden = false
  private var captureWasActive = false
  private var captureHideWaiter: CheckedContinuation<Void, Error>?
  private var captureHideDeadline: Task<Void, Never>?
  private var reopenAfterCapture = false
  private let logger = Logger(subsystem: "com.thekarchan.Firr", category: "SettingsHostClient")
  struct Launch {
    let executable: URL
    let arguments: [String]
  }
  private enum AfterExit { case none, reopen, restart, fallback }
  private let launch: (UUID) -> Launch?
  private let openTimeout: Duration
  private let terminationGrace: Duration
  private let childStarted: ((Int32) -> Void)?
  private let catalog: () -> [SettingsPreferenceCatalog.Entry]
  private var recovery = SettingsWorkerRecovery()
  private var fallback: (@MainActor () -> Void)?
  private var wanted = false
  private var shuttingDown = false
  private var presentationDeadline: Task<Void, Never>?
  private var retiringProcess: Process?
  private var retirementDeadline: Task<Void, Never>?
  private var afterExit = AfterExit.none
  private(set) var lastWindowFrame: CGRect?

  init(launch: ((UUID) -> Launch?)? = nil, openTimeout: Duration = .seconds(5),
       terminationGrace: Duration = .milliseconds(250), childStarted: ((Int32) -> Void)? = nil,
       catalog: (() -> [SettingsPreferenceCatalog.Entry])? = nil) {
    self.launch = launch ?? Self.bundledLaunch
    self.openTimeout = openTimeout; self.terminationGrace = terminationGrace
    self.childStarted = childStarted
    self.catalog = catalog ?? { SettingsPreferenceCatalog.entries() }
  }

  nonisolated static func validatedWorkerURL(bundleURL: URL) -> URL? {
    let root = bundleURL.resolvingSymlinksInPath()
    let candidate = root.appending(path: "Contents/Frameworks/FirrSettings.app/Contents/MacOS/FirrSettingsWorker")
    let resolved = candidate.resolvingSymlinksInPath()
    guard candidate == resolved, resolved.path.hasPrefix(root.path + "/"),
      (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
      FileManager.default.isExecutableFile(atPath: resolved.path) else { return nil }
    return resolved
  }

  nonisolated static func workerEnvironment(_ source: [String: String]) -> [String: String] {
    let keys = ["HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "__CF_USER_TEXT_ENCODING", "CFFIXED_USER_HOME"]
    var result = source.filter { keys.contains($0.key) }
    result["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    return result
  }

  private static func bundledLaunch(session: UUID) -> Launch? {
    guard let url = validatedWorkerURL(bundleURL: Bundle.main.bundleURL) else { return nil }
    var arguments = ["--settings-worker", "--session", session.uuidString, "-AppleLanguages", "(" + Bundle.main.preferredLocalizations.joined(separator: ",") + ")"]
    if ActionTiming.enabled { arguments.append("profile-actions") }
    return Launch(executable: url, arguments: arguments)
  }

  var isRunning: Bool {
    process?.isRunning == true
  }

  func open(onFailure: @escaping @MainActor () -> Void) {
    fallback = onFailure
    open()
  }

  private func open() {
    guard !shuttingDown else { return }
    IdleMemoryReclaimer.shared.cancelPending()
    if closing || retiringProcess != nil { reopenAfterClose = true; return }
    if recovery.usesFallback { fallback?(); return }
    if captureVisibilityToken != nil { reopenAfterCapture = true; return }
    if session == nil { recovery.beginOpen() }
    beginPresentation()
  }

  private func beginPresentation() {
    guard !shuttingDown else { return }
    wanted = true
    guard let request = try? presentation.request() else { handleTermination(); return }
    presentationTiming = (request, .now, isRunning ? "settings.worker.reopenAcknowledged" : "settings.worker.coldOpenAcknowledged")
    if isRunning, let pipe {
      if !pipe.send(.show(request: request)) { closeConnectionAfterDraining(); return }
      schedulePresentationDeadline(request: request)
      if let pid = process?.processIdentifier,
         let app = NSRunningApplication(processIdentifier: pid) {
        app.activate(options: [])
      }
      return
    }

    startWorker()
  }

  private func startWorker() {
    entries = catalog()
    let session = UUID()
    self.session = session
    self.requestOrder = SettingsWire.RequestOrder()
    self.revision = 0
    self.closing = false
    self.lastSnapshot = nil

    let toChild = Pipe()
    let fromChild = Pipe()

    let newPipe = SettingsPipe(
      input: fromChild.fileHandleForReading,
      output: toChild.fileHandleForWriting,
      session: session
    )
    self.pipe = newPipe

    guard let configuration = launch(session) else {
      LocalDiagnostics.shared.error(OCRWorkerFailure.unavailable, component: .settings)
      logger.error("The bundled settings worker is unavailable")
      handleTermination(expectedSession: session)
      return
    }

    let proc = Process()
    proc.executableURL = configuration.executable
    proc.arguments = configuration.arguments
    proc.environment = Self.workerEnvironment(ProcessInfo.processInfo.environment)
    proc.standardInput = toChild
    proc.standardOutput = fromChild
    proc.standardError = FileHandle.nullDevice
    proc.terminationHandler = { [weak self] process in
      let identity = ObjectIdentifier(process)
      Task { @MainActor [weak self] in self?.finishedRetiring(identity) }
    }

    do {
      try proc.run()
      self.process = proc
      LocalDiagnostics.shared.processStarted(pid: proc.processIdentifier, token: session, role: .settingsWorker)
      childStarted?(proc.processIdentifier)
      // Keep only the parent's endpoints. Extra writer copies would prevent EOF after a crash.
      try toChild.fileHandleForReading.close()
      try fromChild.fileHandleForWriting.close()
      newPipe.start()

      let snapshot = currentSnapshot()
      guard newPipe.send(.hello(parentPID: getpid(), snapshot: snapshot)) else {
        handleTermination(expectedSession: session); return
      }
      lastSnapshot = snapshot
      guard newPipe.send(.show(request: presentation.requested)) else {
        handleTermination(expectedSession: session); return
      }

      listenToMessages(newPipe, session: session)
      observeChanges(session: session)
      schedulePresentationDeadline(request: presentation.requested)
    } catch {
      LocalDiagnostics.shared.error(error, component: .settings)
      logger.error("Failed to launch settings worker: \(error.localizedDescription)")
      handleTermination(expectedSession: session)
    }
  }

  private func listenToMessages(_ pipe: SettingsPipe, session: UUID) {
    messageTask?.cancel()
    messageTask = Task { [weak self] in
      defer { self?.handleTermination(expectedSession: session) }
      do {
        for try await envelope in pipe.messages {
          guard let self, self.session == session else { return }
          self.handleEnvelope(envelope)
        }
      } catch {
        // Drain the ordered stream before teardown; EOF never discards already-decoded writes.
      }
    }
  }

  private func handleEnvelope(_ envelope: SettingsWire.Envelope) {
    guard envelope.session == self.session else { return }
    switch envelope.payload {
    case .request(let sequence, let operation):
      handleRequest(sequence: sequence, operation: operation)
    case .shown(let request):
      if let pid = process?.processIdentifier { LocalDiagnostics.shared.observeProcess(pid: pid, role: .settingsWorker) }
      ActionTiming.windowState("settings", visible: true)
      do {
        try presentation.acknowledge(request)
        if !presentation.isPending { presentationDeadline?.cancel(); presentationDeadline = nil }
        if let timing = presentationTiming, timing.request == request {
          ActionTiming.record(timing.action, from: timing.start)
          presentationTiming = nil
        }
      }
      catch { handleTermination(expectedSession: envelope.session) }
    case .visibilityChanged(let token):
      if token == captureVisibilityToken {
        captureHidden = true
        resolveCaptureHiding()
      }
    case .goodbye, .shutdown:
      handleTermination(expectedSession: envelope.session)
    default:
      break
    }
  }

  private func handleRequest(sequence: UInt64, operation: SettingsWire.Operation) {
    guard !closing else { return }
    do {
      try requestOrder.accept(sequence)
    } catch {
      logger.error("Out of order request sequence=\(sequence)")
      handleTermination(expectedSession: session)
      return
    }

    var rejection: SettingsWire.Rejection?

    switch operation {
    case .resourceUsage(let usage):
      if let pid = process?.processIdentifier, usage.pid == pid {
        LocalDiagnostics.shared.observeProcess(pid: pid, role: .settingsWorker, reportedUsage: usage)
      } else { rejection = .invalidRequest }
    case .windowFrame(let frame):
      if let rect = frame.rect { lastWindowFrame = rect }
      else { rejection = .invalidRequest }
    case .preference(let name, let value):
      let applied = SettingsPreferenceCatalog.apply(name: name, data: value, entries: entries)
      if !applied {
        rejection = .invalidPreference
      }

    case .shortcut(let name, let value):
      guard SettingsWire.acceptsShortcut(name: name, value: value, recording: suspendedHotKeys) else {
        revision &+= 1
        pipe?.send(.update(revision: revision, acknowledged: sequence, snapshot: currentSnapshot(), rejection: .invalidRequest))
        return
      }
      let shortcutName = HotKeys.Name(name)
      switch value {
      case .cleared:
        HotKeys.set(nil, for: shortcutName)
      case .assigned(let code, let modifiers):
        let shortcut = HotKeys.Shortcut(code: code, modifiers: modifiers)
        if HotKeys.isAvailable(shortcut, for: shortcutName) {
          HotKeys.set(shortcut, for: shortcutName)
        } else {
          rejection = .shortcutUnavailable
        }
      }
      if rejection == nil, shortcutName == .popup {
        SettingsServices.shared.popupShortcutChanged(shortcutName.shortcut)
      }

    case .recording(let isRecording):
      if isRecording {
        if !suspendedHotKeys {
          HotKeys.beginRecording()
          suspendedHotKeys = true
          recordingStartedAt = .now
          ActionTiming.record("settings.recordingStarted", from: recordingStartedAt!)
        }
      } else {
        if suspendedHotKeys {
          endRecordingLease()
        }
      }

    case .action(let action):
      if action == .quitAfterHold {
        NSApp.terminate(nil)
        return
      }
      SettingsServices.shared.perform(action)

    case .close:
      if let pid = process?.processIdentifier { LocalDiagnostics.shared.observeProcess(pid: pid, role: .settingsWorker) }
      ActionTiming.windowState("settings", visible: false)
      wanted = false
      closing = true
      reopenAfterClose = reopenAfterClose || presentation.isPending
      // All earlier requests have committed. The child exits only after receiving this acknowledgement.
      if pipe?.send(.goodbye) != true { closeConnectionAfterDraining() }
      return
    }

    revision &+= 1
    let snapshot = currentSnapshot()
    lastSnapshot = snapshot
    if pipe?.send(.update(revision: revision, acknowledged: sequence, snapshot: snapshot, rejection: rejection)) != true {
      closeConnectionAfterDraining()
    }
  }

  private func endRecordingLease() {
    guard suspendedHotKeys else { return }
    HotKeys.endRecording()
    suspendedHotKeys = false
    ActionTiming.record("settings.recordingRestored", from: recordingStartedAt ?? .now)
    recordingStartedAt = nil
  }

  func focusRestorationLease() -> UUID? {
    guard isRunning, !closing,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == process?.processIdentifier else { return nil }
    return session
  }

  func restoreFocus(lease: UUID?) {
    guard let lease, lease == session, isRunning, !closing, captureVisibilityToken == nil,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(),
          let pid = process?.processIdentifier else { return }
    NSRunningApplication(processIdentifier: pid)?.activate(options: [])
  }

  private func observeChanges(session: UUID) {
    observationLifetime = ObservationLifetime()
    for name in [Notification.Name.preferenceValueChanged, HotKeys.registrationChanged] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in self?.publishChanges(session: session) }
      })
    }
    observeServices(session: session)
  }

  private func observeServices(session: UUID) {
    guard self.session == session, !closing else { return }
    withObservationTracking {
      _ = observationLifetime?.active
      _ = SettingsServices.shared.parentSnapshot()
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, self.session == session, !self.closing else { return }
        self.publishChanges(session: session)
        self.observeServices(session: session)
      }
    }
  }

  func hideForCapture() {
    guard captureVisibilityToken == nil, isRunning || retiringProcess != nil else { return }
    let token = UUID()
    captureVisibilityToken = token
    captureHidden = false
    captureWasActive = NSWorkspace.shared.frontmostApplication?.processIdentifier == (process ?? retiringProcess)?.processIdentifier
    // A closing worker may still have a window until it is reaped. Capture waits
    // for that exit rather than exposing its settings UI in a screenshot.
    if closing || retiringProcess != nil { return }
    if pipe?.send(.visibility(token: token, hidden: true)) != true { closeConnectionAfterDraining() }
  }

  func waitUntilHiddenForCapture() async throws {
    guard let token = captureVisibilityToken, !captureHidden else { return }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
        guard captureVisibilityToken == token, !captureHidden else { continuation.resume(); return }
        captureHideWaiter = continuation
        captureHideDeadline = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          guard let self, self.captureVisibilityToken == token, !self.captureHidden else { return }
          self.resolveCaptureHiding(error: CancellationError())
          self.handleTermination()
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.resolveCaptureHiding(error: CancellationError()) }
    }
  }

  func restoreAfterCapture(focus: Bool) {
    guard captureVisibilityToken != nil else { return }
    resolveCaptureHiding(error: CancellationError())
    captureVisibilityToken = nil
    captureHidden = false
    let shouldFocus = focus && captureWasActive
      && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
    captureWasActive = false
    if pipe == nil {
      let userRequested = reopenAfterCapture || reopenAfterClose
      reopenAfterCapture = false
      if !shouldFocus && !userRequested { afterExit = .none; wanted = false }
      resumeAfterRetiring()
      return
    }
    if pipe?.send(.visibility(token: UUID(), hidden: false)) != true { closeConnectionAfterDraining(); return }
    if reopenAfterCapture { reopenAfterCapture = false; open() }
    else if shouldFocus, let pid = process?.processIdentifier { NSRunningApplication(processIdentifier: pid)?.activate(options: []) }
  }

  private func resolveCaptureHiding(error: Error? = nil) {
    captureHideDeadline?.cancel(); captureHideDeadline = nil
    let waiter = captureHideWaiter; captureHideWaiter = nil
    if let error { waiter?.resume(throwing: error) }
    else { waiter?.resume() }
  }

  private func publishChanges(session: UUID) {
    guard self.session == session, !closing else { return }
    let snapshot = currentSnapshot()
    guard snapshot != lastSnapshot else { return }
    revision &+= 1
    lastSnapshot = snapshot
    if pipe?.send(.update(revision: revision, acknowledged: requestOrder.last, snapshot: snapshot, rejection: nil)) != true {
      closeConnectionAfterDraining()
    }
  }

  func currentSnapshot() -> SettingsWire.Snapshot {
    let prefs = SettingsPreferenceCatalog.snapshot(entries)
    var shortcuts: [String: SettingsWire.Shortcut] = [:]
    let names: [HotKeys.Name] = [
      .captureRegion, .captureScreen, .captureWindow, .captureRepeat, .pickColor, .captureScroll,
      .recognizeRegion, .translateRegion, .popup, .pin, .delete, .togglePreview
    ]
    for name in names {
      if let sc = name.shortcut {
        shortcuts[name.rawValue] = .assigned(code: sc.carbonKeyCode, modifiers: sc.carbonModifiers)
      } else {
        shortcuts[name.rawValue] = .cleared
      }
    }

    var failures: [String: Int32] = [:]
    for name in names {
      if let status = HotKeys.registrationFailure(for: name) {
        failures[name.rawValue] = status
      }
    }

    let services = SettingsServices.shared.parentSnapshot()
    return SettingsWire.Snapshot(preferences: prefs, shortcuts: shortcuts, registrationFailures: failures, services: services,
      recoveredFromError: recovery.recovered ? true : nil, windowFrame: lastWindowFrame.map(SettingsWire.WindowFrame.init),
      presentationScreen: (NSApp.keyWindow?.screen ?? NSScreen.main).map { SettingsWire.WindowFrame($0.visibleFrame) })
  }

  private func schedulePresentationDeadline(request: UInt64) {
    presentationDeadline?.cancel()
    guard let session else { return }
    presentationDeadline = Task { [weak self, openTimeout] in
      do { try await Task.sleep(for: openTimeout) } catch { return }
      guard let self, self.session == session, !self.closing,
        self.presentation.requested == request, self.presentation.isPending else { return }
      self.logger.error("Settings window presentation timed out")
      self.closeConnectionAfterDraining()
    }
  }

  private func closeConnectionAfterDraining() {
    // Closing the stream finishes it after already-accepted messages. Cancelling
    // its consumer here could discard preference writes queued before EOF.
    if messageTask != nil, let pipe { pipe.close() }
    else { handleTermination() }
  }

  func shutdown() {
    shuttingDown = true
    wanted = false
    afterExit = .none
    reopenAfterClose = false
    reopenAfterCapture = false
    fallback = nil
    resolveCaptureHiding(error: CancellationError())
    captureVisibilityToken = nil
    captureHidden = false
    captureWasActive = false
    handleTermination()
    // App termination must not leave a child that ignores graceful termination.
    if let retiringProcess, retiringProcess.isRunning { kill(retiringProcess.processIdentifier, SIGKILL) }
  }

  func handleTermination(expectedSession: UUID? = nil) {
    if let expectedSession, expectedSession != session { return }
    guard session != nil else { return }
    let oldProcess = process
    let expected = closing || shuttingDown
    if let oldProcess, let token = session {
      LocalDiagnostics.shared.processFinished(pid: oldProcess.processIdentifier, token: token, role: .settingsWorker,
        usage: DiagnosticResourceUsage.read(pid: oldProcess.processIdentifier),
        exitStatus: expected ? 0 : (oldProcess.isRunning ? -1 : oldProcess.terminationStatus))
    }
    let reopen = reopenAfterClose
    presentationDeadline?.cancel()
    presentationDeadline = nil
    observationLifetime?.active = false
    observationLifetime = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    lastSnapshot = nil
    entries.removeAll()
    if suspendedHotKeys {
      endRecordingLease()
    }
    messageTask?.cancel()
    messageTask = nil
    pipe?.close()
    pipe = nil
    process = nil
    session = nil
    closing = false
    presentation = SettingsWire.PresentationOrder()
    presentationTiming = nil
    reopenAfterClose = false

    if shuttingDown { afterExit = .none }
    else if reopen { afterExit = .reopen }
    else if expected {
      recovery.closed()
      afterExit = .none
    } else if wanted {
      logger.error("Settings worker ended unexpectedly")
      switch recovery.failed() {
      case .restart: afterExit = .restart
      case .fallback: afterExit = .fallback
      }
    }

    if let oldProcess, oldProcess.isRunning {
      retiringProcess = oldProcess
      let identity = ObjectIdentifier(oldProcess)
      oldProcess.terminate()
      retirementDeadline?.cancel()
      retirementDeadline = Task { [weak self, terminationGrace] in
        do { try await Task.sleep(for: terminationGrace) } catch { return }
        guard let self, let old = self.retiringProcess, ObjectIdentifier(old) == identity, old.isRunning else { return }
        kill(old.processIdentifier, SIGKILL)
      }
    } else {
      oldProcess?.terminationHandler = nil
      finishRetirement()
    }

    IdleMemoryReclaimer.shared.scheduleAfterClose()
  }

  private func finishedRetiring(_ identity: ObjectIdentifier) {
    // Natural exits are handled by EOF after draining accepted preference writes.
    guard let retiringProcess, ObjectIdentifier(retiringProcess) == identity else { return }
    retiringProcess.terminationHandler = nil
    self.retiringProcess = nil
    finishRetirement()
  }

  private func finishRetirement() {
    retirementDeadline?.cancel()
    retirementDeadline = nil
    if captureVisibilityToken != nil, !captureHidden {
      captureHidden = true
      resolveCaptureHiding()
    }
    resumeAfterRetiring()
  }

  private func resumeAfterRetiring() {
    guard retiringProcess == nil, captureVisibilityToken == nil, !shuttingDown else { return }
    let action = afterExit
    afterExit = .none
    if reopenAfterClose {
      reopenAfterClose = false
      open()
      return
    }
    switch action {
    case .none: break
    case .reopen: open()
    case .restart: beginPresentation()
    case .fallback: fallback?()
    }
  }
}
