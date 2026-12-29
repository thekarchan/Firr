import Foundation
import Dispatch
import Darwin
import ImageIO

@main struct OCRWorkerMain {
  static func main() async {
    let args = CommandLine.arguments
    if args.contains("--session") {
      let idleTimeout = parseDoubleArg("--idle-timeout", in: args) ?? 120
      let clampedTimeout = min(max(idleTimeout, 0.1), 600)
      let explicitParentPID = parseInt32Arg("--parent-pid", in: args)
      await runSession(idleTimeoutSeconds: clampedTimeout, parentPID: explicitParentPID)
      return
    }
    await runSingleShot()
  }

  private static func runSingleShot() async {
    do {
      var data = Data()
      while let chunk = try FileHandle.standardInput.read(upToCount: 4096), !chunk.isEmpty {
        guard data.count <= OCRWorkerWire.maximumRequestBytes - chunk.count else { throw OCRWorkerFailure.invalidRequest }
        data.append(chunk)
      }
      let request = try decodeAndValidate(data)
      // An application quit/crash must not leave a recognizer behind.
      let parent = watchParent(request.parentPID)
      defer { parent.cancel() }
      guard getppid() == request.parentPID else { throw CancellationError() }
      let measured = try await execute(request)
      try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(measured))
    } catch {
      // Recognition content and file paths never go to diagnostic output.
      if let data = try? JSONEncoder().encode(OCRWorkerResponse(text: nil, failed: true,
        resourceUsage: DiagnosticResourceUsage.read(), failure: DiagnosticFailure(error))) {
        try? FileHandle.standardOutput.write(contentsOf: data)
      }
      exit(1)
    }
  }

  /// Persistent session loop: keeps VisionKit / ANE model state warm across
  /// sequential requests and exits cleanly once idle, on EOF, or on error.
  private static func runSession(idleTimeoutSeconds: Double, parentPID: Int32?) async {
    var parentMonitor: (any DispatchSourceProcess)?
    if let parentPID, parentPID > 1, parentPID == getppid() {
      parentMonitor = watchParent(parentPID)
    }
    defer { parentMonitor?.cancel() }

    // Prevent a closed stdout pipe from killing the worker with SIGPIPE before cleanup.
    signal(SIGPIPE, SIG_IGN)

    while true {
      guard let header = readFrameHeader(timeoutSeconds: idleTimeoutSeconds) else {
        // Clean EOF or idle timeout — exit quietly with 0.
        exit(0)
      }
      guard let length = OCRWorkerWire.decodeFrameLength(header),
            length > 0, length <= OCRWorkerWire.maximumRequestBytes,
            let payload = readExact(fd: STDIN_FILENO, count: length) else {
        exit(1)
      }
      do {
        let request = try decodeAndValidate(payload)
        if parentMonitor == nil {
          parentMonitor = watchParent(request.parentPID)
        }
        guard getppid() == request.parentPID else { exit(0) }
        _ = OCRRecognitionPipeline.consumeDetachedTimeout()
        let measured = try await execute(request)
        let encoded = try JSONEncoder().encode(measured)
        guard writeAll(fd: STDOUT_FILENO, data: OCRWorkerWire.encodeFrame(encoded)) else {
          exit(0)
        }
        // If layout refinement timed out with a background Vision task still
        // running, exit cleanly after delivering the transcript so no blocked
        // framework work lingers in this worker.
        if OCRRecognitionPipeline.consumeDetachedTimeout() {
          exit(0)
        }
      } catch {
        if let encoded = try? JSONEncoder().encode(OCRWorkerResponse(text: nil, failed: true,
          resourceUsage: DiagnosticResourceUsage.read(), failure: DiagnosticFailure(error))) {
          _ = writeAll(fd: STDOUT_FILENO, data: OCRWorkerWire.encodeFrame(encoded))
        }
        exit(1)
      }
    }
  }

  private static func decodeAndValidate(_ data: Data) throws -> OCRWorkerRequest {
    let request = try JSONDecoder().decode(OCRWorkerRequest.self, from: data)
    guard request.version == OCRWorkerWire.version, request.imagePath.hasPrefix("/"),
          request.parentPID > 1, request.parentPID == getppid(),
          !(request.detectBoxes && request.sensitiveText == true) else { throw OCRWorkerFailure.invalidRequest }
    return request
  }

  private static func execute(_ request: OCRWorkerRequest) async throws -> OCRWorkerResponse {
    let processingStart = ContinuousClock.now
    let response: OCRWorkerResponse
    if request.sensitiveText == true {
      let url = URL(fileURLWithPath: request.imagePath)
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw OCRWorkerFailure.invalidRequest }
      let result = try await SensitiveTextDetector.detect(image: image)
      let regions = result.candidates.map { candidate in
        SensitiveTextRegion(box: .init(x: candidate.rect.minX, y: candidate.rect.minY,
          width: candidate.rect.width, height: candidate.rect.height), confidence: candidate.confidence)
      }
      response = OCRWorkerResponse(text: nil, timings: result.timings, sensitiveRegions: regions,
        unlocatedCount: result.unlocatedCount, diagnostics: result.diagnostics)
    } else if request.detectBoxes {
      response = try await VisionRecognition.detectBoxesMeasured(url: URL(fileURLWithPath: request.imagePath))
    } else {
      response = try await VisionRecognition.recognizeMeasured(url: URL(fileURLWithPath: request.imagePath), languages: request.languages, visionOnly: request.visionOnly == true, lineBreakMode: request.lineBreakMode ?? "auto")
    }
    var timings = response.timings ?? [:]
    timings["workerTotal"] = ActionTiming.milliseconds(since: processingStart)
    return OCRWorkerResponse(text: response.text, html: response.html, boxes: response.boxes, failed: response.failed, timings: timings,
      sensitiveRegions: response.sensitiveRegions, unlocatedCount: response.unlocatedCount,
      resourceUsage: DiagnosticResourceUsage.read(), diagnostics: response.diagnostics)
  }

  private static func watchParent(_ pid: Int32) -> any DispatchSourceProcess {
    let parent = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
    parent.setEventHandler(handler: exitAfterParent)
    parent.resume()
    return parent
  }

  private static func readFrameHeader(timeoutSeconds: Double) -> Data? {
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int64(timeoutSeconds * 1000)))
    while true {
      let remaining = ContinuousClock.now.duration(to: deadline)
      let remainingMs = Int32(max(0, remaining.components.seconds * 1000 + remaining.components.attoseconds / 1_000_000_000_000_000))
      if remainingMs <= 0 { return nil }
      var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
      let ready = poll(&pfd, 1, remainingMs)
      if ready == 0 { return nil } // Idle timeout
      if ready < 0 {
        if errno == EINTR { continue }
        return nil
      }
      if (pfd.revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
        return readExact(fd: STDIN_FILENO, count: OCRWorkerWire.frameHeaderBytes)
      }
    }
  }

  private static func readExact(fd: Int32, count: Int) -> Data? {
    var buffer = Data(count: count)
    var offset = 0
    while offset < count {
      let n = buffer.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return Darwin.read(fd, base.advanced(by: offset), count - offset)
      }
      if n == 0 { return nil } // EOF
      if n < 0 {
        if errno == EINTR { continue }
        return nil
      }
      offset += n
    }
    return buffer
  }

  private static func writeAll(fd: Int32, data: Data) -> Bool {
    var offset = 0
    let total = data.count
    while offset < total {
      let n = data.withUnsafeBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return Darwin.write(fd, base.advanced(by: offset), total - offset)
      }
      if n <= 0 {
        if n < 0 && errno == EINTR { continue }
        return false
      }
      offset += n
    }
    return true
  }

  private static func parseDoubleArg(_ flag: String, in args: [String]) -> Double? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return Double(args[idx + 1])
  }

  private static func parseInt32Arg(_ flag: String, in args: [String]) -> Int32? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return Int32(args[idx + 1])
  }

  // Dispatch invokes this on its global queue; an inline closure in async main
  // inherits MainActor and traps before it can terminate the orphaned worker.
  nonisolated private static func exitAfterParent() { _exit(0) }
}
