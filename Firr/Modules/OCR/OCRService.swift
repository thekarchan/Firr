import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreText
import os

nonisolated enum OCRIndex {
  private static let posixLocale = Locale(identifier: "en_US_POSIX")
  static func normalize(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: posixLocale)
      .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
  }
  static func queryWords(_ query: String) -> [Substring] {
    normalize(query).split(separator: " ")
  }
  static func matches(words: [Substring], index: String) -> Bool {
    !words.isEmpty && words.allSatisfy { index.contains($0) }
  }
  static func matches(_ query: String, index: String) -> Bool {
    matches(words: queryWords(query), index: index)
  }
}

/// Starts a bundled process only for a requested recognition; no idle OCR process.
nonisolated enum OCRService {
  @concurrent static func recognize(url: URL, languages: [String] = [], id: UUID = UUID(), interactive: Bool = true, visionOnly: Bool = false, lineBreakMode: String? = nil) async throws -> String {
    try await OCRWorkerClient.recognize(url: url, languages: languages, id: id, interactive: interactive, visionOnly: visionOnly, lineBreakMode: lineBreakMode)
  }

  @concurrent static func recognizeStructured(url: URL, languages: [String] = [], id: UUID = UUID(), interactive: Bool = true, visionOnly: Bool = false, lineBreakMode: String? = nil) async throws -> OCRRecognizedContent {
    try await OCRWorkerClient.recognizeStructured(url: url, languages: languages, id: id, interactive: interactive, visionOnly: visionOnly, lineBreakMode: lineBreakMode)
  }

  /// Encoding and file I/O must not block input or result delivery on the main actor.
  @concurrent static func prepare(image: CGImage, at url: URL) async throws {
    try Task.checkCancellation()
    // This is a short-lived local transport, not an exported asset. Uncompressed
    // TIFF preserves every pixel without PNG's deflate pass or a second Data copy.
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil) else {
      throw OCRWorkerFailure.invalidRequest
    }
    let properties = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]] as CFDictionary
    CGImageDestinationAddImage(destination, image, properties)
    guard CGImageDestinationFinalize(destination) else { throw OCRWorkerFailure.invalidRequest }
    try Task.checkCancellation()
  }
}

/// Owns only a speculative task. It never enters result delivery or history.
@MainActor final class OCRWarmup {
  static let shared = OCRWarmup()
  // Experimental until repeated cold-launch measurements establish a benefit.
  nonisolated static func isEnabled(arguments: [String], isTesting: Bool, moduleEnabled: Bool) -> Bool {
    moduleEnabled && !isTesting && arguments.contains("enable-ocr-warmup") && !arguments.contains("disable-ocr-warmup")
  }
  private(set) var task: Task<Void, Never>?
  private var scheduled = false
  private let wait: @Sendable () async throws -> Void
  private let recognize: @Sendable ([String]) async throws -> Void
  private static let logger = Logger(subsystem: "com.thekarchan.Firr", category: "OCRWarmup")

  init(wait: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) },
       recognize: @escaping @Sendable ([String]) async throws -> Void = OCRWarmup.recognizeSample) {
    self.wait = wait
    self.recognize = recognize
  }

  func schedule(enabled: Bool, languages: [String]) {
    guard !scheduled else { return }
    scheduled = true
    guard enabled else { return }
    task = Task(priority: .background) {
      defer { task = nil }
      do {
        try await wait()
        try Task.checkCancellation()
        let start = ContinuousClock.now
        try await recognize(languages)
        ActionTiming.record("ocr.warmup.complete", from: start)
      } catch is CancellationError {
        if ActionTiming.enabled { Self.logger.notice("warmup=cancelled") }
      } catch {
        // Never show a speculative failure as a user-facing OCR error.
        if ActionTiming.enabled { Self.logger.notice("warmup=failed") }
      }
    }
  }

  func cancel() { task?.cancel() }

  @concurrent static func recognizeSample(languages: [String]) async throws {
    try Task.checkCancellation()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-warmup-\(UUID().uuidString).tiff")
    defer { try? FileManager.default.removeItem(at: url) }
    try await OCRService.prepare(image: makeSample(), at: url)
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        // Both ordinary OCR and canvas OCR use the default Live Text pipeline.
        try Task.checkCancellation()
        _ = try await OCRWorkerClient.recognize(url: url, languages: languages, visionOnly: false, priority: .warmup)
      }
      group.addTask {
        try await Task.sleep(for: .seconds(60))
        throw OCRWorkerFailure.unavailable
      }
      defer { group.cancelAll() }
      _ = try await group.next()
    }
  }

  nonisolated static func makeSample() throws -> CGImage {
    guard let context = CGContext(data: nil, width: 480, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      throw OCRWorkerFailure.invalidRequest
    }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 480, height: 120))
    let font = CTFontCreateWithName("Helvetica" as CFString, 28, nil)
    let text = NSAttributedString(string: "Firr OCR 文字识别 4827", attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
    ])
    context.textPosition = CGPoint(x: 20, y: 45)
    CTLineDraw(CTLineCreateWithAttributedString(text), context)
    guard let image = context.makeImage() else { throw OCRWorkerFailure.invalidRequest }
    return image
  }
}
