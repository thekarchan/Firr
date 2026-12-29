// swiftlint:disable file_length
import AppKit.NSRunningApplication
import Foundation
import os
import Observation
import SwiftData

@Observable
class History: ItemsContainer { // swiftlint:disable:this type_body_length
  static let shared = History()
  let logger = Logger(subsystem: "com.thekarchan.Firr", category: "History")

  var pasteStack: PasteStack?

  var items: ConcatenatedCollection<HistoryItemDecorator> {
    switch Preferences[.pinTo] {
    case .top:
      ConcatenatedCollection(pinnedItems, unpinnedItems)
    case .bottom:
      ConcatenatedCollection(unpinnedItems, pinnedItems)
    }
  }
  var pinnedItems: [HistoryItemDecorator] {
    searchQuery.isEmpty ? allPinnedItems : filteredPinnedItems
  }
  var unpinnedItems: [HistoryItemDecorator] {
    searchQuery.isEmpty ? allUnpinnedItems : filteredUnpinnedItems
  }
  var availablePins: [String] { pinManager.availablePins }

  var firstPinnedItem: HistoryItemDecorator? { pinnedItems.first }
  var firstUnpinnedItem: HistoryItemDecorator? { unpinnedItems.first }

  private(set) var isSearching = false

  var searchQuery: String = "" {
    didSet(previousSearchQuery) {
      guard searchQuery != previousSearchQuery else { return }
      isSearching = true
      #if DEBUG
      UITestState.publish()
      #endif
      let query = searchQuery
      let interaction = AppState.shared.popup.interactionRevision
      let generation = AppState.shared.popup.presentationGeneration
      throttler.throttle { [self] in
        guard searchQuery == query else { return }
        updateSearchResults()
        guard AppState.shared.popup.isCurrentPresentation(generation),
              AppState.shared.popup.interactionRevision == interaction else { return }

        if searchQuery.isEmpty {
          AppState.shared.navigator.select(item: firstUnpinnedItem)
        } else {
          AppState.shared.navigator.highlightFirst()
        }

        AppState.shared.popup.needsResize = true
      }
    }
  }

  var pressedShortcutItem: HistoryItemDecorator? {
    guard let event = NSApp.currentEvent else { return nil }
    return shortcutItem(for: event)
  }

