import AppKit
import Foundation
import os
import UniformTypeIdentifiers

nonisolated struct MemoryAnomalyDetector {
  private(set) var recent: [DiagnosticSnapshot] = []
  private var quietSince: Date?
  private var usedUI = false
  private var overBudgetCount = 0
  private var lastWarning = Date.distantPast
  mutating func noteActivity() { usedUI = true }

  mutating func accept(_ sample: DiagnosticSnapshot) -> String? {
    recent.append(sample)
    if recent.count > 20 { recent.removeFirst(recent.count - 20) }
    let busy = sample.context.visibleWindows > 0 || sample.context.capturing || sample.context.recognizing || sample.context.activeHelpers > 0
      || sample.processes.contains { $0.role != .app }
    usedUI = usedUI || busy
    if busy { quietSince = nil; overBudgetCount = 0 }
    else if quietSince == nil { quietSince = sample.time }
    let main = sample.processes.first { $0.role == .app }?.usage.footprintBytes ?? 0
    let total = sample.processes.reduce(UInt64(0)) {
      let sum = $0.addingReportingOverflow($1.usage.footprintBytes)
      return sum.overflow ? UInt64.max : sum.partialValue
    }
    var reason: String?
    if total > 1_073_741_824 || main > 536_870_912 { reason = "memory_high_observation" }
    if let quietSince, sample.time.timeIntervalSince(quietSince) >= 30 {
      let limit: UInt64 = usedUI ? 67_108_864 : 41_943_040
      overBudgetCount = main > limit ? overBudgetCount + 1 : 0
      if overBudgetCount >= 3 { reason = usedUI ? "memory_post_use_budget" : "memory_idle_budget" }
    }
    if let first = recent.first(where: { sample.time.timeIntervalSince($0.time) <= 60 }),
       sample.time.timeIntervalSince(first.time) >= 45,
       let initial = first.processes.first(where: { $0.role == .app })?.usage.footprintBytes,
       main > initial, main - initial > 134_217_728 { reason = reason ?? "memory_growth_observation" }
    guard let reason, sample.time.timeIntervalSince(lastWarning) >= 300 else { return nil }
    lastWarning = sample.time
    return reason
  }
}

