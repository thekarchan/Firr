import XCTest
@testable import Firr

@MainActor
class SorterTests: XCTestCase {
  let savedPinOrder = Preferences[.pinOrder]
  let savedPinTo = Preferences[.pinTo]
  let sorter = Sorter()

  var item1: HistoryItem!
  var item2: HistoryItem!
  var item3: HistoryItem!

  override func setUp() async throws {
    try await super.setUp()
    item1 = historyItem(value: "foo", firstCopiedAt: -300, lastCopiedAt: -100, numberOfCopies: 3)
    item2 = historyItem(value: "bar", firstCopiedAt: -400, lastCopiedAt: -300, numberOfCopies: 2)
    item3 = historyItem(value: "bar", firstCopiedAt: -200, lastCopiedAt: -200, numberOfCopies: 1)
    Preferences[.pinOrder] = PinOrder()
  }

  override func tearDown() {
    super.tearDown()
    Preferences[.pinOrder] = savedPinOrder
    Preferences[.pinTo] = savedPinTo
  }

  func testSortByLastCopiedAt() {
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .lastCopiedAt), [item1, item3, item2])
  }

  func testSortByFirstCopiedAt() {
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .firstCopiedAt), [item3, item1, item2])
  }

  func testSortByNumberOfCopies() {
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .numberOfCopies), [item1, item2, item3])
  }

  func testSortByPinToTop() {
    Preferences[.pinTo] = .top

    item1.pin = "a"
    item3.pin = "b"
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .lastCopiedAt), [item1, item3, item2])
  }

  func testSortByPinToBottom() {
    Preferences[.pinTo] = .bottom

    item1.pin = "a"
    item3.pin = "b"
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .lastCopiedAt), [item2, item1, item3])
  }

  // Invariant: sort is always a true permutation (never drops duplicate pins or duplicates items from duplicate pinOrder),
  // partitions pinned/unpinned contiguously, orders unpinned monotonically, and is idempotent.
  func testSortPermutationPartitionAndIdempotenceProperties() {
    var seed: UInt64 = 0x5047_E471
    func nextInt(_ upper: Int) -> Int {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return Int((seed >> 33) % UInt64(upper))
    }

    let pool: [String?] = [nil, nil, nil, "a", "b", "c", "a"]
    for trial in 0..<40 {
      let count = 1 + nextInt(12)
      let items = (0..<count).map { i -> HistoryItem in
        let item = historyItem(
          value: "v\(trial)-\(i)",
          firstCopiedAt: -1000 + nextInt(500),
          lastCopiedAt: -1000 + nextInt(500),
          numberOfCopies: 1 + nextInt(10)
        )
        item.pin = pool[nextInt(pool.count)]
        return item
      }
      // Deliberately include duplicate pin entries in pinOrder.
      Preferences[.pinOrder] = PinOrder(pins: ["b", "a", "b", "z"])
      for pinTo in [PinsPosition.top, .bottom] {
        Preferences[.pinTo] = pinTo
        for mode in Sorter.By.allCases {
          let sorted = sorter.sort(items, by: mode)
          // 1. Exact permutation (no drops, no duplicates)
          XCTAssertEqual(sorted.count, items.count)
          XCTAssertEqual(Set(sorted.map(ObjectIdentifier.init)), Set(items.map(ObjectIdentifier.init)))
          // 2. Contiguous pin partition
          let pinnedCount = items.filter { $0.pin != nil }.count
          if pinTo == .top {
            XCTAssertTrue(sorted.prefix(pinnedCount).allSatisfy { $0.pin != nil })
            XCTAssertTrue(sorted.dropFirst(pinnedCount).allSatisfy { $0.pin == nil })
          } else {
            XCTAssertTrue(sorted.suffix(pinnedCount).allSatisfy { $0.pin != nil })
            XCTAssertTrue(sorted.dropLast(pinnedCount).allSatisfy { $0.pin == nil })
          }
          // 3. Monotonic unpinned order
          let unpinned = sorted.filter { $0.pin == nil }
          for (a, b) in zip(unpinned, unpinned.dropFirst()) {
            XCTAssertFalse(sorter.precedes(b, a, by: mode))
          }
          // 4. Idempotence
          XCTAssertEqual(sorter.sort(sorted, by: mode), sorted)
        }
      }
    }
  }

  private func historyItem(
    value: String,
    firstCopiedAt: Int,
    lastCopiedAt: Int,
    numberOfCopies: Int
  ) -> HistoryItem {
    let contents = [HistoryItemContent(type: "", value: value.data(using: .utf8)!)]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.firstCopiedAt = Date(timeIntervalSinceNow: TimeInterval(firstCopiedAt))
    item.lastCopiedAt = Date(timeIntervalSinceNow: TimeInterval(lastCopiedAt))
    item.numberOfCopies = numberOfCopies
    return item
  }
}
