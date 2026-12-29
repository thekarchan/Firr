import Foundation
import os

/// Shared recognition control flow; system models remain inside the worker.
nonisolated enum OCRRecognitionPipeline {
  private static let detachedTimeoutState = OSAllocatedUnfairLock(initialState: false)

  /// Returns whether a prior `beforeDeadline` call timed out with background
  /// work still in flight, and resets the flag for the next request.
  static func consumeDetachedTimeout() -> Bool {
    detachedTimeoutState.withLock { flag in
      let value = flag
      flag = false
      return value
    }
  }

  /// Layout is optional. Never hold an available transcript behind a second
  /// model compilation. If a refinement pass times out, a persistent worker
  /// exits after delivering the response so no blocked Vision work lingers.
  @concurrent static func refineLayout(_ response: OCRWorkerResponse, mode: String,
    deadline: ContinuousClock.Instant,
    restore: @escaping @Sendable (String) async throws -> String) async throws -> OCRWorkerResponse {
    try await refineStructuredLayout(response, mode: mode, deadline: deadline) { text in
      OCRRecognizedContent(text: try await restore(text), html: nil)
    }
  }

  @concurrent static func refineStructuredLayout(_ response: OCRWorkerResponse, mode: String,
    deadline: ContinuousClock.Instant,
    restore: @escaping @Sendable (String) async throws -> OCRRecognizedContent) async throws -> OCRWorkerResponse {
    try Task.checkCancellation()
    guard mode == "auto" || mode == "smart", response.diagnostics?.engine == .liveText,
      let text = response.text, text.contains(where: { !$0.isWhitespace }),
      .now < deadline else { return response }

    let restored = try? await beforeDeadline(deadline) { try await restore(text) }
    try Task.checkCancellation()
    guard let restored, restored.text != text || restored.html != nil else { return response }
    return OCRWorkerResponse(text: restored.text, html: restored.html, boxes: response.boxes, failed: response.failed,
      timings: response.timings, sensitiveRegions: response.sensitiveRegions, unlocatedCount: response.unlocatedCount,
      resourceUsage: response.resourceUsage, failure: response.failure, diagnostics: response.diagnostics)
  }

  /// A task group would wait for a blocked Vision request on scope exit, even
  /// after cancellation. Stop listening at the deadline, mark the worker for
  /// exit if the inner work has not completed, and deliver the chosen response.
  @concurrent static func beforeDeadline<Value: Sendable>(_ deadline: ContinuousClock.Instant,
    perform: @escaping @Sendable () async throws -> Value) async throws -> Value {
    try Task.checkCancellation()
    guard .now < deadline else { throw OCRWorkerFailure.timedOut }
    let (results, continuation) = AsyncThrowingStream<Value, Error>.makeStream()
    let completed = OSAllocatedUnfairLock(initialState: false)
    let timer = Task {
      try await Task.sleep(until: deadline, clock: .continuous)
      if !completed.withLock({ $0 }) {
        detachedTimeoutState.withLock { $0 = true }
      }
      continuation.finish(throwing: OCRWorkerFailure.timedOut)
    }
    let work = Task {
      defer { completed.withLock { $0 = true } }
      do {
        try Task.checkCancellation()
        continuation.yield(try await perform())
        continuation.finish()
      } catch { continuation.finish(throwing: error) }
    }
    defer { timer.cancel(); work.cancel() }
    var iterator = results.makeAsyncIterator()
    guard let value = try await iterator.next() else { throw CancellationError() }
    try Task.checkCancellation()
    return value
  }

  /// Live Text is the default OCR engine; an empty transcript is a valid empty
  /// result. Fall back to Vision Accurate only when Live Text fails; never retry cancellation.
  @concurrent static func recognize(initialTimings: [String: Double] = [:],
    primary: @Sendable () async throws -> OCRWorkerResponse,
    fallback: @Sendable ([String: Double]) async throws -> OCRWorkerResponse) async throws -> OCRWorkerResponse {
    try Task.checkCancellation()
    var timings = initialTimings
    let primaryStart = ContinuousClock.now
    do {
      var response = try await primary()
      try Task.checkCancellation()
      if !response.failed, response.text != nil {
        if response.diagnostics == nil {
          response = response.withDiagnostics(.init(primary: .liveText, engine: .liveText))
        }
        return response
      }
      timings = response.timings ?? timings
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try Task.checkCancellation()
      timings["recognize"] = (timings["recognize"] ?? 0) + ActionTiming.milliseconds(since: primaryStart)
    }
    try Task.checkCancellation()
    let response = try await fallback(timings)
    return response.withDiagnostics(.init(primary: .liveText, engine: response.diagnostics?.engine ?? .vision,
      fallbackReason: .failure))
  }

}
