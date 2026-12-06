import AppKit
import Testing
@testable import Firr

extension NativeApplicationTests {
  @MainActor struct HistoryInsertionTests {
    @Test(arguments: Sorter.By.allCases)
    func insertsAtBothEndsAndBetweenItemsWhilePreservingEqualKeyOrder(_ sortBy: Sorter.By) throws {
      try withHistory(sortBy: sortBy) { history in
        var added: [HistoryItemDecorator] = []
        for (index, rank) in [30, 10, 20, 40, 5, 20].enumerated() {
          added.append(try add("insertion-\(index)", rank: rank, to: history))
        }
        #expect(history.items.toArray() == [added[3], added[0], added[2], added[5], added[1], added[4]])
      }
    }

    @Test func preferenceChangeBeforeReloadRestoresOrderForInsertion() throws {
      try withHistory(sortBy: .firstCopiedAt) { history in
        let first = try add("first", rank: 10, copies: 30, to: history)
        let second = try add("second", rank: 20, copies: 10, to: history)
        #expect(history.items.toArray() == [second, first])
        Preferences[.sortBy] = .numberOfCopies
        let third = try add("third", rank: 30, copies: 20, to: history)
        #expect(history.items.toArray() == [first, third, second])
      }
    }

    private func withHistory(sortBy: Sorter.By, body: (History) throws -> Void) rethrows {
      let saved = (Preferences[.size], Preferences[.sortBy])
      let history = History.shared
      history.clearAll()
      Preferences[.size] = 100
      Preferences[.sortBy] = sortBy
      defer {
        history.clearAll()
        Preferences[.size] = saved.0
        Preferences[.sortBy] = saved.1
      }
      try body(history)
    }

    private func add(_ value: String, rank: Int, copies: Int? = nil, to history: History) throws -> HistoryItemDecorator {
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data(value.utf8))]
      item.title = value
      item.firstCopiedAt = Date(timeIntervalSince1970: Double(rank))
      item.lastCopiedAt = item.firstCopiedAt
      item.numberOfCopies = copies ?? rank
      return try history.add(item)
    }
  }
}
