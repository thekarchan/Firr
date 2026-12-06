import AppKit.NSEvent

@Observable
class ModifierFlags {
  var flags: NSEvent.ModifierFlags = []
  @ObservationIgnored private var monitor: Any?

  init() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
      self?.flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      return event
    }
  }

  isolated deinit {
    if let monitor { NSEvent.removeMonitor(monitor) }
  }
}
