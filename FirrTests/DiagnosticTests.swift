import Foundation
import Testing
import os
@testable import Firr

@Suite(.serialized) struct DiagnosticTests {
  private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-DiagnosticTests-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
  private func event(_ date: Date, sequence: Int = 0) -> DiagnosticEvent {
    DiagnosticEvent(time: date, session: UUID(), kind: .operation, code: "test_event",
      measurements: ["sequence": Double(sequence)])
  }
  private func unzip(_ archive: URL, arguments: [String]) throws -> Data {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    process.arguments = arguments + [archive.path]
    process.standardOutput = output; process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    return data
  }
  private func contents(_ archive: URL, suffix: String) throws -> Data {
    let names = String(decoding: try unzip(archive, arguments: ["-Z1"]), as: UTF8.self).split(separator: "\n")
    let matches = names.filter { $0.hasSuffix(suffix) }
    try #require(!matches.isEmpty)
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    process.arguments = ["-p", archive.path] + matches.map(String.init)
    process.standardOutput = output; process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    return data
  }

  @Test func retentionFiltersTheExactRollingCutoffAndProducesAValidArchive() async throws {
    let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
    let start = clock.withLock { $0 }
    let store = DiagnosticStore(root: root.appendingPathComponent("logs"), now: { clock.withLock { $0 } })
    store.append(event(start)); await store.flush()
    clock.withLock { $0 = start.addingTimeInterval(1) }
    store.append(event(clock.withLock { $0 }, sequence: 1)); await store.flush()
    clock.withLock { $0 = start.addingTimeInterval(DiagnosticStore.retention + 1) }
    store.append(event(clock.withLock { $0 }, sequence: 2)); await store.flush()
    let archive = root.appendingPathComponent("report.zip")
    try await store.export(to: archive, environment: ["appVersion": "test"])
    let text = String(decoding: try contents(archive, suffix: ".jsonl"), as: UTF8.self)
    let records = text.split(separator: "\n")
    #expect(records.count == 2)
    #expect(!text.contains(#""sequence":0"#))
    #expect(text.contains(#""sequence":1"#) && text.contains(#""sequence":2"#))
    #expect(try contents(archive, suffix: "summary.json").count > 0)
    #expect(try contents(archive, suffix: "analysis.txt").count > 0)
    clock.withLock { $0 = $0.addingTimeInterval(DiagnosticStore.retention + 1) }
    store.maintenance(); await store.flush()
    #expect(try FileManager.default.contentsOfDirectory(at: store.root, includingPropertiesForKeys: nil).isEmpty)
  }

  @Test func errorsNeverPersistDescriptionsPathsOrArbitraryDomains() async throws {
    let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
    let secret = "private-ocr@example.invalid/Users/private/screenshot.png"
    let store = DiagnosticStore(root: root.appendingPathComponent("logs"))
    let error = NSError(domain: secret, code: 42, userInfo: [
      NSLocalizedDescriptionKey: secret, NSFilePathErrorKey: secret,
      NSUnderlyingErrorKey: NSError(domain: secret, code: 7)])
    #expect(DiagnosticFailure(error).underlyingDomain == .other && DiagnosticFailure(error).underlyingCode == 7)
    #expect(DiagnosticFailure(NSError(domain: "com.apple.Vision", code: 1)).domain == .vision)
    store.append(DiagnosticEvent(time: Date(), session: UUID(), kind: .error,
      code: "capture_failed", failure: DiagnosticFailure(error)))
    let archive = root.appendingPathComponent("report.zip")
    try await store.export(to: archive, environment: ["appVersion": "test"])
    let text = String(decoding: try contents(archive, suffix: ".jsonl"), as: UTF8.self)
    #expect(!text.contains(secret) && !text.contains("screenshot.png") && !text.contains("/Users/"))
    #expect(text.contains("Other") && text.contains("42") && text.contains("capture_failed"))
  }

  @Test func concurrentWritesRemainFramedAndPendingFloodsAreSummarized() async throws {
    let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
    let store = DiagnosticStore(root: root.appendingPathComponent("concurrent"), pendingLimit: 512)
    await withTaskGroup(of: Void.self) { group in
      for i in 0..<100 { group.addTask { store.append(event(Date(), sequence: i)) } }
    }
    await store.flush()
    let archive = root.appendingPathComponent("concurrent.zip")
    try await store.export(to: archive, environment: [:])
    let lines = try contents(archive, suffix: ".jsonl").split(separator: 10)
    #expect(lines.count == 100)
    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
    let numbers = try Set(lines.map { try decoder.decode(DiagnosticEvent.self, from: Data($0)).measurements["sequence"] })
    #expect(numbers.count == 100)

    let queue = DispatchQueue(label: "Firr.tests.suspended-diagnostics")
    queue.suspend()
    let bounded = DiagnosticStore(root: root.appendingPathComponent("bounded"), pendingLimit: 2, queue: queue)
    for i in 0..<20 { bounded.append(event(Date(), sequence: i)) }
    queue.resume()
    await bounded.flush()
    let boundedArchive = root.appendingPathComponent("bounded.zip")
    try await bounded.export(to: boundedArchive, environment: [:])
    let text = String(decoding: try contents(boundedArchive, suffix: ".jsonl"), as: UTF8.self)
    #expect(text.split(separator: "\n").count == 3)
    #expect(text.contains("pending_limit") && text.contains(#""count":18"#))
  }

