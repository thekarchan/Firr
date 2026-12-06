import Foundation
import os

nonisolated enum DiagnosticRole: String, Codable, Sendable { case app, ocrWorker, settingsWorker }

nonisolated struct DiagnosticEnvironment: Codable, Sendable {
  let appVersion: String
  let build: String
  let osVersion: String
  let architecture: String
}

nonisolated struct DiagnosticContext: Codable, Sendable, Equatable {
  var visibleWindows = 0
  var capturing = false
  var recognizing = false
  var pendingOCR = 0
  var activeHelpers = 0
  var clipboardMonitoring = false
  var captureEnabled = true
  var ocrEnabled = true
  var annotationEnabled = true
}

nonisolated struct DiagnosticSnapshot: Codable, Sendable {
  struct ProcessSample: Codable, Sendable {
    let role: DiagnosticRole
    let usage: DiagnosticResourceUsage
  }
  let time: Date
  let context: DiagnosticContext
  let processes: [ProcessSample]
}

nonisolated struct DiagnosticEvent: Codable, Sendable {
  enum Kind: String, Codable, Sendable {
    case session, error, activity, operation, resource, memoryWarning, memoryPressure, suppressed
  }
  var schema = 1
  var time: Date
  var session: UUID
  var kind: Kind
  var code: String
  var role: DiagnosticRole = .app
  var correlation: UUID?
  var failure: DiagnosticFailure?
  var measurements: [String: Double] = [:]
  var snapshot: DiagnosticSnapshot?
  var recentSamples: [DiagnosticSnapshot]?
  var environment: DiagnosticEnvironment?
  var ocr: OCRRecognitionDiagnostics?
}

