import AppKit
import Testing
@testable import Firr

extension NativeApplicationTests {
  @MainActor struct HistoryInsertionTests {
    // 5e1edea5: binary insertion must agree with a stable sort after every arrival.
    @Test(arguments: Sorter.By.allCases, [1, 3, 5, 7])
    func incrementalInsertionMatchesStableOrdering(_ sortBy: Sorter.By, stride: Int) throws {
      try withHistory(sortBy: sortBy) { history in
        let ranks = (0..<11).map { ($0 * stride % 11) % 4 }
        var added: [HistoryItemDecorator] = []
        for (index, rank) in ranks.enumerated() {
          added.append(try add("insertion-\(index)", rank: rank, to: history))
          let expected = added.indices.sorted {
            ranks[$0] == ranks[$1] ? $0 < $1 : ranks[$0] > ranks[$1]
          }.map { added[$0] }
          #expect(history.items.toArray() == expected)
        }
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
