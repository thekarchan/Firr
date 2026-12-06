import Foundation
import Darwin
import CoreGraphics

nonisolated enum OCRWorkerClient {
  private static let sensitivePool = OCRWorkerPool(replacesOlderRequests: false)
  @concurrent static func detectSensitive(image: CGImage) async throws -> SensitiveTextDetection {
    try Task.checkCancellation()
    guard let executable = Bundle.main.url(forAuxiliaryExecutable: "FirrOCRWorker") else {
      throw OCRWorkerFailure.unavailable
    }
    let startedAt = ContinuousClock.now
    defer { ActionTiming.record("privacy.sensitive.worker", from: startedAt) }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-sensitive-\(UUID().uuidString).tiff")
    defer { try? FileManager.default.removeItem(at: url) }
    try await OCRService.prepare(image: image, at: url)
    let request = OCRWorkerRequest(imagePath: url.path, languages: [], parentPID: getpid(), sensitiveText: true)
    let input = try JSONEncoder().encode(request)
    guard input.count <= OCRWorkerWire.maximumRequestBytes else { throw OCRWorkerFailure.invalidRequest }
    let operation = OCRWorkerOperation(executable: executable, arguments: ActionTiming.enabled ? ["profile-actions"] : [], input: input)
    // Bound model memory to one sensitive worker. Each editor owns its waiter;
    // another editor or OCR request cannot silently cancel its privacy review.
    let response = try await sensitivePool.run(operation, priority: .interactive)
    try Task.checkCancellation()
    return try sensitiveDetection(from: response, size: CGSize(width: image.width, height: image.height))
  }

  static func sensitiveDetection(from response: OCRWorkerResponse, size: CGSize) throws -> SensitiveTextDetection {
    guard response.version == OCRWorkerWire.version, !response.failed,
      let regions = response.sensitiveRegions, let unlocated = response.unlocatedCount, unlocated >= 0 else {
      throw OCRWorkerFailure.invalidResponse
    }
    let bounds = CGRect(origin: .zero, size: size)
    let candidates = try regions.map { region in
      let box = region.box
      guard [box.x, box.y, box.width, box.height].allSatisfy(\.isFinite),
        box.width > 0, box.height > 0, region.confidence.isFinite, (0...1).contains(region.confidence) else {
        throw OCRWorkerFailure.invalidResponse
      }
      let rect = CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
      guard bounds.contains(rect) else { throw OCRWorkerFailure.invalidResponse }
      return PrivacyRedactionCandidate(rect: rect, confidence: region.confidence, isIncluded: true)
    }
    return SensitiveTextDetection(candidates: candidates, unlocatedCount: unlocated,
      diagnostics: response.diagnostics, timings: response.timings)
  }

  @concurrent static func recognize(url: URL, languages: [String], id: UUID = UUID(), interactive: Bool = true, visionOnly: Bool = false,
                                   lineBreakMode: String? = nil,
                                   priority: OCRWorkerPool.Priority? = nil) async throws -> String {
    try Task.checkCancellation()
    guard url.isFileURL, let executable = Bundle.main.url(forAuxiliaryExecutable: "FirrOCRWorker") else {
      throw OCRWorkerFailure.unavailable
    }
    let startedAt = ContinuousClock.now
    defer { ActionTiming.record("ocr.worker", from: startedAt) }
    let request = OCRWorkerRequest(imagePath: url.path, languages: languages, parentPID: getpid(), detectBoxes: false, visionOnly: visionOnly, lineBreakMode: lineBreakMode)
    let data = try JSONEncoder().encode(request)
    guard data.count <= OCRWorkerWire.maximumRequestBytes else { throw OCRWorkerFailure.invalidRequest }
    let operation = OCRWorkerOperation(executable: executable, arguments: ActionTiming.enabled ? ["profile-actions"] : [], input: data,
      diagnosticsToken: id)
    let response = try await OCRWorkerPool.shared.run(operation, priority: priority ?? (interactive ? .interactive : .background))
    try Task.checkCancellation()
    let elapsed = ActionTiming.milliseconds(since: startedAt)
    if let diagnostics = response.diagnostics { ActionTiming.ocrDiagnostics(id: id, diagnostics: diagnostics) }
    let timings = response.timings ?? [:]
    for (stage, milliseconds) in timings { ActionTiming.ocr(id: id, stage: stage, milliseconds: milliseconds) }
    if let transport = launchIPCMilliseconds(elapsed: elapsed, timings: timings) {
      ActionTiming.ocr(id: id, stage: "launchIPC", milliseconds: transport)
    }
    guard let text = response.text else { throw OCRWorkerFailure.invalidResponse }
    return text
  }

  /// Engine spans overlap (for example, perform is inside recognize). Subtract
  /// only the worker's complete processing interval and its separate pool wait.
  nonisolated static func launchIPCMilliseconds(elapsed: Double, timings: [String: Double]) -> Double? {
    guard let worker = timings["workerTotal"], let queue = timings["workerQueue"],
      [elapsed, worker, queue].allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
    return max(0, elapsed - worker - queue)
  }

  @concurrent static func detectBoxes(url: URL) async throws -> [TextBoundingBox] {
    try Task.checkCancellation()
    guard url.isFileURL, let executable = Bundle.main.url(forAuxiliaryExecutable: "FirrOCRWorker") else {
      throw OCRWorkerFailure.unavailable
    }
    let startedAt = ContinuousClock.now
    defer { ActionTiming.record("ocr.worker.boxes", from: startedAt) }
    let request = OCRWorkerRequest(imagePath: url.path, languages: [], parentPID: getpid(), detectBoxes: true)
    let data = try JSONEncoder().encode(request)
    guard data.count <= OCRWorkerWire.maximumRequestBytes else { throw OCRWorkerFailure.invalidRequest }
    let operation = OCRWorkerOperation(executable: executable, arguments: ActionTiming.enabled ? ["profile-actions"] : [], input: data)
    let response = try await OCRWorkerPool.shared.run(operation, priority: .boxes)
    try Task.checkCancellation()
    return response.boxes ?? []
  }
}

