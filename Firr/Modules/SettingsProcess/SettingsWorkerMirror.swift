import AppKit
import Observation
import os

nonisolated enum SettingsProcessRole {
  static let isWorker: Bool = {
    let args = CommandLine.arguments
    if args.contains("--settings-worker") { return true }
    return URL(fileURLWithPath: args[0]).lastPathComponent == "FirrSettingsWorker"
  }()
  static var isEnabled: Bool {
    usesWorker(bundleIdentifier: Bundle.main.bundleIdentifier, arguments: CommandLine.arguments,
               testing: AppEnvironment.current.isTesting, worker: isWorker)
  }
  static func usesWorker(bundleIdentifier: String?, arguments: [String], testing: Bool, worker: Bool) -> Bool {
    guard !testing, !worker else { return false }
    return bundleIdentifier == "com.thekarchan.Firr" ||
      allowsPrototype(bundleIdentifier: bundleIdentifier, arguments: arguments, testing: testing, worker: worker)
  }
  static func allowsPrototype(bundleIdentifier: String?, arguments: [String], testing: Bool, worker: Bool) -> Bool {
    !worker && !testing && bundleIdentifier?.hasPrefix("local.Firr") == true
      && arguments.contains("settings-process-validation") && arguments.contains("isolate-pasteboard")
  }
}

/// Assigns every UI request a sequence before handing its bytes to the serial writer.
nonisolated final class SettingsWorkerOutbox: Sendable {
  static let shared = SettingsWorkerOutbox()
  private struct State { var pipe: SettingsPipe?; var sequence: UInt64 = 0; var closing = false }
  private let state = OSAllocatedUnfairLock(initialState: State())
  func connect(_ pipe: SettingsPipe) { state.withLock { $0 = State(pipe: pipe) } }
  @discardableResult func send(_ operation: SettingsWire.Operation) -> UInt64? {
    state.withLock { state in
      guard !state.closing, let pipe = state.pipe else { return nil }
      let (sequence, overflow) = state.sequence.addingReportingOverflow(1)
      guard !overflow, pipe.send(.request(sequence: sequence, operation: operation)) else { return nil }
      state.sequence = sequence
      if operation == .close { state.closing = true }
      return sequence
    }
  }
}

@MainActor @Observable final class SettingsWorkerMirror {
  static let shared = SettingsWorkerMirror()
  nonisolated static let store = PreferenceStore(memory: [:], onWrite: { name, value in
    SettingsWorkerOutbox.shared.send(.preference(name: name, value: value))
  })
  private(set) var services = SettingsWire.Services()
  private(set) var recoveredFromError = false
  private(set) var windowFrame: SettingsWire.WindowFrame?
  private(set) var presentationScreen: SettingsWire.WindowFrame?
  private(set) var shortcuts: [String: SettingsWire.Shortcut] = [:]
  private(set) var registrationFailures: [String: Int32] = [:]
  private var pendingShortcuts: [String: UInt64] = [:]
  private var shortcutCompletions: [UInt64: (Bool) -> Void] = [:]
  private var revision: UInt64 = 0

  func apply(_ snapshot: SettingsWire.Snapshot, acknowledged: UInt64, revision: UInt64) {
    guard revision >= self.revision else { return }
    self.revision = revision
    recoveredFromError = snapshot.recoveredFromError == true
    windowFrame = snapshot.windowFrame
    presentationScreen = snapshot.presentationScreen
    SettingsWorkerMain.updateRecoveryNotice(recoveredFromError)
    Self.store.applySnapshot(snapshot.preferences, acknowledged: acknowledged)
    let oldShortcuts = shortcuts
    for name in Set(shortcuts.keys).union(snapshot.shortcuts.keys).union(pendingShortcuts.keys) {
      guard (pendingShortcuts[name] ?? 0) <= acknowledged else { continue }
      shortcuts[name] = snapshot.shortcuts[name]
      pendingShortcuts.removeValue(forKey: name)
    }
    let changed = Set(registrationFailures.keys).union(snapshot.registrationFailures.keys)
      .union(Set(oldShortcuts.keys).union(shortcuts.keys).filter { oldShortcuts[$0] != shortcuts[$0] })
    registrationFailures = snapshot.registrationFailures
    services = snapshot.services
    NotificationCenter.default.post(name: .preferenceValueChanged, object: nil)
    for name in changed {
      NotificationCenter.default.post(name: HotKeys.registrationChanged, object: nil,
                                      userInfo: ["name": HotKeys.Name(name)])
    }
  }

  func assign(_ shortcut: HotKeys.Shortcut?, name: HotKeys.Name, completion: @escaping (Bool) -> Void) {
    let value: SettingsWire.Shortcut = shortcut.map { .assigned(code: $0.carbonKeyCode, modifiers: $0.carbonModifiers) } ?? .cleared
    guard let sequence = SettingsWorkerOutbox.shared.send(.shortcut(name: name.rawValue, value: value)) else {
      completion(false); return
    }
    pendingShortcuts[name.rawValue] = sequence
    shortcutCompletions[sequence] = completion
  }

  func finishAcknowledgements(_ acknowledged: UInt64, rejection: SettingsWire.Rejection?) {
    let completed = shortcutCompletions.keys.filter { $0 <= acknowledged }.sorted()
    let callbacks = completed.compactMap { sequence in
      shortcutCompletions.removeValue(forKey: sequence).map { (sequence, $0) }
    }
    for (sequence, callback) in callbacks {
      callback(sequence != acknowledged || rejection == nil)
    }
  }
}
