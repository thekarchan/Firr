import AppKit
import Darwin

/// One best-effort return of this process's idle allocator pages after transient UI closes.
@MainActor final class IdleMemoryReclaimer {
  static let shared = IdleMemoryReclaimer(eligible: {
    guard !AppEnvironment.current.isRunningUnitTests else { return false }
    let modules = ModuleCoordinator.shared
    return !modules.isSelecting && !modules.isCapturing && !modules.isRecognizing
      && !NSApp.windows.contains { $0.isVisible && $0.canBecomeKey }
  })

  private let delay: Duration
  private let eligible: () -> Bool
  private let operation: @Sendable () -> Int
  private var pending: Task<Void, Never>?
  private(set) var isRunning = false

  init(delay: Duration = .milliseconds(750), eligible: @escaping () -> Bool,
       operation: @escaping @Sendable () -> Int = { malloc_zone_pressure_relief(nil, 0) }) {
    self.delay = delay
    self.eligible = eligible
    self.operation = operation
  }

  deinit { pending?.cancel() }

  func cancelPending() {
    pending?.cancel()
    pending = nil
  }

  func scheduleAfterClose() {
    cancelPending()
    guard !isRunning else { return }
    let delay = delay
    pending = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard let self, !Task.isCancelled else { return }
      self.pending = nil
      guard self.eligible() else { return }
      self.isRunning = true
      let operation = self.operation
      // The public allocator call is thread-safe; it cannot be interrupted once entered.
      await Task.detached(priority: .utility) {
        let startedAt = ContinuousClock.now
        let bytes = operation()
        ActionTiming.reclaimed(bytes: bytes, from: startedAt)
      }.value
      self.isRunning = false
    }
  }
}
