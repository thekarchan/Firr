import XCTest
import Testing
@testable import Firr

@MainActor
class SearchTests: XCTestCase {
  let savedSearchMode = Preferences[.searchMode]
  var items: [Search.Searchable]!

  override func tearDown() {
    super.tearDown()
    Preferences[.searchMode] = savedSearchMode
  }

  func testSimpleSearch() { // swiftlint:disable:this function_body_length
    Preferences[.searchMode] = Search.Mode.exact
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    XCTAssertEqual(search(""), [
      Search.SearchResult(score: nil, object: items[0], ranges: []),
      Search.SearchResult(score: nil, object: items[1], ranges: []),
      Search.SearchResult(score: nil, object: items[2], ranges: [])
    ])
    XCTAssertEqual(search("z"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 10, to: 10, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 8, to: 8, in: items[1])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 8, to: 8, in: items[2])]
      )
    ])
    XCTAssertEqual(search("foo"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 0, to: 2, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 0, to: 2, in: items[1])]
      )
    ])
    XCTAssertEqual(search("za"), [
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 8, to: 9, in: items[1])]
      )
    ])
    XCTAssertEqual(search("yyy"), [
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 4, to: 6, in: items[2])]
      )
    ])
    XCTAssertEqual(search("fbb"), [])
    XCTAssertEqual(search("m"), [])
  }

  func testFuzzySearch() { // swiftlint:disable:this function_body_length
    Preferences[.searchMode] = Search.Mode.fuzzy
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    XCTAssertEqual(search(""), [
      Search.SearchResult(score: nil, object: items[0], ranges: []),
      Search.SearchResult(score: nil, object: items[1], ranges: []),
      Search.SearchResult(score: nil, object: items[2], ranges: [])
    ])
    XCTAssertEqual(search("z"), [
      Search.SearchResult(
        score: 0.08,
        object: items[1],
        ranges: [range(from: 8, to: 8, in: items[1]), range(from: 10, to: 10, in: items[1])]
      ),
      Search.SearchResult(
        score: 0.08,
        object: items[2],
        ranges: [range(from: 8, to: 10, in: items[2])]
      ),
      Search.SearchResult(
        score: 0.1,
        object: items[0],
        ranges: [range(from: 10, to: 10, in: items[0])]
      )
    ])
    XCTAssertEqual(search("foo"), [
      Search.SearchResult(
        score: 0.0,
        object: items[0],
        ranges: [range(from: 0, to: 2, in: items[0])]
      ),
      Search.SearchResult(
        score: 0.0,
        object: items[1],
        ranges: [range(from: 0, to: 2, in: items[1])]
      )
    ])
    XCTAssertEqual(search("za"), [
      Search.SearchResult(
        score: 0.08,
        object: items[1],
        ranges: [range(from: 5, to: 5, in: items[1]), range(from: 8, to: 9, in: items[1])]
      ),
      Search.SearchResult(
        score: 0.54,
        object: items[0],
        ranges: [range(from: 5, to: 5, in: items[0]), range(from: 9, to: 10, in: items[0])]
      ),
      Search.SearchResult(
        score: 0.58,
        object: items[2],
        ranges: [range(from: 8, to: 10, in: items[2])]
      )
    ])
    XCTAssertEqual(search("yyy"), [
      Search.SearchResult(
        score: 0.04,
        object: items[2],
        ranges: [range(from: 4, to: 6, in: items[2])]
      )
    ])
    XCTAssertEqual(search("fbb"), [
      Search.SearchResult(
        score: 0.6666666666666666,
        object: items[0],
        ranges: [
          range(from: 0, to: 0, in: items[0]),
          range(from: 4, to: 4, in: items[0]),
          range(from: 8, to: 8, in: items[0])
        ]
      ),
      Search.SearchResult(
        score: 0.6666666666666666,
        object: items[1],
        ranges: [range(from: 0, to: 0, in: items[1]), range(from: 4, to: 4, in: items[1])])
    ])
    XCTAssertEqual(search("m"), [])
  }

  func testRegexpSearch() { // swiftlint:disable:this function_body_length
    Preferences[.searchMode] = Search.Mode.regexp
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    XCTAssertEqual(search(""), [
      Search.SearchResult(score: nil, object: items[0], ranges: []),
      Search.SearchResult(score: nil, object: items[1], ranges: []),
      Search.SearchResult(score: nil, object: items[2], ranges: [])
    ])
    XCTAssertEqual(search("z+"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 10, to: 10, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 8, to: 8, in: items[1])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 8, to: 10, in: items[2])]
      )
    ])
    XCTAssertEqual(search("z*"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 0, to: -1, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 0, to: -1, in: items[1])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 0, to: -1, in: items[2])]
      )
    ])
    XCTAssertEqual(search("^foo"), [
      Search.SearchResult(
        score: nil,
        object: items[0], ranges: [range(from: 0, to: 2, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1], ranges: [range(from: 0, to: 2, in: items[1])]
      )
    ])
    XCTAssertEqual(search(" za"), [
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 7, to: 9, in: items[1])]
      )
    ])
    XCTAssertEqual(search("[y]+"), [
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 4, to: 6, in: items[2])]
      )
    ])
    XCTAssertEqual(search("fbb"), [])
    XCTAssertEqual(search("m"), [])
  }

  private func search(_ string: String) -> [Search.SearchResult] {
    return Search().search(string: string, within: items)
  }

  // e8018847 and 28fd68c1: title equality cannot collapse items or override score order.
  func testDuplicateTitlesRetainIdentityAndScoreOrder() throws {
    Preferences[.searchMode] = .fuzzy
    for token in ["needle", "résumé", "漢字", "a🧑🏽‍💻z"] {
      let titles = ["---\(token)", token, "-\(token)", token, "--\(token)"]
      items = titles.map { HistoryItemDecorator(historyItemWithTitle($0)) }
      let results = search(token)
      XCTAssertEqual(results.map(\.object), [items[1], items[3], items[2], items[4], items[0]])
      for result in results {
        let range = try XCTUnwrap(result.ranges.first)
        XCTAssertEqual(String(result.object.title[range]), token)
      }
    }
  }

  // swiftlint:disable:next identifier_name
  private func range(from: Int, to: Int, in item: HistoryItemDecorator) -> Range<String.Index> {
    let startIndex = item.title.startIndex
    let lowerBound = item.title.index(startIndex, offsetBy: from)
    let upperBound = item.title.index(startIndex, offsetBy: to + 1)

    return lowerBound..<upperBound
  }

  private func historyItemWithTitle(_ value: String?) -> HistoryItem {
    let contents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: value?.data(using: .utf8)
      )
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.title = item.generateTitle()

    return item
  }
}

