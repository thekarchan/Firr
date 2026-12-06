import Testing
import Foundation
import os
import Darwin
@testable import Firr

@MainActor struct SettingsProcessTests {
  @Test func productRoutingUsesTheWorkerWithoutEnablingItInsideTestsOrWorkers() {
    #expect(SettingsProcessRole.usesWorker(bundleIdentifier: "com.thekarchan.Firr", arguments: [], testing: false, worker: false))
    #expect(!SettingsProcessRole.usesWorker(bundleIdentifier: "com.thekarchan.Firr", arguments: [], testing: true, worker: false))
    #expect(!SettingsProcessRole.usesWorker(bundleIdentifier: "com.thekarchan.Firr", arguments: [], testing: false, worker: true))
    for identifier: String? in [nil, "com.example.Firr", "local.FirrValidation"] {
      #expect(!SettingsProcessRole.usesWorker(bundleIdentifier: identifier, arguments: [], testing: false, worker: false))
    }
  }

  @Test func settingsSnapshotPreservesAssignedAndClearedTranslationShortcuts() throws {
    let defaults = UserDefaults.standard
    let name = HotKeys.Name.translateRegion
    let key = "KeyboardShortcuts_" + name.rawValue
    let original = defaults.object(forKey: key)
    defer {
      if let original { defaults.set(original, forKey: key) }
      else { defaults.removeObject(forKey: key) }
    }
    let custom = HotKeys.Shortcut(code: 17, modifiers: 0x1B00)
    HotKeys.set(custom, for: name)
    let client = SettingsHostClient()
    let assigned = client.currentSnapshot()
    #expect(assigned.shortcuts[name.rawValue] == .assigned(code: 17, modifiers: 0x1B00))
    #expect(Set(assigned.shortcuts.keys) == SettingsWire.shortcutNames)
    HotKeys.set(nil, for: name)
    #expect(client.currentSnapshot().shortcuts[name.rawValue] == .cleared)
  }

  @Test func recoveryRetriesOnceAndKeepsFallbackLatchedForTheSession() {
    var recovery = SettingsWorkerRecovery()
    recovery.beginOpen()
    #expect(recovery.failed() == .restart)
    #expect(recovery.recovered && !recovery.usesFallback)
    recovery.closed()
    recovery.beginOpen()
    #expect(recovery.failed() == .restart)
    #expect(recovery.failed() == .fallback)
    recovery.beginOpen()
    #expect(recovery.usesFallback && recovery.failed() == .fallback)
  }

