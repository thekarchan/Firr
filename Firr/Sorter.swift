import AppKit

// swiftlint:disable identifier_name
// swiftlint:disable type_name
class Sorter {
  enum By: String, CaseIterable, Identifiable, CustomStringConvertible, Preferences.Serializable {
    case lastCopiedAt
    case firstCopiedAt
    case numberOfCopies

    var id: Self { self }

    var description: String {
      switch self {
      case .lastCopiedAt:
        return NSLocalizedString("LastCopiedAt", tableName: "StorageSettings", comment: "")
      case .firstCopiedAt:
        return NSLocalizedString("FirstCopiedAt", tableName: "StorageSettings", comment: "")
      case .numberOfCopies:
        return NSLocalizedString("NumberOfCopies", tableName: "StorageSettings", comment: "")
      }
    }
  }

  func sort(_ items: [HistoryItem], by: By = Preferences[.sortBy]) -> [HistoryItem] {
    let sortedUnpinned = items
      .filter { $0.pin == nil }
      .sorted(by: { precedes($0, $1, by: by) })

    let pinnedItems = items.filter { $0.pin != nil }
    let pinOrder = Preferences[.pinOrder].pins

    var pinnedByPin: [String: [HistoryItem]] = [:]
    for item in pinnedItems {
      if let pin = item.pin {
        pinnedByPin[pin, default: []].append(item)
      }
    }

    var seenPins: Set<String> = []
    var orderedPinned: [HistoryItem] = []
    orderedPinned.reserveCapacity(pinnedItems.count)
    for pin in pinOrder where seenPins.insert(pin).inserted {
      if let matching = pinnedByPin[pin] {
        orderedPinned.append(contentsOf: matching)
      }
    }
    orderedPinned += pinnedItems.filter {
      guard let pin = $0.pin else { return false }
      return !seenPins.contains(pin)
    }

    switch Preferences[.pinTo] {
    case .top:
      return orderedPinned + sortedUnpinned
    case .bottom:
      return sortedUnpinned + orderedPinned
    }
  }

  func precedes(_ lhs: HistoryItem, _ rhs: HistoryItem, by: By) -> Bool {
    switch by {
    case .firstCopiedAt:
      return lhs.firstCopiedAt > rhs.firstCopiedAt
    case .numberOfCopies:
      return lhs.numberOfCopies > rhs.numberOfCopies
    default:
      return lhs.lastCopiedAt > rhs.lastCopiedAt
    }
  }

}
// swiftlint:enable identifier_name
// swiftlint:enable type_name
