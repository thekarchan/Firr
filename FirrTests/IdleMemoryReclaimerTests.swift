import Foundation
import Testing
@testable import Firr

@MainActor struct IdleMemoryReclaimerTests {
  private nonisolated final class Probe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var ranOnMain = false
    private let releaseGate = DispatchSemaphore(value: 0)
    func run(waitForRelease: Bool = false) -> Int {
      lock.withLock { calls += 1; ranOnMain = ranOnMain || Thread.isMainThread }
      if waitForRelease { releaseGate.wait() }
      return 0
    }
    func release() { releaseGate.signal() }
    var snapshot: (calls: Int, ranOnMain: Bool) { lock.withLock { (calls, ranOnMain) } }
  }

  private func waitUntil(_ condition: () -> Bool) async throws {
    // This coordinates completion, not performance. Cold SwiftUI layouts in
    // other suites can occupy the main actor for more than ten seconds.
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition())
  }

  @Test func closureBurstsCoalesceIntoOneBackgroundCallWithoutARepeatingTimer() async throws {
    let probe = Probe()
    let reclaimer = IdleMemoryReclaimer(delay: .milliseconds(25), eligible: { true }, operation: { probe.run() })
    for _ in 0..<5 { reclaimer.scheduleAfterClose() }
    try await waitUntil { probe.snapshot.calls == 1 && !reclaimer.isRunning }
    try await Task.sleep(for: .milliseconds(100))
    #expect(probe.snapshot.calls == 1)
    #expect(!probe.snapshot.ranOnMain)
  }

  @Test func reopeningCancelsThePendingCall() async throws {
    let probe = Probe()
    let reclaimer = IdleMemoryReclaimer(delay: .milliseconds(25), eligible: { true }, operation: { probe.run() })
    reclaimer.scheduleAfterClose()
    reclaimer.cancelPending()
    try await Task.sleep(for: .milliseconds(100))
    #expect(probe.snapshot.calls == 0)
  }

  @Test func eligibilityIsRecheckedAfterTheDelay() async throws {
    let probe = Probe()
    var idle = true
    let reclaimer = IdleMemoryReclaimer(delay: .milliseconds(25), eligible: { idle }, operation: { probe.run() })
    reclaimer.scheduleAfterClose()
    idle = false
    try await Task.sleep(for: .milliseconds(100))
    #expect(probe.snapshot.calls == 0)
  }

  @Test func repeatedClosuresDoNotOverlapAnInFlightAllocatorCall() async throws {
    let probe = Probe()
    let reclaimer = IdleMemoryReclaimer(delay: .milliseconds(5), eligible: { true }, operation: { probe.run(waitForRelease: true) })
    defer { probe.release(); probe.release() }
    reclaimer.scheduleAfterClose()
    try await waitUntil { probe.snapshot.calls == 1 }
    #expect(reclaimer.isRunning)
    reclaimer.cancelPending() // In-flight synchronous work remains in flight.
    for _ in 0..<5 { reclaimer.scheduleAfterClose() }
    #expect(probe.snapshot.calls == 1 && reclaimer.isRunning)
    probe.release()
    try await waitUntil { !reclaimer.isRunning }
    #expect(probe.snapshot.calls == 1)
    reclaimer.scheduleAfterClose()
    try await waitUntil { probe.snapshot.calls == 2 }
    #expect(reclaimer.isRunning)
    probe.release()
    try await waitUntil { !reclaimer.isRunning }
  }

  @Test func pendingDelayDoesNotRetainItsOwner() async throws {
    let probe = Probe()
    var reclaimer: IdleMemoryReclaimer? = IdleMemoryReclaimer(
      delay: .milliseconds(25), eligible: { true }, operation: { probe.run() })
    weak let owner = reclaimer
    reclaimer?.scheduleAfterClose()
    reclaimer = nil
    #expect(owner == nil)
    try await Task.sleep(for: .milliseconds(100))
    #expect(probe.snapshot.calls == 0)
  }
}