  func shortcutItem(for event: NSEvent) -> HistoryItemDecorator? {
    let modifierFlags = event.modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .numericPad, .function])

    guard HistoryItemAction(modifierFlags) != .unknown else {
      return nil
    }

    let key = KeyboardMap.shared.key(for: Int(event.keyCode))
    return items.first { $0.shortcuts.contains(where: { $0.key == key }) }
  }

  private let search = Search()
  private let sorter = Sorter()
  private let throttler = Throttler(minimumDelay: 0.2)
  private let pinManager = PinManager()
  private var allPinnedItems: [HistoryItemDecorator] { pinManager.pinnedItems }
  private var allUnpinnedItems: [HistoryItemDecorator] = []
  private var unpinnedSortBy = Preferences[.sortBy]
  private var filteredPinnedItems: [HistoryItemDecorator] = []
  private var filteredUnpinnedItems: [HistoryItemDecorator] = []

  @ObservationIgnored private var isAdding = false
  @ObservationIgnored private var hasLoaded = false

  @ObservationIgnored
  private var sessionLog: [Int: HistoryItem] = [:]
  @ObservationIgnored
  private var preferenceUpdateTasks: [Task<Void, Never>] = []

  init() {
    #if DEBUG
    guard !AppEnvironment.current.isRunningUnitTests else { return }
    #endif

    preferenceUpdateTasks = [
      Task { [weak self] in
        for await _ in Preferences.updates(.pasteByDefault, initial: false) {
          await MainActor.run { self?.updateShortcuts() }
        }
      },
      Task { [weak self] in
        for await _ in Preferences.updates(.sortBy, initial: false) {
          try? await self?.load()
        }
      },
      Task { [weak self] in
        for await _ in Preferences.updates(.pinTo, initial: false) {
          try? await self?.load()
        }
      },
      Task { [weak self] in
        for await _ in Preferences.updates(.showSpecialSymbols, initial: false) {
          await MainActor.run {
            guard let self else { return }
            for item in self.items {
              self.updateTitle(item: item, title: item.item.generateTitle())
            }
          }
        }
      },
      Task { [weak self] in
        for await _ in Preferences.updates(.imageMaxHeight, initial: false) {
          await MainActor.run {
            guard let self else { return }
            for item in self.items {
              item.cleanupImages()
            }
          }
        }
      }
    ]
  }

  deinit {
    preferenceUpdateTasks.forEach { $0.cancel() }
  }

  @MainActor
  func load() async throws { try reloadFromStorage() }

  @MainActor
  func loadIfNeeded() throws {
    if !hasLoaded { try reloadFromStorage() }
  }

  @MainActor
  private func reloadFromStorage() throws {
    let descriptor = FetchDescriptor<HistoryItem>()
    let results = try Storage.shared.context.fetch(descriptor)
    let sortBy = Preferences[.sortBy]
    let decorators = sorter.sort(results, by: sortBy).map { HistoryItemDecorator($0) }
    pinManager.load(from: decorators)
    allUnpinnedItems = decorators.filter(\.isUnpinned)
    unpinnedSortBy = sortBy
    filteredPinnedItems = allPinnedItems
    filteredUnpinnedItems = allUnpinnedItems

    limitHistorySize(to: Preferences[.size])

    updateShortcuts()
    hasLoaded = true
    // Ensure that panel size is proper *after* loading all items.
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  private static func referencesExternalAssets(_ item: HistoryItem) -> Bool {
    item.contents.contains {
      $0.isImage || $0.assetPath != nil || $0.thumbnailPath != nil || $0.imageFingerprint != nil
    }
  }

  @MainActor
  @discardableResult
  private func limitHistorySize(to maxSize: Int) -> Bool {
    let clampedMax = max(0, maxSize)
    guard allUnpinnedItems.count > clampedMax else { return false }
    let evicted = Array(allUnpinnedItems[clampedMax...])
    let removedExternalAsset = evicted.contains { Self.referencesExternalAssets($0.item) }
    for item in evicted { cleanup(item) }
    let removed = withLogging("Removing history item") {
      for item in evicted { deleteFromStorage(item.item) }
      Storage.shared.context.processPendingChanges()
      if !isAdding {
        if removedExternalAsset {
          try Storage.shared.saveAndCollectImages()
        } else {
          try Storage.shared.context.save()
        }
      }
    }
    guard removed else { return false }

    allUnpinnedItems.removeSubrange(clampedMax...)
    let evictedIDs = Set(evicted.map(\.id))
    filteredUnpinnedItems.removeAll { evictedIDs.contains($0.id) }
    if !isAdding {
      updateUnpinnedShortcuts()
      Task { AppState.shared.popup.needsResize = true }
    }
    return removedExternalAsset
  }

  @MainActor
  func insertIntoStorage(_ item: HistoryItem) throws {
    logger.debug("Clipboard history changed")
    if item.modelContext == nil { Storage.shared.context.insert(item) }
    try Storage.shared.externalizeImages(in: item)
    Storage.shared.context.processPendingChanges()
  }

  /// Insert before reading model relationships, including on macOS 14's SwiftData runtime.
  @discardableResult
  func addText(_ text: String, html: String? = nil, application: String? = nil) throws -> HistoryItemDecorator {
    var contents = [HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data(text.utf8))]
    if let html, !html.isEmpty {
      contents.append(HistoryItemContent(type: NSPasteboard.PasteboardType.html.rawValue, value: Data(html.utf8)))
    }
    let item = HistoryItem(contents: contents)
    do {
      try insertIntoStorage(item)
      item.application = application
      item.title = item.generateTitle()
      return try add(item)
    } catch {
      Storage.shared.context.rollback()
      throw error
    }
  }

  @discardableResult
  @MainActor
  func add(_ item: HistoryItem) throws -> HistoryItemDecorator {
    do { return try addAndSave(item) }
    catch {
      Storage.shared.context.rollback()
      sessionLog.removeAll()
      pasteStack = nil
      try? reloadFromStorage()
      throw error
    }
  }

  @MainActor
  private func addAndSave(_ item: HistoryItem) throws -> HistoryItemDecorator {
    isAdding = true
    defer { isAdding = false }
    try insertIntoStorage(item)

    var needsImageCollection = false
    var replacedPinnedItem: HistoryItemDecorator?
    if let existingHistoryItem = try findSimilarItem(item) {
      needsImageCollection = needsImageCollection || Self.referencesExternalAssets(existingHistoryItem)
      if isModified(item) == nil {
        transferContents(from: existingHistoryItem, to: item)
      }
      item.firstCopiedAt = existingHistoryItem.firstCopiedAt
      item.numberOfCopies += existingHistoryItem.numberOfCopies
      item.pin = existingHistoryItem.pin
      item.title = existingHistoryItem.title
      item.ocrText = existingHistoryItem.ocrText
      item.ocrSearchIndex = existingHistoryItem.ocrSearchIndex
      item.ocrState = existingHistoryItem.ocrState
      if !item.fromFirr {
        item.application = existingHistoryItem.application
      }
      logger.debug("Clipboard history changed")
      if let existingDecorator = firstStoredItem(where: { $0.item == existingHistoryItem }) {
        cleanup(existingDecorator)
        allUnpinnedItems.removeAll { $0 == existingDecorator }
        if existingDecorator.isPinned {
          replacedPinnedItem = existingDecorator
        }
      }
      deleteFromStorage(existingHistoryItem)
    } else {
      Task {
        Notifier.notify(body: item.title, sound: .write)
      }
    }

    // Remove exceeding items. Do this after the item is added to avoid removing something
    // if a duplicate was found as then the size already stayed the same.
    if limitHistorySize(to: item.pin == nil ? Preferences[.size] - 1 : Preferences[.size]) {
      needsImageCollection = true
    }

    sessionLog[Clipboard.shared.changeCount] = item

    let itemDecorator: HistoryItemDecorator
    if let pin = item.pin {
      itemDecorator = HistoryItemDecorator(item, shortcuts: KeyShortcut.create(character: pin))
      if let replacedPinnedItem {
        pinManager.replace(replacedPinnedItem, with: itemDecorator)
      } else {
        pinManager.add(itemDecorator)
      }
    } else {
      itemDecorator = HistoryItemDecorator(item)
      insertUnpinned(itemDecorator)
    }

    if searchQuery.isEmpty {
      updateUnpinnedShortcuts()
    } else {
      updateSearchResults()
    }
    if needsImageCollection {
      try Storage.shared.saveAndCollectImages()
    } else {
      try Storage.shared.context.save()
    }
    if self === AppState.shared.history { AppState.shared.popup.followInitialHistoryData() }
    AppState.shared.popup.needsResize = true
    return itemDecorator
  }

  @MainActor
  @discardableResult
  private func withLogging(_ msg: String, _ block: () throws -> Void) -> Bool {
    func dataCounts() -> String {
      let historyItemCount = try? Storage.shared.context.fetchCount(FetchDescriptor<HistoryItem>())
      let historyContentCount = try? Storage.shared.context.fetchCount(FetchDescriptor<HistoryItemContent>())
      return "HistoryItem=\(historyItemCount ?? 0) HistoryItemContent=\(historyContentCount ?? 0)"
    }

    logger.info("\(msg) Before: \(dataCounts())")
    var succeeded = true
    do { try block() }
    catch {
      succeeded = false
      Storage.shared.context.rollback()
      sessionLog.removeAll()
      try? reloadFromStorage()
      logger.error("History update failed: \(error.localizedDescription)")
    }
    logger.info("\(msg) After: \(dataCounts())")
    return succeeded
  }

  @MainActor
  func clear(purgeQuarantinedHistory: Bool = true) {
    clear(includingPinned: false, purgeQuarantinedHistory: purgeQuarantinedHistory)
  }

  @MainActor
  func clearAll() {
    clear(includingPinned: true, purgeQuarantinedHistory: true)
  }

  @MainActor
  private func clear(includingPinned: Bool, purgeQuarantinedHistory: Bool) {
    let storage = Storage.shared
    let deleted = withLogging("Clearing history") {
      sessionLog.removeValues { includingPinned || $0.pin == nil }
      try storage.deleteHistory(includingPinned: includingPinned)
    }
    guard deleted else {
      if purgeQuarantinedHistory {
        OCRResultPresenter.shared.showError(NSLocalizedString("Unable to clear history. Try again.", comment: ""))
      }
      return
    }

    allUnpinnedItems.forEach(cleanup)
    allUnpinnedItems.removeAll()
    filteredUnpinnedItems.removeAll()
    interruptPasteStack()
    if includingPinned {
      allPinnedItems.forEach(cleanup)
      filteredPinnedItems.removeAll()
      pinManager.removeAll()
      OCRTableHTMLCache.clear()
    }

    Clipboard.shared.clear()
    AppState.shared.popup.close()
    if purgeQuarantinedHistory {
      do { try storage.finishManualHistoryCleanup() }
      catch {
        Storage.logCleanupError(error)
        OCRResultPresenter.shared.showError(NSLocalizedString(
          "History was cleared, but some files could not be deleted. Clear history again to retry.", comment: ""))
      }
    } else {
      storage.collectUnusedImagesIfPossible()
    }
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  @MainActor
  func delete(_ item: HistoryItemDecorator?) {
    guard let item else { return }

    cleanup(item)
    let hadExternalAssets = Self.referencesExternalAssets(item.item)
    let removed = withLogging("Removing history item") {
      deleteFromStorage(item.item)
      Storage.shared.context.processPendingChanges()
      if !isAdding {
        if hadExternalAssets {
          try Storage.shared.saveAndCollectImages()
        } else {
          try Storage.shared.context.save()
        }
      }
    }
    guard removed else { return }

    pinManager.remove(item)
    allUnpinnedItems.removeAll { $0 == item }
    filteredPinnedItems.removeAll { $0 == item }
    filteredUnpinnedItems.removeAll { $0 == item }
    sessionLog.removeValues { $0 == item.item }

    updateUnpinnedShortcuts()
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  @MainActor
  private func transferContents(from existingItem: HistoryItem, to newItem: HistoryItem) {
    deleteContents(of: newItem)
    newItem.contents = existingItem.contents
    existingItem.contents = []
  }

  @MainActor
  private func deleteFromStorage(_ item: HistoryItem) {
    sessionLog.removeValues { $0 == item }
    deleteContents(of: item)
    Storage.shared.context.delete(item)
  }

  @MainActor
  private func deleteContents(of item: HistoryItem) {
    item.contents.forEach(Storage.shared.context.delete)
  }

  @MainActor
  private func cleanup(_ item: HistoryItemDecorator) {
    item.cleanupImages()
  }

  @MainActor
  func select(_ item: HistoryItemDecorator?, flags modifierFlags: NSEvent.ModifierFlags) {
    guard let item else {
      return
    }

    if modifierFlags.isEmpty {
      AppState.shared.popup.close()
      if Clipboard.shared.copy(item.item, removeFormatting: Preferences[.removeFormattingByDefault]) {
        if Preferences[.pasteByDefault] {
          Clipboard.shared.paste()
        }
      } else {
        NSSound.beep()
      }
    } else {
      switch HistoryItemAction(modifierFlags) {
      case .copy:
        AppState.shared.popup.close()
        if !Clipboard.shared.copy(item.item) {
          NSSound.beep()
        }
      case .paste:
        AppState.shared.popup.close()
        if Clipboard.shared.copy(item.item) {
          Clipboard.shared.paste()
        } else {
          NSSound.beep()
        }
      case .pasteWithoutFormatting:
        AppState.shared.popup.close()
        if Clipboard.shared.copy(item.item, removeFormatting: true) {
          Clipboard.shared.paste()
        } else {
          NSSound.beep()
        }
      case .unknown:
        return
      }
    }

    searchQuery = ""
  }

  @MainActor
  func startPasteStack(selection: inout Selection<HistoryItemDecorator>, flags modifierFlags: NSEvent.ModifierFlags) {
    guard AppState.shared.multiSelectionEnabled else { return }
    guard let item = selection.first else { return }
    PasteStack.initializeIfNeeded()

    let stack = PasteStack(items: selection.items, modifierFlags: modifierFlags)
    pasteStack = stack

    logger.info("Initialising PasteStack with \(stack.items.count) items")
    logger.debug("Clipboard history changed")

    if modifierFlags.isEmpty {
      AppState.shared.popup.close()
      Clipboard.shared.copy(item.item, removeFormatting: Preferences[.removeFormattingByDefault])
    } else {
      switch HistoryItemAction(modifierFlags) {
      case .copy:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
      case .paste:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
      case .pasteWithoutFormatting:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item, removeFormatting: true)
        Clipboard.shared.paste()
      case .unknown:
        return
      }
    }

    Task {
      searchQuery = ""
    }
  }

  func handlePasteStack() {
    guard let stack = pasteStack else {
      return
    }

    guard !stack.items.isEmpty else {
      pasteStack = nil
      logger.info("PasteStack is empty")
      return
    }

    logger.debug("Clipboard history changed")

    stack.items.removeFirst()

    guard let item = stack.items.first else {
      pasteStack = nil
      logger.info("PasteStack is empty")
      return
    }

    logger.debug("Clipboard history changed")

    Task {
      if stack.modifierFlags.isEmpty {
        Clipboard.shared.copy(item.item, removeFormatting: Preferences[.removeFormattingByDefault])
      } else {
        switch HistoryItemAction(stack.modifierFlags) {
        case .copy:
          Clipboard.shared.copy(item.item)
        case .paste:
          Clipboard.shared.copy(item.item)
        case .pasteWithoutFormatting:
          Clipboard.shared.copy(item.item, removeFormatting: true)
        case .unknown:
          return
        }
      }
    }
  }

  func interruptPasteStack() {
    guard pasteStack != nil else {
      return
    }
    logger.info("Interrupting PasteStack")
    pasteStack = nil
  }

  @MainActor
  func togglePin(_ item: HistoryItemDecorator?) {
    guard let item else { return }

    let wasPinned = item.isPinned
    pinManager.toggle(item)
    guard item.isPinned != wasPinned else { return }

    if wasPinned {
      insertUnpinned(item)
    } else {
      allUnpinnedItems.removeAll { $0 == item }
    }

    searchQuery = ""
    updateUnpinnedShortcuts()
    if item.isUnpinned {
      AppState.shared.navigator.scrollTarget = item.id
    }
  }

  @MainActor
  func movePin(from source: IndexSet, to destination: Int) {
    guard searchQuery.isEmpty else { return }
    pinManager.move(from: source, to: destination)
  }

  @MainActor
  func updatePin(_ item: HistoryItem, to pin: String) {
    guard let itemDecorator = firstStoredItem(where: { $0.item.id == item.id }) else { return }

    let wasPinned = itemDecorator.isPinned
    pinManager.updatePin(of: itemDecorator, to: pin)
    if !wasPinned && itemDecorator.isPinned {
      allUnpinnedItems.removeAll { $0 == itemDecorator }
    }
    updateShortcuts()
  }

  @MainActor
  private func findSimilarItem(_ item: HistoryItem) throws -> HistoryItem? {
    if let duplicate = firstStoredItem(where: { $0.item != item && $0.item.supersedes(item) }) {
      return duplicate.item
    }

    // Explicit capture/color actions can run before the history popup has ever loaded.
    // Check persisted payloads without creating thumbnail/decorator graphs for the entire history.
    if !hasLoaded {
      let stored = try Storage.shared.context.fetch(FetchDescriptor<HistoryItem>())
      if let duplicate = stored.first(where: { $0 != item && $0.supersedes(item) }) { return duplicate }
    }
    return isModified(item)
  }

  private func isModified(_ item: HistoryItem) -> HistoryItem? {
    if let modified = item.modified, sessionLog.keys.contains(modified) {
      return sessionLog[modified]
    }

    return nil
  }

  func refreshSearchResults() { updateSearchResults() }

  func finishPendingSearchForInput() {
    guard isSearching else { return }
    throttler.cancel()
    updateSearchResults()
    if searchQuery.isEmpty { AppState.shared.navigator.select(item: firstUnpinnedItem) }
    else { AppState.shared.navigator.highlightFirst() }
    AppState.shared.popup.needsResize = true
  }

  func releaseImageCaches() {
    for item in allPinnedItems + allUnpinnedItems { item.cleanupImages() }
  }

  private func updateSearchResults() {
    defer {
      isSearching = false
      #if DEBUG
      UITestState.publish()
      #endif
    }
    let prepared = search.prepare(string: searchQuery)
    let highlightMatch = searchQuery.isEmpty ? nil : Preferences[.highlightMatch]
    filteredPinnedItems = filteredItems(
      from: search.search(prepared: prepared, within: allPinnedItems),
      highlightMatch: highlightMatch
    )
    filteredUnpinnedItems = filteredItems(
      from: search.search(prepared: prepared, within: allUnpinnedItems),
      highlightMatch: highlightMatch
    )

    updateUnpinnedShortcuts()
  }

  private func filteredItems(
    from results: [Search.SearchResult],
    highlightMatch: HighlightMatch?
  ) -> [HistoryItemDecorator] {
    results.map { result in
      let item = result.object
      item.highlight(searchQuery, result.ranges, highlightMatch: highlightMatch)

      return item
    }
  }

  private func firstStoredItem(
    where predicate: (HistoryItemDecorator) -> Bool
  ) -> HistoryItemDecorator? {
    allPinnedItems.first(where: predicate) ?? allUnpinnedItems.first(where: predicate)
  }

  private func insertUnpinned(_ item: HistoryItemDecorator) {
    let sortBy = Preferences[.sortBy]
    // Preference observation reloads asynchronously. Restore the ordering here
    // too if a clipboard update arrives before that reload.
    if unpinnedSortBy != sortBy {
      allUnpinnedItems.sort { sorter.precedes($0.item, $1.item, by: sortBy) }
      unpinnedSortBy = sortBy
    }
    var lower = 0
    var upper = allUnpinnedItems.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if sorter.precedes(item.item, allUnpinnedItems[middle].item, by: sortBy) {
        upper = middle
      } else {
        lower = middle + 1
      }
    }
    // Equal keys retain arrival order, matching a stable sort of existing + new.
    allUnpinnedItems.insert(item, at: lower)
  }

  private func updateShortcuts() {
    for item in pinManager.pinnedItems {
      if let pin = item.item.pin {
        item.shortcuts = KeyShortcut.create(character: pin)
      }
    }

    updateUnpinnedShortcuts()
  }

  @MainActor
  private func updateTitle(item: HistoryItemDecorator, title: String) {
    item.title = title
    item.item.title = title
  }

  private func updateUnpinnedShortcuts() {
    var index = 1
    for item in unpinnedItems where item.isVisible {
      if index <= 9 {
        let desired = KeyShortcut.create(character: String(index))
        let differs = item.shortcuts.count != desired.count ||
          zip(item.shortcuts, desired).contains { $0.key != $1.key || $0.modifierFlags != $1.modifierFlags }
        if differs { item.shortcuts = desired }
        index += 1
      } else if !item.shortcuts.isEmpty {
        item.shortcuts = []
      }
    }
  }
}
