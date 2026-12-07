import XCTest
@testable import Firr

@MainActor
class CollectionSurroundingTests: XCTestCase {
  let items = ["pin1", "pin2", "recent1", "recent2", "recent3"]

  func testNearest() {
    XCTAssertEqual(items.nearest(to: "recent1") { $0 != "recent1" }, "recent2")
    XCTAssertEqual(items.nearest(to: "recent2") { $0 != "recent2" }, "recent3")
    XCTAssertEqual(items.nearest(to: "recent3") { $0 != "recent3" }, "recent2")
    XCTAssertNil(items.nearest(to: "recent1") { _ in false })
    XCTAssertNil(items.nearest(to: "missing") { _ in true })
  }

  func testNearestWithMultipleLeadingMatchesExcluded() {
    let excluded: Set<String> = ["a", "b", "recent1"]
    let items = ["a", "b", "recent1", "recent2", "recent3"]
    XCTAssertEqual(items.nearest(to: "recent1") { !excluded.contains($0) }, "recent2")
  }

  func testItemBeforeWorksOnNonIntIndexedCollectionsAtStartIndex() {
    let text = "abcdef"
    XCTAssertNil(text.item(before: "a") { _ in true })
    XCTAssertEqual(text.item(before: "d") { $0 == "b" || $0 == "c" }, "c")
    let sub = text.dropFirst(2) // "cdef" with non-zero startIndex
    XCTAssertNil(sub.item(before: "c") { _ in true })
    XCTAssertEqual(sub.item(before: "f") { $0 == "d" }, "d")
  }

  func testConcatenatedCollectionEqualityDependsOnlyOnSequenceElements() {
    let full = [1, 2, 3, 4, 5]
    for i in 0...full.count {
      for j in 0...full.count {
        let lhs = ConcatenatedCollection(Array(full[0..<i]), Array(full[i..<full.count]))
        let rhs = ConcatenatedCollection(Array(full[0..<j]), Array(full[j..<full.count]))
        XCTAssertEqual(lhs, rhs)
        XCTAssertEqual(lhs.toArray(), full)
      }
    }
  }

  func testMoveElementsPreservesMultisetForArbitraryIndexSetsAndDestinations() {
    var seed: UInt64 = 0xA44A_700E
    func nextInt(_ upper: Int) -> Int {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return Int((seed >> 33) % UInt64(upper))
    }
    for _ in 0..<200 {
      let n = nextInt(15)
      let original = (0..<n).map { $0 }
      var array = original
      var indexSet = IndexSet()
      for _ in 0..<nextInt(8) {
        indexSet.insert(nextInt(n + 5)) // deliberately includes out-of-bounds indices
      }
      let destination = nextInt(n + 8) - 3 // deliberately includes negative and > count
      array.moveElements(from: indexSet, to: destination)
      XCTAssertEqual(array.sorted(), original)
    }
  }
}
