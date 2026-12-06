import Foundation

/// Shared recognition control flow; system models remain inside the worker.
nonisolated enum OCRRecognitionPipeline {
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