/// One main-process writer. Pending work, individual records and daily disk use
/// are bounded independently; helpers report through their existing pipes.
nonisolated final class DiagnosticStore: @unchecked Sendable {
  static let retention: TimeInterval = 30 * 24 * 60 * 60
  private struct Inbox { var events: [DiagnosticEvent] = []; var dropped = 0; var scheduled = false }
  private let inbox = OSAllocatedUnfairLock(initialState: Inbox())
  private let queue: DispatchQueue
  let root: URL
  private let now: @Sendable () -> Date
  private let dailyLimit: Int
  private let pendingLimit: Int
  private let encoder: JSONEncoder
  private let decoder: JSONDecoder
  // The following state is owned by queue.
  private var lastMaintenance = Date.distantPast
  private var cappedDays: Set<String> = []
  private var lastStorageFailure = Date.distantPast
  private static let logger = Logger(subsystem: "com.thekarchan.Firr", category: "Diagnostics")

  init(root: URL, dailyLimit: Int = 2 * 1024 * 1024, pendingLimit: Int = 256,
       queue: DispatchQueue = DispatchQueue(label: "com.thekarchan.Firr.diagnostics", qos: .utility, autoreleaseFrequency: .workItem),
       now: @escaping @Sendable () -> Date = { Date() }) {
    self.root = root; self.dailyLimit = max(4096, dailyLimit); self.pendingLimit = max(1, pendingLimit)
    self.queue = queue; self.now = now
    encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
    decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
  }

  func append(_ event: DiagnosticEvent) {
    let schedule = inbox.withLock { state in
      if state.events.count < pendingLimit { state.events.append(event) } else { state.dropped += 1 }
      guard !state.scheduled else { return false }
      state.scheduled = true
      return true
    }
    if schedule { queue.async { self.drain() } }
  }

  func flush() async {
    await withCheckedContinuation { continuation in
      queue.async { self.drain(); continuation.resume() }
    }
  }
  func maintenance() {
    queue.async { do { try self.prepare(); try self.prune(at: self.now()) }
      catch { self.reportStorageFailure() } }
  }
  private func reportStorageFailure() {
    guard now().timeIntervalSince(lastStorageFailure) >= 60 else { return }
    lastStorageFailure = now()
    Self.logger.error("Local diagnostic storage is unavailable")
  }

  private func drain() {
    let batch = inbox.withLock { state -> ([DiagnosticEvent], Int) in
      let result = (state.events, state.dropped)
      state.events = []; state.dropped = 0; state.scheduled = false
      return result
    }
    do {
      try prepare()
      if now().timeIntervalSince(lastMaintenance) >= 3600 { try prune(at: now()) }
      for event in batch.0 { try write(event) }
      if batch.1 > 0 {
        try write(DiagnosticEvent(time: now(), session: batch.0.first?.session ?? UUID(),
          kind: .suppressed, code: "pending_limit", measurements: ["count": Double(batch.1)]))
      }
    } catch {
      reportStorageFailure()
    }
  }

  private func prepare() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let values = try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
    guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
  }

  private static let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
  }()

  private static func day(_ date: Date) -> String {
    let c = utcCalendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
  }

  private func files() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      .filter {
        let name = $0.lastPathComponent
        guard name.range(of: #"^\d{4}-\d{2}-\d{2}\.jsonl$"#, options: .regularExpression) != nil,
          let v = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return v.isRegularFile == true && v.isSymbolicLink != true
      }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  private func write(_ event: DiagnosticEvent) throws {
    guard event.time >= now().addingTimeInterval(-Self.retention), event.time <= now().addingTimeInterval(60) else { return }
    let day = Self.day(event.time)
    guard !cappedDays.contains(day) else { return }
    let file = root.appendingPathComponent(day + ".jsonl")
    if !FileManager.default.fileExists(atPath: file.path) {
      guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
        throw CocoaError(.fileWriteUnknown)
      }
    }
    let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
    var bounded = event
    var data = try encoder.encode(bounded) + Data([10])
    if data.count > 32 * 1024 {
      bounded.recentSamples = bounded.recentSamples.map { Array($0.suffix(8)) }
      data = try encoder.encode(bounded) + Data([10])
    }
    guard data.count <= 32 * 1024 else { return }
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    let size = try handle.seekToEnd()
    if size + UInt64(data.count) > UInt64(dailyLimit - 512) {
      let marker = DiagnosticEvent(time: now(), session: event.session, kind: .suppressed, code: "daily_size_limit")
      let bytes = try encoder.encode(marker) + Data([10])
      if size + UInt64(bytes.count) <= UInt64(dailyLimit) { try handle.write(contentsOf: bytes) }
      cappedDays.insert(day)
      return
    }
    try handle.write(contentsOf: data)
  }

  /// Runs on the writer queue, including export. The cutoff-day file is filtered
  /// by event time, so export is a rolling thirty days rather than thirty-one buckets.
  private func prune(at date: Date) throws {
    let cutoff = date.addingTimeInterval(-Self.retention)
    let firstDay = Self.day(cutoff)
    for file in try files() {
      let day = file.deletingPathExtension().lastPathComponent
      if day < firstDay { try FileManager.default.removeItem(at: file) }
      else if day == firstDay {
        let events = try read(file).filter { $0.time >= cutoff }
        let data = try events.reduce(into: Data()) { $0.append(try encoder.encode($1)); $0.append(10) }
        if data.isEmpty { try FileManager.default.removeItem(at: file) }
        else { try data.write(to: file, options: .atomic) }
      }
    }
    cappedDays = cappedDays.filter { $0 >= firstDay }
    lastMaintenance = date
  }

  private func read(_ file: URL) throws -> [DiagnosticEvent] {
    let size = (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
    guard size <= dailyLimit else { return [] }
    let data = try Data(contentsOf: file)
    return data.split(separator: 10).compactMap { line in
      guard line.count <= 32 * 1024 else { return nil }
      guard let event = try? decoder.decode(DiagnosticEvent.self, from: Data(line)), event.schema == 1 else { return nil }
      return event
    }
  }

  /// No user data or raw OS crash reports are gathered. ZIP creation is provided
  /// by Foundation file coordination and does not invoke a shell or upload data.
  func export(to destination: URL, environment: [String: String]) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      queue.async {
        do { try self.exportOnQueue(to: destination, environment: environment); continuation.resume() }
        catch { continuation.resume(throwing: error) }
      }
    }
  }

  private func exportOnQueue(to destination: URL, environment: [String: String]) throws {
    try prepare()
    drain()
    try prune(at: now())
    let staging = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-Diagnostics-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: staging.appendingPathComponent("logs"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: staging) }
    var counts: [String: Int] = [:], failures: [String: Int] = [:], peaks: [String: UInt64] = [:]
    var versions: Set<String> = []
    var appSamples = 0
    var errorCount = 0, warningCount = 0, mainPeak: UInt64 = 0, mainLifetimePeak: UInt64 = 0, workerPeak: UInt64 = 0
    let cutoff = now().addingTimeInterval(-Self.retention)
    for file in try files() {
      let events = try read(file).filter { $0.time >= cutoff && $0.time <= now() }
      var output = Data()
      for event in events {
        output.append(try encoder.encode(event)); output.append(10)
        counts[event.code, default: 0] += 1
        if event.kind == .error { errorCount += 1 }
        if let failure = event.failure {
          failures[(failure.source?.rawValue ?? "unknown") + ":" + failure.domain.rawValue + ":" + String(failure.code), default: 0] += 1
        }
        if let environment = event.environment { versions.insert(environment.appVersion + " (" + environment.build + ")") }
        if event.kind == .memoryWarning || event.kind == .memoryPressure { warningCount += 1 }
        for sample in event.snapshot?.processes ?? [] {
          peaks[sample.role.rawValue] = max(peaks[sample.role.rawValue] ?? 0, sample.usage.peakFootprintBytes)
          if sample.role == .app {
            appSamples += 1
            mainPeak = max(mainPeak, sample.usage.footprintBytes)
            mainLifetimePeak = max(mainLifetimePeak, sample.usage.peakFootprintBytes)
          }
          else { workerPeak = max(workerPeak, sample.usage.peakFootprintBytes) }
        }
      }
      if !output.isEmpty { try output.write(to: staging.appendingPathComponent("logs/" + file.lastPathComponent)) }
    }
    let format = ISO8601DateFormatter()
    let summary: [String: Any] = ["schema": 1, "retentionDays": 30, "errorEvents": errorCount,
      "windowFromUTC": format.string(from: cutoff), "exportedAtUTC": format.string(from: now()),
      "memoryWarningEvents": warningCount, "eventCounts": counts,
      "failuresByDomainAndCode": failures, "appVersionsObserved": versions.sorted(),
      "reportedLifetimePeaksByRoleBytes": peaks, "maximumReportedAppLifetimePeakBytes": mainLifetimePeak,
      "appSamplesObserved": appSamples,
      "maximumObservedAppFootprintBytes": mainPeak, "maximumReportedWorkerPeakBytes": workerPeak]
    try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys, .prettyPrinted])
      .write(to: staging.appendingPathComponent("summary.json"))
    try JSONSerialization.data(withJSONObject: environment, options: [.sortedKeys, .prettyPrinted])
      .write(to: staging.appendingPathComponent("environment.json"))
    let analysis = """
    Firr local diagnostics — last 30 days
    Error events: \(errorCount)
    Memory observations: \(warningCount)
    App resource samples: \(appSamples) (zero means app memory was not sampled)
    Maximum observed app physical footprint: \(String(format: "%.2f", Double(mainPeak) / 1_048_576)) MiB
    Maximum reported helper lifetime peak: \(String(format: "%.2f", Double(workerPeak) / 1_048_576)) MiB
    App versions observed: \(versions.sorted().joined(separator: ", "))
    Errors by domain/code: \(failures.sorted { $0.key < $1.key }.map { "\($0.key) × \($0.value)" }.joined(separator: "; "))
    Operation counts: \(counts.sorted { $0.value > $1.value }.prefix(10).map { "\($0.key) × \($0.value)" }.joined(separator: "; "))

    Read summary.json first, then correlate the timestamps, operation IDs,
    memory samples and helper roles in logs/. Idle-budget warnings include the
    preceding samples. High usage during image work can be temporary; these
    observations do not by themselves prove a leak or identify an allocation.
    Missing session-end records may mean a crash, forced quit, system shutdown
    or an exit before asynchronous logging finished.
    Suppression markers mean the bounded local log omitted additional events.
    No clipboard contents, recognized text, images, document names or file paths
    are recorded. This archive is created locally and is never uploaded by Firr.
    """
    try analysis.write(to: staging.appendingPathComponent("analysis.txt"), atomically: true, encoding: .utf8)
    var coordinationError: NSError?
    var writeError: (any Error)?
    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: staging, options: .forUploading, error: &coordinationError) { archive in
      do { try Data(contentsOf: archive, options: .mappedIfSafe).write(to: destination, options: .atomic) }
      catch { writeError = error }
    }
    if let error = coordinationError ?? (writeError as NSError?) { throw error }
  }
}