/// Process and pipe callbacks may arrive on different queues. All mutable state
/// is locked; completion waits for both EOF and process exit, exactly once.
nonisolated final class OCRWorkerOperation: @unchecked Sendable {
  private struct State {
    var continuation: CheckedContinuation<OCRWorkerResponse, Error>?
    var launched = false
    var exited = false
    var eof = false
    var finished = false
    var cancelled = false
    var status: Int32 = 0
    var output = Data()
    var failure: (any Error)?
  }
  private struct Completion {
    let continuation: CheckedContinuation<OCRWorkerResponse, Error>
    let output: Data
    let failure: (any Error)?
    let status: Int32
    let cancelled: Bool
    let pid: Int32?
  }
  private let process = Process()
  private let inputPipe = Pipe(), outputPipe = Pipe()
  private let input: Data
  private let onStart: (@Sendable (Int32) -> Void)?
  private let diagnosticsToken: UUID
  private let lock = NSLock()
  private var state = State()

  init(executable: URL, arguments: [String] = [], input: Data,
       diagnosticsToken: UUID = UUID(), onStart: (@Sendable (Int32) -> Void)? = nil) {
    self.input = input; self.onStart = onStart
    self.diagnosticsToken = diagnosticsToken
    process.executableURL = executable
    process.arguments = arguments
    process.standardInput = inputPipe
    process.standardOutput = outputPipe
    process.standardError = FileHandle.nullDevice
  }

  func value() async throws -> String {
    let res = try await response()
    guard let text = res.text else { throw OCRWorkerFailure.invalidResponse }
    return text
  }

  func response() async throws -> OCRWorkerResponse {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { start($0) }
    } onCancel: { self.cancel() }
  }

  private func start(_ continuation: CheckedContinuation<OCRWorkerResponse, Error>) {
    lock.withLock { state.continuation = continuation }
    outputPipe.fileHandleForReading.readabilityHandler = { [self] handle in
      do { received(try handle.read(upToCount: 64 * 1024) ?? Data()) }
      catch { readFailed(error) }
    }
    process.terminationHandler = { [self] process in terminated(process.terminationStatus) }
    do {
      // Prevent an early child exit from delivering SIGPIPE to the application.
      guard fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      try lock.withLock {
        if state.cancelled { throw CancellationError() }
        try process.run()
        state.launched = true
        LocalDiagnostics.shared.processStarted(pid: process.processIdentifier, token: diagnosticsToken, role: .ocrWorker)
      }
      onStart?(process.processIdentifier)
      do {
        try inputPipe.fileHandleForWriting.write(contentsOf: input)
        try inputPipe.fileHandleForWriting.close()
      } catch { readFailed(error) }
    } catch {
      lock.withLock { state.failure = error; state.exited = true; state.eof = true }
      finishIfReady()
    }
  }

  private func received(_ data: Data) {
    let shouldStop = lock.withLock {
      guard !state.finished else { return false }
      if data.isEmpty { state.eof = true; return false }
      guard state.output.count <= OCRWorkerWire.maximumResponseBytes - data.count else {
        state.failure = OCRWorkerFailure.oversizedResponse
        return true
      }
      state.output.append(data)
      return false
    }
    if data.isEmpty { outputPipe.fileHandleForReading.readabilityHandler = nil }
    if shouldStop { stopRunningProcess() }
    finishIfReady()
  }

  private func readFailed(_ error: any Error) {
    lock.withLock {
      if !state.finished { state.failure = error; state.eof = true }
    }
    stopRunningProcess()
    finishIfReady()
  }

  private func terminated(_ status: Int32) {
    lock.withLock { state.exited = true; state.status = status }
    finishIfReady()
  }

  func cancel() {
    lock.withLock { state.cancelled = true }
    stopRunningProcess()
    // Framework work may be waiting in a system service. A cancelled child must
    // not hold the latest request behind an unbounded termination wait.
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
      guard let self else { return }
      self.lock.withLock {
        if self.state.cancelled && self.state.launched && !self.state.exited && self.process.isRunning {
          kill(self.process.processIdentifier, SIGKILL)
        }
      }
    }
  }

  private func stopRunningProcess() {
    let running = lock.withLock { state.launched && !state.exited && !state.finished }
    if running && process.isRunning { process.terminate() }
  }

  private func finishIfReady() {
    let completion: Completion? = lock.withLock {
      guard state.exited, state.eof, !state.finished, let continuation = state.continuation else { return nil }
      state.finished = true; state.continuation = nil
      let completion = Completion(continuation: continuation, output: state.output, failure: state.failure,
                                  status: state.status, cancelled: state.cancelled,
                                  pid: state.launched ? process.processIdentifier : nil)
      state.output = Data()
      return completion
    }
    guard let completion else { return }
    outputPipe.fileHandleForReading.readabilityHandler = nil
    process.terminationHandler = nil
    try? inputPipe.fileHandleForWriting.close()
    try? inputPipe.fileHandleForReading.close()
    try? outputPipe.fileHandleForReading.close()
    try? outputPipe.fileHandleForWriting.close()
    let diagnosticResponse = try? JSONDecoder().decode(OCRWorkerResponse.self, from: completion.output)
    if let pid = completion.pid {
      LocalDiagnostics.shared.processFinished(pid: pid, token: diagnosticsToken, role: .ocrWorker,
        usage: diagnosticResponse?.resourceUsage, failure: diagnosticResponse?.failure,
        exitStatus: completion.status, cancelled: completion.cancelled, diagnostics: diagnosticResponse?.diagnostics)
    } else if let failure = completion.failure { LocalDiagnostics.shared.error(failure, component: .ocr) }
    if completion.cancelled { completion.continuation.resume(throwing: CancellationError()); return }
    if let failure = completion.failure { completion.continuation.resume(throwing: failure); return }
    guard completion.status == 0 else {
      completion.continuation.resume(throwing: OCRWorkerFailure.exited(completion.status)); return
    }
    do {
      guard let response = diagnosticResponse, response.version == OCRWorkerWire.version, !response.failed else {
        throw OCRWorkerFailure.invalidResponse
      }
      completion.continuation.resume(returning: response)
    } catch { completion.continuation.resume(throwing: OCRWorkerFailure.invalidResponse) }
  }
}

