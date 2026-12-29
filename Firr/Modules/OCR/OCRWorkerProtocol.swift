import Foundation
import CoreGraphics

nonisolated enum OCRLanguagePreferences {
  static func resolved(_ languages: [String], supported: [String]) -> [String] {
    guard languages.isEmpty else { return languages }
    // CJK-first disambiguates short CJK runs in Latin-dominated images while
    // retaining Latin recognition and all five automatic languages.
    return ["zh-Hans", "zh-Hant", "ja-JP", "ko-KR", "en-US"].filter(supported.contains)
  }
}

nonisolated enum OCRWorkerWire {
  static let version = 1
  static let maximumRequestBytes = 32 * 1024
  static let maximumResponseBytes = 16 * 1024 * 1024
  static let frameHeaderBytes = 4

  static func encodeFrame(_ payload: Data) -> Data {
    var length = UInt32(payload.count).bigEndian
    var frame = Data(capacity: frameHeaderBytes + payload.count)
    withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
    frame.append(payload)
    return frame
  }

  static func decodeFrameLength(_ header: Data) -> Int? {
    guard header.count >= frameHeaderBytes else { return nil }
    var value: UInt32 = 0
    for byte in header.prefix(frameHeaderBytes) {
      value = (value << 8) | UInt32(byte)
    }
    return Int(value)
  }
}

nonisolated struct TextBoundingBox: Codable, Sendable {
  let x: Double
  let y: Double
  let width: Double
  let height: Double
}

/// Only geometry crosses back from sensitive recognition; no transcript is retained.
nonisolated struct SensitiveTextRegion: Codable, Sendable {
  let box: TextBoundingBox
  let confidence: Float
}

nonisolated struct OCRWorkerRequest: Codable, Sendable {
  let version: Int
  let imagePath: String
  let languages: [String]
  let parentPID: Int32
  let detectBoxes: Bool
  let visionOnly: Bool?
  let sensitiveText: Bool?
  let lineBreakMode: String?
  init(imagePath: String, languages: [String], parentPID: Int32, detectBoxes: Bool = false, visionOnly: Bool = false, sensitiveText: Bool = false, lineBreakMode: String? = nil) {
    version = OCRWorkerWire.version
    self.imagePath = imagePath; self.languages = languages; self.parentPID = parentPID; self.detectBoxes = detectBoxes; self.visionOnly = visionOnly
    self.sensitiveText = sensitiveText; self.lineBreakMode = lineBreakMode
  }
}

