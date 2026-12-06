import Foundation
import Dispatch
import Darwin
import ImageIO

@main struct OCRWorkerMain {
  static func main() async {
    do {
      var data = Data()
      while let chunk = try FileHandle.standardInput.read(upToCount: 4096), !chunk.isEmpty {
        guard data.count <= OCRWorkerWire.maximumRequestBytes - chunk.count else { throw OCRWorkerFailure.invalidRequest }
        data.append(chunk)
      }
      let request = try JSONDecoder().decode(OCRWorkerRequest.self, from: data)
      guard request.version == OCRWorkerWire.version, request.imagePath.hasPrefix("/"),
            request.parentPID > 1, request.parentPID == getppid(),
            !(request.detectBoxes && request.sensitiveText == true) else { throw OCRWorkerFailure.invalidRequest }
      // An application quit/crash must not leave a recognizer behind.
      let parent = DispatchSource.makeProcessSource(identifier: request.parentPID, eventMask: .exit, queue: .global())
      parent.setEventHandler(handler: exitAfterParent)
      parent.resume()
      defer { parent.cancel() }
      guard getppid() == request.parentPID else { throw CancellationError() }
      let processingStart = ContinuousClock.now
      let response: OCRWorkerResponse
      if request.sensitiveText == true {
        let url = URL(fileURLWithPath: request.imagePath)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw OCRWorkerFailure.invalidRequest }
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
      let measured = OCRWorkerResponse(text: response.text, boxes: response.boxes, failed: response.failed, timings: timings,
        sensitiveRegions: response.sensitiveRegions, unlocatedCount: response.unlocatedCount,
        resourceUsage: DiagnosticResourceUsage.read(), diagnostics: response.diagnostics)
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

  // Dispatch invokes this on its global queue; an inline closure in async main
  // inherits MainActor and traps before it can terminate the orphaned worker.
  nonisolated private static func exitAfterParent() { _exit(0) }
}
