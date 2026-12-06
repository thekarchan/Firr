import AppKit
import Testing
@testable import Firr

extension NativeApplicationTests {
  @MainActor struct BrowserSearchTests {
    private var browser: HistoryBrowserSearch.Browser {
      .init(id: "test.browser", name: "Test Browser", url: URL(fileURLWithPath: "/Applications/Test Browser.app"), isDefault: true)
    }

    @Test func discoveredBrowsersAreDeduplicatedAndDefaultComesFirst() throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-browser-list-\(UUID())")
      defer { try? FileManager.default.removeItem(at: root) }
      func app(_ name: String, id: String, type: String = "APPL") throws -> URL {
        let url = root.appendingPathComponent(name + ".app", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": id, "CFBundleDisplayName": name, "CFBundleName": name, "CFBundlePackageType": type]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
          .write(to: url.appendingPathComponent("Contents/Info.plist"))
        return url.standardizedFileURL
      }
      let alpha = try app("Alpha", id: "test.alpha")
      let duplicate = try app("Other Alpha", id: "test.alpha")
      let preferred = try app("Zulu", id: "test.default")
      let helper = try app("Not a Browser App", id: "test.helper", type: "BNDL")
      let result = HistoryBrowserSearch.browsers(from: [alpha, duplicate, alpha, helper,
        root.appendingPathComponent("Missing.app")], defaultURL: preferred)
      #expect(result.map(\.name) == ["Zulu", "Alpha"])
      #expect(result.first?.isDefault == true && result.last?.isDefault == false)
      #expect(result.last?.url == alpha)
    }

    @Test func searchQueryKeepsFullTextAndUsesSearchInputRatherThanURLNavigation() {
      let text = String(repeating: "中文 + & # word\n", count: 150) + "FINAL MARKER"
      let query = HistoryBrowserSearch.query(for: text)
      #expect(query?.hasPrefix("? ") == true && query?.hasSuffix("FINAL MARKER") == true)
      #expect(query?.contains("中文 + & # word") == true)
      #expect(query?.contains("\n") == false)
      #expect(HistoryBrowserSearch.query(for: "javascript:alert(1)") == "? javascript:alert(1)")
      #expect(HistoryBrowserSearch.query(for: " \t\n ") == nil)
    }

    @Test func textSearchCopiesTheFullItemBeforeOpeningOnlyTheSelectedBrowser() throws {
      let board = Clipboard.defaultPasteboard
      try #require(board.name != NSPasteboard.general.name)
      History.shared.clearAll()
      defer { History.shared.clearAll() }
      let text = String(repeating: "full search text\n", count: 150) + "FINAL MARKER"
      let item = try History.shared.addText(text).item
      item.title = "Short display title"
      var steps: [String] = []
      var selected: HistoryBrowserSearch.Browser?
      var query: String?
      try HistoryBrowserSearch.search(item, in: browser, isTrusted: { true }, closePopup: {
        #expect(board.string(forType: .string) == text)
        steps.append("close")
      }, open: { value, target in
        steps.append("open"); selected = target; query = value
      })
      #expect(steps == ["close", "open"] && selected == browser)
      #expect(query?.hasSuffix("FINAL MARKER") == true)
      #expect(board.string(forType: .string) == text)
    }

    @Test func missingPermissionOrCopyFailureCannotOpenABrowserOrCloseTheMenu() throws {
      let item = try History.shared.addText("search text").item
      defer { History.shared.clearAll() }
      var copies = 0, opens = 0, closes = 0
      #expect(throws: HistoryBrowserSearch.Failure.accessibilityRequired) {
        try HistoryBrowserSearch.search(item, in: browser, isTrusted: { false }, copy: { _ in copies += 1; return true },
          closePopup: { closes += 1 }, open: { _, _ in opens += 1 })
      }
      #expect(copies == 0 && opens == 0 && closes == 0)
      #expect(throws: Clipboard.Failure.self) {
        try HistoryBrowserSearch.search(item, in: browser, isTrusted: { true }, copy: { _ in copies += 1; return false },
          closePopup: { closes += 1 }, open: { _, _ in opens += 1 })
      }
      #expect(copies == 1 && opens == 0 && closes == 0)
    }

    @Test func imageAndFileItemsDoNotOfferTextSearch() throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-browser-types-\(UUID())")
      defer { try? FileManager.default.removeItem(at: root) }
      let storage = try Storage(storeURL: root.appendingPathComponent("history.sqlite"))
      func item(_ extra: NSPasteboard.PasteboardType?) -> HistoryItem {
        var contents = [HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("text".utf8))]
        if let extra { contents.append(HistoryItemContent(type: extra.rawValue, value: Data([1, 2, 3]))) }
        let item = HistoryItem(contents: contents); storage.context.insert(item); return item
      }
      #expect(HistoryBrowserSearch.canSearch(item(nil)))
      #expect(!HistoryBrowserSearch.canSearch(item(.png)))
      #expect(!HistoryBrowserSearch.canSearch(item(.fileURL)))
    }

    @Test func browserSearchWritesAndSubmitsThroughTheSelectedBrowsersAddressField() async throws {
      var steps: [String] = []
      try await HistoryBrowserSearch.run(query: "? full text", browser: browser, expectedChangeCount: 42,
        activate: { selected in #expect(selected == browser); steps.append("activate"); return 77 },
        field: { pid, count in
          #expect(pid == 77 && count == 42); steps.append("field")
          return .init(write: { text in #expect(text == "? full text"); steps.append("write"); return true },
            submit: { steps.append("submit"); return true })
        }, isCurrent: { pid, count in pid == 77 && count == 42 })
      #expect(steps == ["activate", "field", "write", "submit"])
    }

    @Test(arguments: [1, 2, 3])
    func browserSearchCancelsIfClipboardOrFocusOwnershipChanges(_ boundary: Int) async throws {
      var checks = 0, writes = 0, submits = 0
      do {
        try await HistoryBrowserSearch.run(query: "? old text", browser: browser, expectedChangeCount: 42,
          activate: { _ in 77 }, field: { _, _ in
            .init(write: { _ in writes += 1; return true }, submit: { submits += 1; return true })
          }, isCurrent: { _, _ in checks += 1; return checks != boundary })
        Issue.record("An interrupted browser search must not submit")
      } catch is CancellationError { }
      #expect(writes == (boundary == 3 ? 1 : 0) && submits == 0)
    }
  }
}