/// Fixed, content-free engine identity. Unknown future values remain readable.
nonisolated struct OCRRecognitionDiagnostics: Codable, Sendable, Equatable {
  enum Engine: String, Codable, Sendable {
    case liveText, vision, barcode, uniform, unknown
    init(from decoder: any Decoder) throws {
      self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
  }
  enum FallbackReason: String, Codable, Sendable {
    case empty, failure, unavailable, unknown
    init(from decoder: any Decoder) throws {
      self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
  }
  let primary: Engine
  let engine: Engine
  var fallbackReason: FallbackReason? = nil
}

nonisolated struct OCRWorkerResponse: Codable, Sendable {
  let version: Int
  let text: String?
  let html: String?
  let boxes: [TextBoundingBox]?
  let failed: Bool
  let timings: [String: Double]?
  let sensitiveRegions: [SensitiveTextRegion]?
  let unlocatedCount: Int?
  let resourceUsage: DiagnosticResourceUsage?
  let failure: DiagnosticFailure?
  let diagnostics: OCRRecognitionDiagnostics?
  init(text: String?, html: String? = nil, boxes: [TextBoundingBox]? = nil, failed: Bool = false, timings: [String: Double]? = nil,
       sensitiveRegions: [SensitiveTextRegion]? = nil, unlocatedCount: Int? = nil,
       resourceUsage: DiagnosticResourceUsage? = nil, failure: DiagnosticFailure? = nil,
       diagnostics: OCRRecognitionDiagnostics? = nil) {
    version = OCRWorkerWire.version; self.text = text; self.html = html; self.boxes = boxes; self.failed = failed; self.timings = timings
    self.sensitiveRegions = sensitiveRegions; self.unlocatedCount = unlocatedCount
    self.resourceUsage = resourceUsage; self.failure = failure; self.diagnostics = diagnostics
  }

  func withDiagnostics(_ value: OCRRecognitionDiagnostics) -> Self {
    Self(text: text, html: html, boxes: boxes, failed: failed, timings: timings, sensitiveRegions: sensitiveRegions,
      unlocatedCount: unlocatedCount, resourceUsage: resourceUsage, failure: failure, diagnostics: value)
  }
}

nonisolated enum OCRWorkerFailure: Error, LocalizedError, Equatable {
  case unavailable, timedOut, exited(Int32), invalidResponse, oversizedResponse, invalidRequest
  var errorDescription: String? { NSLocalizedString("Unable to recognize text. Try again.", comment: "") }
}

/// Analyzes geometric layout and textual properties to determine whether
/// text is a structured list (menus, options, form entries, code) or natural paragraphs.
nonisolated enum OCRLayoutClassifier {
  static func isStructuredLayout(lines rawLines: [(text: String, box: CGRect)]) -> Bool {
    guard rawLines.count >= 2 else { return false }

    let lines = rawLines.sorted { $0.box.midY > $1.box.midY }
    guard lines.count >= 2 else { return false }

    let terminalPunctuations: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";"]
    let terminalCount = lines.filter { line in
      guard let last = line.text.last else { return false }
      return terminalPunctuations.contains(last)
    }.count

    let totalChars = lines.map(\.text.count).reduce(0, +)
    let avgChars = Double(totalChars) / Double(lines.count)
    let maxChars = lines.map(\.text.count).max() ?? 0

    // Rule 1: Short phrases without terminal punctuation (UI options, dropdown items, tags)
    if avgChars <= 15 && maxChars <= 25 && terminalCount == 0 {
      return true
    }

    // Geometry calculations
    let minXs = lines.map(\.box.minX)
    let avgMinX = minXs.reduce(0, +) / CGFloat(minXs.count)
    let maxLeftDiff = minXs.map { abs($0 - avgMinX) }.max() ?? 0

    var steps: [CGFloat] = []
    for i in 0..<(lines.count - 1) {
      steps.append(lines[i].box.midY - lines[i + 1].box.midY)
    }
    let avgStep = steps.reduce(0, +) / CGFloat(steps.count)
    let stepVariance = steps.map { pow($0 - avgStep, 2) }.reduce(0, +) / CGFloat(steps.count)
    let pitchStdDev = sqrt(stepVariance)

    // Rule 2: Strict left alignment, uniform vertical pitch, and low terminal punctuation
    if maxLeftDiff < 0.035 && pitchStdDev < 0.025 && terminalCount <= 1 && avgChars <= 25 {
      return true
    }

    // Rule 3: Local 3-item list cluster (e.g. dropdown menu embedded within a page)
    if lines.count >= 3 {
      for i in 0..<(lines.count - 2) {
        let a = lines[i], b = lines[i + 1], c = lines[i + 2]
        let step1 = a.box.midY - b.box.midY
        let step2 = b.box.midY - c.box.midY
        let xDiff1 = abs(a.box.minX - b.box.minX)
        let xDiff2 = abs(b.box.minX - c.box.minX)
        if step1 > 0, step2 > 0, xDiff1 < 0.025, xDiff2 < 0.025, abs(step1 - step2) < 0.02 {
          let noPunct = [a, b, c].allSatisfy { item in
            guard let last = item.text.last else { return true }
            return !terminalPunctuations.contains(last)
          }
          let shortItems = [a, b, c].allSatisfy { $0.text.count <= 20 }
          if noPunct && shortItems {
            return true
          }
        }
      }
    }

    return false
  }

  /// Restores mistakenly merged line breaks in Live Text when multiple physical lines were combined into one.
  static func restoreBreaks(liveText: String, lines: [(text: String, box: CGRect)]) -> String {
    let lines = lines.compactMap { line -> (text: String, box: CGRect)? in
      let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
      return text.isEmpty ? nil : (text, line.box)
    }
    guard isStructuredLayout(lines: lines) else { return liveText }
    var resultLines: [String] = []
    for line in liveText.components(separatedBy: .newlines) {
      var current = line.trimmingCharacters(in: .whitespaces)
      var matches: [(text: String, box: CGRect)] = []
      while !current.isEmpty {
        guard let match = lines.first(where: { current == $0.text || ($0.text.count >= 2 && current.hasPrefix($0.text)) }) else { break }
        matches.append(match)
        current.removeFirst(match.text.count)
        current = current.trimmingCharacters(in: .whitespaces)
      }
      if current.isEmpty && isStructuredLayout(lines: matches) {
        resultLines.append(contentsOf: matches.map(\.text))
      } else {
        resultLines.append(line)
      }
    }
    return resultLines.joined(separator: "\n")
  }
}