/// Thread-safe, content-free recording facade. Files are owned only by the main
/// process; sampling never constructs an annotation renderer or reads history.
nonisolated final class LocalDiagnostics: @unchecked Sendable {
  enum Component: String, Sendable { case app, capture, ocr, translation, storage, settings, annotation, diagnostics }
  private struct Tracked { let token: UUID; let role: DiagnosticRole }
  private struct State {
    var enabled = false
    var processes: [Int32: Tracked] = [:]
    var ocr: [UUID: [String: Double]] = [:]
    var ocrDetails: [UUID: OCRRecognitionDiagnostics] = [:]
    var context = DiagnosticContext()
    var detector = MemoryAnomalyDetector()
    var lastPersistedSample = Date.distantPast
  }
  static let shared = LocalDiagnostics()
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let session = UUID()
  private let storeLock = OSAllocatedUnfairLock<DiagnosticStore?>(initialState: nil)
  private let samplingQueue = DispatchQueue(label: "com.thekarchan.Firr.memory-diagnostics", qos: .utility)
  private init() {}
  init(store: DiagnosticStore) { storeLock.withLock { $0 = store } }
  private func environment() -> DiagnosticEnvironment {
    #if arch(arm64)
    let architecture = "arm64"
    #else
    let architecture = "x86_64"
    #endif
    return DiagnosticEnvironment(
      appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
      build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
      osVersion: ProcessInfo.processInfo.operatingSystemVersionString, architecture: architecture)
  }

  private func store() -> DiagnosticStore {
    storeLock.withLock { value in
      if let value { return value }
      let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Firr/Diagnostics", isDirectory: true)
      let result = DiagnosticStore(root: root)
      value = result
      return result
    }
  }

  func setEnabled(_ enabled: Bool) {
    let changed = state.withLock { s in
      guard s.enabled != enabled else { return false }
      s.enabled = enabled
      if enabled { s.lastPersistedSample = .distantPast }
      if !enabled { s.ocr.removeAll(); s.ocrDetails.removeAll(); s.detector = MemoryAnomalyDetector() }
      return true
    }
    if changed {
      store().append(DiagnosticEvent(time: Date(), session: session, kind: .session,
        code: enabled ? "logging_started" : "logging_paused", environment: environment()))
    }
  }

  func error(_ error: any Error, component: Component) {
    guard state.withLock({ $0.enabled }), !(error is CancellationError) else { return }
    store().append(DiagnosticEvent(time: Date(), session: session, kind: .error,
      code: component.rawValue + "_failed", failure: DiagnosticFailure(error)))
  }

  func processStarted(pid: Int32, token: UUID, role: DiagnosticRole) {
    state.withLock { s in
      if s.processes.count < 16 { s.processes[pid] = Tracked(token: token, role: role) }
      s.detector.noteActivity()
    }
  }

  func processFinished(pid: Int32, token: UUID, role: DiagnosticRole,
                       usage: DiagnosticResourceUsage? = nil, failure: DiagnosticFailure? = nil,
                       exitStatus: Int32 = 0, cancelled: Bool = false, diagnostics: OCRRecognitionDiagnostics? = nil) {
    let enabled = state.withLock { s in
      if s.processes[pid]?.token == token { s.processes.removeValue(forKey: pid) }
      return s.enabled
    }
    guard enabled else { return }
    let context = state.withLock { $0.context }
    let snapshot = usage.map {
      DiagnosticSnapshot(time: Date(), context: context, processes: [.init(role: role, usage: $0)])
    }
    store().append(DiagnosticEvent(time: Date(), session: session,
      kind: failure != nil || (exitStatus != 0 && !cancelled) ? .error : .operation,
      code: cancelled ? "helper_cancelled" : "helper_finished", role: role, correlation: token,
      failure: failure, measurements: ["exitStatus": Double(exitStatus)], snapshot: snapshot, ocr: diagnostics))
    if let usage, usage.peakFootprintBytes > 1_073_741_824 {
      store().append(DiagnosticEvent(time: Date(), session: session, kind: .memoryWarning,
        code: "helper_peak_observation", role: role, correlation: token, snapshot: snapshot))
    }
  }

  func timing(_ event: ActionTiming.Event) {
    let allowedActions: Set<String> = ["ocr.worker", "ocr.vision", "ocr.worker.boxes",
      "privacy.sensitive.worker", "privacy.sensitive.total", "privacy.faces", "privacy.avatars",
      "capture.actionToFirstDraw", "capture.hotkeyToFirstDraw", "capture.imageToClipboard",
      "settings.showWindow", "settings.worker.reopenAcknowledged", "settings.worker.coldOpenAcknowledged",
      "memory.idlePageRelief"]
    guard state.withLock({ $0.enabled }) else { return }
    switch event {
    case .window(let name, let visible):
      guard ["history", "annotation", "settings"].contains(name) else { return }
      if visible { state.withLock { $0.detector.noteActivity() } }
      store().append(DiagnosticEvent(time: Date(), session: session, kind: .activity,
        code: name + (visible ? "_opened" : "_closed")))
    case .action(let name, let milliseconds):
      guard allowedActions.contains(name), milliseconds.isFinite, milliseconds >= 0 else { return }
      if !name.hasPrefix("memory.") { state.withLock { $0.detector.noteActivity() } }
      store().append(DiagnosticEvent(time: Date(), session: session, kind: .operation,
        code: name, measurements: ["milliseconds": milliseconds]))
    case .ocrDiagnostics(let id, let diagnostics):
      state.withLock { s in
        guard s.ocr[id] != nil || s.ocr.count < 32 else { return }
        if s.ocr[id] == nil { s.ocr[id] = [:] }
        s.ocrDetails[id] = diagnostics
      }
    case .ocr(let id, let stage, let milliseconds):
      let stages: Set<String> = ["capture", "queue", "encode", "workerQueue", "workerTotal", "launchIPC",
        "imageLoad", "blankCheck", "initialize", "recognize", "barcode", "delivery", "callback",
        "analyzerCreate", "analyze", "requestCreate", "handlerCreate", "perform", "parse",
        "complete", "failed", "cancelled"]
      guard stages.contains(stage), milliseconds.isFinite, milliseconds >= 0 else { return }
      let result = state.withLock { s -> ([String: Double], OCRRecognitionDiagnostics?)? in
        guard s.ocr[id] != nil || s.ocr.count < 32 else { return nil }
        s.ocr[id, default: [:]][stage] = milliseconds
        if ["complete", "failed", "cancelled"].contains(stage), let times = s.ocr.removeValue(forKey: id) {
          return (times, s.ocrDetails.removeValue(forKey: id))
        }
        return nil
      }
      if let result {
        store().append(DiagnosticEvent(time: Date(), session: session,
          kind: stage == "failed" ? .error : .operation, code: "ocr_" + stage,
          correlation: id, measurements: result.0, ocr: result.1))
      }
    }
  }

  func sample(context: DiagnosticContext, forcePersist: Bool = false) {
    let values = state.withLock { s -> ([Int32: Tracked], DiagnosticContext)? in
      var context = context
      context.activeHelpers = s.processes.count
      s.context = context
      return s.enabled ? (s.processes, context) : nil
    }
    guard let (tracked, sampledContext) = values else { return }
    samplingQueue.async {
      var processes: [DiagnosticSnapshot.ProcessSample] = []
      if let usage = DiagnosticResourceUsage.read() { processes.append(.init(role: .app, usage: usage)) }
      for (pid, process) in tracked where self.state.withLock({ $0.processes[pid]?.token == process.token }) {
        if let usage = DiagnosticResourceUsage.read(pid: pid) { processes.append(.init(role: process.role, usage: usage)) }
      }
      let snapshot = DiagnosticSnapshot(time: Date(), context: sampledContext, processes: processes)
      let decision = self.state.withLock { s -> (Bool, String?, [DiagnosticSnapshot]) in
        guard s.enabled else { return (false, nil, []) }
        let warning = s.detector.accept(snapshot)
        let persist = forcePersist || snapshot.time.timeIntervalSince(s.lastPersistedSample) >= 60
        if persist { s.lastPersistedSample = snapshot.time }
        return (persist, warning, s.detector.recent)
      }
      if decision.0 {
        self.store().append(DiagnosticEvent(time: snapshot.time, session: self.session,
          kind: .resource, code: "resource_sample", snapshot: snapshot))
      }
      if let warning = decision.1 {
        self.store().append(DiagnosticEvent(time: snapshot.time, session: self.session,
          kind: .memoryWarning, code: warning, snapshot: snapshot, recentSamples: decision.2))
      }
    }
  }

  func pressure(critical: Bool) {
    guard state.withLock({ $0.enabled }) else { return }
    store().append(DiagnosticEvent(time: Date(), session: session, kind: .memoryPressure,
      code: critical ? "memory_pressure_critical" : "memory_pressure_warning"))
    sample(context: state.withLock { $0.context }, forcePersist: true)
  }

  func stop() {
    let enabled = state.withLock { s in let wasEnabled = s.enabled; s.enabled = false; s.ocr.removeAll(); s.ocrDetails.removeAll(); return wasEnabled }
    guard enabled else { return }
    store().append(DiagnosticEvent(time: Date(), session: session, kind: .session, code: "session_ended"))
  }
  func maintenance() { store().maintenance() }
  func flush() async {
    await withCheckedContinuation { continuation in samplingQueue.async { continuation.resume() } }
    await store().flush()
  }

  func observeProcess(pid: Int32, role: DiagnosticRole, reportedUsage: DiagnosticResourceUsage? = nil) {
    guard state.withLock({ $0.enabled }),
          let usage = reportedUsage ?? DiagnosticResourceUsage.read(pid: pid), usage.pid == pid else { return }
    let snapshot = DiagnosticSnapshot(time: Date(), context: state.withLock { $0.context },
      processes: [.init(role: role, usage: usage)])
    store().append(DiagnosticEvent(time: snapshot.time, session: session, kind: .resource,
      code: "helper_snapshot", role: role, snapshot: snapshot))
  }

  func export(to url: URL) async throws {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    #if arch(arm64)
    let architecture = "arm64"
    #else
    let architecture = "x86_64"
    #endif
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    try await store().export(to: url, environment: ["appVersion": version, "build": build,
      "osVersion": ProcessInfo.processInfo.operatingSystemVersionString, "architecture": architecture,
      "physicalMemoryBytes": String(ProcessInfo.processInfo.physicalMemory),
      "loggingEnabled": String(state.withLock { $0.enabled }),
      "machTimebaseNumerator": String(timebase.numer), "machTimebaseDenominator": String(timebase.denom)])
  }
}

