import Foundation
import os

/// Opt-in local diagnostics only: static action names and elapsed time, no content.
nonisolated enum ActionTiming {
  enum Event: Sendable {
    case window(String, Bool)
    case action(String, Double)
    case ocr(UUID, String, Double)
    case ocrDiagnostics(UUID, OCRRecognitionDiagnostics)
  }
  private static let observer = OSAllocatedUnfairLock<(@Sendable (Event) -> Void)?>(initialState: nil)
  static func observe(_ callback: (@Sendable (Event) -> Void)?) { observer.withLock { $0 = callback } }
  private static func emit(_ event: Event) { let callback = observer.withLock { $0 }; callback?(event) }
  static let enabled = CommandLine.arguments.contains("profile-actions")
  private static let logger = Logger(subsystem: "com.thekarchan.Firr", category: "Performance")
  static func windowState(_ name: String, visible: Bool) {
    emit(.window(name, visible))
    guard enabled else { return }
    logger.notice("window=\(name, privacy: .public) visible=\(visible, privacy: .public)")
  }
  static func milliseconds(since start: ContinuousClock.Instant) -> Double {
    let duration = start.duration(to: .now).components
    return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
  }
  static func record(_ action: String, from start: ContinuousClock.Instant) {
    let milliseconds = milliseconds(since: start)
    emit(.action(action, milliseconds))
    guard enabled else { return }
    logger.notice("action=\(action, privacy: .public) milliseconds=\(milliseconds, privacy: .public)")
  }
  static func ocr(id: UUID, stage: String, milliseconds: Double) {
    emit(.ocr(id, stage, milliseconds))
    guard enabled else { return }
    logger.notice("ocrID=\(id.uuidString, privacy: .public) stage=\(stage, privacy: .public) milliseconds=\(milliseconds, privacy: .public)")
  }
  static func ocrDiagnostics(id: UUID, diagnostics: OCRRecognitionDiagnostics) {
    emit(.ocrDiagnostics(id, diagnostics))
    guard enabled else { return }
    logger.notice("ocrID=\(id.uuidString, privacy: .public) primary=\(diagnostics.primary.rawValue, privacy: .public) engine=\(diagnostics.engine.rawValue, privacy: .public) fallback=\(diagnostics.fallbackReason?.rawValue ?? "none", privacy: .public)")
  }
  static func reclaimed(bytes: Int, from start: ContinuousClock.Instant) {
    guard enabled else { return }
    logger.notice("action=memory.idlePageRelief releasedBytes=\(bytes, privacy: .public)")
    record("memory.idlePageRelief", from: start)
  }
}
