import AppKit
import ScreenCaptureKit
import ImageIO
import SwiftData
import Testing
import os
import Darwin
@testable import Firr

extension NativeApplicationTests {

@MainActor @Suite(.serialized) struct OCRTests {
  @Test func transportTimingExcludesOnlyDisjointWorkerAndQueueIntervals() {
    let timings: [String: Double] = ["workerTotal": 800, "workerQueue": 100,
      "preprocess": 50, "imageLoad": 30, "blankCheck": 20,
      "recognize": 750, "perform": 740, "parse": 10]
    #expect(OCRWorkerClient.launchIPCMilliseconds(elapsed: 1000, timings: timings) == 100)
    #expect(OCRWorkerClient.launchIPCMilliseconds(elapsed: 1000, timings: ["recognize": 800]) == nil)
    #expect(OCRWorkerClient.launchIPCMilliseconds(elapsed: 1000,
      timings: ["workerTotal": .nan, "workerQueue": 100]) == nil)
  }
  @Test(arguments: ["LOCAL OCR 4827", "图片标注验收", "Firr — 图片标注验收"])
  func textEffectDetectionCoversEnglishChineseAndMixedText(_ text: String) async throws {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 200,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = graphics
    NSColor.white.setFill(); CGRect(x: 0, y: 0, width: 900, height: 200).fill()
    (text as NSString).draw(at: CGPoint(x: 30, y: 60), withAttributes: [
      .font: NSFont.systemFont(ofSize: 48, weight: .bold), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    let image = try #require(bitmap.cgImage)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-text-effect-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try await OCRService.prepare(image: image, at: url)
    let boxes = try await OCRWorkerClient.detectBoxes(url: url)
    let rects = boxes.map { CGRect(x: $0.x * 900, y: $0.y * 200, width: $0.width * 900, height: $0.height * 200).insetBy(dx: -2, dy: -2) }
    var ink: [CGPoint] = []
    for y in 0..<200 {
      for x in 0..<900 where (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.redComponent ?? 1) < 0.2 {
        ink.append(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
      }
    }
    try #require(ink.count > 100)
    let covered = ink.filter { p in rects.contains { $0.contains(p) } }.count
    #expect(Double(covered) / Double(ink.count) > 0.9)
    for tool in [AnnotationTool.blur, .erase] {
      let session = AnnotationSession(image: image)
      session.selectRegion(session.bounds)
      await session.applyTextEffect(tool, intensity: 20) { _ in
        boxes.map { CGRect(x: $0.x * 900, y: $0.y * 200, width: $0.width * 900, height: $0.height * 200) }
      }
      let output = try AnnotationRenderer().render(session: session)
      let result = NSBitmapImageRep(cgImage: output)
      let changed = ink.filter {
        (result.colorAt(x: Int($0.x), y: Int($0.y))?.usingColorSpace(.deviceRGB)?.redComponent ?? 0) > 0.25
      }.count
      #expect(Double(changed) / Double(ink.count) > (tool == .erase ? 0.9 : 0.1))
      #expect(result.colorAt(x: 880, y: 180)?.usingColorSpace(.deviceRGB)?.redComponent == 1)
    }
  }
  @Test func firstRecognitionNoticeWaitsIgnoresBackgroundAndClosesWithTheJob() async throws {
    let notice = OCRFirstRecognitionNotice(delay: .milliseconds(20))
    var shown = 0
    notice.begin(interactive: false, anchor: nil, onShow: { shown += 1 }, cancel: {})
    try await Task.sleep(for: .milliseconds(50))
    #expect(shown == 0 && notice.panel == nil)
    notice.begin(interactive: true, anchor: nil, onShow: { shown += 1 }, cancel: {})
    #expect(notice.panel == nil)
    for _ in 0..<50 {
      if notice.panel != nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(shown == 1 && notice.panel?.window?.isVisible == true)
    let window = notice.panel?.window
    notice.finish()
    #expect(notice.panel == nil && window?.contentViewController == nil && window?.isVisible == false)
    notice.begin(interactive: true, anchor: nil, onShow: { shown += 1 }, cancel: {})
    try await Task.sleep(for: .milliseconds(50))
    #expect(shown == 1 && notice.panel == nil)
  }

  @Test func firstRecognitionFinishingBeforeTheDeadlineNeverShowsALateNotice() async throws {
    let notice = OCRFirstRecognitionNotice(delay: .milliseconds(40))
    var shown = false
    notice.begin(interactive: true, anchor: nil, onShow: { shown = true }, cancel: {})
    notice.finish()
    try await Task.sleep(for: .milliseconds(80))
    #expect(!shown && notice.panel == nil)
  }
  private func fixture(in storage: Storage) throws -> ImageAsset {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1000, pixelsHigh: 220, bitsPerSample: 8,
                                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                              bytesPerRow: 0, bitsPerPixel: 0))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 1000, height: 220).fill()
    ("LOCAL OCR 4827" as NSString).draw(at: NSPoint(x: 50, y: 80), withAttributes: [
      .font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black
    ])
    NSGraphicsContext.restoreGraphicsState()
    return try storage.assets.save(data: #require(bitmap.representation(using: .png, properties: [:])), type: "public.png")
  }
  @Test func optionalBackendMetadataReadsLegacyResponsesAndUnknownFutureValues() throws {
    let decoder = JSONDecoder()
    let legacy = try decoder.decode(OCRWorkerResponse.self, from: Data(#"{"version":1,"text":"old","failed":false}"#.utf8))
    #expect(legacy.diagnostics == nil && legacy.text == "old")
    let future = try decoder.decode(OCRWorkerResponse.self, from: Data(#"{"version":1,"text":"result","failed":false,"diagnostics":{"primary":"future","engine":"future","fallbackReason":"future"}}"#.utf8))
    #expect(future.diagnostics == .init(primary: .unknown, engine: .unknown, fallbackReason: .unknown))
    let value = OCRWorkerResponse(text: "result", diagnostics: .init(primary: .liveText, engine: .vision, fallbackReason: .empty))
    #expect(try decoder.decode(OCRWorkerResponse.self, from: JSONEncoder().encode(value)).diagnostics == value.diagnostics)
  }

  @Test func normalizesUnicodeAndMatchesWordsAcrossLineBreaks() {
    let index = OCRIndex.normalize("Ｆｉｒｒ\nRésumé\t中文 内容")
    #expect(OCRIndex.matches("firr resume", index: index))
    #expect(OCRIndex.matches("中文 内容", index: index))
    #expect(!OCRIndex.matches("absent", index: index))
    #expect(!OCRIndex.matches("  ", index: index))
  }

  @Test func smartLayoutUsesOnlyTheRemainingRecognitionBudget() async throws {
    let original = OCRWorkerResponse(text: "One Two", timings: ["analyze": 150],
      diagnostics: .init(primary: .liveText, engine: .liveText))
    let restored = try await OCRRecognitionPipeline.refineLayout(original, mode: "auto",
      deadline: .now.advanced(by: .seconds(2))) { text in
      #expect(text == "One Two")
      return "One\nTwo"
    }
    #expect(restored.text == "One\nTwo")
    #expect(restored.timings == original.timings && restored.diagnostics == original.diagnostics)
    let barcode = original.withDiagnostics(.init(primary: .liveText, engine: .barcode))
    for (input, mode, deadline) in [(original, "smart", ContinuousClock.now),
      (barcode, "auto", .now.advanced(by: .seconds(2))), (original, "natural", .now.advanced(by: .seconds(2)))] {
      let result = try await OCRRecognitionPipeline.refineLayout(input, mode: mode, deadline: deadline) { _ in
        Issue.record("Unexpected second recognition")
        return "incorrect"
      }
      #expect(result.text == input.text)
    }
  }

  @Test func slowLayoutDoesNotBlockOrDiscardTheTranscript() async throws {
    let original = OCRWorkerResponse(text: "Original", diagnostics: .init(primary: .liveText, engine: .liveText))
    let start = ContinuousClock.now
    let result = try await OCRRecognitionPipeline.refineLayout(original, mode: "smart",
      deadline: start.advanced(by: .milliseconds(100))) { _ in
      // Simulate a system request that does not respond to task cancellation.
      await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { continuation.resume(returning: "late") }
      }
    }
    #expect(start.duration(to: .now) < .seconds(1))
    #expect(result.text == original.text)
    let failed = try await OCRRecognitionPipeline.refineLayout(original, mode: "auto",
      deadline: .now.advanced(by: .seconds(1))) { _ in throw OCRWorkerFailure.invalidResponse }
    #expect(failed.text == original.text)
  }

  @Test func cancelledLayoutCannotPublishTheTranscript() async throws {
    let (started, signal) = AsyncStream<Void>.makeStream()
    let task = Task {
      defer { signal.finish() }
      let response = OCRWorkerResponse(text: "Original", diagnostics: .init(primary: .liveText, engine: .liveText))
      return try await OCRRecognitionPipeline.refineLayout(response, mode: "auto",
        deadline: .now.advanced(by: .seconds(2))) { _ in
        signal.yield()
        try await Task.sleep(for: .seconds(5))
        return "late"
      }
    }
    for await _ in started { break }
    task.cancel()
    do { _ = try await task.value; Issue.record("Cancelled layout succeeded") }
    catch { #expect(error is CancellationError) }
  }

  @Test func expiredRecoveryCannotPublishAnEmptyOrLateResult() async throws {
    do {
      _ = try await OCRRecognitionPipeline.beforeDeadline(.now.advanced(by: .milliseconds(50))) {
        try await Task.sleep(for: .seconds(2))
        return OCRWorkerResponse(text: "late")
      }
      Issue.record("Late recovery succeeded")
    } catch { #expect(error as? OCRWorkerFailure == .timedOut) }
  }

  @Test func emptyLiveTextReturnsValidEmptyResultWithoutStartingVisionAccurate() async throws {
    let calls = OSAllocatedUnfairLock(initialState: [String]())
    let response = try await OCRRecognitionPipeline.recognize(primary: {
      calls.withLock { $0.append("primary") }
      return OCRWorkerResponse(text: " \n", timings: ["recognize": 12, "initialize": 3],
        diagnostics: .init(primary: .liveText, engine: .liveText))
    }, fallback: { _ in
      calls.withLock { $0.append("accurate") }
      return OCRWorkerResponse(text: "Should not run")
    })
    #expect(response.text == " \n")
    #expect(response.diagnostics == .init(primary: .liveText, engine: .liveText, fallbackReason: nil))
    #expect(calls.withLock { $0 } == ["primary"])
  }

  @Test func failedLiveTextResponseRetriesAccurateRecognitionWithoutLosingTimings() async throws {
    let calls = OSAllocatedUnfairLock(initialState: [String]())
    let response = try await OCRRecognitionPipeline.recognize(primary: {
      calls.withLock { $0.append("primary") }
      return OCRWorkerResponse(text: nil, failed: true, timings: ["recognize": 12, "initialize": 3])
    }, fallback: { timings in
      calls.withLock { $0.append("accurate") }
      #expect(timings["recognize"] == 12 && timings["initialize"] == 3)
      return OCRWorkerResponse(text: "Dense document recovered", timings: timings)
    })
    #expect(response.text == "Dense document recovered")
    #expect(response.diagnostics == .init(primary: .liveText, engine: .vision, fallbackReason: .failure))
    #expect(calls.withLock { $0 } == ["primary", "accurate"])
  }

  @Test func nonUniformNoTextImageUsesLiveTextWithoutVisionAccurateFallback() async throws {
    let context = try #require(CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for y in stride(from: 0, to: 160, by: 16) {
      for x in stride(from: 0, to: 240, by: 16) {
        let shade = CGFloat((x + y) % 64) / 255.0 + 0.65
        context.setFillColor(CGColor(srgbRed: shade, green: shade * 0.95, blue: shade * 0.9, alpha: 1))
        context.fill(CGRect(x: x, y: y, width: 16, height: 16))
      }
    }
    let image = try #require(context.makeImage())
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-notext-\(UUID().uuidString).tiff")
    defer { try? FileManager.default.removeItem(at: url) }
    try await OCRService.prepare(image: image, at: url)
    let executable = try #require(Bundle.main.url(forAuxiliaryExecutable: "FirrOCRWorker"))
    let ocrRequest = OCRWorkerRequest(imagePath: url.path, languages: [], parentPID: getpid())
    let ocrOp = OCRWorkerOperation(executable: executable, input: try JSONEncoder().encode(ocrRequest))
    let response = try await OCRWorkerPool.shared.run(ocrOp, priority: .interactive)
    #expect((response.text ?? "").isEmpty && !response.failed)
    #expect(response.diagnostics == .init(primary: .liveText, engine: .liveText, fallbackReason: nil))
    let boxRequest = OCRWorkerRequest(imagePath: url.path, languages: [], parentPID: getpid(), detectBoxes: true)
    let boxOp = OCRWorkerOperation(executable: executable, input: try JSONEncoder().encode(boxRequest))
    let boxResponse = try await OCRWorkerPool.shared.run(boxOp, priority: .boxes)
    #expect((boxResponse.boxes ?? []).isEmpty && !boxResponse.failed)
    #expect(boxResponse.diagnostics == .init(primary: .liveText, engine: .liveText, fallbackReason: nil))
  }

  @Test func successfulLiveTextNeverStartsAnAdditionalRecognition() async throws {
    let fallbackCalled = OSAllocatedUnfairLock(initialState: false)
    let response = try await OCRRecognitionPipeline.recognize(primary: {
      OCRWorkerResponse(text: "Original\nline breaks")
    }, fallback: { _ in
      fallbackCalled.withLock { $0 = true }
      return OCRWorkerResponse(text: "incorrect")
    })
    #expect(response.text == "Original\nline breaks" && !fallbackCalled.withLock { $0 })
  }

  @Test func failedLiveTextCanRecoverButCancellationCannotStartFallback() async throws {
    let recovered = try await OCRRecognitionPipeline.recognize(primary: {
      throw OCRWorkerFailure.invalidResponse
    }, fallback: { timings in
      #expect((timings["recognize"] ?? -1) >= 0)
      return OCRWorkerResponse(text: "Recovered")
    })
    #expect(recovered.text == "Recovered")
    #expect(recovered.diagnostics?.fallbackReason == .failure)
    let fallbackCalled = OSAllocatedUnfairLock(initialState: false)
    do {
      _ = try await OCRRecognitionPipeline.recognize(primary: { throw CancellationError() }, fallback: { _ in
        fallbackCalled.withLock { $0 = true }
        return OCRWorkerResponse(text: "stale")
      })
      Issue.record("A cancelled primary recognition returned a result")
    } catch { #expect(error is CancellationError) }
    #expect(!fallbackCalled.withLock { $0 })
  }

  @Test(arguments: [TranslationService.ModelAvailability.missing, .unavailable])
  func translationRejectsUnavailableModelsBeforeCreatingASession(_ state: TranslationService.ModelAvailability) async throws {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    do {
      _ = try await TranslationService.translate(text: "Hello world", preferredTarget: "zh-Hans", availability: { pair in
        #expect(pair.source == "en-US" && pair.target == "zh-Hans")
        calls.withLock { $0 += 1 }
        return state
      })
      Issue.record("Unavailable translation models returned a result")
    } catch {
      switch state {
      case .missing: #expect(error as? TranslationService.Failure == .languagesNotInstalled)
      case .unavailable: #expect(error as? TranslationService.Failure == .unavailable)
      case .installed: Issue.record("Unexpected test input")
      }
    }
    #expect(calls.withLock { $0 } == 1)
    let empty = try await TranslationService.translate(text: " \n", availability: { _ in
      calls.withLock { $0 += 1 }; return state
    })
    #expect(empty.isEmpty && calls.withLock { $0 } == 1)
  }

  @Test func translationBatchRestoresRepeatedLinesAndRejectsMissingResponses() throws {
    let batch = TranslationService.LineBatch(text: "Hello\n\n World \nHello\n  \n")
    #expect(batch.inputs.map(\.text) == ["Hello", "World"])
    // Responses may arrive in any order; identifiers restore the original rows.
    #expect(try batch.assembled(["2": "世界", "0": "你好"]) == "你好\n\n世界\n你好\n  \n")
    #expect(throws: TranslationService.Failure.translationFailed) { try batch.assembled(["0": "你好"]) }
    #expect(throws: TranslationService.Failure.translationFailed) { try batch.assembled(["0": "你好", "99": "错误"]) }
    #expect(TranslationService.LineBatch(text: "\n  \n").inputs.isEmpty)
  }

  @Test func recognitionTransportPreservesDimensionsAlphaAndPixels() async throws {
    let context = try #require(CGContext(data: nil, width: 137, height: 83, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 0.5))
    context.fill(CGRect(x: 2, y: 3, width: 51, height: 37))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 80, y: 20, width: 1, height: 1))
    let source = try #require(context.makeImage())
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-Transport-\(UUID()).tiff")
    defer { try? FileManager.default.removeItem(at: url) }
    try await OCRService.prepare(image: source, at: url)
    let decoder = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let decoded = try #require(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
    #expect(decoded.width == source.width && decoded.height == source.height)
    func pixels(_ image: CGImage) throws -> Data {
      let normalized = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      normalized.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return Data(bytes: try #require(normalized.data), count: image.width * image.height * 4)
    }
    #expect(try pixels(source) == pixels(decoded))
  }

  @Test func uiTestEnvironmentPresentsRealResultsAndErrorsWithoutTakingFocus() throws {
    let environment = AppEnvironment(arguments: ["Firr", "enable-testing"], environment: [:])
    let presenter = OCRResultPresenter(environment: environment)
    defer { presenter.current?.close() }
    let keyWindow = NSApp.keyWindow
    presenter.show(text: "recognized text", copied: true)
    let result = try #require(presenter.current)
    #expect(result.window?.isVisible == true)
    #expect(result.window?.canBecomeKey == false && NSApp.keyWindow === keyWindow)
    presenter.showError("controlled failure")
    #expect(result.isClosed)
    let error = try #require(presenter.current)
    #expect(error.state.isError && error.state.error == "controlled failure")
    #expect(error.window?.isVisible == true)
    #expect(error.window?.canBecomeKey == false && NSApp.keyWindow === keyWindow)
    presenter.showNotice("informational prompt")
    #expect(error.isClosed)
    let notice = try #require(presenter.current)
    #expect(notice.state.isNotice && notice.state.text == "informational prompt")
    #expect(!notice.state.isError)
    #expect(notice.window?.isVisible == true)
    #expect(notice.window?.canBecomeKey == false && NSApp.keyWindow === keyWindow)
    presenter.dismiss()
    #expect(notice.isClosed && presenter.current == nil)
  }

  @Test func unitTestEnvironmentSuppressesAutomaticPresentation() {
    let environment = AppEnvironment(arguments: ["Firr", "enable-testing"],
                                     environment: ["XCTestConfigurationFilePath": "/test/configuration"])
    let presenter = OCRResultPresenter(environment: environment)
    presenter.show(text: "recognized text", copied: true)
    presenter.showError("controlled failure")
    #expect(presenter.current == nil)
  }
  @Test func metadataPersistsAndSearchesBeyondDisplayTitleWithoutInvalidHighlights() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Firr.OCRTests.\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = try Storage(storeURL: root.appending(path: "history.sqlite"))
    let asset = try fixture(in: storage)
    let item = HistoryItem(contents: [HistoryItemContent(asset: asset)])
    item.title = "Original title"; item.pin = "b"
    storage.context.insert(item); try storage.context.save()
    let text = String(repeating: "line\n", count: 500) + "IndependentOCRIndex"
    #expect(try OCRMetadata.apply(text: text, id: item.persistentModelID, fingerprint: asset.fingerprint, in: storage))
    #expect(item.title == "Original title" && item.pin == "b" && item.ocrState == "complete")
    let savedMode = Preferences[.searchMode]
    defer { Preferences[.searchMode] = savedMode }
    Preferences[.searchMode] = .exact
    let results = Search().search(string: "independentocrindex", within: [HistoryItemDecorator(item)])
    #expect(results.count == 1 && results[0].ranges.isEmpty)
    let reopened = try Storage(storeURL: root.appending(path: "history.sqlite"))
    let persisted = try #require(try reopened.context.fetch(FetchDescriptor<HistoryItem>()).first)
    #expect(persisted.ocrText == text && persisted.ocrSearchIndex.contains("independentocrindex"))
  }
  @Test func rejectsStaleAndDeletedRecordResults() throws {
    let storage = try Storage(storeURL: URL(fileURLWithPath: "/unused"), isStoredInMemoryOnly: true)
    defer { try? FileManager.default.removeItem(at: storage.assets.root.deletingLastPathComponent()) }
    let asset = try fixture(in: storage)
    let item = HistoryItem(contents: [HistoryItemContent(asset: asset)])
    storage.context.insert(item); try storage.context.save()
    let id = item.persistentModelID
    #expect(try !OCRMetadata.apply(text: "stale", id: id, fingerprint: "changed", in: storage))
    #expect(item.ocrText.isEmpty)
    storage.context.delete(item); try storage.saveAndCollectImages()
    #expect(try !OCRMetadata.apply(text: "late", id: id, fingerprint: asset.fingerprint, in: storage))
  }
  @Test func recognizesLocalFixtureAndHonorsCancellation() async throws {
    let storage = try Storage(storeURL: URL(fileURLWithPath: "/unused"), isStoredInMemoryOnly: true)
    defer { try? FileManager.default.removeItem(at: storage.assets.root.deletingLastPathComponent()) }
    let asset = try fixture(in: storage)
    let url = try storage.assets.url(for: asset.originalPath)
    let text = try await OCRService.recognize(url: url, languages: ["en-US"])
    #expect(text.contains("LOCAL OCR 4827"))
    let task = Task { try await OCRService.recognize(url: url) }
    task.cancel()
    do { _ = try await task.value; Issue.record("Cancelled OCR returned a result") }
    catch is CancellationError { }
  }

  private func multilingualFixture(in storage: Storage) throws -> ImageAsset {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 800, bitsPerSample: 8,
                                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                              bytesPerRow: 0, bitsPerPixel: 0))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1200, height: 800).fill()
    let lines = ["English OCR language test 4827", "简体中文文字识别测试 4827", "繁體中文字辨識測試 4827",
                 "日本語の文字認識テスト 4827", "한국어 문자 인식 테스트 4827"]
    for (index, line) in lines.enumerated() {
      (line as NSString).draw(at: NSPoint(x: 45, y: 700 - index * 125), withAttributes: [
        .font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black
      ])
    }
    NSGraphicsContext.restoreGraphicsState()
    return try storage.assets.save(data: #require(bitmap.representation(using: .png, properties: [:])), type: "public.png")
  }

  @Test func automaticallyRecognizesFiveScriptsAndPreservesLineBreaks() async throws {
    let storage = try Storage(storeURL: URL(fileURLWithPath: "/unused"), isStoredInMemoryOnly: true)
    defer { try? FileManager.default.removeItem(at: storage.assets.root.deletingLastPathComponent()) }
    let asset = try multilingualFixture(in: storage)
    let text = try await OCRService.recognize(url: storage.assets.url(for: asset.originalPath))
    for marker in ["English OCR", "简体中文", "繁體中文", "日本語", "한국어"] { #expect(text.contains(marker)) }
    #expect(text.split(separator: "\n").count == 5)
  }

  @Test(arguments: ["中文識別", "简体中文识别", "日本語の文字認識", "한국어 문자 인식"])
  func automaticRecognitionPreservesShortCJKInAnEnglishDominatedImage(_ phrase: String) async throws {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 800,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1200, height: 800).fill()
    for (index, line) in ["RELEASE CHECK 4827", "English OCR / \(phrase)",
      "alice@example.com", "13800138000"].enumerated() {
      (line as NSString).draw(at: NSPoint(x: 60, y: 650 - index * 130), withAttributes: [
        .font: NSFont.systemFont(ofSize: 42), .foregroundColor: NSColor.black
      ])
    }
    NSGraphicsContext.restoreGraphicsState()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Firr-mixed-short-\(UUID()).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try await OCRService.prepare(image: #require(bitmap.cgImage), at: url)
    let text = try await OCRService.recognize(url: url)
    for expected in ["RELEASE CHECK 4827", phrase, "alice@example.com", "13800138000"] {
      #expect(text.contains(expected))
    }
    #expect(text.split(separator: "\n").count == 4)
  }

  @Test func configuredLanguagesRecognizeTheirScript() async throws {
    let storage = try Storage(storeURL: URL(fileURLWithPath: "/unused"), isStoredInMemoryOnly: true)
    defer { try? FileManager.default.removeItem(at: storage.assets.root.deletingLastPathComponent()) }
    let asset = try multilingualFixture(in: storage)
    let url = try storage.assets.url(for: asset.originalPath)
    for (language, marker) in [("en-US", "English OCR"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"),
                               ("ja-JP", "日本語"), ("ko-KR", "한국어")] {
      let text = try await OCRService.recognize(url: url, languages: [language])
      #expect(text.contains(marker), "Configured recognition language: \(language)")
    }
  }

  @Test func recognizesMirroredImageUsingMetadataOrientation() async throws {
    let storage = try Storage(storeURL: URL(fileURLWithPath: "/unused"), isStoredInMemoryOnly: true)
    defer { try? FileManager.default.removeItem(at: storage.assets.root.deletingLastPathComponent()) }
    let original = try fixture(in: storage)
    let source = try #require(CGImageSourceCreateWithURL(try storage.assets.url(for: original.originalPath) as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: CGFloat(image.width), y: 0)
    context.scaleBy(x: -1, y: 1)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let mirrored = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, mirrored,
                              [kCGImagePropertyOrientation: CGImagePropertyOrientation.upMirrored.rawValue] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    let taggedSource = try #require(CGImageSourceCreateWithData(data, nil))
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(taggedSource, 0, nil) as? [CFString: Any])
    #expect((properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value == CGImagePropertyOrientation.upMirrored.rawValue)
    let asset = try storage.assets.save(data: data as Data, type: "public.tiff")
    let text = try await OCRService.recognize(url: storage.assets.url(for: asset.originalPath), languages: ["en-US"])
    #expect(text.contains("LOCAL OCR 4827"))
  }

  @Test func workerRejectsMissingExecutableAndInvalidPackets() async throws {
    let missing = OCRWorkerOperation(executable: URL(fileURLWithPath: "/nonexistent/FirrOCRWorker"), input: Data())
    do { _ = try await missing.value(); Issue.record("Missing worker succeeded") } catch { }
    for packet in ["{}", "{\"version\":2,\"text\":\"stale\",\"failed\":false}",
                   "{\"version\":1,\"failed\":true}"] {
      let operation = OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/printf"),
                                        arguments: ["%s", packet], input: Data())
      do { _ = try await operation.value(); Issue.record("Invalid packet succeeded") }
      catch { #expect(error as? OCRWorkerFailure == .invalidResponse) }
    }
    let valid = OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/printf"),
                                   arguments: ["%s", "{\"version\":1,\"text\":\"\",\"failed\":false}"], input: Data())
    #expect(try await valid.value().isEmpty)
    let oversized = OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/head"),
                                      arguments: ["-c", String(OCRWorkerWire.maximumResponseBytes + 1), "/dev/zero"], input: Data())
    do { _ = try await oversized.value(); Issue.record("Oversized worker output succeeded") }
    catch { #expect(error as? OCRWorkerFailure == .oversizedResponse) }
  }

  @Test func stalledTextWorkerIsReapedAndReleasesTheSlot() async throws {
    let pool = OCRWorkerPool()
    let child = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    let operation = OCRWorkerOperation(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
      input: Data(), timeout: .milliseconds(300), onStart: { pid in child.withLock { $0 = pid } })
    do {
      _ = try await pool.run(operation, priority: .interactive)
      Issue.record("Stalled worker succeeded")
    } catch { #expect(error as? OCRWorkerFailure == .timedOut) }
    let pid = try #require(child.withLock { $0 })
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
    let next = OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/printf"),
      arguments: ["%s", #"{"version":1,"text":"next","failed":false}"#], input: Data())
    #expect(try await pool.run(next, priority: .interactive).text == "next")
  }

  @Test func workerCancellationReapsRunningChildAndPreventsPrecancelledLaunch() async throws {
    let child = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    let operation = OCRWorkerOperation(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                      input: Data(), onStart: { pid in child.withLock { $0 = pid } })
    let task = Task { try await operation.value() }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while child.withLock({ $0 == nil }) && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let pid = try #require(child.withLock { $0 })
    let start = ContinuousClock.now
    task.cancel()
    do { _ = try await task.value; Issue.record("Cancelled worker succeeded") }
    catch { #expect(error is CancellationError) }
    #expect(start.duration(to: .now) < .seconds(2))
    #expect(kill(pid, 0) == -1 && errno == ESRCH)

    let neverStarted = OSAllocatedUnfairLock(initialState: false)
    let cancelled = Task { @MainActor in
      let operation = OCRWorkerOperation(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                        input: Data(), onStart: { _ in neverStarted.withLock { $0 = true } })
      return try await operation.value()
    }
    cancelled.cancel()
    do { _ = try await cancelled.value; Issue.record("Precancelled worker succeeded") }
    catch { #expect(error is CancellationError) }
    #expect(!neverStarted.withLock { $0 })
  }

  @Test func earlyChildExitDoesNotSignalOrHangApplication() async {
    for _ in 0..<20 {
      let operation = OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/false"),
                                        input: Data(repeating: 65, count: OCRWorkerWire.maximumRequestBytes))
      do { _ = try await operation.value(); Issue.record("Failed child succeeded") } catch { }
    }
  }

  private func awaitIdle(_ coordinator: ModuleCoordinator) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(90))
    while coordinator.isRecognizing && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(!coordinator.isRecognizing, "OCR worker did not finish before deadline")
    if coordinator.isRecognizing { coordinator.cancelOCR() }
  }

  @Test func blankImageIndexingPreservesImageAndClipboardWithoutCreatingTextHistory() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled], languages = Preferences[.ocrLanguages]
    let clipboardEnabled = Preferences[.clipboardModuleEnabled]
    let coordinator = ModuleCoordinator()
    defer {
      coordinator.cancelOCR(); History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled; Preferences[.ocrLanguages] = languages
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
    }
    Preferences[.ocrModuleEnabled] = true; Preferences[.ocrLanguages] = []
    Preferences[.clipboardModuleEnabled] = false
    Clipboard.shared.stop(); History.shared.clearAll()
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 512, pixelsHigh: 320, bitsPerSample: 8,
                                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                              bytesPerRow: 0, bitsPerPixel: 0))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 512, height: 320).fill()
    NSGraphicsContext.restoreGraphicsState()
    let asset = try Storage.shared.assets.save(data: #require(bitmap.representation(using: .png, properties: [:])), type: "public.png")
    let item = try History.shared.add(HistoryItem(contents: [HistoryItemContent(asset: asset)])).item
    item.pin = "b"
    Clipboard.shared.copy(item, recordCopy: false)
    let original = try #require(board.data(forType: .png))
    var result: Result<String, Error>?
    coordinator.enqueueOCR(for: item) { result = $0 }
    try await awaitIdle(coordinator)
    let text = try #require(result).get()
    #expect(text.isEmpty && item.ocrState == "empty" && item.ocrSearchIndex.isEmpty)
    #expect(item.pin == "b" && item.imageAsset == asset)
    #expect(board.data(forType: .png) == original && board.string(forType: .string) == nil)
    #expect(History.shared.items.count == 1 && !Clipboard.shared.isMonitoring)
  }

  @Test(arguments: [false, true], [false, true])
  func historyOCRCopiesFullResultFromCacheOrRecognition(_ cached: Bool, _ removesBreaks: Bool) async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled], clipboardEnabled = Preferences[.clipboardModuleEnabled]
    let previousBreaks = Preferences[.ocrRemoveLineBreaks]
    Preferences[.ocrModuleEnabled] = true
    Preferences[.clipboardModuleEnabled] = false
    Preferences[.ocrRemoveLineBreaks] = removesBreaks
    Clipboard.shared.stop(); History.shared.clearAll(); board.clearContents()
    let text = String(repeating: "Full recognized line\n", count: 100) + "FINAL OCR LINE"
    var calls = 0
    let coordinator = ModuleCoordinator(recognizeText: { _, _, _, interactive in
      #expect(interactive)
      calls += 1
      return text
    })
    defer {
      coordinator.cancelOCR(); History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
      Preferences[.ocrRemoveLineBreaks] = previousBreaks
    }
    let asset = try fixture(in: Storage.shared)
    let item = try History.shared.add(HistoryItem(contents: [HistoryItemContent(asset: asset)])).item
    item.title = "Short display title"
    if cached { item.ocrText = text; item.ocrState = "complete" }
    coordinator.copyRecognizedText(for: item)
    try await awaitIdle(coordinator)
    #expect(calls == (cached ? 0 : 1))
    #expect(board.string(forType: .string) == OCRTextFormatting.defaultOutput(text))
    #expect(board.string(forType: .string)?.hasSuffix("FINAL OCR LINE") == true)
    #expect(item.ocrText == text)
    #expect(History.shared.items.contains { $0.item.text == OCRTextFormatting.defaultOutput(text) })
  }

  @Test func historyOCRWithoutTextPreservesClipboardAndDisabledModuleDoesNotRecognize() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled], clipboardEnabled = Preferences[.clipboardModuleEnabled]
    Preferences[.ocrModuleEnabled] = true
    Preferences[.clipboardModuleEnabled] = false
    Clipboard.shared.stop(); History.shared.clearAll(); board.clearContents()
    board.setString("Keep existing copy", forType: .string)
    var calls = 0
    let coordinator = ModuleCoordinator(recognizeText: { _, _, _, _ in calls += 1; return "" })
    defer {
      coordinator.cancelOCR(); History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
    }
    let asset = try fixture(in: Storage.shared)
    let item = try History.shared.add(HistoryItem(contents: [HistoryItemContent(asset: asset)])).item
    coordinator.copyRecognizedText(for: item)
    try await awaitIdle(coordinator)
    #expect(calls == 1 && item.ocrState == "empty")
    #expect(board.string(forType: .string) == "Keep existing copy")
    Preferences[.ocrModuleEnabled] = false
    coordinator.copyRecognizedText(for: item)
    #expect(calls == 1 && !coordinator.isRecognizing)
    #expect(board.string(forType: .string) == "Keep existing copy")
  }

  @Test func coordinatorSavesLateOCRWithoutOverwritingANewerExplicitCopy() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled], languages = Preferences[.ocrLanguages]
    let clipboardEnabled = Preferences[.clipboardModuleEnabled]
    let coordinator = ModuleCoordinator()
    defer {
      coordinator.cancelOCR()
      History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled
      Preferences[.ocrLanguages] = languages
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
    }
    Preferences[.ocrModuleEnabled] = true
    Preferences[.ocrLanguages] = ["en-US"]
    Preferences[.clipboardModuleEnabled] = false
    Clipboard.shared.stop()
    History.shared.clearAll()
    board.clearContents()
    let asset = try fixture(in: Storage.shared)
    let saved = try History.shared.add(HistoryItem(contents: [HistoryItemContent(asset: asset)])).item
    coordinator.enqueueOCR(for: saved, copyText: true)
    #expect(coordinator.isRecognizing)
    // A newer explicit copy owns the system clipboard; late OCR still enters history.
    let intermediate = try History.shared.addText("COPIED WHILE OCR WAS PENDING").item
    Clipboard.shared.copy(intermediate, recordCopy: false)
    #expect(board.string(forType: .string) == "COPIED WHILE OCR WAS PENDING")
    try await awaitIdle(coordinator)
    #expect(saved.ocrState == "complete" && saved.ocrText.contains("LOCAL OCR 4827"))
    #expect(OCRIndex.matches("LOCAL OCR", index: saved.ocrSearchIndex))
    #expect(saved.contents.first?.value == nil && saved.imageAsset == asset)
    #expect(board.string(forType: .string) == "COPIED WHILE OCR WAS PENDING")
    #expect(!Clipboard.shared.isMonitoring)
    let all = Array(History.shared.items)
    #expect(all.count == 3)
    #expect(all.filter { $0.item.hasImage }.count == 1)
    #expect(all.filter { $0.item.text?.contains("LOCAL OCR 4827") == true }.count == 1)
    let newest = try #require(Sorter().sort(all.map(\.item), by: .lastCopiedAt).first)
    #expect(newest.text?.contains("LOCAL OCR 4827") == true)
    #expect(newest.lastCopiedAt > intermediate.lastCopiedAt)
  }

  @Test func cancellingQueuedOCRCannotCopyOrWriteLateMetadataAndDisabledModuleRejectsWork() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled], clipboardEnabled = Preferences[.clipboardModuleEnabled]
    let coordinator = ModuleCoordinator()
    defer {
      coordinator.cancelOCR()
      History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
    }
    Preferences[.ocrModuleEnabled] = true
    Preferences[.clipboardModuleEnabled] = false
    Clipboard.shared.stop()
    History.shared.clearAll()
    board.clearContents()
    board.setString("preserve existing clipboard", forType: .string)
    let asset = try fixture(in: Storage.shared)
    let saved = try History.shared.add(HistoryItem(contents: [HistoryItemContent(asset: asset)])).item
    coordinator.enqueueOCR(for: saved, copyText: true)
    coordinator.cancelOCR()
    Preferences[.ocrModuleEnabled] = false
    try await awaitIdle(coordinator)
    #expect(saved.ocrState == "cancelled" && saved.ocrText.isEmpty && saved.ocrSearchIndex.isEmpty)
    #expect(board.string(forType: .string) == "preserve existing clipboard")
    #expect(History.shared.items.count == 1)
    coordinator.enqueueOCR(for: saved, copyText: true)
    #expect(!coordinator.isRecognizing && saved.ocrState == "cancelled")
  }

  @Test func explicitCopyJoinsPendingImageIndexingAndNotifiesEveryEditor() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled], languages = Preferences[.ocrLanguages]
    let coordinator = ModuleCoordinator()
    defer {
      coordinator.cancelOCR()
      History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled
      Preferences[.ocrLanguages] = languages
    }
    Preferences[.ocrModuleEnabled] = true
    Preferences[.ocrLanguages] = ["en-US"]
    History.shared.clearAll()
    board.clearContents()
    board.setString("preserve until OCR completes", forType: .string)
    let asset = try fixture(in: Storage.shared)
    let item = try History.shared.add(HistoryItem(contents: [HistoryItemContent(asset: asset)])).item
    // Same main-actor turn: indexing is active but has not yet performed Vision.
    coordinator.enqueueOCR(for: item)
    var results: [Result<String, Error>] = []
    coordinator.enqueueOCR(for: item, copyText: true) { results.append($0) }
    coordinator.enqueueOCR(for: item, copyText: true) { results.append($0) }
    try await awaitIdle(coordinator)
    #expect(results.count == 2)
    for result in results {
      if case .success(let text) = result { #expect(text.contains("LOCAL OCR 4827")) }
      else { Issue.record("An explicit editor request was rejected while indexing the same image") }
    }
    #expect(board.string(forType: .string)?.contains("LOCAL OCR 4827") == true)
    #expect(History.shared.items.filter { $0.item.text?.contains("LOCAL OCR 4827") == true }.count == 1)
  }

  @Test func editorOCRSelectsDefaultBackendAndCopyDoesNotTriggerRecognition() async throws {
    let enabled = Preferences[.ocrModuleEnabled], clipboardEnabled = Preferences[.clipboardModuleEnabled]
    Preferences[.ocrModuleEnabled] = true
    Preferences[.clipboardModuleEnabled] = false; Clipboard.shared.stop()
    var visionCalls = 0, defaultCalls = 0
    let coordinator = ModuleCoordinator(recognizeText: { url, _, _, interactive in
      #expect(FileManager.default.fileExists(atPath: url.path) && interactive)
      defaultCalls += 1; return "DEFAULT LIVE TEXT"
    }, recognizeVisionText: { url, _, _, interactive in
      #expect(FileManager.default.fileExists(atPath: url.path) && interactive)
      visionCalls += 1; return "VISION LOCAL TEXT"
    })
    defer { coordinator.cancelOCR(); Preferences[.ocrModuleEnabled] = enabled; Preferences[.clipboardModuleEnabled] = clipboardEnabled; History.shared.clearAll() }
    let asset = try fixture(in: Storage.shared)
    let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
    var result: Result<String, Error>?
    coordinator.recognize(image: image) { result = $0 }
    try await awaitIdle(coordinator)
    #expect(defaultCalls == 1 && visionCalls == 0)
    #expect(try #require(result).get() == "DEFAULT LIVE TEXT")
    #expect(Clipboard.defaultPasteboard.string(forType: .string) == "DEFAULT LIVE TEXT")
    coordinator.recognize(image: image, visionOnly: true) { result = $0 }
    try await awaitIdle(coordinator)
    #expect(defaultCalls == 1 && visionCalls == 1)
    #expect(try #require(result).get() == "VISION LOCAL TEXT")
    let controller = AnnotationWindowController(image: image, onClose: {})
    defer { controller.window?.close() }
    controller.session.onRecognize = { _ in Issue.record("Copy must not invoke OCR") }
    controller.session.selectRegion(CGRect(x: 0, y: 0, width: 100, height: 80))
    controller.copyImage()
    #expect(!controller.session.isRecognizing && defaultCalls == 1 && visionCalls == 1)
    #expect(Clipboard.defaultPasteboard.data(forType: .png) != nil)
  }

  @Test func editorOCRDoesNotPublishAnIntermediateImageAndEmptyResultsKeepClipboard() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled], languages = Preferences[.ocrLanguages]
    let clipboardEnabled = Preferences[.clipboardModuleEnabled]
    let coordinator = ModuleCoordinator()
    defer {
      coordinator.cancelOCR(); History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled; Preferences[.ocrLanguages] = languages
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
    }
    Preferences[.ocrModuleEnabled] = true; Preferences[.ocrLanguages] = ["en-US"]
    Preferences[.clipboardModuleEnabled] = false; Clipboard.shared.stop()
    History.shared.clearAll(); board.clearContents(); board.setString("before OCR", forType: .string)
    let asset = try fixture(in: Storage.shared)
    let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
    var result: Result<String, Error>?
    coordinator.recognize(image: image) { result = $0 }
    #expect(History.shared.items.isEmpty)
    try await awaitIdle(coordinator)
    #expect(try #require(result).get().contains("LOCAL OCR 4827"))
    #expect(History.shared.items.count == 1 && History.shared.items.allSatisfy { !$0.item.hasImage })
    let c = try #require(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.setFillColor(NSColor.white.cgColor); c.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
    let blank = try #require(c.makeImage())
    board.clearContents(); board.setString("keep after blank OCR", forType: .string)
    coordinator.recognize(image: blank)
    try await awaitIdle(coordinator)
    #expect(board.string(forType: .string) == "keep after blank OCR")
    #expect(History.shared.items.count == 1)
  }

  @Test(arguments: [false, true])
  func lineBreakDefaultInitializesThePanelAndManualToggleRestoresOriginalText(_ removesBreaks: Bool) throws {
    let previous = Preferences[.ocrRemoveLineBreaks]
    Preferences[.ocrRemoveLineBreaks] = removesBreaks
    defer { Preferences[.ocrRemoveLineBreaks] = previous; History.shared.clearAll() }
    let original = "hello\nworld", translated = "第一行\n第二行"
    let panel = OCRResultPanel(text: original, copied: true, isTranslation: true,
      translatedText: translated, onClose: {})
    defer { panel.close() }
    #expect(panel.state.originalText == original && panel.state.rawTranslatedText == translated)
    #expect(panel.state.text == (removesBreaks ? "hello world" : original))
    #expect(panel.state.displayedTranslatedText == (removesBreaks ? "第一行第二行" : translated))
    #expect(panel.state.buttonTitle == (removesBreaks ? "Add break" : "Cut break"))
    let beforeToggle = Clipboard.defaultPasteboard.string(forType: .string)
    panel.toggleBreaks()
    #expect(!panel.state.copied && Clipboard.defaultPasteboard.string(forType: .string) == beforeToggle)
    panel.copyTranslation()
    #expect(Clipboard.defaultPasteboard.string(forType: .string) == (removesBreaks ? translated : "第一行第二行"))
    #expect(Preferences[.ocrRemoveLineBreaks] == removesBreaks)
    panel.toggleBreaks()
    #expect(panel.state.text == (removesBreaks ? "hello world" : original))
    Preferences[.ocrRemoveLineBreaks] = !removesBreaks
    #expect(panel.state.removesBreaks == removesBreaks)
    let next = OCRResultDisplayState(text: original, copied: false)
    #expect(next.removesBreaks == !removesBreaks)
  }

  @Test(arguments: [false, true], ["ocr", "translation", "translation-failure"])
  func lineBreakDefaultFormatsDeliveredCopiesAndHistoryWhilePreservingRawRecognition(_ removesBreaks: Bool, _ mode: String) async throws {
    for interveningCopy in [false, true] {
      let board = Clipboard.defaultPasteboard
      try #require(board.name != NSPasteboard.general.name)
      let previous = Preferences[.ocrRemoveLineBreaks], enabled = Preferences[.ocrModuleEnabled]
      let clipboardEnabled = Preferences[.clipboardModuleEnabled]
      Preferences[.ocrRemoveLineBreaks] = removesBreaks
      Preferences[.ocrModuleEnabled] = true; Preferences[.clipboardModuleEnabled] = false
      Clipboard.shared.stop(); History.shared.clearAll()
      board.clearContents(); board.setString("before OCR", forType: .string)
      let original = "hello\nworld", translated = "第一行\n第二行"
      let coordinator = ModuleCoordinator(recognizeText: { _, _, _, _ in original }, translateText: { text, _ in
        #expect(text == original)
        if mode == "translation-failure" { throw TranslationService.Failure.translationFailed }
        return translated
      })
      defer {
        coordinator.cancelOCR(); History.shared.clearAll()
        Preferences[.ocrRemoveLineBreaks] = previous; Preferences[.ocrModuleEnabled] = enabled
        Preferences[.clipboardModuleEnabled] = clipboardEnabled
      }
      let asset = try fixture(in: Storage.shared)
      let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
      var outcome: Result<String, Error>?
      coordinator.recognize(image: image, translate: mode != "ocr") { outcome = $0 }
      if interveningCopy { board.clearContents(); board.setString("new user copy", forType: .string) }
      try await awaitIdle(coordinator)
      let raw = mode == "translation" ? translated : original
      let expected = removesBreaks ? (mode == "translation" ? "第一行第二行" : "hello world") : raw
      #expect(try #require(outcome).get() == raw)
      #expect(History.shared.items.contains { $0.item.text == expected })
      let expectedCopy = interveningCopy ? "new user copy" : (mode == "translation-failure" ? "before OCR" : expected)
      #expect(board.string(forType: .string) == expectedCopy)
    }
  }

  @Test func removingLineBreaksDoesNotFlattenImageOCRMetadata() async throws {
    let previous = Preferences[.ocrRemoveLineBreaks], enabled = Preferences[.ocrModuleEnabled]
    let clipboardEnabled = Preferences[.clipboardModuleEnabled]
    Preferences[.ocrRemoveLineBreaks] = true; Preferences[.ocrModuleEnabled] = true
    Preferences[.clipboardModuleEnabled] = false; Clipboard.shared.stop(); History.shared.clearAll()
    let coordinator = ModuleCoordinator(recognizeText: { _, _, _, _ in "first\nsecond" })
    defer {
      coordinator.cancelOCR(); History.shared.clearAll()
      Preferences[.ocrRemoveLineBreaks] = previous; Preferences[.ocrModuleEnabled] = enabled
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
    }
    let asset = try fixture(in: Storage.shared)
    let item = try History.shared.add(HistoryItem(contents: [HistoryItemContent(asset: asset)])).item
    let changeCount = Clipboard.defaultPasteboard.changeCount
    coordinator.enqueueOCR(for: item)
    try await awaitIdle(coordinator)
    #expect(item.ocrText == "first\nsecond" && item.ocrState == "complete")
    #expect(Clipboard.defaultPasteboard.changeCount == changeCount)
    #expect(OCRTextFormatting.defaultOutput(item.ocrText) == "first second")
    #expect(item.ocrText == "first\nsecond")
  }

  @Test func resultLineBreakToggleRestoresExactlyTheRecognizedText() {
    let original = "LOCAL NOTE 4827\n箭头 · 矩形 · 文字"
    let state = OCRResultDisplayState(text: original, copied: true)
    #expect(state.text == original && state.buttonTitle == "Cut break")
    state.toggleBreaks()
    #expect(!state.text.contains("\n") && state.buttonTitle == "Add break")
    state.toggleBreaks()
    #expect(state.text == original)
    #expect(OCRResultPanel.displayDuration == .seconds(5))
  }
  @Test func resultOverlayIsTopCenteredAndClampedToTheCurrentDisplay() {
    let visible = CGRect(x: -1440, y: 0, width: 1440, height: 875)
    let page = CGRect(x: -1300, y: 120, width: 1000, height: 700)
    let frame = OCRResultPanel.overlayFrame(anchor: page, visibleFrame: visible)
    #expect(frame.midX == visible.midX && frame.maxY == visible.maxY - 60)
    #expect(visible.contains(frame))
    let offscreen = OCRResultPanel.overlayFrame(anchor: CGRect(x: -1700, y: 20, width: 400, height: 1100), visibleFrame: visible)
    #expect(visible.contains(offscreen))
  }
  @Test(arguments: [CGRect(x: -1440, y: 0, width: 1440, height: 900),
                    CGRect(x: 1920, y: 1080, width: 1080, height: 1920)])
  func allHintsShareTheScreenCenterAndSixtyPointTopInset(_ screen: CGRect) {
    for size in [CGSize(width: 80, height: 28), CGSize(width: 220, height: 40), CGSize(width: 480, height: 144)] {
      let frame = ScreenHintPlacement.frame(size: size, screenFrame: screen)
      #expect(frame.midX == screen.midX && frame.maxY == screen.maxY - 60)
      #expect(screen.contains(frame))
    }
    let offscreenAnchor = CGRect(x: -9000, y: -5000, width: 200, height: 100)
    #expect(OCRResultPanel.overlayFrame(anchor: offscreenAnchor, visibleFrame: screen).midX == screen.midX)
  }
  @Test func resultOverlayDoesNotTakeFocusAndDismissesOnlyOnceAfterRearming() async throws {
    var closed = 0
    let controller = OCRResultPanel(text: "one\ntwo", copied: true, dismissAfter: .milliseconds(20), onClose: { closed += 1 })
    #expect(controller.window?.canBecomeKey == false && controller.window?.canBecomeMain == false)
    #expect(controller.window?.styleMask.contains(.titled) == false)
    #expect(controller.window?.frame.width == 420)
    #expect((controller.window?.frame.height ?? 200) < 144)
    controller.restartDismissal(); controller.restartDismissal()
    for _ in 0..<200 {
      if controller.isClosed { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(controller.isClosed && closed == 1)
    #expect(controller.window?.contentViewController == nil)
    controller.close(); controller.restartDismissal()
    #expect(closed == 1)
  }

  @Test func compactResultsFitTheirContentWithoutAnEmptyBody() async throws {
    let empty = OCRResultPanel(text: "", copied: false, onClose: {})
    let error = OCRResultPanel(text: "", copied: false, isError: true, error: "Unable to recognize text", onClose: {})
    let single = OCRResultPanel(text: "One line", copied: true, onClose: {})
    let multi = OCRResultPanel(text: "First line\nSecond line\nThird line\nFourth line", copied: true, onClose: {})
    defer { [empty, error, single, multi].forEach { $0.close() } }
    for panel in [empty, error, single, multi] { await settlePrompt(panel) }
    for panel in [empty, error] {
      #expect((panel.window?.frame.height ?? 200) <= 64)
      #expect((panel.window?.frame.height ?? 0) >= 44)
    }
    #expect((single.window?.frame.height ?? 0) >= 52)
    for panel in [empty, error, single, multi] { #expect(panel.window?.frame.width == 420) }
    #expect((multi.window?.frame.height ?? 0) > (single.window?.frame.height ?? 0))
    #expect((multi.window?.frame.height ?? 200) < 144)
    for (name, panel) in [("ocr-empty", empty), ("ocr-error", error), ("ocr-single", single), ("ocr-multi", multi)] {
      try recordPromptPreview(window: panel.window, name: name)
    }
  }

  @Test func rearmingDuringFadeCancelsTheObsoleteExitAndClosesOnce() async throws {
    var closed = 0
    let panel = OCRResultPanel(text: "first\nsecond", copied: true, dismissAfter: .milliseconds(80), onClose: { closed += 1 })
    panel.present(); panel.restartDismissal()
    defer { panel.close() }
    for _ in 0..<100 {
      if panel.isDismissing { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(panel.isDismissing && !panel.isClosed)
    panel.setHovered(true)
    #expect(!panel.isDismissing && !panel.isClosed && panel.window?.isVisible == true)
    try await Task.sleep(for: .milliseconds(300))
    #expect(!panel.isDismissing && !panel.isClosed)
    panel.close()
    try await Task.sleep(for: .milliseconds(220))
    #expect(closed == 1 && panel.isClosed && panel.window?.contentViewController == nil)
  }

  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func narrowPromptsWrapLongContentAndKeepTranslationControls(_ appearance: NSAppearance.Name) async throws {
    let previous = NSApp.appearance
    NSApp.appearance = NSAppearance(named: appearance)
    defer { NSApp.appearance = previous }
    let text = String(repeating: "English 中文 繁體 日本語 한국어 long content. ", count: 10)
    let result = OCRResultPanel(text: text, copied: true, onClose: {})
    let translation = OCRResultPanel(text: text, copied: true, isTranslation: true,
      translatedText: text, onClose: {})
    let error = OCRResultPanel(text: "", copied: false, isError: true, error: text, onClose: {})
    let failedTranslation = OCRResultPanel(text: text, copied: false, isTranslation: true,
      translationError: text, onClose: {})
    let progress = OCRProgressPanel(cancel: {})
    defer { result.close(); translation.close(); error.close(); failedTranslation.close(); progress.close() }
    for (name, controller) in [("long-result", result as NSWindowController), ("translation", translation),
                               ("long-error", error), ("translation-error", failedTranslation), ("progress", progress)] {
      let window = try #require(controller.window)
      if let result = controller as? OCRResultPanel { await settlePrompt(result) }
      let expectedWidth: CGFloat = controller is OCRResultPanel ? 420 : 250
      #expect(window.frame.width == expectedWidth)
      #expect(window.contentView?.fittingSize.width == expectedWidth)
      #expect(window.frame.height > 0)
      try recordPromptPreview(window: window, name: name + "-" + String(describing: appearance))
    }
    #expect((translation.window?.frame.height ?? 0) > (result.window?.frame.height ?? 0))
  }

  private func settlePrompt(_ panel: OCRResultPanel) async {
    for _ in 0..<12 {
      panel.window?.contentView?.layoutSubtreeIfNeeded()
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test func regionMenuResultStartsAtTheFirstLine() async throws {
    let text = (1...27).map { $0 == 12 || $0 == 22 ? "" : "项目 \($0)" }.joined(separator: "\n")
    let panel = OCRResultPanel(text: text, copied: true, onClose: {})
    defer { panel.close() }
    let window = try #require(panel.window)
    window.appearance = NSAppearance(named: .aqua)
    await settlePrompt(panel)
    func scrollView(in view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView { return scroll }
      return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
    let content = try #require(window.contentView)
    let scroll = try #require(scrollView(in: content))
    let document = try #require(scroll.documentView)
    func topLineInkCount() throws -> Int {
      let clip = scroll.contentView
      clip.layoutSubtreeIfNeeded()
      let bounds = clip.bounds
      let bitmap = try #require(clip.bitmapImageRepForCachingDisplay(in: bounds))
      clip.cacheDisplay(in: bounds, to: bitmap)
      let scale = CGFloat(bitmap.pixelsWide) / bounds.width
      return (0..<Int(15 * scale)).reduce(0) { count, y in
        count + (0..<Int(60 * scale)).filter { x in
          guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
          return color.alphaComponent > 0.2 && color.brightnessComponent < 0.45
        }.count
      }
    }
    let normalInk = try topLineInkCount()
    try #require(normalInk > 0)
    // Reproduce the intermediate frame from a height change before the viewport catches up.
    document.setFrameSize(NSSize(width: document.frame.width, height: document.frame.height + 240))
    #expect(try topLineInkCount() >= normalInk)
    try recordPromptPreview(window: window, name: "ocr-menu-size-transition")
  }

  @Test func escapeShortcutIsScopedToTheCurrentOCRAndTranslationResult() throws {
    let presenter = OCRResultPresenter(environment: AppEnvironment(arguments: ["enable-testing"], environment: [:]))
    defer { presenter.dismiss() }
    let escape = HotKeys.Shortcut(.escape, modifiers: [])
    let probe = HotKeys.Name("test.escapeAvailability")
    try #require(HotKeys.isAvailable(escape, for: probe))
    presenter.show(text: "Recognized text", copied: true)
    let ocr = try #require(presenter.current)
    #expect(HotKeys.registrationFailure(for: HotKeys.Name("firr.dismissOCRResult")) == nil)
    #expect(!HotKeys.isAvailable(escape, for: probe))
    #expect(ocr.window?.canBecomeKey == false)
    presenter.showTranslation(originalText: "Recognized text", translatedText: "翻译文本", copied: false)
    #expect(ocr.isClosed)
    #expect(!HotKeys.isAvailable(escape, for: probe))
    presenter.showNotice("Notice")
    #expect(HotKeys.isAvailable(escape, for: probe))
    presenter.show(text: "Recognized text", copied: true)
    presenter.dismiss()
    #expect(HotKeys.isAvailable(escape, for: probe))
  }

  @Test func resultOverflowUsesEightRenderedLinesIncludingAutomaticWrapping() async throws {
    let eight = OCRResultPanel(text: (1...8).map { "Line \($0)" }.joined(separator: "\n"), copied: true, onClose: {})
    let nine = OCRResultPanel(text: (1...9).map { "Line \($0)" }.joined(separator: "\n"), copied: true, onClose: {})
    let wrapped = OCRResultPanel(text: String(repeating: "中文 English 日本語 한국어 ", count: 60), copied: true, onClose: {})
    defer { [eight, nine, wrapped].forEach { $0.close() } }
    for panel in [eight, nine, wrapped] { await settlePrompt(panel) }
    #expect(!eight.state.hasOverflow)
    #expect(nine.state.hasOverflow && wrapped.state.hasOverflow)
    #expect(!wrapped.state.originalText.contains("\n"))
    #expect((eight.window?.frame.height ?? 0) > 150)
    try recordPromptPreview(window: nine.window, name: "ocr-nine-lines")
  }

  @Test func expandedResultScrollsToTheEndWithinTheScreenHeightCapWithoutCopying() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    board.clearContents(); board.setString("keep this copy", forType: .string)
    let original = (1...150).map { "Line \($0) 中文 English" }.joined(separator: "\n")
    let panel = OCRResultPanel(text: original, copied: false, onClose: {})
    defer { panel.close() }
    await settlePrompt(panel)
    let collapsedWindow = try #require(panel.window)
    let collapsedHeight = collapsedWindow.frame.height
    panel.setHovered(true)
    await settlePrompt(panel)
    let window = try #require(panel.window)
    #expect(panel.state.isExpanded && panel.state.hasOverflow)
    #expect(window.frame.height > collapsedHeight)
    #expect(window.frame.height <= OCRResultPanel.maximumExpandedHeight(screenFrame: NSScreen.hintScreenFrame(for: nil)))
    #expect(window.canBecomeKey == false && window.canBecomeMain == false)
    #expect(board.string(forType: .string) == "keep this copy")
    func scrollView(in view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView { return scroll }
      return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
    let content = try #require(window.contentView)
    let scroll = try #require(scrollView(in: content))
    let document = try #require(scroll.documentView)
    #expect(document.bounds.height > scroll.contentView.bounds.height)
    #expect(scroll.hasVerticalScroller && !scroll.autohidesScrollers && scroll.scrollerStyle == .legacy)
    let scroller = try #require(scroll.verticalScroller)
    #expect(!scroller.isHidden && scroller.frame.width > 0 && scroller.knobProportion < 1)
    let end = document.bounds.height - scroll.contentView.bounds.height
    scroll.contentView.scroll(to: CGPoint(x: 0, y: end))
    scroll.reflectScrolledClipView(scroll.contentView)
    #expect(abs(scroll.contentView.bounds.origin.y - end) < 1)
    try recordPromptPreview(window: window, name: "ocr-expanded-scrolled-to-end")
    panel.setHovered(false)
    await settlePrompt(panel)
    #expect(!panel.state.isExpanded && window.frame.height == collapsedHeight)
    #expect(!scroll.hasVerticalScroller)
    #expect(abs(scroll.contentView.bounds.origin.y) < 1)
  }

  @Test func translationOverflowTracksBothColumnsAndLateTranslation() async throws {
    let long = (1...30).map { "第 \($0) 行" }.joined(separator: "\n")
    let panel = OCRResultPanel(text: "Short original", copied: true, isTranslation: true,
      translatedText: "Short translation", onClose: {})
    defer { panel.close() }
    await settlePrompt(panel)
    #expect(!panel.state.hasOverflow)
    panel.setHovered(true)
    panel.state.rawTranslatedText = long
    await settlePrompt(panel)
    #expect(!panel.state.originalOverflows && panel.state.translationOverflows)
    panel.setHovered(true)
    await settlePrompt(panel)
    #expect(panel.state.isExpanded)
    #expect(try #require(panel.window).frame.height <= OCRResultPanel.maximumExpandedHeight(screenFrame: NSScreen.hintScreenFrame(for: nil)))
    try recordPromptPreview(window: panel.window, name: "translation-expanded")
    panel.state.rawTranslatedText = "Short again"
    await settlePrompt(panel)
    #expect(!panel.state.hasOverflow && panel.state.isExpanded && panel.isHovered)
    panel.setHovered(false)
    #expect(!panel.state.isExpanded)
    let originalOnly = OCRResultPanel(text: long, copied: true, isTranslation: true,
      translatedText: "Short", onClose: {})
    defer { originalOnly.close() }
    await settlePrompt(originalOnly)
    #expect(originalOnly.state.originalOverflows && !originalOnly.state.translationOverflows)
  }

  @Test func hoverSuspendsDismissalAndLeavingStartsAFreshDeadline() async throws {
    var closed = 0
    let panel = OCRResultPanel(text: "Hover to read", copied: true,
      dismissAfter: .milliseconds(60), onClose: { closed += 1 })
    defer { panel.close() }
    panel.restartDismissal()
    panel.setHovered(true)
    // Actions while hovering must not accidentally arm another dismissal.
    panel.restartDismissal()
    try await Task.sleep(for: .milliseconds(150))
    #expect(panel.isHovered && !panel.isClosed && !panel.isDismissing && closed == 0)
    panel.setHovered(false)
    try await Task.sleep(for: .milliseconds(20))
    #expect(!panel.isClosed)
    for _ in 0..<100 {
      if panel.isClosed { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(panel.isClosed && closed == 1 && panel.window?.contentViewController == nil)
    panel.setHovered(true); panel.restartDismissal()
    #expect(!panel.isHovered && closed == 1)
  }

  @Test func nonactivatingResultUsesAlwaysActiveNativeHoverTracking() async throws {
    let panel = OCRResultPanel(text: String(repeating: "line\n", count: 30), copied: true, onClose: {})
    defer { panel.close() }
    await settlePrompt(panel)
    let window = try #require(panel.window)
    func tracker(in view: NSView) -> NSView? {
      if view.identifier?.rawValue == "ocr-result-hover-tracker" { return view }
      return view.subviews.lazy.compactMap { tracker(in: $0) }.first
    }
    let content = try #require(window.contentView)
    let tracking = try #require(tracker(in: content))
    #expect(tracking.bounds.width == content.bounds.width && abs(tracking.bounds.height - content.bounds.height) < 1)
    tracking.updateTrackingAreas()
    #expect(tracking.trackingAreas.contains { $0.options.contains(.activeAlways) })
    let entered = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero,
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, trackingNumber: 0, userData: nil))
    tracking.mouseEntered(with: entered)
    #expect(panel.isHovered && panel.state.isExpanded && !window.isKeyWindow)
    let exited = try #require(NSEvent.enterExitEvent(with: .mouseExited, location: .zero,
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, trackingNumber: 0, userData: nil))
    tracking.mouseExited(with: exited)
    #expect(!panel.isHovered && !panel.state.isExpanded && !window.isKeyWindow)
  }

  @Test func resultWidthClampsOnNarrowScreensWithoutChangingOtherHints() {
    let screen = CGRect(x: -320, y: 0, width: 320, height: 600)
    let frame = OCRResultPanel.overlayFrame(anchor: screen, visibleFrame: screen)
    #expect(frame.width == 280 && frame.midX == screen.midX && screen.contains(frame))
    #expect(OCRResultPanel.maximumExpandedHeight(screenFrame: screen) == 300)
    #expect(ScreenHintPlacement.promptWidth == 250)
  }

  @Test(arguments: [1, 2])
  func resultLogoUsesTheDisplayAreaAtBothBackingScales(_ scale: Int) throws {
    let image = try #require(NSImage(named: "FirrLogo"))
    let size = 24 * scale
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    graphics.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    image.draw(in: CGRect(x: 0, y: 0, width: 24, height: 24))
    NSGraphicsContext.restoreGraphicsState()
    let occupiedRows = (0..<size).filter { y in
      (0..<size).contains { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 }
    }
    let first = try #require(occupiedRows.first), last = try #require(occupiedRows.last)
    #expect(last - first + 1 >= 18 * scale)
  }

  @Test func resultToggleImmediatelyCopiesBothFlattenedAndOriginalLineBreaks() throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    History.shared.clearAll()
    let controller = OCRResultPanel(text: "first\nsecond", copied: true, onClose: {})
    defer { controller.close(); History.shared.clearAll() }
    controller.toggleBreaks()
    #expect(controller.state.text == "first second")
    #expect(board.string(forType: .string) == "first second")
    #expect(!controller.isClosed)
    controller.toggleBreaks()
    #expect(controller.state.text == "first\nsecond")
    #expect(board.string(forType: .string) == "first\nsecond")
  }

  @Test func resultRecognizesCompleteWebAddressesWithoutChangingAmbiguousCharacters() {
    #expect(OCRTextFormatting.webURL(in: " \nhttps://example.com/O0o?code=0oO#part\n")?.absoluteString
      == "https://example.com/O0o?code=0oO#part")
    #expect(OCRTextFormatting.webURL(in: "www.example.com")?.host == "www.example.com")
    #expect(OCRTextFormatting.webURL(in: "http://localhost:8080/")?.port == 8080)
    for text in ["", "1O3", "alice@example.com", "file:///tmp/index.html", "ftp://example.com", "https://",
                 "javascript:https://example.com", "See https://example.com", "https://example.com\n/path"] {
      #expect(OCRTextFormatting.webURL(in: text) == nil, Comment(rawValue: text))
    }
  }

  @Test func resultPassesExactRecognizedAddressToTheBrowserOpener() async throws {
    let address = "https://example.com/1O0o3"
    let panel = OCRResultPanel(text: address, copied: false, onClose: {})
    let plainText = OCRResultPanel(text: "See \(address)", copied: false, onClose: {})
    defer { panel.close(); plainText.close() }
    panel.present()
    await settlePrompt(panel)
    try recordPromptPreview(window: panel.window, name: "ocr-web-address")
    #expect(panel.window?.canBecomeKey == false)
    #expect(plainText.state.webURL == nil)
    await plainText.openRecognizedURL { _ in
      Issue.record("Ordinary text must not open the browser")
      return true
    }
    await panel.openRecognizedURL { _ in false }
    #expect(!panel.state.error.isEmpty && !panel.isClosed)
    var opened: URL?
    await panel.openRecognizedURL { opened = $0; return true }
    #expect(opened?.absoluteString == address && panel.isClosed)
  }

  @Test func languageResolutionHandlesAutoBidirectionalAndExplicitTargets() {
    let enToZh = TranslationService.resolveLanguages(for: "Hello world from Firr", preferredTarget: "auto", systemPreferredLanguage: "zh-Hans-CN")
    #expect(enToZh == TranslationService.LanguagePair(source: "en-US", target: "zh-Hans"))

    let enToZhHant = TranslationService.resolveLanguages(for: "Hello world from Firr", preferredTarget: "auto", systemPreferredLanguage: "zh-Hant-TW")
    #expect(enToZhHant == TranslationService.LanguagePair(source: "en-US", target: "zh-Hant"))

    let zhToEn = TranslationService.resolveLanguages(for: "这是一段简体中文测试内容", preferredTarget: "auto", systemPreferredLanguage: "zh-Hans-CN")
    #expect(zhToEn == TranslationService.LanguagePair(source: "zh-Hans", target: "en-US"))

    let jaToZh = TranslationService.resolveLanguages(for: "日本語の文字認識テスト", preferredTarget: "auto", systemPreferredLanguage: "zh-Hans-CN")
    #expect(jaToZh == TranslationService.LanguagePair(source: "ja-JP", target: "zh-Hans"))

    let koToZh = TranslationService.resolveLanguages(for: "한국어 문자 인식 테스트", preferredTarget: "auto", systemPreferredLanguage: "zh-Hans-CN")
    #expect(koToZh == TranslationService.LanguagePair(source: "ko-KR", target: "zh-Hans"))

    let explicitJa = TranslationService.resolveLanguages(for: "Hello world", preferredTarget: "ja-JP", systemPreferredLanguage: "en-US")
    #expect(explicitJa == TranslationService.LanguagePair(source: "en-US", target: "ja-JP"))

    let sameLanguage = TranslationService.resolveLanguages(for: "Hello world", preferredTarget: "en-US", systemPreferredLanguage: "zh-Hans-CN")
    #expect(sameLanguage == TranslationService.LanguagePair(source: "en-US", target: "en-US"))
  }

  @Test(arguments: [
    ("en-US", "  Hello from Firr!\nHow are you?\n", "  Hello from Firr!\nHow are you?\n"),
    ("ja-JP", "日本語の文章です。", "日本語の文章です。"),
    ("ko-KR", "한국어 문장입니다.", "한국어 문장입니다."),
    ("zh-Hant", "这是一段简体中文测试内容。\n请检查转换。", "這是一段簡體中文測試內容。\n請檢查轉換。"),
    ("zh-Hans", "這是一段繁體中文測試內容。\n請檢查轉換。", "这是一段繁体中文测试内容。\n请检查转换。")
  ])
  func translationHonorsExplicitTargetWithoutANewModelWhenSourceSharesTheLanguage(
    _ target: String, _ source: String, _ expected: String
  ) async throws {
    let output = try await TranslationService.translate(text: source, preferredTarget: target) { _ in
      Issue.record("A same-language request should not query model availability")
      return .unavailable
    }
    #expect(output == expected)
  }

  @Test func translationResultOverlayDisplaysOriginalAndTranslationAndSupportsIndependentCopyAndBreakToggle() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    History.shared.clearAll()
    let controller = OCRResultPanel(
      text: "first line\nsecond line",
      copied: false,
      isTranslation: true,
      translatedText: "第一行\n第二行",
      onClose: {}
    )
    defer { controller.close(); History.shared.clearAll() }
    #expect(controller.window?.frame.width == 420)
    await settlePrompt(controller)
    #expect(controller.state.isTranslation)
    #expect(controller.state.copiedTarget == .translation)
    #expect(controller.state.text == "first line\nsecond line")
    #expect(controller.state.displayedTranslatedText == "第一行\n第二行")

    controller.copyOriginal()
    #expect(controller.state.copiedTarget == .original)
    #expect(board.string(forType: .string) == "first line\nsecond line")

    controller.copyTranslation()
    #expect(controller.state.copiedTarget == .translation)
    #expect(board.string(forType: .string) == "第一行\n第二行")

    controller.toggleBreaks()
    #expect(controller.state.text == "first line second line")
    #expect(controller.state.displayedTranslatedText == "第一行第二行")
    #expect(!controller.state.copied && board.string(forType: .string) == "第一行\n第二行")
    controller.copyTranslation()
    #expect(board.string(forType: .string) == "第一行第二行")

    controller.toggleBreaks()
    #expect(controller.state.text == "first line\nsecond line")
    #expect(controller.state.displayedTranslatedText == "第一行\n第二行")
    #expect(!controller.state.copied && board.string(forType: .string) == "第一行第二行")
    controller.copyTranslation()
    #expect(board.string(forType: .string) == "第一行\n第二行")
  }

  @Test func lateTranslationPreservesTheOriginalCopyUntilTranslatedContentIsClicked() throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let panel = OCRResultPanel(text: "original", copied: false, isTranslation: true, onClose: {})
    defer { panel.close(); History.shared.clearAll() }
    panel.copyOriginal()
    panel.applyViewTranslation("译文")
    #expect(board.string(forType: .string) == "original")
    #expect(panel.state.copied && panel.state.copiedTarget == .original)
    panel.copyTranslation()
    #expect(board.string(forType: .string) == "译文" && panel.state.copiedTarget == .translation)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["FIRR_INSTALLED_TRANSLATION_PIPELINE"] == "1"))
  func installedModelsRecognizeTranslateAndCommitTheSyntheticImage() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled]
    let languages = Preferences[.ocrLanguages]
    let target = Preferences[.translationTargetLanguage]
    let clipboardEnabled = Preferences[.clipboardModuleEnabled]
    let coordinator = ModuleCoordinator()
    defer {
      coordinator.cancelOCR(); History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled; Preferences[.ocrLanguages] = languages
      Preferences[.translationTargetLanguage] = target; Preferences[.clipboardModuleEnabled] = clipboardEnabled
    }
    Preferences[.ocrModuleEnabled] = true; Preferences[.ocrLanguages] = ["en-US"]
    Preferences[.translationTargetLanguage] = "zh-Hans"; Preferences[.clipboardModuleEnabled] = false
    Clipboard.shared.stop(); History.shared.clearAll(); board.clearContents()
    let availability = await TranslationService.modelAvailability(for: .init(source: "en-US", target: "zh-Hans"))
    guard case .installed = availability else { Issue.record("Installed English/Chinese models are required"); return }
    let asset = try fixture(in: Storage.shared)
    let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
    let visionOnly = ProcessInfo.processInfo.environment["FIRR_TRANSLATION_PIPELINE_VISION_ONLY"] == "1"
    var outcome: Result<String, Error>?
    let start = ContinuousClock.now
    coordinator.recognize(image: image, translate: true, visionOnly: visionOnly) { outcome = $0 }
    let deadline = start.advanced(by: .seconds(90))
    while coordinator.isRecognizing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    let cancelledAtDeadline = coordinator.isRecognizing
    if cancelledAtDeadline {
      coordinator.cancelOCR()
      let drain = ContinuousClock.now.advanced(by: .seconds(5))
      while coordinator.isRecognizing && ContinuousClock.now < drain { try await Task.sleep(for: .milliseconds(10)) }
    }
    var translated: String?
    var failure = ""
    if case .success(let text) = outcome { translated = text }
    if case .failure(let error) = outcome { failure = String(reflecting: error) }
    let output = translated.map { OCRTextFormatting.defaultOutput($0) }
    let copied = output.map { board.string(forType: .string) == $0 } ?? false
    let saved = output.map { text in History.shared.items.contains { $0.item.text == text } } ?? false
    if let directory = ProcessInfo.processInfo.environment["FIRR_INSTALLED_TRANSLATION_PIPELINE_EVIDENCE_DIR"] {
      let folder = URL(fileURLWithPath: directory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let row: [String: Any] = ["visionOnly": visionOnly, "milliseconds": ActionTiming.milliseconds(since: start),
        "cancelledAtNinetySecondProtocolDeadline": cancelledAtDeadline, "stillRecognizing": coordinator.isRecognizing,
        "output": translated ?? "", "error": failure, "copied": copied, "saved": saved,
        "input": "locally generated 1000x220 LOCAL OCR 4827 fixture", "screenCaptureIncluded": false]
      try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .prettyPrinted])
        .write(to: folder.appendingPathComponent(visionOnly ? "pipeline-vision.json" : "pipeline-default.json"))
    }
    #expect(!cancelledAtDeadline && !coordinator.isRecognizing)
    let text = try #require(translated)
    #expect(text.contains("4827"))
    #expect(text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) })
    #expect(copied && saved)
  }

  @Test func translationCommitPreservesCopiesMadeWhileTheTranslatorWasSuspended() async throws {
    let responses: [String?] = ["实际译文", nil, " \n"]
    for response in responses {
      let board = Clipboard.defaultPasteboard
      try #require(board.name != NSPasteboard.general.name)
      let enabled = Preferences[.ocrModuleEnabled]
      let target = Preferences[.translationTargetLanguage]
      let clipboardEnabled = Preferences[.clipboardModuleEnabled]
      var waiting: CheckedContinuation<String, Error>?
      var outcome: Result<String, Error>?
      let coordinator = ModuleCoordinator(recognizeText: { _, _, _, _ in "LOCAL OCR 4827" },
        translateText: { _, _ in try await withCheckedThrowingContinuation { waiting = $0 } })
      defer {
        waiting?.resume(throwing: CancellationError()); waiting = nil
        coordinator.cancelOCR(); History.shared.clearAll()
        Preferences[.ocrModuleEnabled] = enabled
        Preferences[.translationTargetLanguage] = target
        Preferences[.clipboardModuleEnabled] = clipboardEnabled
      }
      Preferences[.ocrModuleEnabled] = true
      Preferences[.translationTargetLanguage] = "zh-Hans"
      Preferences[.clipboardModuleEnabled] = false
      Clipboard.shared.stop(); History.shared.clearAll(); board.clearContents()
      let asset = try fixture(in: Storage.shared)
      let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
      coordinator.recognize(image: image, translate: true) { outcome = $0 }
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      while waiting == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
      let continuation = try #require(waiting)
      let marker = "USER COPY DURING TRANSLATION"
      let copied = try History.shared.addText(marker).item
      #expect(Clipboard.shared.copy(copied, recordCopy: false))
      waiting = nil
      if let response { continuation.resume(returning: response) }
      else { continuation.resume(throwing: TranslationService.Failure.translationFailed) }
      try await awaitIdle(coordinator)
      let expected = response == "实际译文" ? "实际译文" : "LOCAL OCR 4827"
      #expect(try #require(outcome).get() == expected)
      #expect(History.shared.items.contains { $0.item.text == expected })
      #expect(board.string(forType: .string) == marker)
    }
  }

  @Test func cancelledTranslationCannotPublishAnOriginalWhenTheFrameworkReturnsAnError() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled]
    let clipboardEnabled = Preferences[.clipboardModuleEnabled]
    var waiting: CheckedContinuation<String, Error>?
    var outcome: Result<String, Error>?
    let coordinator = ModuleCoordinator(recognizeText: { _, _, _, _ in "LOCAL OCR 4827" },
      translateText: { _, _ in try await withCheckedThrowingContinuation { waiting = $0 } })
    defer {
      waiting?.resume(throwing: CancellationError()); waiting = nil
      coordinator.cancelOCR(); History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
    }
    Preferences[.ocrModuleEnabled] = true; Preferences[.clipboardModuleEnabled] = false
    Clipboard.shared.stop(); History.shared.clearAll(); board.clearContents(); board.setString("ORIGINAL MARKER", forType: .string)
    let asset = try fixture(in: Storage.shared)
    let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
    coordinator.recognize(image: image, translate: true) { outcome = $0 }
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while waiting == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
    let continuation = try #require(waiting)
    coordinator.cancelOCR()
    waiting = nil; continuation.resume(throwing: TranslationService.Failure.translationFailed)
    try await awaitIdle(coordinator)
    if case .failure(let error) = outcome { #expect(error is CancellationError) }
    else { Issue.record("Cancelled translation returned a successful result") }
    #expect(board.string(forType: .string) == "ORIGINAL MARKER")
    #expect(!History.shared.items.contains { $0.item.text == "LOCAL OCR 4827" })
  }

  @Test func changingTheTargetStartsANewTranslationForTheSameImage() async throws {
    let enabled = Preferences[.ocrModuleEnabled]
    let target = Preferences[.translationTargetLanguage]
    let clipboardEnabled = Preferences[.clipboardModuleEnabled]
    var waiting: CheckedContinuation<String, Error>?
    var firstResult: Result<String, Error>?
    var secondResult: Result<String, Error>?
    var targets: [String] = []
    let coordinator = ModuleCoordinator(recognizeText: { _, _, _, _ in "LOCAL OCR 4827" },
      translateText: { _, target in
        targets.append(target)
        if target == "ja-JP" { return try await withCheckedThrowingContinuation { waiting = $0 } }
        return "한국어 번역"
      })
    defer {
      waiting?.resume(throwing: CancellationError())
      coordinator.cancelOCR()
      History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled
      Preferences[.translationTargetLanguage] = target
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
    }
    Preferences[.ocrModuleEnabled] = true
    Preferences[.clipboardModuleEnabled] = false
    Preferences[.translationTargetLanguage] = "ja-JP"
    Clipboard.shared.stop()
    History.shared.clearAll()
    let asset = try fixture(in: Storage.shared)
    let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
    coordinator.recognize(image: image, translate: true) { firstResult = $0 }
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while waiting == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
    let firstTranslation = try #require(waiting)
    Preferences[.translationTargetLanguage] = "ko-KR"
    coordinator.recognize(image: image, translate: true) { secondResult = $0 }
    waiting = nil
    firstTranslation.resume(returning: "日本語の翻訳")
    try await awaitIdle(coordinator)

    #expect(targets == ["ja-JP", "ko-KR"])
    if case .failure(let error) = firstResult { #expect(error is CancellationError) }
    else { Issue.record("Superseded translation was not cancelled") }
    #expect(try #require(secondResult).get() == "한국어 번역")
    #expect(!History.shared.items.contains { $0.item.text == "日本語の翻訳" })
  }

  @Test func regionTranslationReplacesThePreviousScreenshotAndCanBeCopiedFromHistory() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled]
    let languages = Preferences[.ocrLanguages]
    let targetLang = Preferences[.translationTargetLanguage]
    let clipboardEnabled = Preferences[.clipboardModuleEnabled]
    let removesBreaks = Preferences[.ocrRemoveLineBreaks]
    let coordinator = ModuleCoordinator(
      recognizeText: { url, languages, _, interactive in
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(languages == ["en-US"] && interactive)
        try await Task.sleep(for: .milliseconds(25))
        return "LOCAL OCR 4827"
      },
      translateText: { text, target in
        "译文（\(target)）\n\(text)"
      }
    )
    defer {
      coordinator.cancelOCR()
      History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled
      Preferences[.ocrLanguages] = languages
      Preferences[.translationTargetLanguage] = targetLang
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
      Preferences[.ocrRemoveLineBreaks] = removesBreaks
    }
    Preferences[.ocrModuleEnabled] = true
    Preferences[.ocrLanguages] = ["en-US"]
    Preferences[.translationTargetLanguage] = "zh-Hans"
    Preferences[.clipboardModuleEnabled] = false
    Preferences[.ocrRemoveLineBreaks] = true
    Clipboard.shared.stop()
    History.shared.clearAll()
    board.clearContents()

    let asset = try fixture(in: Storage.shared)
    let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
    let screenshot = try AnnotationExport.publish(image: image, copy: true)
    try #require(board.data(forType: .png) != nil)

    var result: Result<String, Error>?
    coordinator.recognize(image: image, translate: true) { result = $0 }
    try await awaitIdle(coordinator)
    #expect(try #require(result).get() == "译文（zh-Hans）\nLOCAL OCR 4827")
    let expected = "译文（zh-Hans）LOCAL OCR 4827"
    #expect(board.string(forType: .string) == expected)
    #expect(board.data(forType: .png) == nil)

    let translation = try #require(History.shared.items.first { $0.item.text == expected })
    try #require(Clipboard.shared.copy(screenshot, recordCopy: false))
    History.shared.select(translation, flags: .command)
    #expect(board.string(forType: .string) == expected)
    #expect(board.data(forType: .png) == nil)
  }

  @Test func recognizesQRCodeAndBarcodePayloads() async throws {
    let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
    let testPayload = "https://github.com/thekarchan/Firr"
    filter.setValue(testPayload.data(using: .utf8), forKey: "inputMessage")
    let transform = CGAffineTransform(scaleX: 10, y: 10)
    let ciImage = try #require(filter.outputImage?.transformed(by: transform))
    let rep = NSCIImageRep(ciImage: ciImage)
    let nsImage = NSImage(size: rep.size)
    nsImage.addRepresentation(rep)
    let tiff = try #require(nsImage.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: tiff))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let tempURL = FileManager.default.temporaryDirectory.appending(path: "firr-qr-\(UUID().uuidString).png")
    try png.write(to: tempURL)
    defer { try? FileManager.default.removeItem(at: tempURL) }

    let recognized = try await OCRService.recognize(url: tempURL)
    #expect(recognized.contains(testPayload))
  }
  @Test func latestRecognitionCancelsObsoleteWorkWithoutBuildingAQueue() async throws {
    let enabled = Preferences[.ocrModuleEnabled], languages = Preferences[.ocrLanguages]
    Preferences[.ocrModuleEnabled] = true; Preferences[.ocrLanguages] = ["en-US"]
    let coordinator = ModuleCoordinator()
    defer { coordinator.cancelOCR(); History.shared.clearAll(); Preferences[.ocrModuleEnabled] = enabled; Preferences[.ocrLanguages] = languages }
    let asset = try fixture(in: Storage.shared)
    let source = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
    var results: [Int: Result<String, Error>] = [:]
    for index in 0..<20 {
      let image = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: 1000 - index, height: 220)))
      coordinator.recognize(image: image) { results[index] = $0 }
      #expect(coordinator.pendingOCRCount <= 1)
    }
    try await awaitIdle(coordinator)
    #expect(results.count == 20)
    for index in 0..<19 {
      if case .failure(let error) = results[index] { #expect(error is CancellationError) }
      else { Issue.record("Obsolete request returned text") }
    }
    #expect(try #require(results[19]).get().contains("LOCAL OCR 4827"))
    #expect(coordinator.pendingOCRCount == 0)
  }

  @Test func identicalEditorRequestsShareRecognitionAndPreserveAllCallbacks() async throws {
    let enabled = Preferences[.ocrModuleEnabled]
    Preferences[.ocrModuleEnabled] = true
    let coordinator = ModuleCoordinator()
    defer { coordinator.cancelOCR(); History.shared.clearAll(); Preferences[.ocrModuleEnabled] = enabled }
    History.shared.clearAll()
    let asset = try fixture(in: Storage.shared)
    let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
    var results: [Result<String, Error>] = []
    for _ in 0..<3 { coordinator.recognize(image: image) { results.append($0) } }
    #expect(coordinator.pendingOCRCount == 0)
    try await awaitIdle(coordinator)
    #expect(results.count == 3)
    for result in results { #expect(try result.get().contains("LOCAL OCR 4827")) }
    #expect(History.shared.items.filter { $0.item.text?.contains("LOCAL OCR 4827") == true }.count == 1)
  }

  @Test func interactiveRecognitionPreemptsBackgroundAndBackgroundCannotPreemptIt() async throws {
    let enabled = Preferences[.ocrModuleEnabled]
    Preferences[.ocrModuleEnabled] = true
    let coordinator = ModuleCoordinator()
    defer { coordinator.cancelOCR(); History.shared.clearAll(); Preferences[.ocrModuleEnabled] = enabled }
    let asset = try fixture(in: Storage.shared)
    let item = try History.shared.add(HistoryItem(contents: [HistoryItemContent(asset: asset)])).item
    let image = try AnnotationEditorCoordinator.decode(Storage.shared.assets.data(for: asset.originalPath))
    var background: Result<String, Error>?, foreground: Result<String, Error>?
    coordinator.enqueueOCR(for: item) { background = $0 }
    coordinator.recognize(image: image) { foreground = $0 }
    try await awaitIdle(coordinator)
    if case .failure(let error) = background { #expect(error is CancellationError) }
    else { Issue.record("Background work was not preempted") }
    #expect(item.ocrState == "cancelled")
    #expect(try #require(foreground).get().contains("LOCAL OCR 4827"))
    // A newer background indexing request must leave the interactive one intact.
    foreground = nil
    coordinator.recognize(image: image) { foreground = $0 }
    coordinator.enqueueOCR(for: item)
    #expect(coordinator.pendingOCRCount == 1)
    try await awaitIdle(coordinator)
    #expect(try #require(foreground).get().contains("LOCAL OCR 4827"))
    #expect(item.ocrState == "complete")
  }

  @Test func cancellationEscalatesWhenChildIgnoresTermination() async throws {
    let child = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    let operation = OCRWorkerOperation(executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "trap '' TERM; exec /bin/sleep 30"], input: Data(), onStart: { pid in child.withLock { $0 = pid } })
    let task = Task { try await operation.value() }
    while child.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(100))
    let start = ContinuousClock.now
    task.cancel()
    do { _ = try await task.value; Issue.record("Cancelled worker returned a result") }
    catch { #expect(error is CancellationError) }
    #expect(start.duration(to: .now) < .seconds(1))
    #expect(kill(try #require(child.withLock { $0 }), 0) == -1 && errno == ESRCH)
  }
  @Test func emptyResultOverlayCannotCopyOrCreateHistory() {
    let board = Clipboard.defaultPasteboard
    let count = board.changeCount
    let controller = OCRResultPanel(text: "", copied: false, onClose: {})
    defer { controller.close() }
    controller.toggleBreaks()
    #expect(board.changeCount == count)
    #expect(controller.state.text.isEmpty && !controller.state.removesBreaks)
  }

  @Test func errorResultOverlayDisplaysErrorWithoutCopyingOrCreatingHistory() {
    let board = Clipboard.defaultPasteboard
    let count = board.changeCount
    let controller = OCRResultPanel(text: "", copied: false, isError: true, error: "Model timeout", onClose: {})
    defer { controller.close() }
    #expect(controller.state.isError)
    #expect(controller.state.error == "Model timeout")
    #expect(controller.state.text.isEmpty)
    controller.toggleBreaks()
    #expect(board.changeCount == count)
  }

  @Test func compactProgressPanelUsesTheSameScreenTopWithOrWithoutSelection() {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    // 1. With anchor in middle of screen
    let anchor = CGRect(x: 400, y: 300, width: 200, height: 100)
    let frameWithAnchor = OCRProgressPanel.progressFrame(anchor: anchor, visibleFrame: visible)
    #expect(frameWithAnchor.width == 250)
    #expect(frameWithAnchor.height == 40)
    #expect(frameWithAnchor.maxY == visible.maxY - 60)
    #expect(frameWithAnchor.midX == visible.midX)

    // 2. Without anchor: positioned at top of screen, not center
    let frameNoAnchor = OCRProgressPanel.progressFrame(anchor: nil, visibleFrame: visible)
    #expect(frameNoAnchor.width == 250)
    #expect(frameNoAnchor.height == 40)
    #expect(frameNoAnchor == frameWithAnchor)
  }

  @Test func warmupRunsOnceWithoutClipboardHistoryOrResultDelivery() async throws {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let board = Clipboard.defaultPasteboard
    let count = board.changeCount
    let contents = board.string(forType: .string)
    let history = History.shared.items.map(\.id)
    let warmup = OCRWarmup(wait: {}, recognize: { languages in
      #expect(languages == ["en-US"])
      calls.withLock { $0 += 1 }
    })
    warmup.schedule(enabled: true, languages: ["en-US"])
    await warmup.task?.value
    warmup.schedule(enabled: true, languages: [])
    #expect(calls.withLock { $0 } == 1)
    #expect(board.changeCount == count && board.string(forType: .string) == contents)
    #expect(History.shared.items.map(\.id) == history)
    #expect(warmup.task == nil)
  }

  @Test func experimentalWarmupRequiresExplicitEnableAndHonorsDisable() {
    #expect(!OCRWarmup.isEnabled(arguments: [], isTesting: false, moduleEnabled: true))
    #expect(OCRWarmup.isEnabled(arguments: ["enable-ocr-warmup"], isTesting: false, moduleEnabled: true))
    #expect(!OCRWarmup.isEnabled(arguments: ["enable-ocr-warmup", "disable-ocr-warmup"], isTesting: false, moduleEnabled: true))
    #expect(!OCRWarmup.isEnabled(arguments: ["enable-ocr-warmup"], isTesting: true, moduleEnabled: true))
    #expect(!OCRWarmup.isEnabled(arguments: ["enable-ocr-warmup"], isTesting: false, moduleEnabled: false))
  }

  @Test func disabledOrCancelledWarmupDoesNotRecognize() async {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let disabled = OCRWarmup(wait: {}, recognize: { _ in calls.withLock { $0 += 1 } })
    disabled.schedule(enabled: false, languages: [])
    disabled.schedule(enabled: true, languages: [])
    #expect(disabled.task == nil)
    let cancelled = OCRWarmup(wait: { try await Task.sleep(for: .seconds(30)) },
                              recognize: { _ in calls.withLock { $0 += 1 } })
    cancelled.schedule(enabled: true, languages: [])
    cancelled.cancel()
    await cancelled.task?.value
    #expect(calls.withLock { $0 } == 0)
    #expect(cancelled.task == nil)
  }

  @Test func failedWarmupDoesNotRetryOrPublish() async {
    let count = Clipboard.defaultPasteboard.changeCount
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let warmup = OCRWarmup(wait: {}, recognize: { _ in
      calls.withLock { $0 += 1 }
      throw OCRWorkerFailure.unavailable
    })
    warmup.schedule(enabled: true, languages: [])
    await warmup.task?.value
    warmup.schedule(enabled: true, languages: [])
    #expect(calls.withLock { $0 } == 1 && warmup.task == nil)
    #expect(Clipboard.defaultPasteboard.changeCount == count)
  }

  @Test(arguments: [OCRWorkerPool.Priority.background, .boxes, .interactive])
  func realWorkPreemptsWarmupAndPreventsLaterWarmup(priority: OCRWorkerPool.Priority) async throws {
    let pool = OCRWorkerPool()
    let child = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    let warmup = Task {
      try await pool.run(OCRWorkerOperation(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], input: Data(),
        onStart: { pid in child.withLock { $0 = pid } }), priority: .warmup)
    }
    while child.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(5)) }
    let pid = try #require(child.withLock { $0 })
    let packet = "{\"version\":1,\"text\":\"REAL\",\"failed\":false}"
    let real = OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["%s", packet], input: Data(),
      onStart: { _ in #expect(kill(pid, 0) == -1) })
    #expect(try await pool.run(real, priority: priority).text == "REAL")
    do { _ = try await warmup.value; Issue.record("Preempted warmup returned") }
    catch { #expect(error is CancellationError) }
    let launched = OSAllocatedUnfairLock(initialState: false)
    do {
      _ = try await pool.run(OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["%s", packet], input: Data(),
        onStart: { _ in launched.withLock { $0 = true } }), priority: .warmup)
      Issue.record("Warmup accepted after real work")
    } catch { #expect(error is CancellationError) }
    #expect(!launched.withLock { $0 })
  }

  @Test func fifoWorkerLanePreservesOtherEditorsAndSensitiveGeometry() async throws {
    let pool = OCRWorkerPool(replacesOlderRequests: false)
    let child = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    let secondStarted = OSAllocatedUnfairLock(initialState: false)
    let first = Task {
      try await pool.run(OCRWorkerOperation(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], input: Data(),
        onStart: { pid in child.withLock { $0 = pid } }), priority: .interactive)
    }
    while child.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(5)) }
    let pid = try #require(child.withLock { $0 })
    let packet = "{\"version\":1,\"failed\":false,\"sensitiveRegions\":[{\"box\":{\"x\":4,\"y\":5,\"width\":6,\"height\":7},\"confidence\":0.5}],\"unlocatedCount\":2}"
    let second = Task {
      try await pool.run(OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["%s", packet], input: Data(),
        onStart: { _ in secondStarted.withLock { $0 = true } }), priority: .interactive)
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(kill(pid, 0) == 0 && !secondStarted.withLock { $0 })
    first.cancel()
    do { _ = try await first.value; Issue.record("Cancelled review returned a result") }
    catch { #expect(error is CancellationError) }
    let response = try await second.value
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
    #expect(response.sensitiveRegions?.first?.box.x == 4 && response.unlocatedCount == 2)
  }

  @Test func sharedWorkerSlotPreemptsBackgroundAndReapsBeforeNextLaunch() async throws {
    let pool = OCRWorkerPool()
    let child = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    let overlap = OSAllocatedUnfairLock(initialState: false)
    let old = OCRWorkerOperation(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], input: Data(),
      onStart: { pid in child.withLock { $0 = pid } })
    let background = Task { try await pool.run(old, priority: .background) }
    while child.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(5)) }
    let pid = try #require(child.withLock { $0 })
    let packet = "{\"version\":1,\"text\":\"VALID RESULT\",\"failed\":false}"
    let next = OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["%s", packet], input: Data(),
      onStart: { _ in overlap.withLock { $0 = kill(pid, 0) == 0 } })
    let response = try await pool.run(next, priority: .interactive)
    #expect(response.text == "VALID RESULT" && !overlap.withLock { $0 })
    do { _ = try await background.value; Issue.record("Preempted background returned a result") }
    catch { #expect(error is CancellationError) }

    let foregroundStarted = OSAllocatedUnfairLock(initialState: false)
    let backgroundStarted = OSAllocatedUnfairLock(initialState: false)
    let foreground = Task {
      try await pool.run(OCRWorkerOperation(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], input: Data(),
        onStart: { _ in foregroundStarted.withLock { $0 = true } }), priority: .interactive)
    }
    while !foregroundStarted.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
    let waiting = Task {
      try await pool.run(OCRWorkerOperation(executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["%s", packet], input: Data(),
        onStart: { _ in backgroundStarted.withLock { $0 = true } }), priority: .background)
    }
    try await Task.sleep(for: .milliseconds(30))
    #expect(!backgroundStarted.withLock { $0 })
    foreground.cancel()
    do { _ = try await foreground.value; Issue.record("Cancelled foreground returned a result") }
    catch { #expect(error is CancellationError) }
    #expect(try await waiting.value.text == "VALID RESULT")
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["FIRR_OCR_ENGINE_COMPARISON"] == "1"))
  func compareAutomaticAndAccurateVisionWithoutChangingProductDefaults() async throws {
    let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FIRR_OCR_BENCHMARK_ROOT"]))
    let executable = try #require(Bundle.main.url(forAuxiliaryExecutable: "FirrOCRWorker"))
    let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FIRR_OCR_ENGINE_EVIDENCE_DIR"]))
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    var rows: [[String: Any]] = []
    for iteration in 0..<3 {
      for name in ["english", "multilingual", "dark-small", "low-contrast", "blank"] {
        for visionOnly in (iteration.isMultiple(of: 2) ? [false, true] : [true, false]) {
          let url = root.appendingPathComponent(name + ".png")
          let request = OCRWorkerRequest(imagePath: url.path, languages: [], parentPID: getpid(), visionOnly: visionOnly)
          let operation = OCRWorkerOperation(executable: executable, input: try JSONEncoder().encode(request))
          let start = ContinuousClock.now
          do {
            let response = try await withThrowingTaskGroup(of: OCRWorkerResponse.self) { group in
              group.addTask { try await OCRWorkerPool.shared.run(operation, priority: .interactive) }
              group.addTask { try await Task.sleep(for: .seconds(90)); throw OCRWorkerFailure.unavailable }
              defer { group.cancelAll() }
              return try await #require(group.next())
            }
            let text = response.text ?? ""
            let valid = name == "blank" ? text.isEmpty : name == "multilingual"
              ? ["English OCR", "简体中文", "繁體中文", "日本語", "한국어"].allSatisfy { text.contains($0) }
              : text.contains("LOCAL OCR 4827")
            // The product path must retain quality; a rejected experimental path
            // is recorded as rejected rather than silently becoming the default.
            if !visionOnly { #expect(valid && !response.failed) }
            rows.append(["fixture": name, "iteration": iteration, "mode": visionOnly ? "accurateVision" : "automatic",
              "milliseconds": ActionTiming.milliseconds(since: start), "valid": valid && !response.failed,
              "timings": response.timings ?? [:], "primary": response.diagnostics?.primary.rawValue ?? "unknown",
              "engine": response.diagnostics?.engine.rawValue ?? "unknown",
              "fallback": response.diagnostics?.fallbackReason?.rawValue ?? "none"])
          } catch {
            rows.append(["fixture": name, "iteration": iteration, "mode": visionOnly ? "accurateVision" : "automatic",
              "milliseconds": ActionTiming.milliseconds(since: start), "valid": false, "status": "failed-or-diagnostic-timeout"])
            if !visionOnly { Issue.record("The existing automatic OCR path failed in the controlled comparison") }
          }
          try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys, .prettyPrinted])
            .write(to: output.appendingPathComponent("engine-comparison.json"), options: .atomic)
        }
      }
    }
  }

  /// Opt-in integration benchmark: real capture of this process's synthetic window.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["FIRR_OCR_BENCHMARK"] == "1"))
  func screenshotPipelinePerformance() async throws {
    let capturesScreen = ProcessInfo.processInfo.environment["FIRR_OCR_BENCHMARK_CAPTURE_MODE"] != "fixture"
    if capturesScreen {
      if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
      try #require(CGPreflightScreenCaptureAccess(), "Screen recording access is required for the capture benchmark")
    }
    let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FIRR_OCR_BENCHMARK_ROOT"]))
    let enabled = Preferences[.ocrModuleEnabled], languages = Preferences[.ocrLanguages]
    Preferences[.ocrModuleEnabled] = true; Preferences[.ocrLanguages] = []
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = NSImageView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    view.imageScaling = .scaleAxesIndependently
    window.contentView = view
    if capturesScreen { window.orderFrontRegardless() }
    let coordinator = ModuleCoordinator(captureImage: { _, _ in
      if !capturesScreen { return try #require(view.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)) }
      let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
      let ownWindow = try #require(content.windows.first { $0.windowID == UInt32(window.windowNumber) })
      return try await ScreenCaptureService.capture(window: SCContentFilter(desktopIndependentWindow: ownWindow))
    })
    defer { coordinator.cancelOCR(); window.close(); History.shared.clearAll(); Preferences[.ocrModuleEnabled] = enabled; Preferences[.ocrLanguages] = languages }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let output = root.appending(path: "pipeline.jsonl")
    FileManager.default.createFile(atPath: output.path, contents: nil)
    let file = try FileHandle(forWritingTo: output)
    defer { try? file.close() }
    for index in 0..<125 {
      let name = ["english", "multilingual", "dark-small", "low-contrast", "blank"][index % 5]
      view.image = NSImage(contentsOf: root.appending(path: name + ".png"))
      window.displayIfNeeded()
      // Fixture display setup is outside the OCR trigger; no recognizer prewarming.
      try await Task.sleep(for: .milliseconds(30))
      History.shared.clearAll()
      Clipboard.defaultPasteboard.clearContents()
      Clipboard.defaultPasteboard.setString("blank marker", forType: .string)
      let start = ContinuousClock.now
      var lastTick = start, maximumActorGap = 0.0
      coordinator.begin(.text, mode: .screen)
      let deadline = start.advanced(by: .seconds(100))
      while (coordinator.isCapturing || coordinator.isRecognizing) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
        let tick = ContinuousClock.now
        let gap = lastTick.duration(to: tick).components
        maximumActorGap = max(maximumActorGap, Double(gap.seconds) * 1000 + Double(gap.attoseconds) / 1e15)
        lastTick = tick
      }
      let elapsed = start.duration(to: .now).components
      let text = Clipboard.defaultPasteboard.string(forType: .string) ?? ""
      let valid = name == "multilingual" ? ["English OCR", "简体中文", "繁體中文", "日本語", "한국어"].allSatisfy { text.contains($0) } : (name == "blank" ? text == "blank marker" : text.contains("LOCAL OCR 4827"))
      #expect(valid)
      #expect(!coordinator.isRecognizing && !coordinator.isCapturing)
      let row: [String: Any] = ["iteration": index, "fixture": name, "milliseconds": Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15, "valid": valid, "captureMode": capturesScreen ? "ScreenCaptureKit" : "fixture-image", "maximumActorGapMs": maximumActorGap]
      try file.write(contentsOf: JSONSerialization.data(withJSONObject: row, options: .sortedKeys) + Data([10]))
    }
  }

  @Test func ocrLineBreakModeDefaultIsSmartAndAcceptsValidModes() {
    let originalMode = Preferences[.ocrLineBreakMode]
    defer { Preferences[.ocrLineBreakMode] = originalMode }

    #expect(originalMode == "auto")
    Preferences[.ocrLineBreakMode] = "physical"
    #expect(Preferences[.ocrLineBreakMode] == "physical")
    Preferences[.ocrLineBreakMode] = "natural"
    #expect(Preferences[.ocrLineBreakMode] == "natural")
    Preferences[.ocrLineBreakMode] = "auto"
    #expect(Preferences[.ocrLineBreakMode] == "auto")
  }

  @Test func ocrLayoutClassifierDetectsStructuredListsAndMenus() {
    // 1. 下拉菜单 / 选项列表（如用户截取的 3 行选项）
    let dropdownOptions: [(text: String, box: CGRect)] = [
      ("记录填写错误", CGRect(x: 0.421, y: 0.291, width: 0.144, height: 0.052)),
      ("记录与划扣不符", CGRect(x: 0.421, y: 0.197, width: 0.167, height: 0.054)),
      ("小类重复", CGRect(x: 0.418, y: 0.104, width: 0.101, height: 0.054))
    ]
    #expect(OCRLayoutClassifier.isStructuredLayout(lines: dropdownOptions))

    // 2. 表格/状态列表项
    let statusList: [(text: String, box: CGRect)] = [
      ("待处理", CGRect(x: 0.779, y: 0.186, width: 0.077, height: 0.052)),
      ("已完成", CGRect(x: 0.779, y: 0.116, width: 0.077, height: 0.052)),
      ("已取消", CGRect(x: 0.779, y: 0.046, width: 0.077, height: 0.052))
    ]
    #expect(OCRLayoutClassifier.isStructuredLayout(lines: statusList))

    // 3. 连续长篇正文段落（应当判定为 false，交由 Live Text 自然重构）
    let narrativeParagraph: [(text: String, box: CGRect)] = [
      ("自然语言处理是计算机科学领域与人工智能领域中的一个重要研究方向。", CGRect(x: 0.05, y: 0.80, width: 0.90, height: 0.04)),
      ("它研究能实现人与计算机之间用自然语言进行有效通信的各种理论和方法。", CGRect(x: 0.05, y: 0.74, width: 0.90, height: 0.04)),
      ("因此，这一领域的研究将涉及自然语言理解和自然语言生成两个核心维度。", CGRect(x: 0.05, y: 0.68, width: 0.88, height: 0.04))
    ]
    #expect(!OCRLayoutClassifier.isStructuredLayout(lines: narrativeParagraph))

    // 4. 单行内容不应被误判为多行结构化列表
    let singleLine: [(text: String, box: CGRect)] = [
      ("单一文本行", CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.05))
    ]
    #expect(!OCRLayoutClassifier.isStructuredLayout(lines: singleLine))
  }

  @Test func ocrLayoutClassifierRestoresMergedBreaksInStructuredDropdowns() {
    let liveText = "记录填写错误记录与划扣不符\n小类重复"
    let menu = ["记录填写错误", "记录与划扣不符", "小类重复"].enumerated().map { index, text in
      (text: text, box: CGRect(x: 0.42, y: 0.32 - CGFloat(index) * 0.06, width: 0.14, height: 0.04))
    }
    let restored = OCRLayoutClassifier.restoreBreaks(liveText: liveText, lines: menu)
    #expect(restored == "记录填写错误\n记录与划扣不符\n小类重复")

    let paragraph = ["这是一段超过二十五个汉字的连续正文内容，应该由实况文本自然重构",
                     "成同一段文字，而不会因为截图宽度有限就被强制分割成两个自然段。"]
    let physicalLines = paragraph.enumerated().map { index, text in
      (text: text, box: CGRect(x: 0.05, y: 0.8 - CGFloat(index) * 0.06, width: 0.9, height: 0.04))
    }
    let prose = paragraph.joined()
    #expect(OCRLayoutClassifier.restoreBreaks(liveText: prose, lines: physicalLines) == prose)
    #expect(OCRLayoutClassifier.restoreBreaks(liveText: prose + "\n" + liveText, lines: physicalLines + menu)
      == prose + "\n" + restored)
  }

  @Test func translationErrorIncludesSettingsLinkAction() async throws {
    let opened = OSAllocatedUnfairLock(initialState: 0)
    let panel = OCRResultPanel(
      text: "测试文本",
      copied: false,
      isTranslation: true,
      translationError: "Install the required system translation languages, then try again.",
      openSettings: { opened.withLock { $0 += 1 } },
      onClose: {}
    )
    defer { panel.close() }
    let window = try #require(panel.window)
    await settlePrompt(panel)
    #expect(window.frame.width == 420)
    panel.openTranslationSettings()
    #expect(opened.withLock { $0 } == 1)
  }

  @Test func workerWireFrameRoundTripsLengthAndPayload() {
    let payload = Data("{\"version\":1}".utf8)
    let frame = OCRWorkerWire.encodeFrame(payload)
    #expect(frame.count == OCRWorkerWire.frameHeaderBytes + payload.count)
    #expect(OCRWorkerWire.decodeFrameLength(frame) == payload.count)
    #expect(frame.dropFirst(OCRWorkerWire.frameHeaderBytes) == payload)
    #expect(OCRWorkerWire.decodeFrameLength(Data([0, 1])) == nil)
  }

  @Test func persistentWorkerSessionReusesSameProcessAutoExitsWhenIdleAndInvalidatesCleanly() async throws {
    let script = #"""
    use strict;
    use warnings;
    $| = 1;
    binmode(STDIN);
    binmode(STDOUT);
    my $idle = 5.0;
    for (my $i = 0; $i < @ARGV; $i++) {
      $idle = $ARGV[$i + 1] + 0 if $ARGV[$i] eq '--idle-timeout' && $i + 1 < @ARGV;
    }
    while (1) {
      my $rin = '';
      vec($rin, fileno(STDIN), 1) = 1;
      my $nfound = select($rin, undef, undef, $idle);
      exit(0) if !$nfound;
      my $hdr = '';
      my $got = sysread(STDIN, $hdr, 4);
      exit(0) if !defined($got) || $got < 4;
      my $len = unpack('N', $hdr);
      my $body = '';
      while (length($body) < $len) {
        my $chunk = '';
        my $n = sysread(STDIN, $chunk, $len - length($body));
        exit(1) if !defined($n) || $n == 0;
        $body .= $chunk;
      }
      my $resp = "{\"version\":1,\"text\":\"$$\",\"failed\":false}";
      my $frame = pack('N', length($resp)) . $resp;
      syswrite(STDOUT, $frame);
    }
    """#
    let executable = URL(fileURLWithPath: "/usr/bin/perl")
    let args = ["-e", script, "--"]
    let input = Data("{\"version\":1}".utf8)
    let pool = OCRWorkerPool()

    // Two back-to-back requests must reuse the exact same warm worker PID.
    let first = try await pool.runSession(executable: executable, arguments: args, input: input, priority: .interactive, idleTimeoutSeconds: 0.3)
    let firstPID = try #require(await pool.warmSessionPID)
    #expect(first.text == String(firstPID))

    let second = try await pool.runSession(executable: executable, arguments: args, input: input, priority: .interactive, idleTimeoutSeconds: 0.3)
    let secondPID = try #require(await pool.warmSessionPID)
    #expect(firstPID == secondPID)
    #expect(second.text == String(firstPID))

    // After the idle timeout elapses, the worker exits on its own and the next request seamlessly spawns a new PID.
    try await Task.sleep(for: .milliseconds(550))
    let third = try await pool.runSession(executable: executable, arguments: args, input: input, priority: .interactive, idleTimeoutSeconds: 0.3)
    let thirdPID = try #require(await pool.warmSessionPID)
    #expect(thirdPID != firstPID)
    #expect(third.text == String(thirdPID))

    // Explicit invalidation immediately tears down the warm session.
    await pool.invalidateSession()
    #expect(await pool.warmSessionPID == nil)
  }

  @Test func detachedTimeoutFlagIsSetOnlyWhenBeforeDeadlineAbandonsWork() async throws {
    _ = OCRRecognitionPipeline.consumeDetachedTimeout()
    let fast = try await OCRRecognitionPipeline.beforeDeadline(.now.advanced(by: .seconds(1))) { "ok" }
    #expect(fast == "ok")
    #expect(!OCRRecognitionPipeline.consumeDetachedTimeout())

    await #expect(throws: OCRWorkerFailure.timedOut) {
      try await OCRRecognitionPipeline.beforeDeadline(.now.advanced(by: .milliseconds(30))) {
        try await Task.sleep(for: .seconds(5))
        return "late"
      }
    }
    #expect(OCRRecognitionPipeline.consumeDetachedTimeout())
    #expect(!OCRRecognitionPipeline.consumeDetachedTimeout())
  }

  @Test func geometricMultiTableLayoutSeparatesStackedTablesWithDifferentColumnCountsAndEmptyCells() throws {
    // Top table: 3 columns with an empty cell in row 2 col 1.
    // Bottom table: 4 columns after a vertical gap, with different X tracks.
    let lines: [(text: String, box: CGRect)] = [
      ("姓名", CGRect(x: 0.08, y: 0.84, width: 0.06, height: 0.035)),
      ("部门", CGRect(x: 0.36, y: 0.84, width: 0.06, height: 0.035)),
      ("分数", CGRect(x: 0.64, y: 0.84, width: 0.06, height: 0.035)),
      ("张三", CGRect(x: 0.08, y: 0.75, width: 0.06, height: 0.035)),
      ("研发部", CGRect(x: 0.36, y: 0.75, width: 0.08, height: 0.035)),
      ("95", CGRect(x: 0.66, y: 0.75, width: 0.04, height: 0.035)),
      ("李四", CGRect(x: 0.08, y: 0.66, width: 0.06, height: 0.035)),
      ("88", CGRect(x: 0.66, y: 0.66, width: 0.04, height: 0.035)),

      ("产品", CGRect(x: 0.08, y: 0.36, width: 0.06, height: 0.035)),
      ("单价", CGRect(x: 0.28, y: 0.36, width: 0.06, height: 0.035)),
      ("数量", CGRect(x: 0.50, y: 0.36, width: 0.06, height: 0.035)),
      ("合计", CGRect(x: 0.72, y: 0.36, width: 0.06, height: 0.035)),
      ("键盘", CGRect(x: 0.08, y: 0.27, width: 0.06, height: 0.035)),
      ("299", CGRect(x: 0.28, y: 0.27, width: 0.05, height: 0.035)),
      ("2", CGRect(x: 0.52, y: 0.27, width: 0.03, height: 0.035)),
      ("598", CGRect(x: 0.72, y: 0.27, width: 0.05, height: 0.035)),
      ("鼠标", CGRect(x: 0.08, y: 0.18, width: 0.06, height: 0.035)),
      ("159", CGRect(x: 0.28, y: 0.18, width: 0.05, height: 0.035)),
      ("3", CGRect(x: 0.52, y: 0.18, width: 0.03, height: 0.035)),
      ("477", CGRect(x: 0.72, y: 0.18, width: 0.05, height: 0.035))
    ]

    let elements = OCRTableLayout.extractGeometricElements(from: lines)
    #expect(elements.filter(\.isTable).count == 2)
    let output = try #require(OCRTableLayout.composeStructuredOutput(elements: elements))
    let expectedTSV = [
      "姓名\t部门\t分数",
      "张三\t研发部\t95",
      "李四\t\t88",
      "",
      "产品\t单价\t数量\t合计",
      "键盘\t299\t2\t598",
      "鼠标\t159\t3\t477"
    ].joined(separator: "\n")
    #expect(output.text == expectedTSV)
    let html = try #require(output.html)
    #expect(html.contains("<table>") && html.contains("<td>李四</td><td></td><td>88</td><td></td>"))
    #expect(html.contains("<tr><td></td><td></td><td></td><td></td></tr>"))
    #expect(html.contains("<td>键盘</td><td>299</td><td>2</td><td>598</td>"))
  }

  @Test func sideBySideAndDashboardMultiTablesAlignColumnsAndSpacerTracks() throws {
    // 2x2 dashboard: Top-Left (2 cols), Top-Right (3 cols), Bottom-Left (3 cols), Bottom-Right (2 cols).
    let topLeft = OCRTableBlock(
      boundingBox: CGRect(x: 0.05, y: 0.58, width: 0.35, height: 0.30),
      rowCount: 2,
      columnCount: 2,
      cells: [
        .init(text: "月份", rowRange: 0...0, columnRange: 0...0),
        .init(text: "收入", rowRange: 0...0, columnRange: 1...1),
        .init(text: "Q1", rowRange: 1...1, columnRange: 0...0),
        .init(text: "120", rowRange: 1...1, columnRange: 1...1)
      ]
    )
    let topRight = OCRTableBlock(
      boundingBox: CGRect(x: 0.52, y: 0.58, width: 0.42, height: 0.30),
      rowCount: 2,
      columnCount: 3,
      cells: [
        .init(text: "地区", rowRange: 0...0, columnRange: 0...0),
        .init(text: "订单", rowRange: 0...0, columnRange: 1...1),
        .init(text: "增速", rowRange: 0...0, columnRange: 2...2),
        .init(text: "华东", rowRange: 1...1, columnRange: 0...0),
        .init(text: "340", rowRange: 1...1, columnRange: 1...1),
        .init(text: "12%", rowRange: 1...1, columnRange: 2...2)
      ]
    )
    let bottomLeft = OCRTableBlock(
      boundingBox: CGRect(x: 0.05, y: 0.12, width: 0.38, height: 0.30),
      rowCount: 2,
      columnCount: 3,
      cells: [
        .init(text: "渠道", rowRange: 0...0, columnRange: 0...0),
        .init(text: "UV", rowRange: 0...0, columnRange: 1...1),
        .init(text: "转化", rowRange: 0...0, columnRange: 2...2),
        .init(text: "自然", rowRange: 1...1, columnRange: 0...0),
        .init(text: "900", rowRange: 1...1, columnRange: 1...1),
        .init(text: "8%", rowRange: 1...1, columnRange: 2...2)
      ]
    )
    let bottomRight = OCRTableBlock(
      boundingBox: CGRect(x: 0.52, y: 0.12, width: 0.40, height: 0.30),
      rowCount: 2,
      columnCount: 2,
      cells: [
        .init(text: "等级", rowRange: 0...0, columnRange: 0...0),
        .init(text: "占比", rowRange: 0...0, columnRange: 1...1),
        .init(text: "VIP", rowRange: 1...1, columnRange: 0...0),
        .init(text: "35%", rowRange: 1...1, columnRange: 1...1)
      ]
    )

    let output = try #require(OCRTableLayout.composeStructuredOutput(elements: [
      .table(topLeft), .table(topRight), .table(bottomLeft), .table(bottomRight)
    ]))
    let rows = OCRTableLayout.parseTSV(output.text)
    #expect(rows.count == 5)
    // Left lane max width is 3 cols (0..2), col 3 is blank spacer, so both right-hand tables start at col 4!
    #expect(rows[0] == ["月份", "收入", "", "", "地区", "订单", "增速"])
    #expect(rows[1] == ["Q1", "120", "", "", "华东", "340", "12%"])
    #expect(rows[2] == [""])
    #expect(rows[3] == ["渠道", "UV", "转化", "", "等级", "占比"])
    #expect(rows[4] == ["自然", "900", "8%", "", "VIP", "35%"])
  }

  @Test func mergedCellsAndMultiLineCellsPreserveSpansAcrossHTMLAndTranslation() throws {
    let mergedTable = OCRTableBlock(
      boundingBox: CGRect(x: 0.05, y: 0.20, width: 0.85, height: 0.65),
      rowCount: 3,
      columnCount: 3,
      cells: [
        .init(text: "大区", rowRange: 0...1, columnRange: 0...0),
        .init(text: "上半年业绩", rowRange: 0...0, columnRange: 1...2),
        .init(text: "Q1", rowRange: 1...1, columnRange: 1...1),
        .init(text: "Q2", rowRange: 1...1, columnRange: 2...2),
        .init(text: "华东\n重点区", rowRange: 2...2, columnRange: 0...0),
        .init(text: "520", rowRange: 2...2, columnRange: 1...1),
        .init(text: "610", rowRange: 2...2, columnRange: 2...2)
      ]
    )

    let output = try #require(OCRTableLayout.composeStructuredOutput(elements: [.table(mergedTable)]))
    let html = try #require(output.html)
    #expect(html.contains("<td rowspan=\"2\">大区</td><td colspan=\"2\">上半年业绩</td>"))
    #expect(html.contains("<tr><td>Q1</td><td>Q2</td></tr>"))
    #expect(html.contains("华东<br style=\"mso-data-placement:same-cell;\" />重点区"))
    #expect(output.text.contains("\"华东\n重点区\"\t520\t610"))

    // Translate tabular TSV cell-by-cell and repopulate HTML without losing rowspan/colspan.
    let batch = TranslationService.LineBatch(text: output.text)
    var mapping: [String: String] = [:]
    for input in batch.inputs {
      switch input.text {
      case "大区": mapping[input.identifier] = "Region"
      case "上半年业绩": mapping[input.identifier] = "H1 Revenue"
      case "华东\n重点区": mapping[input.identifier] = "East China\nKey Zone"
      default: mapping[input.identifier] = input.text
      }
    }
    let translatedTSV = try batch.assembled(mapping)
    #expect(translatedTSV.contains("Region\tH1 Revenue"))
    #expect(translatedTSV.contains("\tQ1\tQ2"))
    #expect(translatedTSV.contains("\"East China\nKey Zone\"\t520\t610"))

    let translatedHTML = try #require(OCRTableLayout.repopulateHTML(html, translatedTSV: translatedTSV))
    #expect(translatedHTML.contains("<td rowspan=\"2\">Region</td><td colspan=\"2\">H1 Revenue</td>"))
    #expect(translatedHTML.contains("<tr><td>Q1</td><td>Q2</td></tr>"))
    #expect(translatedHTML.contains("East China<br style=\"mso-data-placement:same-cell;\" />Key Zone"))
  }

  @Test func proseAndSingleColumnMenusAreNotMisclassifiedAsTables() {
    let prose: [(text: String, box: CGRect)] = [
      ("自然语言处理是计算机科学领域与人工智能领域中的一个重要研究方向。", CGRect(x: 0.05, y: 0.80, width: 0.90, height: 0.04)),
      ("它研究能实现人与计算机之间用自然语言进行有效通信的各种理论和方法。", CGRect(x: 0.05, y: 0.72, width: 0.90, height: 0.04)),
      ("因此，这一领域的研究将涉及自然语言理解和自然语言生成两个核心维度。", CGRect(x: 0.05, y: 0.64, width: 0.88, height: 0.04))
    ]
    #expect(OCRTableLayout.composeStructuredOutput(elements: OCRTableLayout.extractGeometricElements(from: prose)) == nil)

    let dropdown: [(text: String, box: CGRect)] = [
      ("记录填写错误", CGRect(x: 0.42, y: 0.30, width: 0.14, height: 0.05)),
      ("记录与划扣不符", CGRect(x: 0.42, y: 0.20, width: 0.17, height: 0.05)),
      ("小类重复", CGRect(x: 0.42, y: 0.10, width: 0.10, height: 0.05))
    ]
    #expect(OCRTableLayout.composeStructuredOutput(elements: OCRTableLayout.extractGeometricElements(from: dropdown)) == nil)

    let singleRowButtons = OCRTableBlock(
      boundingBox: CGRect(x: 0.3, y: 0.1, width: 0.4, height: 0.08),
      rowCount: 1,
      columnCount: 2,
      cells: [
        .init(text: "Cancel", rowRange: 0...0, columnRange: 0...0),
        .init(text: "OK", rowRange: 0...0, columnRange: 1...1)
      ]
    )
    let merged = OCRTableLayout.mergeDocumentAndGeometric(documentTables: [singleRowButtons], lines: [])
    #expect(OCRTableLayout.composeStructuredOutput(elements: merged) == nil)
  }

  @Test func liveTextGlyphReconciliationRepairsSingleCharacterBorderConfusionsWithoutAlteringConfirmedCells() throws {
    let table = OCRTableBlock(
      boundingBox: CGRect(x: 0.05, y: 0.10, width: 0.85, height: 0.50),
      rowCount: 3,
      columnCount: 3,
      cells: [
        .init(text: "产品", rowRange: 0...0, columnRange: 0...0),
        .init(text: "单价", rowRange: 0...0, columnRange: 1...1),
        .init(text: "库存", rowRange: 0...0, columnRange: 2...2),
        .init(text: "键盘", rowRange: 1...1, columnRange: 0...0),
        .init(text: "299", rowRange: 1...1, columnRange: 1...1),
        .init(text: "42", rowRange: 1...1, columnRange: 2...2),
        .init(text: "［标", rowRange: 2...2, columnRange: 0...0),
        .init(text: "159", rowRange: 2...2, columnRange: 1...1),
        .init(text: "158", rowRange: 2...2, columnRange: 2...2)
      ]
    )
    let liveText = "产品\n单价\n库存\n键盘\n299\n42\n鼠标\n159\n158"
    let reconciled = OCRTableLayout.reconcileWithLiveText(elements: [.table(table)], liveText: liveText)
    let output = try #require(OCRTableLayout.composeStructuredOutput(elements: reconciled))
    #expect(output.text.contains("鼠标\t159\t158"))
  }

  @Test func endToEndMultiTableRecognitionCopiesTSVAndHTMLTableToPasteboard() async throws {
    let board = Clipboard.defaultPasteboard
    try #require(board.name != NSPasteboard.general.name)
    let enabled = Preferences[.ocrModuleEnabled]
    let languages = Preferences[.ocrLanguages]
    let clipboardEnabled = Preferences[.clipboardModuleEnabled]
    let removesBreaks = Preferences[.ocrRemoveLineBreaks]
    let lineBreakMode = Preferences[.ocrLineBreakMode]
    let coordinator = ModuleCoordinator()
    defer {
      coordinator.cancelOCR()
      History.shared.clearAll()
      Preferences[.ocrModuleEnabled] = enabled
      Preferences[.ocrLanguages] = languages
      Preferences[.clipboardModuleEnabled] = clipboardEnabled
      Preferences[.ocrRemoveLineBreaks] = removesBreaks
      Preferences[.ocrLineBreakMode] = lineBreakMode
    }
    Preferences[.ocrModuleEnabled] = true
    Preferences[.ocrLanguages] = []
    Preferences[.clipboardModuleEnabled] = false
    Preferences[.ocrRemoveLineBreaks] = false
    Preferences[.ocrLineBreakMode] = "auto"
    Clipboard.shared.stop()
    History.shared.clearAll()
    board.clearContents()

    let width = 1400, height = 1100
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    NSColor.darkGray.setStroke()
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 44),
      .foregroundColor: NSColor.black
    ]

    // Table 1 (top): merged header spanning 3 columns + 3x3 cells with an empty middle cell ("李四", "", "88").
    let headerRect = NSRect(x: 80, y: 920, width: 1080, height: 100)
    NSBezierPath.stroke(headerRect)
    ("人员绩效统计表" as NSString).draw(at: NSPoint(x: headerRect.minX + 390, y: headerRect.minY + 26), withAttributes: attrs)

    let table1 = [
      ["姓名", "部门", "分数"],
      ["张三", "研发部", "95"],
      ["李四", "", "88"]
    ]
    for r in 0..<3 {
      for c in 0..<3 {
        let rect = NSRect(x: 80 + c * 360, y: 820 - r * 100, width: 360, height: 100)
        NSBezierPath.stroke(rect)
        if !table1[r][c].isEmpty {
          (table1[r][c] as NSString).draw(at: NSPoint(x: rect.minX + 24, y: rect.minY + 26), withAttributes: attrs)
        }
      }
    }

    // Table 2 (bottom): separate 3x3 table separated by vertical whitespace.
    let table2 = [
      ["产品", "单价", "库存"],
      ["键盘", "299", "42"],
      ["显示器", "159", "108"]
    ]
    for r in 0..<3 {
      for c in 0..<3 {
        let rect = NSRect(x: 80 + c * 360, y: 320 - r * 100, width: 360, height: 100)
        NSBezierPath.stroke(rect)
        (table2[r][c] as NSString).draw(at: NSPoint(x: rect.minX + 24, y: rect.minY + 26), withAttributes: attrs)
      }
    }
    NSGraphicsContext.restoreGraphicsState()

    let image = try #require(bitmap.cgImage)
    var outcome: Result<String, Error>?
    coordinator.recognize(image: image) { outcome = $0 }
    try await awaitIdle(coordinator)

    let recognizedTSV = try #require(outcome).get()
    let copiedString = try #require(board.string(forType: .string))
    let copiedHTML = try #require(board.string(forType: .html))

    #expect(copiedString == recognizedTSV)
    #expect(copiedString.contains("姓名\t部门\t分数"))
    #expect(copiedString.contains("张三\t研发部\t95"))
    #expect(copiedString.contains("李四\t\t88"))
    #expect(copiedString.contains("\n\n产品\t单价\t库存"))
    #expect(copiedString.contains("键盘\t299\t42"))
    #expect(copiedString.contains("显示器\t159\t108"))
    #expect(copiedHTML.contains("<table>") && copiedHTML.contains("</table>"))
    #expect(copiedHTML.contains("<td colspan=\"3\">人员绩效统计表</td>"))
    #expect(copiedHTML.contains("<td>李四</td><td></td><td>88</td>"))

    // Verify result panel line-break toggle clears HTML when flattened and restores TSV + HTML when re-enabled.
    let panel = OCRResultPanel(text: recognizedTSV, html: copiedHTML, copied: true, onClose: {})
    defer { panel.close() }
    panel.toggleBreaks()
    #expect(board.string(forType: .html) == nil)
    #expect(board.string(forType: .string)?.contains("\t") == false)
    panel.toggleBreaks()
    #expect(board.string(forType: .string) == recognizedTSV)
    #expect(board.string(forType: .html) == copiedHTML)

    // Verify image history indexing + copyRecognizedText preserves both TSV and merged-cell HTML.
    let pngData = try #require(bitmap.representation(using: .png, properties: [:]))
    let asset = try Storage.shared.assets.save(data: pngData, type: "public.png")
    let imageItem = try History.shared.add(HistoryItem(contents: [HistoryItemContent(asset: asset)])).item
    coordinator.enqueueOCR(for: imageItem)
    try await awaitIdle(coordinator)
    board.clearContents()
    coordinator.copyRecognizedText(for: imageItem)
    #expect(board.string(forType: .string) == recognizedTSV)
    #expect(board.string(forType: .html)?.contains("<td colspan=\"3\">人员绩效统计表</td>") == true)
  }

}

/// Optional artifact output for visual review; normal test runs do not write preview files.
}

@MainActor func recordPromptPreview(window: NSWindow?, name: String) throws {
  let environment = ProcessInfo.processInfo.environment
  guard let folder = environment["FIRR_TEST_EVIDENCE_DIR"] ?? environment["TEST_RUNNER_FIRR_TEST_EVIDENCE_DIR"],
    let view = window?.contentView else { return }
  view.layoutSubtreeIfNeeded()
  let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
  view.cacheDisplay(in: view.bounds, to: bitmap)
  let data = try #require(bitmap.representation(using: .png, properties: [:]))
  let directory = URL(fileURLWithPath: folder, isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  try data.write(to: directory.appendingPathComponent(name + ".png"))
}