@MainActor final class DiagnosticController {
  static let shared = DiagnosticController()
  private var task: Task<Void, Never>?
  private var pressure: (any DispatchSourceMemoryPressure)?

  // Dispatch invokes this handler on its source queue. Returning an explicitly
  // nonisolated, Sendable closure prevents a main-actor assertion before the hop.
  nonisolated static func pressureEventHandler(_ callback: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void {
    { Task { @MainActor in callback() } }
  }

  func start() {
    guard task == nil, !AppEnvironment.current.isTesting, !SettingsProcessRole.isWorker else { return }
    LocalDiagnostics.shared.setEnabled(Preferences[.diagnosticsEnabled])
    LocalDiagnostics.shared.maintenance()
    ActionTiming.observe { LocalDiagnostics.shared.timing($0) }
    let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
    pressure.setEventHandler(handler: Self.pressureEventHandler { [weak self] in
      guard let pressure = self?.pressure else { return }
      LocalDiagnostics.shared.pressure(critical: pressure.data.contains(.critical))
    })
    pressure.resume(); self.pressure = pressure
    task = Task { [weak self] in
      var lastMaintenance = Date()
      while !Task.isCancelled {
        guard self != nil else { return }
        let modules = ModuleCoordinator.shared
        LocalDiagnostics.shared.sample(context: DiagnosticContext(
          visibleWindows: NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }.count,
          capturing: modules.isCapturing || modules.isSelecting, recognizing: modules.isRecognizing,
          pendingOCR: modules.pendingOCRCount, clipboardMonitoring: Clipboard.shared.isMonitoring,
          captureEnabled: Preferences[.captureModuleEnabled], ocrEnabled: Preferences[.ocrModuleEnabled],
          annotationEnabled: Preferences[.annotationModuleEnabled]))
        if Date().timeIntervalSince(lastMaintenance) >= 3600 {
          LocalDiagnostics.shared.maintenance(); lastMaintenance = Date()
        }
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
      }
    }
    Task {
      for await enabled in Preferences.updates(.diagnosticsEnabled, initial: false) {
        LocalDiagnostics.shared.setEnabled(enabled)
      }
    }
  }
  func stop() { task?.cancel(); task = nil; pressure?.cancel(); pressure = nil; ActionTiming.observe(nil); LocalDiagnostics.shared.stop() }
}
