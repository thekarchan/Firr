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
    let response = try await OCRWorkerPool.shared.runSession(
      executable: executable,
      arguments: ActionTiming.enabled ? ["profile-actions"] : [],
      input: data,
      diagnosticsToken: id,
      timeout: .seconds(90),
      priority: priority ?? (interactive ? .interactive : .background)
    )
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
    let response = try await OCRWorkerPool.shared.runSession(
      executable: executable,
      arguments: ActionTiming.enabled ? ["profile-actions"] : [],
      input: data,
      priority: .boxes
    )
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
  private let timeout: Duration?
  private let lock = NSLock()
  private var state = State()

  init(executable: URL, arguments: [String] = [], input: Data,
       diagnosticsToken: UUID = UUID(), timeout: Duration? = nil, onStart: (@Sendable (Int32) -> Void)? = nil) {
    self.input = input; self.onStart = onStart
    self.diagnosticsToken = diagnosticsToken
    self.timeout = timeout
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
    // Start the timeout only after acquiring the pool slot. Cancellation reaps
    // the child before allowing the next request to launch.
    guard let timeout else { return try await awaitResponse() }
    return try await withThrowingTaskGroup(of: OCRWorkerResponse.self) { group in
      group.addTask { try await self.awaitResponse() }
      group.addTask {
        try await Task.sleep(for: timeout)
        throw OCRWorkerFailure.timedOut
      }
      defer { group.cancelAll() }
      guard let response = try await group.next() else { throw CancellationError() }
      return response
    }
  }

  private func awaitResponse() async throws -> OCRWorkerResponse {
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

private nonisolated enum OCRWorkerSessionError: Error {
  case staleSession
}

/// Persistent worker session using length-prefixed JSON frames over stdin/stdout.
/// Keeps VisionKit / ANE model state warm across sequential requests while still
/// exiting automatically after an idle timeout or immediately on cancellation.
nonisolated final class OCRWorkerSession: @unchecked Sendable {
  private struct State {
    var launched = false
    var exited = false
    var closed = false
    var cancelled = false
    var exitStatus: Int32 = 0
    var requestCount = 0
    var activeRequestWasReused = false
    var buffer = Data()
    var pendingContinuation: CheckedContinuation<OCRWorkerResponse, Error>?
    var exitContinuations: [CheckedContinuation<Void, Never>] = []
    var lastUsage: DiagnosticResourceUsage?
    var lastFailure: DiagnosticFailure?
    var lastDiagnostics: OCRRecognitionDiagnostics?
  }

  let executable: URL
  let extraArguments: [String]
  let idleTimeoutSeconds: Double

  private let process = Process()
  private let inputPipe = Pipe(), outputPipe = Pipe()
  private let sessionToken = UUID()
  private let lock = NSLock()
  private var state = State()

  init(executable: URL, extraArguments: [String] = [], idleTimeoutSeconds: Double = 120) {
    self.executable = executable
    self.extraArguments = extraArguments
    self.idleTimeoutSeconds = idleTimeoutSeconds
    process.executableURL = executable
    process.arguments = extraArguments + [
      "--session",
      "--idle-timeout", String(idleTimeoutSeconds),
      "--parent-pid", String(getpid())
    ]
    process.standardInput = inputPipe
    process.standardOutput = outputPipe
    process.standardError = FileHandle.nullDevice
  }

  var isAlive: Bool {
    let valid = lock.withLock { state.launched && !state.exited && !state.closed && !state.cancelled }
    return valid && process.isRunning
  }

  var processIdentifier: Int32? {
    lock.withLock { state.launched ? process.processIdentifier : nil }
  }

  func matches(executable: URL, arguments: [String], idleTimeoutSeconds: Double) -> Bool {
    self.executable == executable && self.extraArguments == arguments && self.idleTimeoutSeconds == idleTimeoutSeconds
  }

  func send(_ input: Data, timeout: Duration? = nil) async throws -> OCRWorkerResponse {
    guard let timeout else { return try await awaitFrame(input) }
    return try await withThrowingTaskGroup(of: OCRWorkerResponse.self) { group in
      group.addTask { try await self.awaitFrame(input) }
      group.addTask {
        try await Task.sleep(for: timeout)
        throw OCRWorkerFailure.timedOut
      }
      defer { group.cancelAll() }
      guard let response = try await group.next() else { throw CancellationError() }
      return response
    }
  }

  private func awaitFrame(_ input: Data) async throws -> OCRWorkerResponse {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        dispatchFrame(input, continuation: continuation)
      }
    } onCancel: {
      self.cancel()
    }
  }

  private func dispatchFrame(_ input: Data, continuation: CheckedContinuation<OCRWorkerResponse, Error>) {
    var shouldLaunch = false
    let preflightError: (any Error)? = lock.withLock {
      if state.cancelled { return CancellationError() }
      if state.closed || state.exited {
        return state.requestCount > 0 ? OCRWorkerSessionError.staleSession : OCRWorkerFailure.unavailable
      }
      state.activeRequestWasReused = state.requestCount > 0
      state.requestCount += 1
      state.pendingContinuation = continuation
      if !state.launched { shouldLaunch = true }
      return nil
    }
    if let preflightError {
      continuation.resume(throwing: preflightError)
      return
    }

    if shouldLaunch {
      outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
        guard let self else { return }
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let n = Darwin.read(handle.fileDescriptor, &chunk, chunk.count)
        if n > 0 {
          self.received(Data(chunk.prefix(n)))
        } else if n == 0 {
          self.received(Data())
        } else if errno != EINTR && errno != EAGAIN {
          self.ioFailed(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
        }
      }
      process.terminationHandler = { [weak self] process in
        self?.terminated(process.terminationStatus)
      }
      do {
        guard fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try lock.withLock {
          if state.cancelled { throw CancellationError() }
          try process.run()
          state.launched = true
          LocalDiagnostics.shared.processStarted(pid: process.processIdentifier, token: sessionToken, role: .ocrWorker)
        }
      } catch {
        let cont: CheckedContinuation<OCRWorkerResponse, Error>? = lock.withLock {
          state.closed = true; state.exited = true
          let c = state.pendingContinuation; state.pendingContinuation = nil
          return c
        }
        cleanupPipes()
        cont?.resume(throwing: error)
        return
      }
    }

    do {
      try inputPipe.fileHandleForWriting.write(contentsOf: OCRWorkerWire.encodeFrame(input))
    } catch {
      ioFailed(error)
    }
  }

  private func received(_ data: Data) {
    if data.isEmpty {
      outputPipe.fileHandleForReading.readabilityHandler = nil
      let resolution: (CheckedContinuation<OCRWorkerResponse, Error>, any Error)? = lock.withLock {
        state.closed = true
        guard let cont = state.pendingContinuation else { return nil }
        state.pendingContinuation = nil
        if state.cancelled { return (cont, CancellationError()) }
        if state.activeRequestWasReused && state.buffer.isEmpty {
          return (cont, OCRWorkerSessionError.staleSession)
        }
        return (cont, state.exited && state.exitStatus != 0 ? OCRWorkerFailure.exited(state.exitStatus) : OCRWorkerFailure.invalidResponse)
      }
      if let (cont, err) = resolution { cont.resume(throwing: err) }
      return
    }

    enum Action {
      case none
      case oversized(CheckedContinuation<OCRWorkerResponse, Error>?)
      case frame(CheckedContinuation<OCRWorkerResponse, Error>, Data)
    }

    let action: Action = lock.withLock {
      guard !state.closed else { return .none }
      state.buffer.append(data)
      guard state.buffer.count >= OCRWorkerWire.frameHeaderBytes,
            let length = OCRWorkerWire.decodeFrameLength(state.buffer) else {
        return .none
      }
      guard length > 0, length <= OCRWorkerWire.maximumResponseBytes else {
        state.closed = true
        let cont = state.pendingContinuation; state.pendingContinuation = nil
        return .oversized(cont)
      }
      let total = OCRWorkerWire.frameHeaderBytes + length
      guard state.buffer.count >= total else { return .none }
      let start = state.buffer.startIndex
      let payload = Data(state.buffer[(start + OCRWorkerWire.frameHeaderBytes)..<(start + total)])
      state.buffer = state.buffer.count == total ? Data() : Data(state.buffer.dropFirst(total))
      guard let cont = state.pendingContinuation else { return .none }
      state.pendingContinuation = nil
      return .frame(cont, payload)
    }

    switch action {
    case .none:
      break
    case .oversized(let cont):
      stopRunningProcess()
      cont?.resume(throwing: OCRWorkerFailure.oversizedResponse)
    case .frame(let cont, let payload):
      let decoded = try? JSONDecoder().decode(OCRWorkerResponse.self, from: payload)
      lock.withLock {
        state.lastUsage = decoded?.resourceUsage
        state.lastFailure = decoded?.failure
        state.lastDiagnostics = decoded?.diagnostics
      }
      guard let response = decoded, response.version == OCRWorkerWire.version, !response.failed else {
        stopRunningProcess()
        cont.resume(throwing: OCRWorkerFailure.invalidResponse)
        return
      }
      cont.resume(returning: response)
    }
  }

  private func ioFailed(_ error: any Error) {
    let resolution: (CheckedContinuation<OCRWorkerResponse, Error>, any Error)? = lock.withLock {
      state.closed = true
      guard let cont = state.pendingContinuation else { return nil }
      state.pendingContinuation = nil
      if state.cancelled { return (cont, CancellationError()) }
      if state.activeRequestWasReused && state.buffer.isEmpty {
        return (cont, OCRWorkerSessionError.staleSession)
      }
      return (cont, error)
    }
    stopRunningProcess()
    if let (cont, err) = resolution { cont.resume(throwing: err) }
  }

  func cancel() {
    let cont: CheckedContinuation<OCRWorkerResponse, Error>? = lock.withLock {
      state.cancelled = true
      state.closed = true
      let c = state.pendingContinuation; state.pendingContinuation = nil
      return c
    }
    try? inputPipe.fileHandleForWriting.close()
    stopRunningProcess()
    scheduleForceKill()
    cont?.resume(throwing: CancellationError())
  }

  func terminateAndWait() async {
    let alreadyExited = lock.withLock {
      state.closed = true
      return !state.launched || state.exited
    }
    try? inputPipe.fileHandleForWriting.close()
    if alreadyExited {
      cleanupPipes()
      return
    }
    stopRunningProcess()
    scheduleForceKill()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let done = lock.withLock { () -> Bool in
        if state.exited { return true }
        state.exitContinuations.append(continuation)
        return false
      }
      if done { continuation.resume() }
    }
  }

  private func stopRunningProcess() {
    let running = lock.withLock { state.launched && !state.exited }
    if running && process.isRunning { process.terminate() }
  }

  private func scheduleForceKill() {
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
      guard let self else { return }
      self.lock.withLock {
        if self.state.launched && !self.state.exited && self.process.isRunning {
          kill(self.process.processIdentifier, SIGKILL)
        }
      }
    }
  }

  private func terminated(_ status: Int32) {
    let (pid, usage, failure, diagnostics, cancelled, pendingCont, wasReused, emptyBuf, exitConts) = lock.withLock {
      state.exited = true
      state.closed = true
      state.exitStatus = status
      let cont = state.pendingContinuation; state.pendingContinuation = nil
      let exits = state.exitContinuations; state.exitContinuations.removeAll()
      return (
        state.launched ? process.processIdentifier : nil,
        state.lastUsage,
        state.lastFailure,
        state.lastDiagnostics,
        state.cancelled,
        cont,
        state.activeRequestWasReused,
        state.buffer.isEmpty,
        exits
      )
    }
    cleanupPipes()
    if let pid {
      LocalDiagnostics.shared.processFinished(pid: pid, token: sessionToken, role: .ocrWorker,
        usage: usage, failure: failure, exitStatus: status, cancelled: cancelled, diagnostics: diagnostics)
    }
    if let pendingCont {
      if cancelled { pendingCont.resume(throwing: CancellationError()) }
      else if wasReused && emptyBuf { pendingCont.resume(throwing: OCRWorkerSessionError.staleSession) }
      else { pendingCont.resume(throwing: status == 0 ? OCRWorkerFailure.invalidResponse : OCRWorkerFailure.exited(status)) }
    }
    for exitCont in exitConts { exitCont.resume() }
  }

  private func cleanupPipes() {
    outputPipe.fileHandleForReading.readabilityHandler = nil
    process.terminationHandler = nil
    try? inputPipe.fileHandleForWriting.close()
    try? inputPipe.fileHandleForReading.close()
    try? outputPipe.fileHandleForReading.close()
    try? outputPipe.fileHandleForWriting.close()
  }
}