  @Test func workerPathRejectsEscapingSymlinksAndEnvironmentDropsSecrets() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("app")
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appending(path: "Contents/Frameworks/FirrSettings.app/Contents/MacOS/FirrSettingsWorker")
    try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: URL(fileURLWithPath: "/bin/sleep"))
    #expect(SettingsHostClient.validatedWorkerURL(bundleURL: root) == nil)
    try FileManager.default.removeItem(at: executable)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: executable)
    #expect(SettingsHostClient.validatedWorkerURL(bundleURL: root) == executable.resolvingSymlinksInPath())
    let environment = SettingsHostClient.workerEnvironment(["HOME": "/tmp/example", "LANG": "en_US.UTF-8", "PRIVATE_TOKEN": "secret", "MallocNanoZone": "0", "DYLD_INSERT_LIBRARIES": "/tmp/foreign"])
    #expect(environment["HOME"] == "/tmp/example" && environment["LANG"] == "en_US.UTF-8")
    #expect(environment["PRIVATE_TOKEN"] == nil && environment["MallocNanoZone"] == nil && environment["DYLD_INSERT_LIBRARIES"] == nil)
  }

  @Test func presentationTimeoutReapsIgnoringChildrenBeforeRetryAndFallback() async throws {
    var pids: [Int32] = []
    var overlaps = false
    var fallbackCount = 0
    let store = PreferenceStore(memory: [:])
    let client = SettingsHostClient(launch: { _ in
      .init(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "trap '' TERM; exec /bin/sleep 30"])
    }, openTimeout: .milliseconds(60), terminationGrace: .milliseconds(30), childStarted: { pid in
      overlaps = overlaps || pids.contains { kill($0, 0) == 0 }
      pids.append(pid)
    }, catalog: { SettingsPreferenceCatalog.entries(store: store) })
    defer { client.shutdown() }
    client.open { fallbackCount += 1 }
    try await waitForRecovery { fallbackCount == 1 }
    #expect(pids.count == 2 && !overlaps && !client.isRunning)
    #expect(pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH })
    client.open { fallbackCount += 1 }
    #expect(fallbackCount == 2 && pids.count == 2)
  }

  @Test func unavailableWorkerFallsBackWithoutAnUnboundedRestartLoop() {
    var launches = 0
    var fallbackCount = 0
    let client = SettingsHostClient(launch: { _ in launches += 1; return nil })
    defer { client.shutdown() }
    client.open { fallbackCount += 1 }
    #expect(launches == 2 && fallbackCount == 1)
    client.open { fallbackCount += 1 }
    #expect(launches == 2 && fallbackCount == 2)
  }

  @Test func captureWaitsForRetiringSettingsBeforeProceeding() async throws {
    var pids: [Int32] = []
    var completed = false
    let client = SettingsHostClient(launch: { _ in
      .init(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "trap '' TERM; exec /bin/sleep 30"])
    }, openTimeout: .milliseconds(60), terminationGrace: .milliseconds(250), childStarted: { pids.append($0) })
    defer { client.shutdown() }
    client.open { }
    try await waitForRecovery { pids.count == 1 && !client.isRunning }
    client.hideForCapture()
    let waiting = Task { try await client.waitUntilHiddenForCapture(); completed = true }
    try await Task.sleep(for: .milliseconds(30))
    #expect(!completed)
    try await waiting.value
    #expect(kill(pids[0], 0) == -1 && errno == ESRCH)
    client.restoreAfterCapture(focus: false)
    try await Task.sleep(for: .milliseconds(30))
    #expect(pids.count == 1)
  }

  @Test func shutdownCannotReopenOrLeaveAnIgnoringChild() async throws {
    var pids: [Int32] = []
    var fallbacks = 0
    let client = SettingsHostClient(launch: { _ in
      .init(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "trap '' TERM; exec /bin/sleep 30"])
    }, childStarted: { pids.append($0) })
    client.open { fallbacks += 1 }
    try await waitForRecovery { pids.count == 1 }
    client.shutdown()
    try await waitForRecovery { kill(pids[0], 0) == -1 && errno == ESRCH }
    client.open { fallbacks += 1 }
    #expect(pids.count == 1 && fallbacks == 0)
  }

  @Test func windowPlacementAndRecoveryNoticeUseValidatedProtocolValues() throws {
    let frame = SettingsWire.WindowFrame(CGRect(x: -1200, y: 100, width: 900, height: 700))
    #expect(frame.rect == CGRect(x: -1200, y: 100, width: 900, height: 700))
    #expect(SettingsWire.WindowFrame(CGRect(x: CGFloat.infinity, y: 0, width: 900, height: 700)).rect == nil)
    #expect(SettingsWire.WindowFrame(CGRect(x: 0, y: 0, width: 50_000, height: 700)).rect == nil)
    let snapshot = SettingsWire.Snapshot(recoveredFromError: true, windowFrame: frame, presentationScreen: frame)
    let value = SettingsWire.Envelope(session: UUID(), payload: .hello(parentPID: 123, snapshot: snapshot))
    #expect(try JSONDecoder().decode(SettingsWire.Envelope.self, from: JSONEncoder().encode(value)) == value)
  }

  @Test func workerExitStillCommitsAllAcceptedPreferenceWritesBeforeRecovery() async throws {
    let store = PreferenceStore(memory: [:])
    let value = try encoded(false)
    var fallbacks = 0
    let client = SettingsHostClient(launch: { session in
      let frames = ["showTitle", "showFooter"].enumerated().reduce(into: Data()) { data, pair in
        let envelope = SettingsWire.Envelope(session: session, payload: .request(sequence: UInt64(pair.offset + 1), operation: .preference(name: pair.element, value: value)))
        data.append(try! SettingsWire.encode(envelope))
      }
      let script = "import sys,os,struct,base64\nfor _ in range(2):\n h=sys.stdin.buffer.read(4)\n n=struct.unpack('>I',h)[0]\n sys.stdin.buffer.read(n)\nos.write(1,base64.b64decode('" + frames.base64EncodedString() + "'))\nos._exit(0)"
      return .init(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", script])
    }, catalog: { SettingsPreferenceCatalog.entries(store: store) })
    defer { client.shutdown() }
    client.open { fallbacks += 1 }
    try await waitForRecovery { fallbacks == 1 }
    #expect(!Preferences[Preferences.Key("showTitle", default: true, store: store)])
    #expect(!Preferences[Preferences.Key("showFooter", default: true, store: store)])
  }

  private func waitForRecovery(_ predicate: () -> Bool) async throws {
    // This waits for callbacks, not a latency budget. A wall-clock deadline can
    // expire while another suite occupies the main actor, before queued recovery
    // callbacks get a turn. Bound the number of coordination turns instead.
    for _ in 0..<3_000 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw TestFailure.timeout
  }
  private nonisolated final class Writes: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [(String, Data?)]())
    func append(_ name: String, _ data: Data?) -> UInt64 {
      state.withLock { $0.append((name, data)); return UInt64($0.count) }
    }
    var count: Int { state.withLock { $0.count } }
  }
  private nonisolated enum TestFailure: Error { case timeout }
  private nonisolated func encoded(_ value: some PreferenceValue) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: value.preferenceObject, format: .binary, options: 0)
  }
  private nonisolated func receive(_ pipe: SettingsPipe) async throws -> SettingsWire.Envelope? {
    try await withThrowingTaskGroup(of: SettingsWire.Envelope?.self) { group in
      group.addTask {
        var iterator = pipe.messages.makeAsyncIterator()
        return try await iterator.next()
      }
      group.addTask {
        try await Task.sleep(for: .seconds(3))
        throw TestFailure.timeout
      }
      defer { group.cancelAll() }
      return try await group.next() ?? nil
    }
  }

  @Test func wireValidatesVersionSessionAndMaximumLength() throws {
    let session = UUID()
    let envelope = SettingsWire.Envelope(session: session, payload: .show(request: 1))
    let payload = try JSONEncoder().encode(envelope)
    #expect(try SettingsWire.decode(payload, session: session) == envelope)
    #expect(throws: SettingsWire.Failure.wrongSession) { try SettingsWire.decode(payload, session: UUID()) }
    var obsolete = envelope
    obsolete.version = SettingsWire.version + 1
    let badVersion = try JSONEncoder().encode(obsolete)
    #expect(throws: SettingsWire.Failure.unsupportedVersion) { try SettingsWire.decode(badVersion, session: session) }
    #expect(throws: SettingsWire.Failure.oversizedFrame) {
      try SettingsWire.decode(Data(repeating: 0, count: SettingsWire.maximumFrameBytes + 1), session: session)
    }
    let unknown = Data("{\"version\":\(SettingsWire.version),\"session\":\"\(session.uuidString)\",\"payload\":{\"runSelector\":{}}}".utf8)
    #expect(throws: (any Error).self) { try SettingsWire.decode(unknown, session: session) }
  }

  @Test func framerHandlesEveryByteAndCoalescedFrames() throws {
    let session = UUID()
    let envelopes: [SettingsWire.Envelope] = [.init(session: session, payload: .show(request: 1)), .init(session: session, payload: .goodbye)]
    let bytes = try envelopes.reduce(into: Data()) { $0.append(try SettingsWire.encode($1)) }
    for chunkSize in [1, 7, bytes.count] {
      var framer = SettingsWire.Framer()
      var received: [SettingsWire.Envelope] = []
      for offset in stride(from: 0, to: bytes.count, by: chunkSize) {
        for frame in try framer.append(bytes.subdata(in: offset..<min(offset + chunkSize, bytes.count))) {
          received.append(try SettingsWire.decode(frame, session: session))
        }
      }
      try framer.finish()
      #expect(received == envelopes)
    }
  }

  @Test func framerRejectsHostileHeadersAndTruncatedEOF() throws {
    for bytes in [Data([0, 0, 0, 0]), Data([0x7F, 0xFF, 0xFF, 0xFF])] {
      var framer = SettingsWire.Framer()
      #expect(throws: SettingsWire.Failure.oversizedFrame) { try framer.append(bytes) }
    }
    for bytes in [Data([0, 0]), Data([0, 0, 0, 3, 1, 2])] {
      var framer = SettingsWire.Framer()
      _ = try framer.append(bytes)
      #expect(throws: SettingsWire.Failure.incompleteFrame) { try framer.finish() }
    }
    let frame = try SettingsWire.encode(.init(session: UUID(), payload: .show(request: 1)))
    var framer = SettingsWire.Framer()
    let overflow = (0...SettingsWire.maximumBufferedMessages).reduce(into: Data()) { bytes, _ in bytes.append(frame) }
    #expect(throws: SettingsWire.Failure.oversizedFrame) { try framer.append(overflow) }
  }

  @Test func stalePresentationAcknowledgementCannotConsumeANewerReopen() throws {
    var order = SettingsWire.PresentationOrder()
    #expect(try order.request() == 1)
    #expect(try order.request() == 2)
    try order.acknowledge(1)
    #expect(order.isPending)
    try order.acknowledge(2)
    #expect(!order.isPending)
    #expect(throws: SettingsWire.Failure.outOfOrder) { try order.acknowledge(3) }
    #expect(throws: SettingsWire.Failure.outOfOrder) { try order.acknowledge(0) }
    #expect(order.shown == 2)
    #expect(try order.request() == 3)
    try order.acknowledge(2)
    #expect(order.isPending)
  }

  @Test func serviceSnapshotsRoundTripWithoutSendingBookmarksToTheWorker() throws {
    var services = SettingsWire.Services()
    services.parentBundleID = "local.FirrFixture"
    services.captureFolderPath = "/fixture/output"
    services.captureFolderError = "fixture failure"
    services.hasPendingScreenshot = true
    services.isCapturing = true
    services.storageSize = "111 KB"
    let snapshot = SettingsWire.Snapshot(services: services)
    let session = UUID()
    let envelope = SettingsWire.Envelope(session: session, payload: .hello(parentPID: 42, snapshot: snapshot))
    #expect(try SettingsWire.decode(JSONEncoder().encode(envelope), session: session) == envelope)
    let entries = SettingsPreferenceCatalog.entries(store: PreferenceStore(memory: [:]))
    #expect(!entries.contains { $0.name == "firr.captureFolderBookmark" })
    #expect(!SettingsPreferenceCatalog.apply(name: "firr.captureFolderBookmark", data: try encoded("untrusted"), entries: entries))
  }

  @Test func rejectedRequestSequenceNeverAdvancesTheCommitPosition() throws {
    var order = SettingsWire.RequestOrder()
    for invalid: UInt64 in [0, 2, UInt64.max] {
      #expect(throws: SettingsWire.Failure.outOfOrder) { try order.accept(invalid) }
      #expect(order.last == 0)
    }
    try order.accept(1)
    for invalid: UInt64 in [1, 3, UInt64.max] {
      #expect(throws: SettingsWire.Failure.outOfOrder) { try order.accept(invalid) }
      #expect(order.last == 1)
    }
    try order.accept(2)
    #expect(order.last == 2)
  }

  @Test func shortcutRequestsRequireKnownNamesRecordingAndExactCarbonValues() {
    let valid = SettingsWire.Shortcut.assigned(code: 90, modifiers: 0x1900)
    #expect(SettingsWire.acceptsShortcut(name: "firr.captureRegion", value: valid, recording: true))
    #expect(SettingsWire.acceptsShortcut(name: "firr.translateRegion", value: valid, recording: true))
    #expect(SettingsWire.acceptsShortcut(name: "popup", value: .cleared, recording: true))
    #expect(!SettingsWire.acceptsShortcut(name: "popup", value: valid, recording: false))
    #expect(!SettingsWire.acceptsShortcut(name: "arbitraryKey", value: .cleared, recording: true))
    for (code, flags) in [(-1, 256), (128, 256), (90, -1), (90, Int.max), (90, 0x400), (90, 0x200), (90, 0)] {
      #expect(!SettingsWire.acceptsShortcut(name: "popup", value: .assigned(code: code, modifiers: flags), recording: true))
    }
  }

  @Test func validationOverridesStayLimitedToIsolatedLocalBundles() {
    let arguments = ["Firr", "settings-process-validation", "isolate-pasteboard"]
    #expect(SettingsProcessRole.allowsPrototype(bundleIdentifier: "local.FirrValidation", arguments: arguments, testing: false, worker: false))
    for identifier: String? in [nil, "org.p0deje.Maccy", "com.thekarchan.Firr", "com.example.Firr"] {
      #expect(!SettingsProcessRole.allowsPrototype(bundleIdentifier: identifier, arguments: arguments, testing: false, worker: false))
    }
    for flags in [[], ["isolate-pasteboard"], ["settings-process-validation"]] {
      #expect(!SettingsProcessRole.allowsPrototype(bundleIdentifier: "local.FirrValidation", arguments: flags, testing: false, worker: false))
    }
    #expect(!SettingsProcessRole.allowsPrototype(bundleIdentifier: "local.FirrValidation", arguments: arguments, testing: true, worker: false))
    #expect(!SettingsProcessRole.allowsPrototype(bundleIdentifier: "local.FirrValidation", arguments: arguments, testing: false, worker: true))
  }

  @Test func ocrLineBreakSettingRoundTripsThroughTheSettingsCatalogAndWorkerSnapshot() throws {
    let store = PreferenceStore(memory: [:])
    let key = Preferences.Key(Preferences.Keys.ocrRemoveLineBreaks.name, default: false, store: store)
    let entries = SettingsPreferenceCatalog.entries(store: store)
    #expect(!Preferences[key])
    #expect(SettingsPreferenceCatalog.snapshot(entries)[key.name] != nil)
    #expect(SettingsPreferenceCatalog.apply(name: key.name, data: try encoded(true), entries: entries))
    #expect(Preferences[key])
    let mirror = PreferenceStore(memory: SettingsPreferenceCatalog.snapshot(entries))
    let mirroredKey = Preferences.Key(key.name, default: false, store: mirror)
    #expect(Preferences[mirroredKey])
    Preferences[mirroredKey] = false
    let mirroredEntries = SettingsPreferenceCatalog.entries(store: mirror)
    let updated = try #require(SettingsPreferenceCatalog.snapshot(mirroredEntries)[key.name])
    #expect(SettingsPreferenceCatalog.apply(name: key.name, data: updated, entries: entries))
    #expect(!Preferences[key])
    #expect(!SettingsPreferenceCatalog.apply(name: key.name, data: try encoded("invalid"), entries: entries))
    #expect(SettingsPreferenceCatalog.apply(name: key.name, data: nil, entries: entries))
    #expect(!Preferences[key])
  }

  @Test func annotationPinSettingRoundTripsAndDefaultsToWhileUsingFirr() throws {
    let store = PreferenceStore(memory: [:])
    let key = Preferences.Key(Preferences.Keys.annotationAlwaysOnTop.name, default: false, store: store)
    let entries = SettingsPreferenceCatalog.entries(store: store)
    #expect(!Preferences[key])
    #expect(SettingsPreferenceCatalog.apply(name: key.name, data: try encoded(true), entries: entries))
    let mirror = PreferenceStore(memory: SettingsPreferenceCatalog.snapshot(entries))
    let mirrored = Preferences.Key(key.name, default: false, store: mirror)
    #expect(Preferences[mirrored])
    Preferences[mirrored] = false
    let data = try #require(SettingsPreferenceCatalog.snapshot(SettingsPreferenceCatalog.entries(store: mirror))[key.name])
    #expect(SettingsPreferenceCatalog.apply(name: key.name, data: data, entries: entries))
    #expect(!Preferences[key])
    #expect(!SettingsPreferenceCatalog.apply(name: key.name, data: try encoded("invalid"), entries: entries))
  }

  @Test func zoomScrollDirectionSettingRoundTripsThroughSettingsCatalog() throws {
    let store = PreferenceStore(memory: [:])
    let key = Preferences.Key(Preferences.Keys.invertZoomScrollDirection.name, default: false, store: store)
    let entries = SettingsPreferenceCatalog.entries(store: store)
    #expect(!Preferences[key])
    #expect(SettingsPreferenceCatalog.apply(name: key.name, data: try encoded(true), entries: entries))
    let mirror = PreferenceStore(memory: SettingsPreferenceCatalog.snapshot(entries))
    let mirrored = Preferences.Key(key.name, default: false, store: mirror)
    #expect(Preferences[mirrored])
    Preferences[mirrored] = false
    let data = try #require(SettingsPreferenceCatalog.snapshot(SettingsPreferenceCatalog.entries(store: mirror))[key.name])
    #expect(SettingsPreferenceCatalog.apply(name: key.name, data: data, entries: entries))
    #expect(!Preferences[key])
    #expect(!SettingsPreferenceCatalog.apply(name: key.name, data: try encoded("invalid"), entries: entries))
  }

  @Test func catalogUsesAnIsolatedStoreAndRejectsUnknownOrInvalidValues() throws {
    let store = PreferenceStore(memory: [:])
    let entries = SettingsPreferenceCatalog.entries(store: store)
    let snapshot = SettingsPreferenceCatalog.snapshot(entries)
    #expect(snapshot.count == entries.count && Set(entries.map(\.name)).count == entries.count)
    #expect(snapshot["ignoreEvents"] != nil)
    let key = Preferences.Key("showTitle", default: true, store: store)
    #expect(SettingsPreferenceCatalog.apply(name: key.name, data: try encoded(false), entries: entries))
    #expect(!Preferences[key])
    #expect(!SettingsPreferenceCatalog.apply(name: key.name, data: Data([0xFF]), entries: entries))
    #expect(!Preferences[key])
    #expect(SettingsPreferenceCatalog.apply(name: key.name, data: nil, entries: entries))
    #expect(Preferences[key])
    for name in ["migrations", "numberOfUsages", "arbitraryKey"] {
      #expect(!SettingsPreferenceCatalog.apply(name: name, data: nil, entries: entries))
    }
    for (name, invalid) in [("historySize", 0), ("imageMaxHeight", 201), ("previewDelay", 199), ("firr.captureDelay", 4)] {
      let before = SettingsPreferenceCatalog.snapshot(entries)
      #expect(!SettingsPreferenceCatalog.apply(name: name, data: try encoded(invalid), entries: entries))
      #expect(SettingsPreferenceCatalog.snapshot(entries) == before)
    }
    #expect(SettingsPreferenceCatalog.apply(name: "firr.captureDelay", data: try encoded(5), entries: entries))
    #expect(SettingsPreferenceCatalog.apply(name: "firr.translationTargetLanguage", data: try encoded("en-US"), entries: entries))
    #expect(!SettingsPreferenceCatalog.apply(name: "firr.translationTargetLanguage", data: try encoded("fr-FR"), entries: entries))
  }

  @Test func oldAcknowledgementCannotReplaceANewerOptimisticEditOrReset() throws {
    let writes = Writes()
    let store = PreferenceStore(memory: ["test": try encoded(1)], onWrite: { writes.append($0, $1) })
    store.write(2, name: "test")
    store.write(3, name: "test")
    store.applySnapshot(["test": try encoded(2)], acknowledged: 1)
    #expect(store.read("test", fallback: 0) == 3)
    // Canonical rejection of the second edit returns the parent value, without an outbound feedback loop.
    store.applySnapshot(["test": try encoded(2)], acknowledged: 2)
    #expect(store.read("test", fallback: 0) == 2)
    store.remove("test")
    store.applySnapshot(["test": try encoded(2)], acknowledged: 2)
    #expect(store.read("test", fallback: 9) == 9)
    store.applySnapshot(["test": try encoded(1)], acknowledged: 3)
    #expect(store.read("test", fallback: 9) == 1)
    #expect(writes.count == 3)
  }

  @Test func disconnectRefusesOptimisticMutationAndAcknowledgementsCanRemoveKeys() throws {
    let store = PreferenceStore(memory: ["test": try encoded(4)], onWrite: { _, _ in nil })
    store.write(5, name: "test")
    store.remove("test")
    #expect(store.read("test", fallback: 0) == 4)
    store.applySnapshot([:], acknowledged: 0)
    #expect(store.read("test", fallback: 0) == 0)
    #expect(SettingsWorkerOutbox().send(.close) == nil)
  }

  @Test func anonymousPipesDeliverSmallFramesWithoutWaitingForABufferToFill() async throws {
    let incoming = Pipe(), outgoing = Pipe(), session = UUID()
    let host = SettingsPipe(input: incoming.fileHandleForReading, output: outgoing.fileHandleForWriting, session: session)
    let worker = SettingsPipe(input: outgoing.fileHandleForReading, output: incoming.fileHandleForWriting, session: session)
    defer { host.close(); worker.close() }
    host.start(); host.start(); worker.start() // Starting twice must not create two consumers.
    #expect(host.send(.show(request: 1)))
    #expect(try await receive(worker)?.payload == .show(request: 1))
    #expect(worker.send(.shown(request: 1)))
    #expect(try await receive(host)?.payload == .shown(request: 1))
  }

  @Test func EOFDrainsAllAcceptedMessagesBeforeEndingTheStream() async throws {
    let incoming = Pipe(), outgoing = Pipe(), session = UUID()
    let host = SettingsPipe(input: incoming.fileHandleForReading, output: outgoing.fileHandleForWriting, session: session)
    let worker = SettingsPipe(input: outgoing.fileHandleForReading, output: incoming.fileHandleForWriting, session: session)
    defer { host.close(); worker.close() }
    host.start(); worker.start()
    for sequence: UInt64 in 1...4 { #expect(worker.send(.request(sequence: sequence, operation: .recording(true)))) }
    worker.finishSending()
    #expect(!worker.send(.show(request: 1)))
    let received = try await withThrowingTaskGroup(of: [UInt64].self) { group in
      group.addTask {
        var sequences: [UInt64] = []
        for try await envelope in host.messages {
          if case .request(let sequence, _) = envelope.payload { sequences.append(sequence) }
        }
        return sequences
      }
      group.addTask { try await Task.sleep(for: .seconds(3)); throw TestFailure.timeout }
      defer { group.cancelAll() }
      return try await group.next() ?? []
    }
    #expect(received == [1, 2, 3, 4])
    // The reverse direction remains open until the explicit final acknowledgement.
    #expect(host.send(.goodbye))
    #expect(try await receive(worker)?.payload == .goodbye)
  }

  @Test func peerWriteFailureAndCloseDoNotCrashOrHangTheApplication() async throws {
    let incoming = Pipe(), outgoing = Pipe()
    let connection = SettingsPipe(input: incoming.fileHandleForReading, output: outgoing.fileHandleForWriting, session: UUID())
    defer { connection.close(); try? incoming.fileHandleForWriting.close() }
    connection.start()
    try outgoing.fileHandleForReading.close()
    #expect(connection.send(.show(request: 1)))
    do {
      _ = try await receive(connection)
      Issue.record("A broken sending endpoint must finish with an error")
    } catch is TestFailure { Issue.record("Broken-pipe error timed out") }
    catch { /* Expected EPIPE, with SIGPIPE suppressed on this descriptor only. */ }
    connection.close(); connection.close()
    #expect(!connection.send(.show(request: 1)))
  }

  @Test func blockedPeerCannotCreateAnUnboundedWriterQueue() throws {
    let incoming = Pipe(), outgoing = Pipe()
    let connection = SettingsPipe(input: incoming.fileHandleForReading, output: outgoing.fileHandleForWriting, session: UUID())
    defer { connection.close(); try? incoming.fileHandleForWriting.close(); try? outgoing.fileHandleForReading.close() }
    // Larger than the pipe capacity: the first write stalls while this peer deliberately does not read.
    let payload = SettingsWire.Payload.request(sequence: 1, operation: .preference(name: "test", value: Data(repeating: 7, count: 131_072)))
    for _ in 0..<SettingsWire.maximumBufferedMessages { #expect(connection.send(payload)) }
    #expect(!connection.send(payload))
    // Simulate the stalled peer exiting. F_SETNOSIGPIPE keeps this failure local to the connection.
    try outgoing.fileHandleForReading.close()
    connection.close()
  }

  @Test func cancellingAReadReleasesTheConnectionEvenWhenThePeerRemainsOpen() async throws {
    let incoming = Pipe(), outgoing = Pipe()
    var connection: SettingsPipe? = SettingsPipe(input: incoming.fileHandleForReading, output: outgoing.fileHandleForWriting, session: UUID())
    weak var released = connection
    defer { try? incoming.fileHandleForWriting.close(); try? outgoing.fileHandleForReading.close() }
    connection?.start()
    connection?.close()
    connection = nil
    for _ in 0..<200 {
      if released == nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(released == nil)
  }
}