  @Test func dailyLimitAndCorruptLinesDoNotBreakExport() async throws {
    let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
    let store = DiagnosticStore(root: root.appendingPathComponent("logs"), dailyLimit: 4096)
    for i in 0..<100 { store.append(event(Date(), sequence: i)) }
    await store.flush()
    let file = try #require(FileManager.default.contentsOfDirectory(at: store.root,
      includingPropertiesForKeys: nil).first { $0.pathExtension == "jsonl" })
    #expect((try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0 <= 4096)
    let archive = root.appendingPathComponent("report.zip")
    try await store.export(to: archive, environment: [:])
    #expect(String(decoding: try contents(archive, suffix: ".jsonl"), as: UTF8.self).contains("daily_size_limit"))
    let corrupted = root.appendingPathComponent("corrupted")
    let clean = DiagnosticStore(root: corrupted)
    clean.append(event(Date())); await clean.flush()
    let log = try #require(FileManager.default.contentsOfDirectory(at: corrupted, includingPropertiesForKeys: nil).first)
    let handle = try FileHandle(forWritingTo: log); try handle.seekToEnd()
    try handle.write(contentsOf: Data("not json\n".utf8)); try handle.close()
    try await clean.export(to: root.appendingPathComponent("corrupted.zip"), environment: [:])
  }

  @Test func symbolicLinksCannotPullUnrelatedFilesIntoTheArchive() async throws {
    let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
    let outside = root.appendingPathComponent("outside"); try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let linked = root.appendingPathComponent("linked")
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
    let store = DiagnosticStore(root: linked)
    do { try await store.export(to: root.appendingPathComponent("report.zip"), environment: [:]); Issue.record("Export followed a symbolic root") }
    catch { #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("report.zip").path)) }
  }

  private func sample(_ seconds: Double, mebibytes: UInt64, windows: Int = 0) -> DiagnosticSnapshot {
    DiagnosticSnapshot(time: Date(timeIntervalSince1970: 1_700_000_000 + seconds),
      context: DiagnosticContext(visibleWindows: windows), processes: [.init(role: .app,
        usage: DiagnosticResourceUsage(pid: 1, footprintBytes: mebibytes * 1_048_576,
          peakFootprintBytes: mebibytes * 1_048_576, userTimeTicks: 0, systemTimeTicks: 0))])
  }

  @Test func idleBudgetsWaitForQuietAndUseTheExpandedBudgetAfterActivity() {
    var idle = MemoryAnomalyDetector()
    for time in stride(from: 0.0, through: 45.0, by: 15) { #expect(idle.accept(sample(time, mebibytes: 50)) == nil) }
    #expect(idle.accept(sample(60, mebibytes: 50)) == "memory_idle_budget")
    #expect(idle.accept(sample(75, mebibytes: 50)) == nil)
    var expanded = MemoryAnomalyDetector()
    _ = expanded.accept(sample(0, mebibytes: 100, windows: 1))
    for time in stride(from: 15.0, through: 120.0, by: 15) { #expect(expanded.accept(sample(time, mebibytes: 50)) == nil) }
    var busy = MemoryAnomalyDetector()
    for time in stride(from: 0.0, through: 120.0, by: 15) { #expect(busy.accept(sample(time, mebibytes: 100, windows: 1)) == nil) }
    #expect(idle.recent.count <= 20)
  }

  @Test func resourceReportsUsePhysicalFootprintAndRejectMissingProcesses() throws {
    let usage = try #require(DiagnosticResourceUsage.read())
    #expect(usage.footprintBytes > 0 && usage.peakFootprintBytes >= usage.footprintBytes)
    #expect(DiagnosticResourceUsage.read(pid: -1) == nil)
  }

  @Test func sandboxedHelperReportsRoundTripAndRejectAnotherProcessIdentity() async throws {
    let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
    let store = DiagnosticStore(root: root.appendingPathComponent("logs"))
    let recorder = LocalDiagnostics(store: store)
    let usage = DiagnosticResourceUsage(pid: 123, footprintBytes: 12_345,
      peakFootprintBytes: 23_456, userTimeTicks: 0, systemTimeTicks: 0)
    let envelope = SettingsWire.Envelope(session: UUID(), payload: .request(sequence: 1, operation: .resourceUsage(usage)))
    let frame = try SettingsWire.encode(envelope)
    #expect(try SettingsWire.decode(Data(frame.dropFirst(4)), session: envelope.session) == envelope)
    recorder.setEnabled(true)
    recorder.observeProcess(pid: 456, role: .settingsWorker, reportedUsage: usage)
    recorder.observeProcess(pid: 123, role: .settingsWorker, reportedUsage: usage)
    await recorder.flush()
    let archive = root.appendingPathComponent("report.zip")
    try await store.export(to: archive, environment: [:])
    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
    let events = try contents(archive, suffix: ".jsonl").split(separator: 10)
      .map { try decoder.decode(DiagnosticEvent.self, from: Data($0)) }
    let reports = events.filter { $0.code == "helper_snapshot" }
    #expect(reports.count == 1)
    #expect(reports.first?.snapshot?.processes.first?.usage == usage)
    #expect(reports.first?.role == .settingsWorker)
  }

  @Test func pressurePersistsAnImmediateSampleAndDisablingStopsNewRecords() async throws {
    let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
    let store = DiagnosticStore(root: root.appendingPathComponent("logs"))
    let recorder = LocalDiagnostics(store: store)
    recorder.setEnabled(true)
    recorder.sample(context: DiagnosticContext())
    await recorder.flush()
    recorder.pressure(critical: true)
    await recorder.flush()
    recorder.setEnabled(false)
    await recorder.flush()
    let before = root.appendingPathComponent("before.zip")
    try await store.export(to: before, environment: [:])
    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
    let events = try contents(before, suffix: ".jsonl").split(separator: 10)
      .map { try decoder.decode(DiagnosticEvent.self, from: Data($0)) }
    #expect(events.filter { $0.kind == .resource }.count == 2)
    #expect(events.contains { $0.kind == .memoryPressure && $0.code == "memory_pressure_critical" })
    recorder.error(NSError(domain: NSCocoaErrorDomain, code: 4), component: .storage)
    recorder.pressure(critical: false)
    await recorder.flush()
    let after = root.appendingPathComponent("after.zip")
    try await store.export(to: after, environment: [:])
    #expect(try contents(after, suffix: ".jsonl").split(separator: 10).count == events.count)
  }

  @Test @MainActor func dispatchPressureCallbackHopsToMainActorBeforeRecording() async throws {
    let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
    let store = DiagnosticStore(root: root.appendingPathComponent("logs"))
    let recorder = LocalDiagnostics(store: store)
    recorder.setEnabled(true)
    // A real utility-queue source exercises the same callback boundary without
    // imposing memory pressure on the user's other applications.
    let source = DispatchSource.makeUserDataAddSource(queue: .global(qos: .utility))
    defer { source.cancel() }
    await withCheckedContinuation { continuation in
      source.setEventHandler(handler: DiagnosticController.pressureEventHandler {
        MainActor.preconditionIsolated()
        recorder.pressure(critical: true)
        continuation.resume()
      })
      source.resume()
      source.add(data: 1)
    }
    await recorder.flush()
    let archive = root.appendingPathComponent("report.zip")
    try await store.export(to: archive, environment: [:])
    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
    let events = try contents(archive, suffix: ".jsonl").split(separator: 10)
      .map { try decoder.decode(DiagnosticEvent.self, from: Data($0)) }
    #expect(events.contains { $0.code == "memory_pressure_critical" && $0.kind == .memoryPressure })
    #expect(events.contains { $0.kind == .resource && $0.snapshot?.processes.first?.role == .app })
  }

  @Test func engineMetadataAndNestedStagesCoalesceWithoutContent() async throws {
    let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
    let store = DiagnosticStore(root: root.appendingPathComponent("logs"))
    let recorder = LocalDiagnostics(store: store); recorder.setEnabled(true)
    let id = UUID()
    recorder.timing(.ocrDiagnostics(id, .init(primary: .liveText, engine: .vision, fallbackReason: .empty)))
    recorder.timing(.ocr(id, "capture", 2))
    recorder.timing(.ocr(id, "analyze", 10))
    recorder.timing(.ocr(id, "perform", 20))
    recorder.timing(.ocr(id, "private-transcript", 7))
    recorder.timing(.ocr(id, "complete", 35))
    await recorder.flush()
    let archive = root.appendingPathComponent("report.zip")
    try await store.export(to: archive, environment: [:])
    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
    let events = try contents(archive, suffix: ".jsonl").split(separator: 10)
      .map { try decoder.decode(DiagnosticEvent.self, from: Data($0)) }
    let completed = try #require(events.first { $0.code == "ocr_complete" })
    #expect(completed.ocr == .init(primary: .liveText, engine: .vision, fallbackReason: .empty))
    #expect(completed.measurements["analyze"] == 10 && completed.measurements["perform"] == 20)
    #expect(completed.measurements["private-transcript"] == nil)
    #expect(events.filter { $0.correlation == id }.count == 1)
  }

}