/// Shares the child-process slot across text extraction and editor text effects.
/// Retains one latest waiter per priority, keeps at most one warm OCR worker
/// session alive across active requests (auto-exiting after idle timeout), and
/// always reaps a cancelled child before another worker can use Vision.
actor OCRWorkerPool {
  enum Priority: Int, Sendable { case warmup, background, boxes, interactive }
  private struct SessionRequest: Sendable {
    let executable: URL
    let arguments: [String]
    let input: Data
    let timeout: Duration?
    let idleTimeoutSeconds: Double
  }
  private enum Work: Sendable {
    case operation(OCRWorkerOperation)
    case session(SessionRequest)
  }
  private struct Entry {
    let id: UUID
    let work: Work
    let priority: Priority
    let continuation: CheckedContinuation<OCRWorkerResponse, Error>
    let queuedAt = ContinuousClock.now
  }
  static let shared = OCRWorkerPool()
  private var running: Entry?
  private var runningTask: Task<Void, Never>?
  private var warmSession: OCRWorkerSession?
  private var invalidateAfterRun = false
  private var pending: [Entry] = []
  private let replacesOlderRequests: Bool
  private var receivedRealWork = false

  init(replacesOlderRequests: Bool = true) { self.replacesOlderRequests = replacesOlderRequests }

  var warmSessionPID: Int32? { warmSession?.isAlive == true ? warmSession?.processIdentifier : nil }

  func run(_ operation: OCRWorkerOperation, priority: Priority) async throws -> OCRWorkerResponse {
    try await enqueue(.operation(operation), priority: priority)
  }

  func runSession(executable: URL, arguments: [String] = [], input: Data,
                  diagnosticsToken: UUID = UUID(), timeout: Duration? = nil,
                  priority: Priority, idleTimeoutSeconds: Double = 120) async throws -> OCRWorkerResponse {
    let request = SessionRequest(executable: executable, arguments: arguments, input: input,
                                 timeout: timeout, idleTimeoutSeconds: idleTimeoutSeconds)
    return try await enqueue(.session(request), priority: priority)
  }

  func invalidateSession() async {
    if running != nil {
      invalidateAfterRun = true
      return
    }
    if let session = warmSession {
      warmSession = nil
      await session.terminateAndWait()
    }
  }

  private func enqueue(_ work: Work, priority: Priority) async throws -> OCRWorkerResponse {
    try Task.checkCancellation()
    let id = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        submit(Entry(id: id, work: work, priority: priority, continuation: continuation))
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
    if replacesOlderRequests, let running, running.priority.rawValue <= entry.priority.rawValue {
      cancelRunning(running)
    }
    for old in obsolete { old.continuation.resume(throwing: CancellationError()) }
    startNext()
  }

  private func cancel(_ id: UUID) {
    if let running, running.id == id {
      cancelRunning(running)
      return
    }
    if let index = pending.firstIndex(where: { $0.id == id }) {
      pending.remove(at: index).continuation.resume(throwing: CancellationError())
    }
  }

  private func cancelRunning(_ entry: Entry) {
    switch entry.work {
    case .operation(let op): op.cancel()
    case .session: runningTask?.cancel()
    }
  }

  private func startNext() {
    guard running == nil,
      let next = replacesOlderRequests ? pending.max(by: { $0.priority.rawValue < $1.priority.rawValue }) : pending.first else { return }
    pending.removeAll { $0.id == next.id }
    running = next
    invalidateAfterRun = false
    let queueMilliseconds = ActionTiming.milliseconds(since: next.queuedAt)
    let existingSession = warmSession
    warmSession = nil
    runningTask = Task {
      let (result, reusableSession) = await execute(next.work, existingSession: existingSession)
      finished(next.id, result: result, reusableSession: reusableSession, queueMilliseconds: queueMilliseconds)
    }
  }

  private func execute(_ work: Work, existingSession: OCRWorkerSession?) async -> (Result<OCRWorkerResponse, Error>, OCRWorkerSession?) {
    switch work {
    case .operation(let op):
      if let existingSession { await existingSession.terminateAndWait() }
      do { return (.success(try await op.response()), nil) }
      catch { return (.failure(error), nil) }

    case .session(let req):
      var session: OCRWorkerSession
      if let existingSession, existingSession.isAlive,
         existingSession.matches(executable: req.executable, arguments: req.arguments, idleTimeoutSeconds: req.idleTimeoutSeconds) {
        session = existingSession
      } else {
        if let existingSession { await existingSession.terminateAndWait() }
        session = OCRWorkerSession(executable: req.executable, extraArguments: req.arguments, idleTimeoutSeconds: req.idleTimeoutSeconds)
      }

      do {
        let response = try await session.send(req.input, timeout: req.timeout)
        if session.isAlive { return (.success(response), session) }
        await session.terminateAndWait()
        return (.success(response), nil)
      } catch OCRWorkerSessionError.staleSession where !Task.isCancelled {
        // The idle worker exited right as we reused it; respawn once cleanly.
        await session.terminateAndWait()
        let fresh = OCRWorkerSession(executable: req.executable, extraArguments: req.arguments, idleTimeoutSeconds: req.idleTimeoutSeconds)
        do {
          let response = try await fresh.send(req.input, timeout: req.timeout)
          if fresh.isAlive { return (.success(response), fresh) }
          await fresh.terminateAndWait()
          return (.success(response), nil)
        } catch {
          await fresh.terminateAndWait()
          return (.failure(error), nil)
        }
      } catch {
        await session.terminateAndWait()
        return (.failure(error), nil)
      }
    }
  }

  private func finished(_ id: UUID, result: Result<OCRWorkerResponse, Error>, reusableSession: OCRWorkerSession?, queueMilliseconds: Double) {
    guard let running, running.id == id else { return }
    self.running = nil
    self.runningTask = nil
    if let reusableSession {
      if invalidateAfterRun {
        Task { await reusableSession.terminateAndWait() }
      } else {
        self.warmSession = reusableSession
      }
    }
    invalidateAfterRun = false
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
