import Foundation
import Testing
@testable import Firr

@MainActor struct ThrottlerTests {
  @Test func firstRequestRunsWithoutWaitingForTheMinimumInterval() async {
    let throttler = Throttler(minimumDelay: 2)
    var ran = false
    throttler.throttle { ran = true }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(ran)
    throttler.cancel()
  }

  @Test func sustainedRequestsDeliverLatestValueWithoutWaitingForInputToStop() async throws {
    let throttler = Throttler(minimumDelay: 0.2)
    var delivered: [Int] = []
    for value in 0..<12 {
      throttler.throttle { delivered.append(value) }
      try await Task.sleep(for: .milliseconds(50))
    }
    // Input is still arriving more often than the minimum interval. A debounce
    // would not have delivered anything yet.
    #expect(delivered.count >= 2)
    try await Task.sleep(for: .milliseconds(300))
    #expect(delivered.last == 11)
    #expect(delivered == delivered.sorted())
  }

  @Test func cancelDiscardsPendingRequest() async throws {
    let throttler = Throttler(minimumDelay: 0.2)
    var delivered: [Int] = []
    await withCheckedContinuation { continuation in
      throttler.throttle {
        delivered.append(1)
        continuation.resume()
      }
    }
    throttler.throttle { delivered.append(2) }
    throttler.cancel()
    try await Task.sleep(for: .milliseconds(300))
    #expect(delivered == [1])
  }
}
