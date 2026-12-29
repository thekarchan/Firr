import Foundation
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

nonisolated enum TranslationService {
  /// Deduplicate within this operation only; retain no recognized text cache.
  /// Preserves TSV cell boundaries (`\t`, empty cells, and quoted multi-line cells) when translating tables.
  struct LineBatch {
    struct Input: Equatable {
      let identifier: String
      let text: String
    }
    let lines: [String]
    let inputs: [Input]
    private let isTabular: Bool
    private let tsvRows: [[String]]
    private let lineDestinations: [String: [Int]]
    private let cellDestinations: [String: [(row: Int, col: Int)]]

    init(text: String) {
      if text.contains("\t") {
        isTabular = true
        lines = []
        lineDestinations = [:]
        let parsed = OCRTableLayout.parseTSV(text)
        tsvRows = parsed
        var identifiers: [String: String] = [:]
        var inputs: [Input] = []
        var destinations: [String: [(row: Int, col: Int)]] = [:]
        for (r, row) in parsed.enumerated() {
          for (c, cell) in row.enumerated() {
            let stripped = cell.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stripped.isEmpty else { continue }
            let identifier: String
            if let existing = identifiers[stripped] {
              identifier = existing
            } else {
              identifier = "\(r):\(c)"
              identifiers[stripped] = identifier
              inputs.append(Input(identifier: identifier, text: stripped))
            }
            destinations[identifier, default: []].append((r, c))
          }
        }
        self.inputs = inputs
        self.cellDestinations = destinations
      } else {
        isTabular = false
        tsvRows = []
        cellDestinations = [:]
        lines = text.components(separatedBy: "\n")
        var identifiers: [String: String] = [:]
        var inputs: [Input] = []
        var destinations: [String: [Int]] = [:]
        for (index, line) in lines.enumerated() {
          let stripped = line.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !stripped.isEmpty else { continue }
          let identifier: String
          if let existing = identifiers[stripped] { identifier = existing }
          else {
            identifier = String(index)
            identifiers[stripped] = identifier
            inputs.append(Input(identifier: identifier, text: stripped))
          }
          destinations[identifier, default: []].append(index)
        }
        self.inputs = inputs
        self.lineDestinations = destinations
      }
    }

    func assembled(_ translations: [String: String]) throws -> String {
      guard translations.count == inputs.count else { throw Failure.translationFailed }
      if isTabular {
        var result = tsvRows
        for input in inputs {
          guard let text = translations[input.identifier] else { throw Failure.translationFailed }
          for (r, c) in cellDestinations[input.identifier] ?? [] {
            result[r][c] = text
          }
        }
        return OCRTableLayout.formatTSV(result)
      }
      var result = lines
      for input in inputs {
        guard let text = translations[input.identifier] else { throw Failure.translationFailed }
        for index in lineDestinations[input.identifier] ?? [] { result[index] = text }
      }
      return result.joined(separator: "\n")
    }
  }

  struct LanguagePair: Equatable, Sendable {
    let source: String
    let target: String
  }

  enum Failure: LocalizedError, Equatable {
    case unavailable
    case languagesNotInstalled
    case translationFailed

    var errorDescription: String? {
      if self == .languagesNotInstalled {
        return NSLocalizedString("Install the required system translation languages, then try again.", comment: "")
      }
      return NSLocalizedString("Unable to translate text. Check system language settings and try again.", comment: "")
    }
  }

  enum ModelAvailability: Sendable { case installed, missing, unavailable }

  @concurrent static func modelAvailability(for pair: LanguagePair) async -> ModelAvailability {
    #if canImport(Translation)
    if #available(macOS 26.0, *) {
      let status = await LanguageAvailability().status(from: Locale.Language(identifier: pair.source),
        to: Locale.Language(identifier: pair.target))
      switch status {
      case .installed: return .installed
      case .supported: return .missing
      case .unsupported: return .unavailable
      @unknown default: return .unavailable
      }
    }
    #endif
    return .unavailable
  }

  static let supportedTargets = ["auto", "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]

  static func detectSourceLanguage(for text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "en-US" }

    var hasKana = false
    var hasHangul = false
    var hanCount = 0
    var latinCount = 0

    for scalar in trimmed.unicodeScalars {
      switch scalar.value {
      case 0x3040...0x309F, 0x30A0...0x30FF, 0xFF66...0xFF9F:
        hasKana = true
      case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
        hasHangul = true
      case 0x4E00...0x9FFF, 0x3400...0x4DBF:
        hanCount += 1
      case 0x0041...0x005A, 0x0061...0x007A:
        latinCount += 1
      default:
        break
      }
    }

    if hasKana { return "ja-JP" }
    if hasHangul { return "ko-KR" }

    let recognizer = NLLanguageRecognizer()
    recognizer.processString(trimmed)
    if let dominant = recognizer.dominantLanguage {
      switch dominant {
      case .simplifiedChinese: return "zh-Hans"
      case .traditionalChinese: return "zh-Hant"
      case .japanese: return "ja-JP"
      case .korean: return "ko-KR"
      case .english:
        if hanCount > latinCount { return "zh-Hans" }
        return "en-US"
      default:
        if hanCount > 0 && latinCount == 0 { return "zh-Hans" }
        return dominant.rawValue
      }
    }

    if hanCount > 0 { return "zh-Hans" }
    return "en-US"
  }

  static func resolveLanguages(
    for text: String,
    preferredTarget: String = "auto",
    systemPreferredLanguage: String? = Locale.preferredLanguages.first
  ) -> LanguagePair {
    let source = detectSourceLanguage(for: text)
    let prefersTraditional = systemPreferredLanguage?.contains("Hant") == true
      || systemPreferredLanguage?.contains("TW") == true
      || systemPreferredLanguage?.contains("HK") == true
    let defaultChinese = prefersTraditional ? "zh-Hant" : "zh-Hans"

    if preferredTarget == "auto" || preferredTarget.isEmpty {
      if source.hasPrefix("zh") {
        return LanguagePair(source: source, target: "en-US")
      }
      return LanguagePair(source: source, target: defaultChinese)
    }

    return LanguagePair(source: source, target: preferredTarget)
  }

  @concurrent static func translate(text: String, preferredTarget: String = "auto",
    availability: @Sendable (LanguagePair) async -> ModelAvailability = modelAvailability) async throws -> String {
    try Task.checkCancellation()
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let pair = resolveLanguages(for: text, preferredTarget: preferredTarget)
    if pair.source == pair.target { return text }

    let scriptTransform: StringTransform?
    switch (pair.source, pair.target) {
    case ("zh-Hans", "zh-Hant"): scriptTransform = StringTransform("Hans-Hant")
    case ("zh-Hant", "zh-Hans"): scriptTransform = StringTransform("Hant-Hans")
    default: scriptTransform = nil
    }
    if let scriptTransform {
      guard let converted = text.applyingTransform(scriptTransform, reverse: false) else { throw Failure.translationFailed }
      return converted
    }

    let installed = await availability(pair)
    try Task.checkCancellation()
    switch installed {
    case .installed: break
    case .missing: throw Failure.languagesNotInstalled
    case .unavailable: throw Failure.unavailable
    }

    #if canImport(Translation)
    if #available(macOS 26.0, *) {
      let sourceLanguage = Locale.Language(identifier: pair.source)
      let targetLanguage = Locale.Language(identifier: pair.target)
      let session = TranslationSession(installedSource: sourceLanguage, target: targetLanguage)
      let batch = LineBatch(text: text)
      let requests = batch.inputs.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.identifier) }
      guard !requests.isEmpty else { return "" }
      do {
        let responses = try await session.translations(from: requests)
        try Task.checkCancellation()
        var translated: [String: String] = [:]
        for response in responses {
          guard let identifier = response.clientIdentifier, translated[identifier] == nil else { throw Failure.translationFailed }
          translated[identifier] = response.targetText
        }
        return try batch.assembled(translated)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        throw Failure.translationFailed
      }
    }
    #endif
    throw Failure.unavailable
  }
}
