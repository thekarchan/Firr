import XCTest
@testable import Firr

@MainActor
final class ShortenedTests: XCTestCase {
  func testShortenedReturnsAtMostMaxLength() {
    XCTAssertEqual("abcdef".shortened(to: 3), "abc")
  }

  func testShortenedNoOpWhenWithinLimit() {
    XCTAssertEqual("abc".shortened(to: 3), "abc")
    XCTAssertEqual("".shortened(to: 3), "")
  }

  func testShortenedLargeCapIsNoOp() {
    XCTAssertEqual("abcdefghij".shortened(to: 1_000), "abcdefghij")
  }

  func testShortenedResultNeverExceedsMaxLength() {
    let input = "abcdef"
    for length in -5...8 {
      let result = input.shortened(to: length)
      let expectedLength = min(max(0, length), input.count)
      XCTAssertEqual(result.count, expectedLength, "shortened(to: \(length)) must be \(expectedLength) chars")
      XCTAssertTrue(input.hasPrefix(result))
    }
  }

  func testUTF8ShortenedNeverSplitsScalarAcrossUnicodeAndLineBreaks() {
    let pieces = ["a", "é", "漢", "🧑🏽‍💻", "\n", "\r\n", "\r", "\u{0085}", "\u{2028}", "\u{2029}"]
    var seed: UInt64 = 0x5407_E1ED
    func nextInt(_ upper: Int) -> Int {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return Int((seed >> 33) % UInt64(upper))
    }
    for _ in 0..<150 {
      let str = (0..<(1 + nextInt(40))).map { _ in pieces[nextInt(pieces.count)] }.joined()
      let limit = nextInt(25) - 2 // includes negative & zero limits
      let sub = str.utf8.shortened(maxParagraphBytes: limit)
      // Must be valid UTF-8 (no split continuation bytes -> valid Substring conversion)
      let decoded = String(sub)
      XCTAssertNotNil(decoded)
      XCTAssertEqual(Array(decoded!.utf8), Array(sub))
      XCTAssertTrue(str.utf8.starts(with: sub))
    }
  }
}