/// Shares the child-process slot across text extraction and editor text effects.
/// Retains one latest waiter per priority, and always reaps a cancelled child
/// before another worker can use Vision. No worker or recognizer stays idle.
actor OCRWorkerPool {
  enum Priority: Int, Sendable { case warmup, background, boxes, interactive }
  private struct Entry {
    let id: UUID
    let operation: OCRWorkerOperation
    let priority: Priority
    let continuation: CheckedContinuation<OCRWorkerResponse, Error>
    let queuedAt = ContinuousClock.now
  }
  static let shared = OCRWorkerPool()
  private var running: Entry?
  private var pending: [Entry] = []
  private let replacesOlderRequests: Bool
  private var receivedRealWork = false

  init(replacesOlderRequests: Bool = true) { self.replacesOlderRequests = replacesOlderRequests }

  func run(_ operation: OCRWorkerOperation, priority: Priority) async throws -> OCRWorkerResponse {
    try Task.checkCancellation()
    let id = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        submit(Entry(id: id, operation: operation, priority: priority, continuation: continuation))
      }
    } onCancel: {
      Task { await self.cancel(id) }
    }
  }

  private func submit(_ entry: Entry) {
    // Do not enqueue speculative model loading after any real request, even if
    // that request already completed during the launch delay.
    if entry.priority == .warmup && receivedRealWork {
      entry.continuation.resume(throwing: CancellationError())
      return
    }
    if entry.priority != .warmup { receivedRealWork = true }
    let obsolete = replacesOlderRequests ? pending.filter { $0.priority.rawValue <= entry.priority.rawValue } : []
    if replacesOlderRequests { pending.removeAll { $0.priority.rawValue <= entry.priority.rawValue } }
    pending.append(entry)
    if replacesOlderRequests, let running, running.priority.rawValue <= entry.priority.rawValue { running.operation.cancel() }
    for old in obsolete { old.continuation.resume(throwing: CancellationError()) }
    startNext()
  }

  private func cancel(_ id: UUID) {
    if running?.id == id { running?.operation.cancel(); return }
    if let index = pending.firstIndex(where: { $0.id == id }) {
      pending.remove(at: index).continuation.resume(throwing: CancellationError())
    }
  }

  private func startNext() {
    guard running == nil,
      let next = replacesOlderRequests ? pending.max(by: { $0.priority.rawValue < $1.priority.rawValue }) : pending.first else { return }
    pending.removeAll { $0.id == next.id }
    running = next
    let queueMilliseconds = ActionTiming.milliseconds(since: next.queuedAt)
    Task {
      let result: Result<OCRWorkerResponse, Error>
      do { result = .success(try await next.operation.response()) }
      catch { result = .failure(error) }
      finished(next.id, result: result, queueMilliseconds: queueMilliseconds)
    }
  }

  private func finished(_ id: UUID, result: Result<OCRWorkerResponse, Error>, queueMilliseconds: Double) {
    guard let running, running.id == id else { return }
    self.running = nil
    let measured = result.map { response in
      var timings = response.timings ?? [:]
      timings["workerQueue"] = queueMilliseconds
      return OCRWorkerResponse(text: response.text, boxes: response.boxes, failed: response.failed, timings: timings,
        sensitiveRegions: response.sensitiveRegions, unlocatedCount: response.unlocatedCount,
        resourceUsage: response.resourceUsage, failure: response.failure, diagnostics: response.diagnostics)
    }
    running.continuation.resume(with: measured)
    startNext()
  }
}
