import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
  var panel: FloatingPanel<ContentView>!
  #if DEBUG
  var uiTestStatusState: [String: Any] {
    guard panel != nil else { return ["launchPrepared": false] }
    var state: [String: Any] = ["launchPrepared": true, "statusVisible": statusItem.isVisible,
      "statusRequested": Preferences[.showInStatusBar]]
    if let button = statusItem.button, let window = button.window {
      let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
      let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
      state["statusFrame"] = ["x": rect.minX, "y": primaryTop - rect.maxY,
        "width": rect.width, "height": rect.height, "number": Double(window.windowNumber)]
    }
    return state
  }
  #endif
  private lazy var quitHoldController = CommandQuitHoldController()

  @objc
  private lazy var statusItem: NSStatusItem = {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    statusItem.behavior = .removalAllowed
    statusItem.button?.action = #selector(performStatusItemClick)
    statusItem.button?.image = Preferences[.menuIcon].image
    statusItem.button?.imagePosition = .imageLeft
    statusItem.button?.target = self
    return statusItem
  }()

  // Base accessibility label for the status item; kept separate from the optional
  // dynamic `title` (recent copy text) so VoiceOver always announces something
  // meaningful even when that preference is off or the app is disabled.
  private func updateStatusItemAccessibilityLabel() {
    var accessibilityLabel = NSLocalizedString("status_item_accessibility_label", comment: "")
    if isStatusItemDisabled {
      accessibilityLabel += " — \(NSLocalizedString("status_item_disabled_accessibility_suffix", comment: ""))"
    }
    statusItem.button?.setAccessibilityLabel(accessibilityLabel)
  }

  private var isStatusItemDisabled: Bool {
    Preferences[.ignoreEvents] || Preferences[.enabledPasteboardTypes].isEmpty
  }

  private var statusItemVisibilityObserver: NSKeyValueObservation?
  private var shortcutChangeObserver: NSObjectProtocol?
  private var preferenceUpdateTasks: [Task<Void, Never>] = []

  func applicationWillFinishLaunching(_ notification: Notification) { // swiftlint:disable:this function_body_length
    SensitiveTextDetector.prepareMetalArchiveCacheIfNeeded()
    if SettingsProcessRole.isWorker {
      SettingsWorkerMain.start()
      return
    }
    DiagnosticController.shared.start()

    #if DEBUG
    if AppEnvironment.current.isTesting {
      // Start from a clean slate for the isolated testing preferences.
      UserDefaults.standard.removePersistentDomain(forName: Preferences.Keys.testingSuiteName)
    }
    #endif

    // Bridge FloatingPanel via AppDelegate.
    AppState.shared.appDelegate = self

    Clipboard.shared.onNewCopy { item in
      do {
        let saved = try History.shared.add(item).item
        ModuleCoordinator.shared.enqueueOCR(for: saved)
      }
      catch {
        LocalDiagnostics.shared.error(error, component: .storage)
        NSLog("Unable to save clipboard history: %@", error.localizedDescription)
      }
    }
    ModuleCoordinator.shared.start()

    statusItemVisibilityObserver = observe(\.statusItem.isVisible, options: .new) { _, change in
      if let newValue = change.newValue, Preferences[.showInStatusBar] != newValue {
        Preferences[.showInStatusBar] = newValue
      }
    }

    Preferences[.appAppearance].apply()

    preferenceUpdateTasks.forEach { $0.cancel() }
    preferenceUpdateTasks = [
      Task {
        for await value in Preferences.updates(.appAppearance) {
          value.apply()
        }
      },
      Task { [weak self] in
        for await value in Preferences.updates(.showInStatusBar) {
          self?.statusItem.isVisible = value
        }
      },
      Task { [weak self] in
        for await value in Preferences.updates(.menuIcon, initial: false) {
          self?.statusItem.button?.image = value.image
        }
      },
      Task { [weak self] in
        for await value in Preferences.updates(.showRecentCopyInMenuBar) {
          if value {
            self?.statusItem.button?.title = AppState.shared.menuIconText
          } else {
            self?.statusItem.button?.title = ""
          }
        }
      },
      Task { [weak self] in
        for await _ in Preferences.updates(.ignoreEvents) {
          guard let self else { return }
          self.statusItem.button?.appearsDisabled = self.isStatusItemDisabled
          self.updateStatusItemAccessibilityLabel()
        }
      },
      Task { [weak self] in
        for await _ in Preferences.updates(.enabledPasteboardTypes) {
          guard let self else { return }
          self.statusItem.button?.appearsDisabled = self.isStatusItemDisabled
          self.updateStatusItemAccessibilityLabel()
        }
      }
    ]

    synchronizeMenuIconText()
    updateStatusItemAccessibilityLabel()
  }

  func applicationDidFinishLaunching(_ aNotification: Notification) {
    if !AppEnvironment.current.isTesting { quitHoldController.start() }
    if SettingsProcessRole.isWorker { return }
    migrateUserDefaults()
    do { _ = try Storage.shared.migrateImagesToDisk() }
    catch {
      LocalDiagnostics.shared.error(error, component: .storage)
      NSLog("Unable to migrate image history: %@", error.localizedDescription)
    }
    disableUnusedGlobalHotkeys()

    panel = FloatingPanel(
      contentRect: NSRect(origin: .zero, size: Preferences[.windowSize]),
      identifier: Bundle.main.bundleIdentifier ?? "com.thekarchan.Firr",
      statusBarButton: statusItem.button,
      onClose: { AppState.shared.popup.reset() },
      prepareContent: {
        do { try AppState.shared.history.loadIfNeeded() }
        catch {
          LocalDiagnostics.shared.error(error, component: .storage)
          NSLog("Unable to load clipboard history: %@", error.localizedDescription)
        }
      },
      measureContentHeight: { view in
        view.layoutSubtreeIfNeeded()
        return AppState.shared.popup.height
      }
    ) {
      ContentView()
    }
    #if DEBUG
    if CommandLine.arguments.contains("annotation-fixture") {
      AnnotationEditorCoordinator.shared.openValidationFixture()
    }
    #endif
    if !AppEnvironment.current.isTesting && !CommandLine.arguments.contains("annotation-fixture") {
      AnnotationEditorCoordinator.shared.offerRecovery()
    }
    if !AppEnvironment.current.isTesting && !CommandLine.arguments.contains("annotation-fixture") && !CommandLine.arguments.contains("no-startup-window") {
      if StartupHome.shouldPresentAtLaunch() {
        StartupHome.show()
      }
    }
    OCRWarmup.shared.schedule(enabled: OCRWarmup.isEnabled(arguments: CommandLine.arguments,
      isTesting: AppEnvironment.current.isTesting, moduleEnabled: Preferences[.ocrModuleEnabled]), languages: Preferences[.ocrLanguages])
    #if DEBUG
    UITestState.publish()
    #endif
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if SettingsProcessRole.isWorker {
      SettingsWorkerMain.show()
      return true
    }
    // Launch Services and accessibility clients may activate an already-open app.
    // Reopening reveals history; only its explicit hotkey/status item toggles it.
    if panel.isPresented {
      panel.orderFrontRegardless()
      panel.makeKey()
    } else {
      panel.open(height: AppState.shared.popup.height)
    }
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    quitHoldController.stop()
    preferenceUpdateTasks.forEach { $0.cancel() }
    preferenceUpdateTasks.removeAll()
    if let shortcutChangeObserver {
      NotificationCenter.default.removeObserver(shortcutChangeObserver)
      self.shortcutChangeObserver = nil
    }
    if SettingsProcessRole.isWorker {
      _ = SettingsWorkerOutbox.shared.send(.action(.quitAfterHold))
      return
    }
    DiagnosticController.shared.stop()
    SettingsHostClient.shared.shutdown()
    AnnotationEditorCoordinator.shared.discardDraftsForQuit()
    ModuleCoordinator.shared.shutdown()
    if Preferences[.clearOnQuit] {
      AppState.shared.history.clear(purgeQuarantinedHistory: false)
    }
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    quitHoldController.terminationReply(for: sender.currentEvent)
  }

  private func ensureMigration(key: String, _ action: () -> Void) {
    if Preferences[.migrations][key] != true {
      action()
      Preferences[.migrations][key] = true
    }
  }

  @MainActor
  private func migrateUserDefaults() {
    ensureMigration(key: "2024-07-01-version-2") {
      // Start 2.x from scratch.
      Preferences.reset(.migrations)

      // Inverse hide* configuration keys.
      Preferences[.showFooter] = !UserDefaults.standard.bool(forKey: "hideFooter")
      Preferences[.showSearch] = !UserDefaults.standard.bool(forKey: "hideSearch")
      Preferences[.showTitle] = !UserDefaults.standard.bool(forKey: "hideTitle")
      UserDefaults.standard.removeObject(forKey: "hideFooter")
      UserDefaults.standard.removeObject(forKey: "hideSearch")
      UserDefaults.standard.removeObject(forKey: "hideTitle")
    }

    ensureMigration(key: "2025-07-04-add-jpeg-heic") {
      var types = Preferences[.enabledPasteboardTypes]
      if !types.isDisjoint(with: StorageType.images.types) {
        types.formUnion(StorageType.images.types)
      }
      Preferences[.enabledPasteboardTypes] = types
    }

    ensureMigration(key: "2026-08-12-cleanup-orphaned-history-item-contents") {
      _ = try? Storage.shared.cleanupOrphanedContents()
    }

    ensureMigration(key: "2026-08-31-sanitize-history-item-titles") {
      _ = try? Storage.shared.sanitizeTitles()
    }

    ensureMigration(key: "2026-09-15-remove-unpersistable-contents") {
      _ = try? Storage.shared.removeUnpersistableContents()
    }

    ensureMigration(key: "2026-10-19-faster-preview-delay") {
      if Preferences[.previewDelay] == 1500 {
        Preferences[.previewDelay] = 200
      }
    }

    // The following defaults are not used in Firr 2.x
    // and should be removed in 3.x.
    // - LaunchAtLogin__hasMigrated
    // - avoidTakingFocus
    // - saratovSeparator
    // - maxMenuItemLength
    // - maxMenuItems
  }

  @objc
  private func performStatusItemClick() {
    let modifierFlags = (NSApp.currentEvent?.modifierFlags ?? [])
      .union(NSEvent.modifierFlags)
      .intersection(.deviceIndependentFlagsMask)

    if modifierFlags.contains(.option) {
      Preferences[.ignoreEvents].toggle()

      if modifierFlags.contains(.shift) {
        Preferences[.ignoreOnlyNextEvent] = Preferences[.ignoreEvents]
      }

      return
    }

    panel.toggle(height: AppState.shared.popup.height, at: .statusItem)
  }

  func openPopup(at position: PopupPosition = .statusItem) {
    panel?.open(height: AppState.shared.popup.height, at: position)
  }

  private func synchronizeMenuIconText() {
    _ = withObservationTracking {
      AppState.shared.menuIconText
    } onChange: {
      DispatchQueue.main.async {
        if Preferences[.showRecentCopyInMenuBar] {
          self.statusItem.button?.title = AppState.shared.menuIconText
        }
        self.synchronizeMenuIconText()
      }
    }
  }

  private func disableUnusedGlobalHotkeys() {
    let names: [HotKeys.Name] = [.delete, .pin, .togglePreview]
    HotKeys.disable(names)

    if let shortcutChangeObserver {
      NotificationCenter.default.removeObserver(shortcutChangeObserver)
    }
    shortcutChangeObserver = NotificationCenter.default.addObserver(
      forName: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"),
      object: nil,
      queue: nil
    ) { notification in
      if let name = notification.userInfo?["name"] as? HotKeys.Name, names.contains(name) {
        Task { @MainActor in HotKeys.disable(name) }
      }
    }
  }
}


