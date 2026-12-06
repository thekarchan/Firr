import Foundation

nonisolated enum AnnotationToolbarAction: String, CaseIterable, Hashable, Sendable {
  case save, saveToPhotos, copy
  var title: String {
    switch self {
    case .save: "Save"
    case .saveToPhotos: "Save to Photos"
    case .copy: "Copy"
    }
  }
  var symbol: String {
    switch self {
    case .save: "arrow.down.circle"
    case .saveToPhotos: "photo.badge.arrow.down"
    case .copy: "doc.on.doc"
    }
  }
}

nonisolated extension AnnotationToolbarItem {
  var configurationID: String {
    switch self {
    case .action(let action): "action.\(action.rawValue)"
    case .tool(let tool): "tool.\(tool.rawValue)"
    case .shape: "shape"
    case .privacy(let kind): "privacy.\(kind.rawValue)"
    }
  }
  var title: String {
    switch self {
    case .action(let action): action.title
    case .tool(let tool): tool.title
    case .shape: "Shapes"
    case .privacy(let kind): kind.title
    }
  }
  var symbol: String {
    switch self {
    case .action(let action): action.symbol
    case .tool(let tool): tool.symbol
    case .shape: "square.on.circle"
    case .privacy(let kind): kind.symbol
    }
  }
}

nonisolated struct AnnotationToolbarEntry: Equatable, Identifiable, Sendable {
  let id: String
  let item: AnnotationToolbarItem?
  var isSeparator: Bool { item == nil }
  static let leadingSeparator = Self(id: "separator.leading", item: nil)
  static let trailingSeparator = Self(id: "separator.trailing", item: nil)
  static let all: [Self] = AnnotationToolbarAction.allCases.map {
    let item = AnnotationToolbarItem.action($0)
    return Self(id: item.configurationID, item: item)
  } + [.leadingSeparator]
    + AnnotationToolbarLayout.orderedItems.filter {
      if case .action = $0 { return false }; return true
    }.map { Self(id: $0.configurationID, item: $0) } + [.trailingSeparator]
}

/// Stores command identities, never localized names or transient width overflow.
nonisolated struct AnnotationToolbarConfiguration: Codable, Equatable, Sendable, PreferenceValue {
  var order: [String] = AnnotationToolbarEntry.all.map(\.id)
  var hidden: Set<String> = []
  static let `default` = Self()

  var normalized: Self {
    let known = AnnotationToolbarEntry.all.map(\.id), valid = Set(known)
    var seen: Set<String> = []
    var ordered = order.filter { valid.contains($0) && seen.insert($0).inserted }
    let missingActions = AnnotationToolbarAction.allCases.map { AnnotationToolbarItem.action($0).configurationID }
      .filter { !seen.contains($0) }
    ordered.insert(contentsOf: missingActions, at: 0)
    let missing = known.filter { !seen.contains($0) && !missingActions.contains($0) }
    ordered.insert(contentsOf: missing, at: ordered.firstIndex(of: AnnotationToolbarEntry.trailingSeparator.id) ?? ordered.endIndex)
    let toolIDs = Set(AnnotationToolbarLayout.orderedItems.map(\.configurationID))
    return Self(order: ordered, hidden: hidden.intersection(toolIDs))
  }
  var entries: [AnnotationToolbarEntry] {
    let byID = Dictionary(uniqueKeysWithValues: AnnotationToolbarEntry.all.map { ($0.id, $0) })
    return normalized.order.compactMap { byID[$0] }
  }
  var isCustomized: Bool { normalized != .default }
  func editingConfiguration(visibleEntries: [AnnotationToolbarEntry]) -> Self {
    let current = normalized
    let visibleIDs = visibleEntries.map(\.id)
    let visible = Set(visibleIDs)
    return Self(order: visibleIDs + current.order.filter { !visible.contains($0) }, hidden: current.hidden).normalized
  }
  var residentItems: [AnnotationToolbarItem] {
    entries.compactMap(\.item).filter { !hidden.contains($0.configurationID) }
  }
  mutating func setResident(_ resident: Bool, for id: String) {
    guard AnnotationToolbarLayout.orderedItems.contains(where: { $0.configurationID == id }) else { return }
    if resident { hidden.remove(id) } else { hidden.insert(id) }
  }
  mutating func move(_ id: String, before destination: String) {
    guard id != destination, let source = order.firstIndex(of: id), order.contains(destination) else { return }
    order.remove(at: source)
    if let target = order.firstIndex(of: destination) { order.insert(id, at: target) }
  }
  mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
    guard offsets.allSatisfy({ order.indices.contains($0) }), (0...order.count).contains(destination) else { return }
    let moved = offsets.sorted().map { order[$0] }
    for index in offsets.sorted().reversed() { order.remove(at: index) }
    order.insert(contentsOf: moved, at: destination - offsets.filter { $0 < destination }.count)
  }
  func displayedEntries(visibleItems: [AnnotationToolbarItem]) -> (tools: [AnnotationToolbarEntry], statusSeparator: Bool) {
    let selected = Set(visibleItems)
    var result: [AnnotationToolbarEntry] = []
    for entry in entries where entry.item.map({ selected.contains($0) }) ?? true {
      if entry.isSeparator && result.last?.isSeparator == true { continue }
      result.append(entry)
    }
    let statusSeparator = result.last?.isSeparator == true
    if statusSeparator { result.removeLast() }
    return (result, statusSeparator)
  }
}