nonisolated struct LongFuzzySearchProperties {
  // c9b5032c: long Unicode queries bypass the machine-word Bitap mask.
  @Test(arguments: [64, 65, 99, 100, 101, 191], [0.0, 0.2, 0.7, 1.0])
  func matchesUnprunedEditDistance(length: Int, threshold: Double) throws {
    let alphabet = Array("Abé漢🧑🏽‍💻Σ")
    let query = String((0..<length).map { alphabet[($0 * 11 + $0 / 7) % alphabet.count] })
    let matcher = NativeFuzzyMatcher(threshold: threshold)
    let pattern = try #require(matcher.createPattern(from: query))
    let nearMatch = String(query.prefix(length / 2)) + "XYZ" + String(query.dropFirst(length / 2 + 1))
    let texts = [query, "🌍" + query, query + "末", nearMatch, nearMatch.decomposedStringWithCanonicalMapping,
                 String(query.prefix(length / 4)),
                 String(query.dropFirst(5)) + String(query.prefix(5)), String(repeating: "א", count: length),
                 String(repeating: "漢", count: length)]
    for title in texts {
      let text = Array(title.lowercased())
      let expectedScore = referenceScore(pattern.characters, text: text)
      let actual = matcher.search(pattern, in: title)
      if expectedScore > threshold {
        #expect(actual == nil)
      } else {
        let result = try #require(actual)
        #expect(result.score == expectedScore)
        let expectedIndices = text.indices.filter { pattern.characters.contains(text[$0]) }
        #expect(result.ranges.flatMap { Array($0) } == expectedIndices)
      }
    }
  }

  private func referenceScore(_ query: [Character], text: [Character]) -> Double {
    let length = Double(query.count)
    var previous = (0...text.count).map { Double($0) / 100 * length }
    for (index, character) in query.enumerated() {
      var row = [Double(index + 1)]
      for (column, other) in text.enumerated() {
        row.append(min(previous[column + 1] + 1, row[column] + 1,
                       previous[column] + (character == other ? 0 : 1)))
      }
      previous = row
    }
    return previous.dropFirst().min()! / length
  }

  @Test func fuzzyMatcherPropertiesHoldAcrossSeededInputs() throws {
    var seed: UInt64 = 0xD00D_F00D_CAFE_BABE
    func nextInt(_ upper: Int) -> Int {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return Int((seed >> 33) % UInt64(upper))
    }
    let asciiPool = Array("abcdeABCDE012-_ /")
    let unicodePool = Array("aBé漢🧑🏽‍💻ΣΩ_ ")

    for trial in 0..<250 {
      let useUnicode = trial % 5 == 0
      let pool = useUnicode ? unicodePool : asciiPool
      let qLen = trial % 10 == 0 ? 64 + nextInt(20) : 1 + nextInt(20)
      let tLen = 1 + nextInt(120)
      let query = String((0..<qLen).map { _ in pool[nextInt(pool.count)] })
      let text = String((0..<tLen).map { _ in pool[nextInt(pool.count)] })
      let threshold = [0.0, 0.3, 0.7][trial % 3]
      let matcher = NativeFuzzyMatcher(threshold: threshold)
      let pattern = try #require(matcher.createPattern(from: query))

      // Exact self-match always has score 0 and covers entire string.
      let selfMatch = try #require(matcher.search(pattern, in: query))
      #expect(selfMatch.score == 0)
      #expect(selfMatch.ranges == [0...(query.count - 1)])

      // Case-insensitivity on ASCII inputs.
      let result = matcher.search(pattern, in: text)
      if !useUnicode {
        let upperPat = try #require(matcher.createPattern(from: query.uppercased()))
        let swapped = matcher.search(upperPat, in: text.lowercased())
        #expect(result?.score == swapped?.score)
        #expect(result?.ranges == swapped?.ranges)
      }

      if let result {
        #expect(result.score >= 0 && result.score <= threshold + 1e-12)
        // Ranges must be strictly sorted, non-empty, non-adjacent, and in bounds.
        var prevUpper = -2
        for r in result.ranges {
          #expect(r.lowerBound >= 0 && r.upperBound < text.count)
          #expect(r.lowerBound > prevUpper + 1)
          prevUpper = r.upperBound
        }
      }

      // Long ASCII queries (> 63 chars) must match unpruned DP reference score.
      if !useUnicode && qLen > 63 {
        let expected = referenceScore(pattern.characters, text: Array(text.lowercased()))
        if expected > threshold {
          #expect(result == nil)
        } else {
          let actual = try #require(result)
          #expect(abs(actual.score - expected) < 1e-12)
        }
      }
    }
  }

  @Test func ocrIndexNormalizationIsIdempotentAndMatchesPreparedWords() {
    let samples = [
      "  Café   RÉSUMÉ  \n\t ＦＩＲＲ １２３ ",
      "Hello\r\nWorld   2026",
      "截图 注释 工具  ABC",
      "naïve façade über",
      "   \t\n  "
    ]
    for sample in samples {
      let norm = OCRIndex.normalize(sample)
      #expect(OCRIndex.normalize(norm) == norm)
      for query in ["cafe", "resume", "firr 123", "hello world", "截图", "naive", "   ", "nonexistent"] {
        #expect(OCRIndex.matches(query, index: norm) == OCRIndex.matches(words: OCRIndex.queryWords(query), index: norm))
      }
    }
  }
}
