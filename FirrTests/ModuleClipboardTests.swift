import AppKit
import Testing
@testable import Firr

@MainActor struct ModuleClipboardTests {
  @Test func monitoringCanStopAndRestartWithoutCreatingAnotherTimer() {
    let board = NSPasteboard(name: .init("local.Firr.module.test.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(pasteboard: board)
    clipboard.start()
    clipboard.start()
    #expect(clipboard.isMonitoring)
    clipboard.stop()
    #expect(!clipboard.isMonitoring)
    clipboard.restart()
    #expect(clipboard.isMonitoring)
    clipboard.stop()
  }
  @Test func explicitCopyWhileMonitoringIsOffDoesNotReimportPersistedRecord() async {
    let board = NSPasteboard(name: .init("local.Firr.module.test.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(pasteboard: board)
    clipboard.stop()
    var imports = 0
    clipboard.onNewCopy { _ in imports += 1 }
    let item = HistoryItem(contents: [HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue,
                                                        value: Data("explicit result".utf8))])
    clipboard.copy(item, recordCopy: false)
    await Task.yield()
    #expect(!clipboard.isMonitoring && imports == 0)
    #expect(board.string(forType: .string) == "explicit result")
    #expect(clipboard.changeCount == board.changeCount)
  }
}
