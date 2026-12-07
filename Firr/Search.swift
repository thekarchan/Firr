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

  func search(string: String, within: [Searchable]) -> [SearchResult] {
    guard !string.isEmpty else {
      return within.map { SearchResult(object: $0) }
    }

    let mode = Preferences[.searchMode]
    let titleResults: [SearchResult]
    switch mode {
    case .mixed:
      titleResults = mixedSearch(string: string, within: within)
    case .regexp:
      titleResults = simpleSearch(string: string, within: within, options: .regularExpression)
    case .fuzzy:
      titleResults = fuzzySearch(string: string, within: within)
    default:
      titleResults = simpleSearch(string: string, within: within, options: .caseInsensitive)
    }
    let found = Set(titleResults.map { $0.object.id })
    let ocrRegex = mode == .regexp ? try? NSRegularExpression(pattern: string) : nil
    let ocrWords = mode == .regexp ? [] : OCRIndex.queryWords(string)
    let ocrResults = within.filter { item in
      guard !found.contains(item.id), !item.item.ocrSearchIndex.isEmpty else { return false }
      if mode == .regexp {
        guard let ocrRegex else { return false }
        let text = item.item.ocrText
        return ocrRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
      }
      return OCRIndex.matches(words: ocrWords, index: item.item.ocrSearchIndex)
    }.map { SearchResult(score: 1, object: $0) }
    // OCR indices never supply ranges into the unrelated display title.
    return titleResults + ocrResults
  }

  private func fuzzySearch(string: String, within: [Searchable]) -> [SearchResult] {
    let pattern = fuse.createPattern(from: string)
    let searchResults: [SearchResult] = within.compactMap { item in
      fuzzySearch(for: pattern, in: item.title, of: item)
    }
    let sortedResults = searchResults.sorted(by: { ($0.score ?? 0) < ($1.score ?? 0) })
    return sortedResults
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

  private func simpleSearch(
    string: String,
    within: [Searchable],
    options: NSString.CompareOptions
  ) -> [SearchResult] {
    if options == .regularExpression {
      guard let regex = try? NSRegularExpression(pattern: string) else { return [] }
      return within.compactMap { item in
        let title = item.title
        guard let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let range = Range(match.range, in: title) else { return nil }
        return SearchResult(object: item, ranges: [range])
      }
    }
    return within.compactMap { item in
      guard let range = item.title.range(of: string, options: options) else { return nil }
      return SearchResult(object: item, ranges: [range])
    }
  }

  private func mixedSearch(string: String, within: [Searchable]) -> [SearchResult] {
    var results = simpleSearch(string: string, within: within, options: .caseInsensitive)
    guard results.isEmpty else {
      return results
    }

    results = simpleSearch(string: string, within: within, options: .regularExpression)
    guard results.isEmpty else {
      return results
    }

    return fuzzySearch(string: string, within: within)
  }
}
