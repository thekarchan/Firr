import AppKit
import Carbon
import SwiftUI
import os

@MainActor enum HotKeys {
  struct Name: Hashable, Sendable {
    let rawValue: String
    let initial: Shortcut?
    init(_ rawValue: String, initial: Shortcut? = nil) { self.rawValue = rawValue; self.initial = initial }
    var shortcut: Shortcut? { Shortcut(name: self) }
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.rawValue == rhs.rawValue }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }
  }
  struct Shortcut: Hashable, Sendable {
    let carbonKeyCode: Int
    let carbonModifiers: Int
    var key: Key? { Key(QWERTYKeyCode: carbonKeyCode) }
    init(_ key: Key, modifiers: NSEvent.ModifierFlags) {
      carbonKeyCode = Int(KeyboardMap.shared.keyCode(for: key))
      carbonModifiers = Self.carbonFlags(modifiers)
    }
    init(code: Int, modifiers: Int) { carbonKeyCode = code; carbonModifiers = modifiers }
    init?(name: Name, defaults: UserDefaults = .standard) {
      if SettingsProcessRole.isWorker {
        guard let shortcut = SettingsWorkerMirror.shared.shortcuts[name.rawValue] else {
          guard let initial = name.initial else { return nil }; self = initial; return
        }
        switch shortcut {
        case .cleared: return nil
        case .assigned(let code, let modifiers): self.init(code: code, modifiers: modifiers)
        }
        return
      }
      guard let value = defaults.object(forKey: "KeyboardShortcuts_" + name.rawValue) else {
        guard let initial = name.initial else { return nil }; self = initial; return
      }
      guard let string = value as? String, !string.isEmpty else { return nil }
      var decoded: Any? = string.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }
      if let nested = decoded as? String, let data = nested.data(using: .utf8) {
        decoded = try? JSONSerialization.jsonObject(with: data)
      }
      guard let object = decoded as? [String: Int],
            let code = object["carbonKeyCode"], let flags = object["carbonModifiers"],
            (0...127).contains(code), UInt32(exactly: flags) != nil else { return nil }
      self.init(code: code, modifiers: flags)
    }
    var modifiers: NSEvent.ModifierFlags {
      var result: NSEvent.ModifierFlags = []
      if carbonModifiers & cmdKey != 0 { result.insert(.command) }
      if carbonModifiers & optionKey != 0 { result.insert(.option) }
      if carbonModifiers & controlKey != 0 { result.insert(.control) }
      if carbonModifiers & shiftKey != 0 { result.insert(.shift) }
      return result
    }
    nonisolated static func carbonFlags(_ flags: NSEvent.ModifierFlags) -> Int {
      var result = 0
      if flags.contains(.command) { result |= cmdKey }
      if flags.contains(.option) { result |= optionKey }
      if flags.contains(.control) { result |= controlKey }
      if flags.contains(.shift) { result |= shiftKey }
      return result
    }
    static let specialKeyLabels = [36:"↩",76:"⌤",48:"⇥",49:"Space",51:"⌫",53:"⎋",126:"↑",125:"↓",123:"←",124:"→",122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12",105:"F13",107:"F14",113:"F15",106:"F16",64:"F17",79:"F18",80:"F19",90:"F20"]
    var description: String {
      let character = Self.specialKeyLabels[carbonKeyCode] ?? KeyboardMap.shared.currentASCIICapableCharacter(for: carbonKeyCode, modifiers: .cocoa([]))?.uppercased() ?? "?"
      return modifiers.description + character
    }
    func toKeyEquivalent() -> KeyEquivalent? {
      KeyboardMap.shared.currentASCIICapableCharacter(for: carbonKeyCode, modifiers: .cocoa([]))?.first.map { KeyEquivalent($0) }
    }
    func toEventModifiers() -> SwiftUI.EventModifiers {
      var flags: SwiftUI.EventModifiers = []
      if modifiers.contains(.command) { flags.insert(.command) }
      if modifiers.contains(.control) { flags.insert(.control) }
      if modifiers.contains(.option) { flags.insert(.option) }
      if modifiers.contains(.shift) { flags.insert(.shift) }
      return flags
    }
  }
  private struct Registration { let id: UInt32; let reference: EventHotKeyRef }
  private static var registrations: [Name: Registration] = [:]
  private static var actions: [Name: (ContinuousClock.Instant) -> Void] = [:]
  private static var disabled: Set<Name> = []
  private static var handler: EventHandlerRef?
  private static var nextID: UInt32 = 0
  private static var isRecording = false
  static let registrationChanged = Notification.Name("FirrHotKeysRegistrationDidChange")
  private static var registrationFailures: [Name: OSStatus] = [:]
  private static let logger = Logger(subsystem: "com.thekarchan.Firr", category: "HotKeys")
  static func registrationFailure(for name: Name) -> OSStatus? {
    if SettingsProcessRole.isWorker {
      return SettingsWorkerMirror.shared.registrationFailures[name.rawValue]
    }
    return registrationFailures[name]
  }
  static var isRecordingShortcut: Bool { isRecording }
  static var quitKeyCode: CGKeyCode {
    KeyboardLayout.current.commandSwitchesToQWERTY ? Key.q.QWERTYKeyCode : KeyboardMap.shared.keyCode(for: .q)
  }

  static func onKeyDown(for name: Name, action: @escaping () -> Void) {
    actions[name] = { _ in action() }
    register(name)
  }
  static func onKeyDown(for name: Name, timedAction: @escaping (ContinuousClock.Instant) -> Void) {
    actions[name] = timedAction
    register(name)
  }
  static func disable(_ name: Name) {
    disabled.insert(name); unregister(name); setRegistrationFailure(nil, for: name)
  }
  static func disable(_ names: [Name]) { names.forEach(disable) }
  static func enable(_ name: Name) { disabled.remove(name); register(name) }
  static func remove(_ name: Name) {
    unregister(name); actions.removeValue(forKey: name); disabled.remove(name)
    setRegistrationFailure(nil, for: name)
  }
  private static func setRegistrationFailure(_ status: OSStatus?, for name: Name) {
    guard registrationFailures[name] != status else { return }
    registrationFailures[name] = status
    if let status { logger.error("Unable to register shortcut action=\(name.rawValue, privacy: .public) status=\(status)") }
    NotificationCenter.default.post(name: registrationChanged, object: nil, userInfo: ["name": name])
  }
  private static func unregister(_ name: Name) {
    if let registration = registrations.removeValue(forKey: name) { UnregisterEventHotKey(registration.reference) }
  }
  private static func register(_ name: Name) {
    guard !SettingsProcessRole.isWorker else { return }
    unregister(name)
    guard !isRecording, !disabled.contains(name), actions[name] != nil, let shortcut = name.shortcut else {
      setRegistrationFailure(nil, for: name)
      return
    }
    guard let code = UInt32(exactly: shortcut.carbonKeyCode),
          let modifiers = UInt32(exactly: shortcut.carbonModifiers) else {
      setRegistrationFailure(OSStatus(paramErr), for: name)
      return
    }
    if handler == nil {
      var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      let status = InstallEventHandler(GetApplicationEventTarget(), receiveNativeHotKey, 1, &type, nil, &handler)
      guard status == noErr else { setRegistrationFailure(status, for: name); return }
    }
    nextID &+= 1
    var reference: EventHotKeyRef?
    let status = RegisterEventHotKey(code, modifiers,
                                     EventHotKeyID(signature: 0x46697272, id: nextID), GetApplicationEventTarget(), 0, &reference)
    if status == noErr, let reference {
      registrations[name] = Registration(id: nextID, reference: reference)
      setRegistrationFailure(nil, for: name)
    } else { setRegistrationFailure(status == noErr ? OSStatus(paramErr) : status, for: name) }
  }
  fileprivate static func fire(_ id: UInt32, receivedAt: ContinuousClock.Instant) {
    guard let name = registrations.first(where: { $0.value.id == id })?.key else { return }
    actions[name]?(receivedAt)
  }
  static func set(_ shortcut: Shortcut?, for name: Name) {
    if SettingsProcessRole.isWorker {
      SettingsWorkerMirror.shared.assign(shortcut, name: name) { _ in }
      return
    }
    if let shortcut,
       let data = try? JSONSerialization.data(withJSONObject: ["carbonKeyCode":shortcut.carbonKeyCode,"carbonModifiers":shortcut.carbonModifiers]),
       let value = String(data: data, encoding: .utf8) {
      UserDefaults.standard.set(value, forKey: "KeyboardShortcuts_" + name.rawValue)
    } else { UserDefaults.standard.set("", forKey: "KeyboardShortcuts_" + name.rawValue) }
    register(name)
    NotificationCenter.default.post(name: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"), object: nil, userInfo: ["name":name])
  }
  static func beginRecording() {
    if SettingsProcessRole.isWorker {
      isRecording = true
      SettingsWorkerOutbox.shared.send(.recording(true))
      return
    }
    isRecording = true; Array(registrations.keys).forEach(unregister)
  }
  static func endRecording() {
    if SettingsProcessRole.isWorker {
      isRecording = false
      SettingsWorkerOutbox.shared.send(.recording(false))
      return
    }
    isRecording = false; Array(actions.keys).forEach(register)
  }
  static func isAvailable(_ shortcut: Shortcut, for name: Name) -> Bool {
    guard !(shortcut.modifiers == .command && shortcut.carbonKeyCode == Int(quitKeyCode)) else { return false }
    if SettingsProcessRole.isWorker {
      for (otherName, other) in SettingsWorkerMirror.shared.shortcuts {
        if otherName != name.rawValue, case .assigned(let code, let modifiers) = other,
           code == shortcut.carbonKeyCode && modifiers == shortcut.carbonModifiers {
          return false
        }
      }
      return true
    }
    guard !actions.keys.contains(where: { $0 != name && $0.shortcut == shortcut }) else { return false }
    var reference: EventHotKeyRef?
    let status = RegisterEventHotKey(UInt32(shortcut.carbonKeyCode), UInt32(shortcut.carbonModifiers),
                                     EventHotKeyID(signature: 0x46697272, id: UInt32.max), GetApplicationEventTarget(), 0, &reference)
    if let reference { UnregisterEventHotKey(reference) }
    return status == noErr
  }

  struct Recorder: NSViewRepresentable {
    let name: Name
    let onChange: ((Shortcut?) -> Void)?
    init(for name: Name, onChange: ((Shortcut?) -> Void)? = nil) { self.name = name; self.onChange = onChange }
    func makeNSView(context: Context) -> ShortcutRecorderButton {
      let button = ShortcutRecorderButton(title: "", target: nil, action: nil)
      button.bezelStyle = .rounded
      button.contentTintColor = FirrTheme.nativeAccent
      button.name = name
      button.onChange = onChange
      button.target = button
      button.action = #selector(ShortcutRecorderButton.begin)
      button.updateTitle()
      return button
    }
    func updateNSView(_ view: ShortcutRecorderButton, context: Context) {
      view.name = name; view.onChange = onChange
      if !view.recording { view.updateTitle() }
    }
    static func dismantleNSView(_ view: ShortcutRecorderButton, coordinator: ()) { view.finish() }
  }
}

