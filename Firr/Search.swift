import AppKit

class Search {
  enum Mode: String, CaseIterable, Identifiable, CustomStringConvertible, Preferences.Serializable {
    case exact
    case fuzzy
    case regexp
    case mixed

    var id: Self { self }

    var description: String {
      switch self {
      case .exact:
        return NSLocalizedString("Exact", tableName: "GeneralSettings", comment: "")
      case .fuzzy:
        return NSLocalizedString("Fuzzy", tableName: "GeneralSettings", comment: "")
      case .regexp:
        return NSLocalizedString("Regex", tableName: "GeneralSettings", comment: "")
      case .mixed:
        return NSLocalizedString("Mixed", tableName: "GeneralSettings", comment: "")
      }
    }
  }

  struct SearchResult: Equatable {
    var score: Double?
    var object: Searchable
    var ranges: [Range<String.Index>] = []
  }

  typealias Searchable = HistoryItemDecorator

  private let fuse = NativeFuzzyMatcher(threshold: 0.7) // threshold found by trial-and-error
  private let fuzzySearchLimit = 5_000

  struct PreparedQuery {
    let string: String
    let mode: Mode
    let fuzzyPattern: NativeFuzzyMatcher.Pattern?
    let regex: NSRegularExpression?
    let ocrWords: [Substring]
  }

  func prepare(string: String) -> PreparedQuery {
    let mode = Preferences[.searchMode]
    let needsRegex = mode == .regexp || mode == .mixed
    let needsFuzzy = mode == .fuzzy || mode == .mixed
    return PreparedQuery(
      string: string,
      mode: mode,
      fuzzyPattern: needsFuzzy ? fuse.createPattern(from: string) : nil,
      regex: needsRegex ? (try? NSRegularExpression(pattern: string)) : nil,
      ocrWords: mode == .regexp ? [] : OCRIndex.queryWords(string)
    )
  }

  func search(string: String, within: [Searchable]) -> [SearchResult] {
    guard !string.isEmpty else {
      return within.map { SearchResult(object: $0) }
    }
    return search(prepared: prepare(string: string), within: within)
  }

  func search(prepared: PreparedQuery, within: [Searchable]) -> [SearchResult] {
    guard !prepared.string.isEmpty else {
      return within.map { SearchResult(object: $0) }
    }

    let titleResults: [SearchResult]
    switch prepared.mode {
    case .mixed:
      titleResults = mixedSearch(prepared: prepared, within: within)
    case .regexp:
      titleResults = regexSearch(prepared.regex, within: within)
    case .fuzzy:
      titleResults = fuzzySearch(pattern: prepared.fuzzyPattern, within: within)
    default:
      titleResults = simpleSearch(string: prepared.string, within: within, options: .caseInsensitive)
    }
    let found = Set(titleResults.map { $0.object.id })
    let ocrResults = within.filter { item in
      guard !found.contains(item.id), !item.item.ocrSearchIndex.isEmpty else { return false }
      if prepared.mode == .regexp {
        guard let ocrRegex = prepared.regex else { return false }
        let text = item.item.ocrText
        return ocrRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
      }
      return OCRIndex.matches(words: prepared.ocrWords, index: item.item.ocrSearchIndex)
    }.map { SearchResult(score: 1, object: $0) }
    // OCR indices never supply ranges into the unrelated display title.
    return titleResults + ocrResults
  }

  private func fuzzySearch(pattern: NativeFuzzyMatcher.Pattern?, within: [Searchable]) -> [SearchResult] {
    let searchResults: [SearchResult] = within.compactMap { item in
      fuzzySearch(for: pattern, in: item.title, of: item)
    }
    return searchResults.sorted(by: { ($0.score ?? 0) < ($1.score ?? 0) })
  }

  private func fuzzySearch(
    for pattern: NativeFuzzyMatcher.Pattern?,
    in searchString: String,
    of item: Searchable
  ) -> SearchResult? {
    var searchString = searchString
    if searchString.utf8.count > fuzzySearchLimit, searchString.count > fuzzySearchLimit {
      // shortcut to avoid slow search
      let stopIndex = searchString.index(searchString.startIndex, offsetBy: fuzzySearchLimit)
      searchString = "\(searchString[...stopIndex])"
    }

    guard let fuzzyResult = fuse.search(pattern, in: searchString) else {
      return nil
    }
    // Single O(N) walk for sorted ranges instead of O(K * N) repeated index(_:offsetBy:),
    // clamped to endIndex so Unicode case-folding length changes can never trap.
    var converted: [Range<String.Index>] = []
    converted.reserveCapacity(fuzzyResult.ranges.count)
    var currentIndex = searchString.startIndex
    var currentOffset = 0
    for range in fuzzyResult.ranges {
      let lowerOffset = range.lowerBound
      let upperOffset = range.upperBound + 1
      guard lowerOffset >= currentOffset else { continue }
      guard let lower = searchString.index(currentIndex, offsetBy: lowerOffset - currentOffset, limitedBy: searchString.endIndex),
            lower < searchString.endIndex else { break }
      let upper = searchString.index(lower, offsetBy: upperOffset - lowerOffset, limitedBy: searchString.endIndex) ?? searchString.endIndex
      converted.append(lower..<upper)
      currentIndex = upper
      currentOffset = upperOffset
    }
    return SearchResult(
      score: fuzzyResult.score,
      object: item,
      ranges: converted
    )
  }

  private func regexSearch(
    _ regex: NSRegularExpression?,
    within: [Searchable]
  ) -> [SearchResult] {
    guard let regex else { return [] }
    return within.compactMap { item in
      let title = item.title
      guard let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
            let range = Range(match.range, in: title) else { return nil }
      return SearchResult(object: item, ranges: [range])
    }
  }

  private func simpleSearch(
    string: String,
    within: [Searchable],
    options: NSString.CompareOptions
  ) -> [SearchResult] {
    return within.compactMap { item in
      guard let range = item.title.range(of: string, options: options) else { return nil }
      return SearchResult(object: item, ranges: [range])
    }
  }

  private func mixedSearch(prepared: PreparedQuery, within: [Searchable]) -> [SearchResult] {
    var results = simpleSearch(string: prepared.string, within: within, options: .caseInsensitive)
    guard results.isEmpty else {
      return results
    }

    results = regexSearch(prepared.regex, within: within)
    guard results.isEmpty else {
      return results
    }

    return fuzzySearch(pattern: prepared.fuzzyPattern, within: within)
  }
}
