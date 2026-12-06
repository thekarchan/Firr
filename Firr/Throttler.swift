import Foundation

// Based on https://www.craftappco.com/blog/2018/5/30/simple-throttling-in-swift.
class Throttler {
  var minimumDelay: TimeInterval

  private var workItem: DispatchWorkItem = DispatchWorkItem(block: {})
  private var previousRun: DispatchTime?
  private let queue: DispatchQueue

  init(minimumDelay: TimeInterval, queue: DispatchQueue = DispatchQueue.main) {
    self.minimumDelay = minimumDelay
    self.queue = queue
  }

  func throttle(_ block: @escaping () -> Void) {
    // Cancel any existing work item if it has not yet executed
    cancel()

    // Re-assign workItem with the new block task,
    // resetting the previousRun time when it executes
    workItem = DispatchWorkItem { [weak self] in
      self?.previousRun = .now()
      block()
    }

    // Execute immediately when idle; otherwise keep the latest request for the
    // remaining interval. A monotonic clock avoids wall-clock adjustments.
    let delay = previousRun.map {
      max(0, minimumDelay - Double(DispatchTime.now().uptimeNanoseconds - $0.uptimeNanoseconds) / 1_000_000_000)
    } ?? 0
    queue.asyncAfter(deadline: .now() + delay, execute: workItem)
  }

  func cancel() {
    workItem.cancel()
  }
}