/// Only Command-Q changes its quit behavior; menu and system termination retain their existing path.
@MainActor final class CommandQuitHoldController {
  static let holdDuration: Duration = .seconds(1)
  private let terminate: () -> Void
  private let isKeyPressed: (UInt16) -> Bool
  private var monitor: Any?
  private var deactivationObserver: NSObjectProtocol?
  private var holdTask: Task<Void, Never>?
  private var reminderTask: Task<Void, Never>?
  private var generation = 0
  private var heldKeyCode: UInt16?
  private var startedAt: ContinuousClock.Instant?
  private(set) var deadline: ContinuousClock.Instant?
  private(set) var terminationApproved = false
  var isHolding: Bool { deadline != nil }
  private var hint: NSPanel?
  var hintPanel: NSPanel? { hint }

  init(isKeyPressed: @escaping (UInt16) -> Bool = {
    CGEventSource.keyState(.combinedSessionState, key: $0) &&
      NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
  }, terminate: @escaping () -> Void = { NSApp.terminate(nil) }) {
    self.isKeyPressed = isKeyPressed
    self.terminate = terminate
  }

  func start() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
      guard let self else { return event }
      return self.handle(event)
    }
    deactivationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willResignActiveNotification, object: NSApp, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.cancel() }
    }
  }

  func stop() {
    cancel()
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }
    monitor = nil; deactivationObserver = nil
    hint?.orderOut(nil); hint?.contentView = nil; hint = nil
  }

  func terminationReply(for event: NSEvent?) -> NSApplication.TerminateReply {
    guard !terminationApproved else { return .terminateNow }
    guard let event, Self.isQuitKeyDown(event) else { return .terminateNow }
    _ = handle(event)
    return .terminateCancel
  }

  private static func isQuitKeyDown(_ event: NSEvent) -> Bool {
    event.type == .keyDown && event.keyCode == HotKeys.quitKeyCode &&
      event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
  }

  func handle(_ event: NSEvent) -> NSEvent? {
    guard !terminationApproved else { return event }
    guard !HotKeys.isRecordingShortcut else { cancel(); return event }
    if Self.isQuitKeyDown(event) {
      if !isHolding && !event.isARepeat { beginHold(keyCode: event.keyCode) }
      return nil
    }
    if isHolding {
      if event.type == .keyUp && event.keyCode == heldKeyCode {
        cancel(showReminder: true)
        return nil
      }
      if event.type == .flagsChanged &&
        event.modifierFlags.intersection([.command, .control, .option, .shift]) != .command {
        cancel(showReminder: true)
      } else if event.type == .keyDown { cancel() }
    }
    return event
  }

  private func beginHold(keyCode: UInt16) {
    generation += 1
    reminderTask?.cancel(); reminderTask = nil
    let now = ContinuousClock.now
    startedAt = now; deadline = now.advanced(by: Self.holdDuration); heldKeyCode = keyCode
    showHint()
    let currentGeneration = generation
    holdTask = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
        guard let self, self.generation == currentGeneration, self.isHolding else { return }
        self.advanceHold(to: .now)
      }
    }
  }

  /// A monotonic deadline and a final physical-key check also cover delayed key-up delivery.
  func advanceHold(to now: ContinuousClock.Instant) {
    guard let deadline, let heldKeyCode else { return }
    guard now >= deadline else { return }
    guard isKeyPressed(heldKeyCode), !HotKeys.isRecordingShortcut else { cancel(showReminder: true); return }
    terminationApproved = true
    cancel()
    terminate()
  }

  func cancel(showReminder: Bool = false) {
    generation += 1
    holdTask?.cancel(); holdTask = nil
    reminderTask?.cancel(); reminderTask = nil
    startedAt = nil; deadline = nil; heldKeyCode = nil
    guard showReminder else { hint?.orderOut(nil); return }
    showHint()
    let currentGeneration = generation
    reminderTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
      guard let self, self.generation == currentGeneration else { return }
      self.hint?.orderOut(nil); self.reminderTask = nil
    }
  }

  private func showHint() {
    let screen = NSScreen.hintScreenFrame(for: NSApp.keyWindow?.frame)
    if hint == nil {
      let label = NSTextField(wrappingLabelWithString: NSLocalizedString("Hold ⌘Q to quit", comment: ""))
      label.font = .systemFont(ofSize: 13, weight: .semibold)
      label.setAccessibilityLabel(label.stringValue)
      let width = min(ScreenHintPlacement.promptWidth, max(1, screen.width - 40))
      let labelWidth = max(1, width - 62)
      let measured = label.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: labelWidth, height: 10000))
      let size = CGSize(width: width, height: max(52, ceil(measured.height) + 28))
      let panel = QuitHintPanel(contentRect: ScreenHintPlacement.frame(size: size, screenFrame: screen),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.isReleasedWhenClosed = false; panel.isFloatingPanel = true
      panel.hidesOnDeactivate = true; panel.ignoresMouseEvents = true
      panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
      panel.level = .statusBar; panel.animationBehavior = .none
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
      let surface = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
      surface.material = .hudWindow; surface.blendingMode = .behindWindow; surface.state = .active
      surface.wantsLayer = true; surface.layer?.cornerRadius = 14; surface.layer?.masksToBounds = true
      let icon = NSImageView(image: NSImage(named: .firrStatusBar)!)
      icon.contentTintColor = .secondaryLabelColor
      icon.frame = CGRect(x: 14, y: (size.height - 24) / 2, width: 24, height: 24)
      label.frame = CGRect(x: 48, y: (size.height - ceil(measured.height)) / 2, width: labelWidth, height: ceil(measured.height))
      surface.addSubview(icon); surface.addSubview(label); panel.contentView = surface
      hint = panel
    }
    if let hint {
      hint.setFrame(ScreenHintPlacement.frame(size: hint.frame.size, screenFrame: screen), display: false)
      hint.orderFrontRegardless()
    }
  }
}

@MainActor private final class QuitHintPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
