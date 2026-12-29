import Foundation
import Vision
import VisionKit
import os
import ImageIO

/// System recognizers and decoded pixels live only in the on-demand worker.
nonisolated enum VisionRecognition {
  /// Explicit overrides for controlled engine comparisons; product calls keep the defaults.
  struct VisionOptions: Sendable {
    var recognitionLevel: VNRequestTextRecognitionLevel = .accurate
    var usesLanguageCorrection = true
    var preferCompatibleRevision = false
  }

  static func cachedTranscript(for image: CGImage) -> String? {
    SensitiveTextDetector.cachedTranscript(for: image)
  }

  static func cacheTranscript(_ transcript: String, for image: CGImage) {
    SensitiveTextDetector.cacheTranscript(transcript, for: image)
  }

  static func liveTextConfiguration(languages: [String] = []) -> ImageAnalyzer.Configuration {
    var configuration = ImageAnalyzer.Configuration([.text])
    configuration.locales = OCRLanguagePreferences.resolved(languages,
      supported: ImageAnalyzer.supportedTextRecognitionLanguages)
    return configuration
  }

  @concurrent static func recognizeLiveTextTranscript(image: CGImage, orientation: CGImagePropertyOrientation = .up,
                                                      languages: [String] = []) async throws -> String {
    try Task.checkCancellation()
    if languages.isEmpty, orientation == .up, let cached = cachedTranscript(for: image) {
      return cached
    }
    let analyzer = OCRStage.measure("LiveText.Create") { ImageAnalyzer() }
    let analysis = try await OCRStage.measureAsync("LiveText.Analyze") {
      try await analyzer.analyze(image, orientation: orientation, configuration: liveTextConfiguration(languages: languages))
    }
    try Task.checkCancellation()
    let text = OCRStage.measure("LiveText.Parse") { analysis.transcript }
    if languages.isEmpty, orientation == .up {
      cacheTranscript(text, for: image)
    }
    return text
  }

  @concurrent static func recognize(url: URL, languages: [String] = []) async throws -> String {
    try await recognizeMeasured(url: url, languages: languages).text ?? ""
  }

  @concurrent static func recognizeMeasured(url: URL, languages: [String] = [], visionOnly: Bool = false,
                                           visionOptions: VisionOptions = .init(), allowVisionFallback: Bool = true,
                                           lineBreakMode: String = "auto") async throws -> OCRWorkerResponse {
    try Task.checkCancellation()
    SensitiveTextDetector.prepareMetalArchiveCacheIfNeeded()
    var timings: [String: Double] = [:]
    let decodeStart = ContinuousClock.now
    let (image, orientation) = try loadImageAndOrientation(at: url)
    timings["imageLoad"] = ActionTiming.milliseconds(since: decodeStart)
    // Scan original decoded bytes at full resolution. No thumbnail, contrast or
    // text-size threshold may classify sparse, faint text or a barcode as blank.
    let blankStart = ContinuousClock.now
    let blank = try OCRStage.measure("UniformCheck") { try isUniform(image) }
    timings["blankCheck"] = ActionTiming.milliseconds(since: blankStart)
    timings["preprocess"] = ActionTiming.milliseconds(since: decodeStart)
    if blank {
      timings["initialize"] = 0; timings["recognize"] = 0; timings["barcode"] = 0
      return OCRWorkerResponse(text: "", timings: timings, diagnostics: .init(primary: .uniform, engine: .uniform))
    }

    // 1. Keep physical lines mode or explicit vision-only
    if visionOnly || lineBreakMode == "physical" {
      return try await recognizeWithVision(image: image, orientation: orientation, languages: languages, timings: timings,
        options: visionOptions, resolveTables: lineBreakMode != "natural")
    }

    // 2. Primary pipeline for Smart and Natural modes (Live Text is primary engine)
    if ImageAnalyzer.isSupported {
      let initialTimings = timings
      let layoutDeadline = decodeStart.advanced(by: .seconds(2))
      let primaryBlock: @Sendable () async throws -> OCRWorkerResponse = {
        let response = try await recognizeWithLiveText(image: image, orientation: orientation, languages: languages, timings: initialTimings)
        return try await OCRRecognitionPipeline.refineStructuredLayout(response, mode: lineBreakMode,
          deadline: layoutDeadline) { text in
          let vision = try await recognizeWithVisionDetails(image: image, orientation: orientation, languages: languages,
            timings: [:], detectBarcode: false, options: visionOptions, resolveTables: false)
          if let structured = try await resolveStructuredTable(lines: vision.lines, liveText: text, image: image,
            orientation: orientation, languages: languages, deadline: layoutDeadline) {
            return structured
          }
          return OCRRecognizedContent(
            text: OCRLayoutClassifier.restoreBreaks(liveText: text, lines: vision.lines),
            html: nil
          )
        }
      }

      if !allowVisionFallback {
        return try await primaryBlock()
      }
      let response = try await OCRRecognitionPipeline.recognize(initialTimings: initialTimings, primary: primaryBlock, fallback: { measured in
        try await recognizeWithVision(image: image, orientation: orientation, languages: languages, timings: measured,
          detectBarcode: measured["barcode"] == nil, options: visionOptions, resolveTables: lineBreakMode != "natural")
      })
      // The system service can report success with an empty transcript when
      // model initialization fails. Require independent evidence of text first.
      guard response.diagnostics?.engine == .liveText, response.text?.isEmpty == true else { return response }
      return try await OCRRecognitionPipeline.beforeDeadline(.now.advanced(by: .seconds(3))) {
        guard hasTextRegions(image: image, orientation: orientation) else { return response }
        try Task.checkCancellation()
        var recovery = visionOptions
        recovery.preferCompatibleRevision = !languages.isEmpty
        let recovered = try await recognizeWithVision(image: image, orientation: orientation, languages: languages,
          timings: response.timings ?? initialTimings, detectBarcode: false, options: recovery,
          resolveTables: lineBreakMode != "natural")
        return recovered.withDiagnostics(.init(primary: .liveText, engine: .vision, fallbackReason: .empty))
      }
    }

    let response = try await recognizeWithVision(image: image, orientation: orientation, languages: languages, timings: timings,
      options: visionOptions, resolveTables: lineBreakMode != "natural")
    if !visionOnly {
      return response.withDiagnostics(.init(primary: .liveText, engine: response.diagnostics?.engine ?? .vision, fallbackReason: .unavailable))
    }
    return response
  }

  static func loadImageAndOrientation(at url: URL) throws -> (CGImage, CGImagePropertyOrientation) {
    try OCRStage.measure("ImageLoad") {
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
        throw OCRWorkerFailure.invalidRequest
      }
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
      let orientation = CGImagePropertyOrientation(rawValue: (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1) ?? .up
      return (image, orientation)
    }
  }

  @concurrent private static func recognizeWithLiveText(image: CGImage, orientation: CGImagePropertyOrientation,
    languages: [String], timings initialTimings: [String: Double]) async throws -> OCRWorkerResponse {
    var timings = initialTimings
    let initializeStart = ContinuousClock.now
    let analyzer = OCRStage.measure("LiveText.Create") { ImageAnalyzer() }
    timings["initialize"] = ActionTiming.milliseconds(since: initializeStart)
    timings["analyzerCreate"] = timings["initialize"]
    let recognizeStart = ContinuousClock.now
    let analysis = try await OCRStage.measureAsync("LiveText.Analyze") {
      try await analyzer.analyze(image, orientation: orientation, configuration: liveTextConfiguration(languages: languages))
    }
    timings["analyze"] = ActionTiming.milliseconds(since: recognizeStart)
    try Task.checkCancellation()
    timings["recognize"] = ActionTiming.milliseconds(since: recognizeStart)
    let parseStart = ContinuousClock.now
    let text = OCRStage.measure("LiveText.Parse") { analysis.transcript }
    timings["parse"] = ActionTiming.milliseconds(since: parseStart)
    if languages.isEmpty, orientation == .up {
      cacheTranscript(text, for: image)
    }
    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return OCRWorkerResponse(text: text, timings: timings, diagnostics: .init(primary: .liveText, engine: .liveText))
    }
    // Preserve the existing quick QR/barcode path when Live Text finds no text.
    let barcodeStart = ContinuousClock.now
    let barcode = try await detectBarcodes(image: image, orientation: orientation)
    timings["barcode"] = ActionTiming.milliseconds(since: barcodeStart)
    return OCRWorkerResponse(text: barcode, timings: timings, diagnostics: .init(primary: .liveText, engine: barcode.isEmpty ? .liveText : .barcode))
  }

  static func isUniform(_ image: CGImage) throws -> Bool {
    try SensitiveTextDetector.isUniform(image)
  }

  private static func hasTextRegions(image: CGImage, orientation: CGImagePropertyOrientation) -> Bool {
    let request = VNDetectTextRectanglesRequest()
    let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
    do { try handler.perform([request]) } catch { return false }
    return request.results?.isEmpty == false
  }

  // Preserve recognition on devices that report Live Text unavailable. This
  // compatibility path retains its separate, unresolved first-use latency gate.
  @concurrent private static func recognizeWithVisionDetails(image: CGImage, orientation: CGImagePropertyOrientation, languages: [String],
                                                            timings initialTimings: [String: Double], detectBarcode: Bool = true,
                                                            options: VisionOptions = .init(),
                                                            resolveTables: Bool = true) async throws -> (response: OCRWorkerResponse, lines: [(text: String, box: CGRect)]) {
    var timings = initialTimings
    let initializeStart = ContinuousClock.now
    let startedAt = ContinuousClock.now
    defer { ActionTiming.record("ocr.vision", from: startedAt) }
    try Task.checkCancellation()
    let request = OCRStage.measure("Vision.Request") {
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = options.recognitionLevel
      request.usesLanguageCorrection = options.usesLanguageCorrection
      // Only use the older model if it covers the entire explicit selection.
      // Automatic mode needs both Japanese and Korean.
      if options.preferCompatibleRevision, VNRecognizeTextRequest.supportedRevisions.contains(2) {
        let revision = request.revision
        request.revision = 2
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        if !languages.allSatisfy(supported.contains) { request.revision = revision }
      }
      request.automaticallyDetectsLanguage = languages.isEmpty
      if !languages.isEmpty { request.recognitionLanguages = languages }
      else {
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "ja-JP", "ko-KR", "en-US"]
      }
      return request
    }
    timings["requestCreate"] = ActionTiming.milliseconds(since: initializeStart)
    // VNRequest.cancel is safe while perform is running. The lock transfers access
    // to the framework object solely to request cancellation, never to its results.
    let cancellation = OSAllocatedUnfairLock(uncheckedState: request)
    timings["initialize"] = (timings["initialize"] ?? 0) + ActionTiming.milliseconds(since: initializeStart)
    let recognizeStart = ContinuousClock.now
    let lines: [(text: String, box: CGRect)] = try await withTaskCancellationHandler {
      try autoreleasepool {
        try Task.checkCancellation()
        let handlerStart = ContinuousClock.now
        let handler = OCRStage.measure("Vision.Handler") {
          VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        }
        timings["handlerCreate"] = ActionTiming.milliseconds(since: handlerStart)
        let performStart = ContinuousClock.now
        do { try OCRStage.measure("Vision.Perform") { try handler.perform([request]) } }
        catch { try Task.checkCancellation(); throw error }
        timings["perform"] = ActionTiming.milliseconds(since: performStart)
        try Task.checkCancellation()
        let parseStart = ContinuousClock.now
        let lines = OCRStage.measure("Vision.Parse") {
          (request.results ?? []).compactMap { observation -> (String, CGRect)? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return (text, observation.boundingBox)
          }
        }
        timings["parse"] = ActionTiming.milliseconds(since: parseStart)
        return lines
      }
    } onCancel: {
      cancellation.withLock { $0.cancel() }
    }
    timings["recognize"] = (timings["recognize"] ?? 0) + ActionTiming.milliseconds(since: recognizeStart)
    if resolveTables, !lines.isEmpty,
       let structured = try await resolveStructuredTable(lines: lines, image: image, orientation: orientation,
         languages: languages, deadline: .now.advanced(by: .milliseconds(1200))) {
      return (OCRWorkerResponse(text: structured.text, html: structured.html, timings: timings,
        diagnostics: .init(primary: .vision, engine: .vision)), lines)
    }
    let text = lines.map(\.text).joined(separator: "\n")
    if !detectBarcode || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return (OCRWorkerResponse(text: text, timings: timings, diagnostics: .init(primary: .vision, engine: .vision)), lines)
    }
    let barcodeStart = ContinuousClock.now
    let barcode = try await detectBarcodes(image: image, orientation: orientation)
    timings["barcode"] = ActionTiming.milliseconds(since: barcodeStart)
    return (OCRWorkerResponse(text: barcode.isEmpty ? text : barcode, timings: timings,
      diagnostics: .init(primary: .vision, engine: barcode.isEmpty ? .vision : .barcode)), lines)
  }

  @concurrent private static func recognizeWithVision(image: CGImage, orientation: CGImagePropertyOrientation, languages: [String],
                                                    timings initialTimings: [String: Double], detectBarcode: Bool = true,
                                                    options: VisionOptions = .init(),
                                                    resolveTables: Bool = true) async throws -> OCRWorkerResponse {
    try await recognizeWithVisionDetails(image: image, orientation: orientation, languages: languages,
                                         timings: initialTimings, detectBarcode: detectBarcode, options: options,
                                         resolveTables: resolveTables).response
  }

  @concurrent private static func resolveStructuredTable(
    lines: [(text: String, box: CGRect)],
    liveText: String? = nil,
    image: CGImage,
    orientation: CGImagePropertyOrientation,
    languages: [String],
    deadline: ContinuousClock.Instant?
  ) async throws -> OCRRecognizedContent? {
    try Task.checkCancellation()
    var geometricElements = OCRTableLayout.extractGeometricElements(from: lines)
    if let liveText {
      geometricElements = OCRTableLayout.reconcileWithLiveText(elements: geometricElements, liveText: liveText)
    }
    let geometricOutput = OCRTableLayout.composeStructuredOutput(elements: geometricElements)
    guard geometricOutput != nil || OCRTableLayout.mayContainMultiColumnTable(lines: lines) else {
      return nil
    }

    if #available(macOS 26.0, *) {
      let docDeadline = deadline ?? .now.advanced(by: .milliseconds(1200))
      if .now < docDeadline,
         let docTables = try? await OCRRecognitionPipeline.beforeDeadline(docDeadline, perform: {
           try await recognizeDocumentTables(image: image, orientation: orientation, languages: languages, referenceLines: lines)
         }),
         !docTables.isEmpty {
        try Task.checkCancellation()
        var merged = OCRTableLayout.mergeDocumentAndGeometric(documentTables: docTables, lines: lines)
        if let liveText {
          merged = OCRTableLayout.reconcileWithLiveText(elements: merged, liveText: liveText)
        }
        if let structured = OCRTableLayout.composeStructuredOutput(elements: merged) {
          return structured
        }
      }
      try Task.checkCancellation()
    }
    return geometricOutput
  }

  @available(macOS 26.0, *)
  @concurrent private static func recognizeDocumentTables(
    image: CGImage,
    orientation: CGImagePropertyOrientation,
    languages: [String],
    referenceLines: [(text: String, box: CGRect)]
  ) async throws -> [OCRTableBlock] {
    try Task.checkCancellation()
    var request = RecognizeDocumentsRequest()
    request.barcodeDetectionOptions.enabled = false
    request.textRecognitionOptions.useLanguageCorrection = true
    request.textRecognitionOptions.automaticallyDetectLanguage = languages.isEmpty
    let resolved = languages.isEmpty ? ["zh-Hans", "zh-Hant", "ja-JP", "ko-KR", "en-US"] : languages
    request.textRecognitionOptions.recognitionLanguages = resolved.map { Locale.Language(identifier: $0) }

    let observations = try await OCRStage.measureAsync("Document.Recognize") {
      try await request.perform(on: image, orientation: orientation)
    }
    try Task.checkCancellation()

    var claimedLineIndices = Set<Int>()
    var tables: [OCRTableBlock] = []

    for observation in observations {
      for table in observation.document.tables {
        var seenSpans = Set<String>()
        var cells: [OCRTableCell] = []
        for row in table.rows {
          for cell in row {
            let key = "\(cell.rowRange.lowerBound):\(cell.rowRange.upperBound):\(cell.columnRange.lowerBound):\(cell.columnRange.upperBound)"
            guard seenSpans.insert(key).inserted else { continue }
            let cellRect = cell.content.boundingRegion.boundingBox.cgRect
            let matchedText = textFromReferenceLines(
              referenceLines,
              inside: cellRect,
              claimed: &claimedLineIndices
            )
            let fallbackText = cell.content.text.transcript
              .split(whereSeparator: \.isNewline)
              .map { $0.trimmingCharacters(in: .whitespaces) }
              .filter { !$0.isEmpty }
              .joined(separator: "\n")
            cells.append(OCRTableCell(
              text: matchedText ?? fallbackText,
              rowRange: cell.rowRange,
              columnRange: cell.columnRange
            ))
          }
        }
        let maxRow = (cells.map(\.rowRange.upperBound).max() ?? -1) + 1
        let maxCol = (cells.map(\.columnRange.upperBound).max() ?? -1) + 1
        let rowCount = max(table.rows.count, maxRow)
        let colCount = max(table.columns.count, maxCol)
        guard rowCount >= 1, colCount >= 2 else { continue }
        tables.append(OCRTableBlock(
          boundingBox: table.boundingRegion.boundingBox.cgRect,
          rowCount: rowCount,
          columnCount: colCount,
          cells: cells
        ))
      }
    }
    return tables
  }

  /// Prefer uncropped full-image Vision glyphs located inside a cell's bounding box so
  /// tight cell border strokes never clip leading strokes (e.g. turning "鼠标" into "［标").
  private static func textFromReferenceLines(
    _ referenceLines: [(text: String, box: CGRect)],
    inside cellRect: CGRect,
    claimed: inout Set<Int>
  ) -> String? {
    guard cellRect.width > 0, cellRect.height > 0 else { return nil }
    var matched: [(index: Int, text: String, box: CGRect)] = []
    for (idx, line) in referenceLines.enumerated() where !claimed.contains(idx) {
      let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      let center = CGPoint(x: line.box.midX, y: line.box.midY)
      if cellRect.contains(center) {
        matched.append((idx, trimmed, line.box))
      }
    }
    guard !matched.isEmpty else { return nil }
    for item in matched { claimed.insert(item.index) }

    // Group fragments inside the cell into top-to-bottom visual lines.
    let sorted = matched.sorted {
      abs($0.box.midY - $1.box.midY) > min($0.box.height, $1.box.height) * 0.45
        ? $0.box.midY > $1.box.midY
        : $0.box.minX < $1.box.minX
    }
    var cellRows: [[(text: String, box: CGRect)]] = []
    for item in sorted {
      if let lastIdx = cellRows.indices.last,
         let anchor = cellRows[lastIdx].first,
         abs(item.box.midY - anchor.box.midY) <= max(item.box.height, anchor.box.height) * 0.48 {
        cellRows[lastIdx].append((item.text, item.box))
      } else {
        cellRows.append([(item.text, item.box)])
      }
    }
    return cellRows.map { rowItems in
      let ordered = rowItems.sorted { $0.box.minX < $1.box.minX }
      return ordered.reduce("") { acc, part in
        guard !acc.isEmpty else { return part.text }
        let joiner = (acc.last?.isASCII == true && part.text.first?.isASCII == true) ? " " : ""
        return acc + joiner + part.text
      }
    }.joined(separator: "\n")
  }

  @concurrent private static func performVisionRequest<R: VNRequest, T>(
    _ request: R,
    on image: CGImage,
    orientation: CGImagePropertyOrientation,
    extract: (R) -> T
  ) async throws -> T {
    let cancellation = OSAllocatedUnfairLock(uncheckedState: request)
    return try await withTaskCancellationHandler {
      try autoreleasepool {
        try Task.checkCancellation()
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        do { try handler.perform([request]) }
        catch { try Task.checkCancellation(); throw error }
        try Task.checkCancellation()
        return extract(request)
      }
    } onCancel: {
      cancellation.withLock { $0.cancel() }
    }
  }

  @concurrent private static func detectBarcodes(image: CGImage, orientation: CGImagePropertyOrientation) async throws -> String {
    try Task.checkCancellation()
    return try await performVisionRequest(VNDetectBarcodesRequest(), on: image, orientation: orientation) { request in
      (request.results ?? []).compactMap(\.payloadStringValue).joined(separator: "\n")
    }
  }

  @concurrent static func detectBoxes(url: URL) async throws -> [TextBoundingBox] {
    try await detectBoxesMeasured(url: url).boxes ?? []
  }

  @concurrent static func detectBoxesMeasured(url: URL) async throws -> OCRWorkerResponse {
    try Task.checkCancellation()
    SensitiveTextDetector.prepareMetalArchiveCacheIfNeeded()
    var timings: [String: Double] = [:]
    let decodeStart = ContinuousClock.now
    let (image, orientation) = try loadImageAndOrientation(at: url)
    timings["imageLoad"] = ActionTiming.milliseconds(since: decodeStart)
    let blankStart = ContinuousClock.now
    let blank = try OCRStage.measure("UniformCheck") { try isUniform(image) }
    timings["blankCheck"] = ActionTiming.milliseconds(since: blankStart)
    if blank {
      return OCRWorkerResponse(text: nil, boxes: [], timings: timings, diagnostics: .init(primary: .uniform, engine: .uniform))
    }
    if ImageAnalyzer.isSupported {
      let liveStart = ContinuousClock.now
      if let transcript = try? await recognizeLiveTextTranscript(image: image, orientation: orientation) {
        timings["liveTextPrecheck"] = ActionTiming.milliseconds(since: liveStart)
        try Task.checkCancellation()
        if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          return OCRWorkerResponse(text: nil, boxes: [], timings: timings, diagnostics: .init(primary: .liveText, engine: .liveText))
        }
      }
    }
    try Task.checkCancellation()
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    request.usesLanguageCorrection = false
    let performStart = ContinuousClock.now
    let boxes: [TextBoundingBox] = try await performVisionRequest(request, on: image, orientation: orientation) { request in
      (request.results ?? []).map { obs in
        TextBoundingBox(x: Double(obs.boundingBox.minX),
                        y: Double(1 - obs.boundingBox.maxY),
                        width: Double(obs.boundingBox.width),
                        height: Double(obs.boundingBox.height))
      }
    }
    timings["perform"] = ActionTiming.milliseconds(since: performStart)
    return OCRWorkerResponse(text: nil, boxes: boxes, timings: timings, diagnostics: .init(primary: .vision, engine: .vision))
  }
}

/// Content-free spans, including failed calls; enabled only by `profile-actions`.
private nonisolated enum OCRStage {
  static let log = OSLog(subsystem: "com.thekarchan.Firr", category: .pointsOfInterest)

  static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
    let start = ContinuousClock.now
    let id = ActionTiming.enabled ? OSSignpostID(log: log) : .invalid
    if ActionTiming.enabled { os_signpost(.begin, log: log, name: name, signpostID: id) }
    defer {
      if ActionTiming.enabled {
        os_signpost(.end, log: log, name: name, signpostID: id)
        ActionTiming.record("ocr.engine.\(name)", from: start)
      }
    }
    return try body()
  }

  static func measureAsync<T>(_ name: StaticString, _ body: () async throws -> T) async rethrows -> T {
    let start = ContinuousClock.now
    let id = ActionTiming.enabled ? OSSignpostID(log: log) : .invalid
    if ActionTiming.enabled { os_signpost(.begin, log: log, name: name, signpostID: id) }
    defer {
      if ActionTiming.enabled {
        os_signpost(.end, log: log, name: name, signpostID: id)
        ActionTiming.record("ocr.engine.\(name)", from: start)
      }
    }
    return try await body()
  }
}
