import XCTest
import AppIntents
import SwiftData
@testable import Firr

@MainActor
final class AppIntentTests: XCTestCase {
  private let history = History.shared
  private var savedSuppress = false
  private var savedPasteByDefault = false

  override func setUp() async throws {
    try await super.setUp()
    savedSuppress = Preferences[.suppressClearAlert]
    savedPasteByDefault = Preferences[.pasteByDefault]
    Preferences[.pasteByDefault] = false
    history.clearAll()
  }

  override func tearDown() async throws {
    try await super.tearDown()
    Preferences[.suppressClearAlert] = savedSuppress
    Preferences[.pasteByDefault] = savedPasteByDefault
    history.clearAll()
  }

  func testDeleteOutOfRangeThrowsNotFound() async throws {
    var deleteIntent = Delete()
    deleteIntent.number = 1
    do {
      _ = try await deleteIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }

    deleteIntent.number = 0
    do {
      _ = try await deleteIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }

    deleteIntent.number = -5
    do {
      _ = try await deleteIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }

    try history.addText("Single Item")
    XCTAssertEqual(history.items.count, 1)

    deleteIntent.number = 2
    do {
      _ = try await deleteIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }
  }

  func testDeleteValidItemRemovesFromHistory() async throws {
    try history.addText("Item to delete")
    XCTAssertEqual(history.items.count, 1)

    var deleteIntent = Delete()
    deleteIntent.number = 1
    _ = try await deleteIntent.perform()

    XCTAssertEqual(history.items.count, 0)
  }

  func testSelectOutOfRangeThrowsNotFound() async throws {
    var selectIntent = Select()
    selectIntent.number = 1
    do {
      _ = try await selectIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }

    selectIntent.number = 0
    do {
      _ = try await selectIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }

    selectIntent.number = -1
    do {
      _ = try await selectIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }
  }

  func testSelectValidItemReturnsTitleAndSelects() async throws {
    try history.addText("Select Me")
    XCTAssertEqual(history.items.count, 1)

    var selectIntent = Select()
    selectIntent.number = 1
    let result = try await selectIntent.perform()
    XCTAssertEqual(result.value, "Select Me")
  }

  func testGetOutOfRangeOrWithoutSelectionThrowsNotFound() async throws {
    var getIntent = Get()
    getIntent.selected = false
    getIntent.number = 1
    do {
      _ = try await getIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }

    getIntent.number = 0
    do {
      _ = try await getIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }

    getIntent.selected = true
    do {
      _ = try await getIntent.perform()
      XCTFail("Expected notFound to be thrown")
    } catch {
      XCTAssertEqual(error as? Firr.AppIntentError, .notFound)
    }
  }

  func testGetValidItemReturnsContents() async throws {
    try history.addText("Content to get")
    XCTAssertEqual(history.items.count, 1)

    var getIntent = Get()
    getIntent.selected = false
    getIntent.number = 1
    let result = try await getIntent.perform()
    XCTAssertEqual(result.value?.text, "Content to get")
  }

  func testClearIntentClearsUnpinnedHistory() async throws {
    let unpinned = try history.addText("Unpinned")
    let pinned = try history.addText("Pinned")
    history.togglePin(pinned)

    XCTAssertEqual(history.items.count, 2)
    XCTAssertTrue(pinned.isPinned)
    XCTAssertFalse(unpinned.isPinned)

    Preferences[.suppressClearAlert] = true

    let clearIntent = Clear()
    _ = try await clearIntent.perform()

    XCTAssertEqual(history.items.count, 1)
    XCTAssertEqual(history.items.first?.item.title, "Pinned")
  }
}