@MainActor final class ShortcutRecorderButton: NSButton {
  var name = HotKeys.Name("")
  var onChange: ((HotKeys.Shortcut?) -> Void)?
  var recording = false
  private var pendingAssignment = false
  private var recordingGeneration: UInt64 = 0
  private var windowObserver: (any NSObjectProtocol)?
  private var registrationObserver: (any NSObjectProtocol)?
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
    windowObserver = nil
    guard let window else { finish(); return }
    windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.finish() }
    }
  }
  isolated deinit {
    if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
    if let registrationObserver { NotificationCenter.default.removeObserver(registrationObserver) }
  }
  override var acceptsFirstResponder: Bool { true }
  @objc func begin() {
    guard !recording else { return }
    recordingGeneration &+= 1
    recording = true
    title = NSLocalizedString("Press shortcut…", comment: "")
    window?.makeFirstResponder(self)
    HotKeys.beginRecording()
  }
  func updateTitle() {
    if registrationObserver == nil {
      registrationObserver = NotificationCenter.default.addObserver(forName: HotKeys.registrationChanged,
        object: nil, queue: .main) { [weak self] notification in
        let changedName = notification.userInfo?["name"] as? HotKeys.Name
        MainActor.assumeIsolated {
          guard let self, !self.recording, changedName == self.name else { return }
          self.updateTitle()
        }
      }
    }
    let unavailable = HotKeys.registrationFailure(for: name) != nil
    let shortcut = name.shortcut?.description ?? NSLocalizedString("Record shortcut", comment: "")
    title = unavailable ? shortcut + " ⚠︎" : shortcut
    let help = unavailable ? NSLocalizedString("This shortcut could not be registered. Choose another shortcut.", comment: "") : nil
    toolTip = help
    setAccessibilityHelp(help)
  }
  func finish() {
    guard recording else { return }
    recording = false
    recordingGeneration &+= 1
    pendingAssignment = false
    HotKeys.endRecording()
    updateTitle()
  }
  override func resignFirstResponder() -> Bool { finish(); return super.resignFirstResponder() }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard recording else { return super.performKeyEquivalent(with: event) }
    keyDown(with: event)
    return true
  }
  override func keyDown(with event: NSEvent) {
    guard recording else { super.keyDown(with: event); return }
    let flags = event.modifierFlags.intersection([.command,.control,.option,.shift])
    if event.keyCode == 53 { finish(); return }
    guard !pendingAssignment else { return }
    if event.keyCode == 51, flags.isEmpty { assign(nil); return }
    guard !flags.intersection([.command,.control,.option]).isEmpty else { NSSound.beep(); return }
    let shortcut = HotKeys.Shortcut(code: Int(event.keyCode), modifiers: HotKeys.Shortcut.carbonFlags(flags))
    guard HotKeys.isAvailable(shortcut, for: name) else {
      title = NSLocalizedString("Shortcut unavailable", comment: "")
      NSSound.beep()
      return
    }
    assign(shortcut)
  }
  private func assign(_ shortcut: HotKeys.Shortcut?) {
    guard SettingsProcessRole.isWorker else {
      HotKeys.set(shortcut, for: name); onChange?(shortcut); finish(); return
    }
    pendingAssignment = true
    let generation = recordingGeneration
    SettingsWorkerMirror.shared.assign(shortcut, name: name) { [weak self] accepted in
      guard let self, self.recording, self.recordingGeneration == generation else { return }
      self.pendingAssignment = false
      if accepted { self.onChange?(shortcut); self.finish() }
      else { self.title = NSLocalizedString("Shortcut unavailable", comment: ""); NSSound.beep() }
    }
  }
}

private nonisolated func receiveNativeHotKey(_ call: EventHandlerCallRef?, _ event: EventRef?,
                                            _ userData: UnsafeMutableRawPointer?) -> OSStatus {
  guard let event else { return OSStatus(eventNotHandledErr) }
  var id = EventHotKeyID()
  let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                 MemoryLayout<EventHotKeyID>.size, nil, &id)
  guard status == noErr else { return status }
  let value = id.id
  let receivedAt = ContinuousClock.now
  Task { @MainActor in HotKeys.fire(value, receivedAt: receivedAt) }
  return noErr
}
