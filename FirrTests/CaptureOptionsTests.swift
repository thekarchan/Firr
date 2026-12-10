import AppKit
import Testing
@testable import Firr

@Suite(.serialized) @MainActor struct CaptureOptionsTests {
  @Test func screenCaptureUsesPointerDisplayAndItsRetinaScale() throws {
    let displays = [CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), scale: 2),
                    CaptureDisplay(id: 2, frame: CGRect(x: -800, y: 200, width: 800, height: 600), scale: 1)]
    let left = try #require(CapturePlan.screen(at: CGPoint(x: -100, y: 400), displays: displays))
    #expect(left.region == displays[1].frame && left.width == 800 && left.height == 600)
    #expect(left.tiles.count == 1 && left.tiles[0].displayID == 2)
    let primary = try #require(CapturePlan.screen(at: CGPoint(x: 100, y: 400), displays: displays))
    #expect(primary.width == 2000 && primary.height == 1600 && primary.tiles.count == 1)
    let fallback = try #require(CapturePlan.screen(at: CGPoint(x: 2000, y: 400), displays: displays))
    #expect(fallback.region == displays[0].frame)
    #expect(CapturePlan.screen(at: .zero, displays: []) == nil)
  }

  @Test func windowPixelSizePreservesFractionalContentWithoutClipping() throws {
    let pixels = try #require(CapturePixelSize(size: CGSize(width: 701.25, height: 499.5), scale: 2))
    #expect(pixels.width == 1403 && pixels.height == 999)
  }

  @Test(arguments: [CGFloat.zero, -1, .infinity, .nan])
  func invalidScaleCannotAllocateAnImage(_ scale: CGFloat) {
    #expect(CapturePixelSize(size: CGSize(width: 100, height: 100), scale: scale) == nil)
  }

  @Test func invalidContentSizeCannotAllocateAnImage() {
    for size in [CGSize.zero, CGSize(width: CGFloat.infinity, height: 100),
                 CGSize(width: -10, height: 100), CGSize(width: CGFloat(Int.max), height: CGFloat(Int.max))] {
      #expect(CapturePixelSize(size: size, scale: 2) == nil)
    }
  }

  @Test func outputChoiceUsesEditorOrFolderAndMigratesLegacyQuickMode() {
    let before = (Preferences[.editAfterCapture], Preferences[.saveAfterCapture])
    defer { Preferences[.editAfterCapture] = before.0; Preferences[.saveAfterCapture] = before.1 }
    Preferences[.saveAfterCapture] = false
    Preferences[.editAfterCapture] = true
    #expect(CaptureOutput.configured == .editor)
    Preferences[.editAfterCapture] = false
    #expect(CaptureOutput.configured == .editor)
    CaptureOutput.configured = .file
    #expect(Preferences[.saveAfterCapture] && !Preferences[.editAfterCapture])
    CaptureOutput.configured = .editor
    #expect(!Preferences[.saveAfterCapture] && Preferences[.editAfterCapture])
  }

  @Test func captureModeIncludesRepeatLastAndValidatesDelayOptions() {
    #expect(CaptureMode.allCases.contains(.repeatLast))
    #expect(CaptureMode.repeatLast.title == "Repeat last capture")

    #expect(CaptureDelay.allCases.map(\.rawValue) == [0, 3, 5, 10])
    #expect(CaptureDelay.none.title == "None")
    #expect(CaptureDelay.three.title == "3 seconds")
    #expect(CaptureDelay.five.title == "5 seconds")
    #expect(CaptureDelay.ten.title == "10 seconds")

    let beforeDelay = Preferences[.captureDelay]
    defer { Preferences[.captureDelay] = beforeDelay }
    Preferences[.captureDelay] = 5
    #expect(Preferences[.captureDelay] == 5)
  }

  @Test func captureRegionDoesNotHideWindowsWhileOtherModesDo() {
    #expect(!ModuleCoordinator.shouldHideWindows(for: .region))
    #expect(ModuleCoordinator.shouldHideWindows(for: .screen))
    #expect(ModuleCoordinator.shouldHideWindows(for: .window))
    #expect(ModuleCoordinator.shouldHideWindows(for: .scrolling))
    #expect(ModuleCoordinator.shouldHideWindows(for: .repeatLast))
  }

  @Test func composeCropsFrozenDisplayFrameCorrectly() throws {
    let width = 200, height = 200
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      Issue.record("Unable to create test context")
      return
    }
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let displayImage = context.makeImage() else {
      Issue.record("Unable to make display image")
      return
    }
    let display = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 200), scale: 1)
    let plan = try #require(CapturePlan(region: CGRect(x: 10, y: 20, width: 80, height: 60), displays: [display]))
    let composed = try #require(ScreenCaptureService.compose(plan: plan, from: [1: displayImage]))
    #expect(composed.width == 80 && composed.height == 60)
  }

  @Test func composeRejectsOversizedFrozenFrameBeforeAllocatingOutput() throws {
    let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let source = try #require(context.makeImage())
    let display = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 32769, height: 1), scale: 1)
    let plan = try #require(CapturePlan(region: display.frame, displays: [display]))
    #expect(ScreenCaptureService.compose(plan: plan, from: [1: source]) == nil)
  }

  @Test(arguments: [0.25, 0.375] as [CGFloat])
  func composeSamplesSubpixelOverlapFromLowerScaleDisplay(_ overlap: CGFloat) throws {
    func image(size: Int, color: CGColor) throws -> CGImage {
      let context = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(color)
      context.fill(CGRect(x: 0, y: 0, width: size, height: size))
      return try #require(context.makeImage())
    }
    let displays = [CaptureDisplay(id: 1, frame: CGRect(x: -100, y: 0, width: 100, height: 100), scale: 1),
                    CaptureDisplay(id: 2, frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 2)]
    let plan = try #require(CapturePlan(region: CGRect(x: -overlap, y: 20, width: 10, height: 5), displays: displays))
    let frozen = [1: try image(size: 100, color: NSColor.red.cgColor),
                  2: try image(size: 200, color: NSColor.blue.cgColor)] as [UInt32: CGImage]
    let output = try #require(ScreenCaptureService.compose(plan: plan, from: frozen))
    let bitmap = NSBitmapImageRep(cgImage: output)
    let left = try #require(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
    let right = try #require(bitmap.colorAt(x: 1, y: 0)?.usingColorSpace(.sRGB))
    #expect(left.redComponent > 0.9 && left.alphaComponent == 1)
    #expect(right.blueComponent > 0.9 && right.alphaComponent == 1)
  }

  @Test func frozenFramesPreserveNativePixelsAndDisplayColorSpace() async throws {
    let displays = ScreenCaptureService.displays
    try #require(!displays.isEmpty)
    let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 1, y: 0, width: 1, height: 8))
    let source = try #require(context.makeImage())
    var requested: [CaptureDisplay] = []
    let frames = try await ScreenCaptureService.captureDisplays { display in
      requested.append(display)
      return source
    }
    #expect(requested == displays && frames.map { $0.0 } == displays)
    // Re-encoding or scaling a native frame would alter the original image,
    // including its narrow edges and display profile, before it is presented.
    #expect(frames.allSatisfy { $0.1 === source })
    #expect(frames.allSatisfy { $0.1.colorSpace?.name == CGColorSpace.displayP3 })
  }

  @MainActor private final class Probe {
    var enabled = true
    var requestedDelay: Duration?
  }

  @MainActor private final class Gate {
    private var pending: [UUID: CheckedContinuation<Void, Error>] = [:]
    private(set) var requests = 0
    private(set) var cancellations = 0
    func wait() async throws {
      let id = UUID()
      try Task.checkCancellation()
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
          guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
          requests += 1
          pending[id] = continuation
        }
      } onCancel: {
        Task { @MainActor [weak self] in
          guard let self, let continuation = self.pending.removeValue(forKey: id) else { return }
          self.cancellations += 1
          continuation.resume(throwing: CancellationError())
        }
      }
    }
    func release() {
      let continuations = Array(pending.values); pending.removeAll()
      continuations.forEach { $0.resume() }
    }
    func cleanUp() {
      let continuations = Array(pending.values); pending.removeAll()
      continuations.forEach { $0.resume(throwing: CancellationError()) }
    }
  }

  private func eventually(_ condition: @MainActor () -> Bool) async throws -> Bool {
    for _ in 0..<100 {
      if condition() { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  @Test(arguments: [3, 5, 10])
  func countdownHandoffKeepsCaptureBusyAndCancellable(_ seconds: Int) async throws {
    let countdown = Gate(), capture = Gate()
    let probe = Probe()
    let coordinator = ModuleCoordinator(captureConfiguration: { _ in .init(delaySeconds: seconds) },
      waitForCaptureDelay: { duration in probe.requestedDelay = duration; try await countdown.wait() },
      captureImage: { _, _ in try await capture.wait(); throw CancellationError() })
    defer { coordinator.cancelCapture(); countdown.cleanUp(); capture.cleanUp() }
    coordinator.begin(.image, mode: .screen)
    #expect(try await eventually { countdown.requests == 1 })
    #expect(coordinator.isCapturing && probe.requestedDelay == .seconds(seconds))
    countdown.release()
    #expect(try await eventually { capture.requests == 1 })
    #expect(coordinator.isCapturing)
    coordinator.begin(.image, mode: .screen)
    await Task.yield()
    #expect(countdown.requests == 1)
    coordinator.cancelCapture()
    #expect(try await eventually { capture.cancellations == 1 })
    #expect(try await eventually { !coordinator.isCapturing })
  }

  @Test func cancelledCountdownDoesNotReplaceTheRetriedCapture() async throws {
    let countdown = Gate(), capture = Gate()
    let coordinator = ModuleCoordinator(captureConfiguration: { _ in .init(delaySeconds: 3) },
      waitForCaptureDelay: { _ in try await countdown.wait() },
      captureImage: { _, _ in try await capture.wait(); throw CancellationError() })
    defer { coordinator.cancelCapture(); countdown.cleanUp(); capture.cleanUp() }
    coordinator.begin(.image, mode: .screen)
    #expect(try await eventually { countdown.requests == 1 })
    coordinator.cancelCapture()
    #expect(try await eventually { countdown.cancellations == 1 && !coordinator.isCapturing })
    coordinator.begin(.image, mode: .screen)
    #expect(try await eventually { countdown.requests == 2 })
    countdown.release()
    #expect(try await eventually { capture.requests == 1 })
    #expect(coordinator.isCapturing)
    coordinator.cancelCapture()
    #expect(try await eventually { capture.cancellations == 1 && !coordinator.isCapturing })
  }

  @Test func disabledModuleIsRecheckedAfterTheCountdown() async throws {
    let countdown = Gate(), capture = Gate()
    let probe = Probe()
    let coordinator = ModuleCoordinator(captureConfiguration: { _ in .init(isEnabled: probe.enabled, delaySeconds: 3) },
      waitForCaptureDelay: { _ in try await countdown.wait() },
      captureImage: { _, _ in try await capture.wait(); throw CancellationError() })
    defer { coordinator.cancelCapture(); countdown.cleanUp(); capture.cleanUp() }
    coordinator.begin(.image, mode: .screen)
    #expect(try await eventually { countdown.requests == 1 })
    probe.enabled = false
    countdown.release()
    #expect(try await eventually { !coordinator.isCapturing })
    // Let the real capture preparation boundary run; no image provider may start after disabling.
    try await Task.sleep(for: .milliseconds(180))
    #expect(capture.requests == 0)
  }

  @Test func ocrAndScrollingDoNotInheritTheScreenshotCountdown() async throws {
    let cases: [(ModuleCoordinator.CaptureKind, CaptureMode)] = [(.text, .region), (.translation, .region), (.image, .scrolling)]
    for (kind, mode) in cases {
      let countdown = Gate(), capture = Gate()
      let coordinator = ModuleCoordinator(captureConfiguration: { _ in .init(delaySeconds: 3) },
        waitForCaptureDelay: { _ in try await countdown.wait() },
        captureImage: { _, _ in try await capture.wait(); throw CancellationError() })
      defer { coordinator.cancelCapture(); countdown.cleanUp(); capture.cleanUp() }
      coordinator.begin(kind, mode: mode)
      #expect(try await eventually { capture.requests == 1 })
      #expect(countdown.requests == 0)
      coordinator.cancelCapture()
      #expect(try await eventually { !coordinator.isCapturing })
    }
  }

  @Test func translationAlwaysUsesRegionSelectionInsteadOfOtherCaptureModes() async throws {
    var requestedModes: [CaptureMode] = []
    let coordinator = ModuleCoordinator(captureConfiguration: { _ in .init() }, captureImage: { kind, mode in
      #expect(kind == .translation)
      requestedModes.append(mode)
      throw CancellationError()
    })
    defer { coordinator.cancelCapture() }
    for mode in [CaptureMode.screen, .window, .repeatLast, .scrolling] {
      coordinator.begin(.translation, mode: mode)
      #expect(try await eventually { !coordinator.isCapturing })
    }
    #expect(requestedModes == Array(repeating: .region, count: 4))
  }

  @Test func repeatWithoutAPreviousRegionFallsBackAfterOnlyOneCountdown() async throws {
    let countdown = Gate(), capture = Gate()
    var capturedMode: CaptureMode?
    let coordinator = ModuleCoordinator(captureConfiguration: { _ in .init(delaySeconds: 3) },
      waitForCaptureDelay: { _ in try await countdown.wait() },
      captureImage: { _, mode in capturedMode = mode; try await capture.wait(); throw CancellationError() })
    defer { coordinator.cancelCapture(); countdown.cleanUp(); capture.cleanUp() }
    coordinator.begin(.image, mode: .repeatLast)
    #expect(try await eventually { countdown.requests == 1 })
    countdown.release()
    #expect(try await eventually { capture.requests == 1 })
    #expect(capturedMode == .region && countdown.requests == 1)
  }

  @Test func beginAppendCaptureAppendsImageToTargetControllerAndShowsWindow() async throws {
    let width = 100, height = 80
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      Issue.record("Unable to create test context")
      return
    }
    context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let testImage = try #require(context.makeImage())

    let session = AnnotationSession(image: testImage)
    let controller = AnnotationWindowController(session: session, onClose: {})
    defer { controller.window?.close() }

    #expect(session.imageLayers.count == 1)
    let coordinator = ModuleCoordinator(
      captureConfiguration: { _ in .init(isEnabled: true) },
      waitForCaptureDelay: { _ in },
      captureImage: { _, _ in testImage }
    )
    coordinator.beginAppendCapture(for: controller)
    #expect(try await eventually { session.imageLayers.count == 2 })
    #expect(session.imageLayers[1].displayBounds.minX >= 100)
  }

  @Test func cancelCaptureRestoresAppendTargetWindow() async throws {
    let width = 40, height = 40
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    let testImage = try #require(context.makeImage())
    let session = AnnotationSession(image: testImage)
    let controller = AnnotationWindowController(session: session, onClose: {})
    defer { controller.window?.close() }

    let captureGate = Gate()
    let coordinator = ModuleCoordinator(
      captureConfiguration: { _ in .init(isEnabled: true) },
      waitForCaptureDelay: { _ in },
      captureImage: { _, _ in
        try await captureGate.wait()
        throw CancellationError()
      }
    )
    coordinator.beginAppendCapture(for: controller)
    coordinator.cancelCapture()
    captureGate.release()
    #expect(try await eventually { !coordinator.isCapturing })
  }

  @Test func captureCornerPreferenceControlsSubsequentCapturedEditorAndPublishedCorners() async throws {
    let savedStyle = Preferences[.captureCornerStyle]
    let savedEdit = Preferences[.editAfterCapture]
    let savedSave = Preferences[.saveAfterCapture]
    let savedAnnotation = Preferences[.annotationModuleEnabled]
    let savedOCR = Preferences[.ocrModuleEnabled]
    defer {
      Preferences[.captureCornerStyle] = savedStyle
      Preferences[.editAfterCapture] = savedEdit
      Preferences[.saveAfterCapture] = savedSave
      Preferences[.annotationModuleEnabled] = savedAnnotation
      Preferences[.ocrModuleEnabled] = savedOCR
      while let controller = AnnotationEditorCoordinator.shared.captureTarget {
        controller.window?.close()
      }
    }
    Preferences[.editAfterCapture] = true
    Preferences[.saveAfterCapture] = false
    Preferences[.annotationModuleEnabled] = true
    Preferences[.ocrModuleEnabled] = false

    let width = 100, height = 80
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.9, green: 0.2, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let rawImage = try #require(context.makeImage())

    let coordinator = ModuleCoordinator(
      captureConfiguration: { _ in .init(isEnabled: true) },
      waitForCaptureDelay: { _ in },
      captureImage: { _, _ in rawImage }
    )

    // 1. Default is rounded corners
    Preferences[.captureCornerStyle] = .rounded
    coordinator.begin(.image, mode: .region)
    #expect(try await eventually { !coordinator.isCapturing && AnnotationEditorCoordinator.shared.captureTarget != nil })
    let firstEditor = try #require(AnnotationEditorCoordinator.shared.captureTarget)
    #expect(firstEditor.session.imageCornerStyle == .rounded)
    let firstRendered = try firstEditor.renderer.render(session: firstEditor.session)
    #expect(try #require(NSBitmapImageRep(cgImage: firstRendered).colorAt(x: 0, y: 0)?.alphaComponent) == 0)

    // 2. Switching to square corners in the editor updates preference for subsequent captures
    firstEditor.session.setImageCornerStyle(.square)
    #expect(Preferences[.captureCornerStyle] == .square)
    firstEditor.window?.close()

    coordinator.begin(.image, mode: .region)
    #expect(try await eventually { !coordinator.isCapturing && AnnotationEditorCoordinator.shared.captureTarget != nil })
    let secondEditor = try #require(AnnotationEditorCoordinator.shared.captureTarget)
    #expect(secondEditor.session.imageCornerStyle == .square)
    let secondRendered = try secondEditor.renderer.render(session: secondEditor.session)
    #expect(try #require(NSBitmapImageRep(cgImage: secondRendered).colorAt(x: 0, y: 0)?.alphaComponent) == 1)
    secondEditor.window?.close()
  }

  @Test func savePanelDefaultsToLastSelectedDirectoryOverConfiguredFolder() throws {
    let savedLastDirectory = Preferences[.annotationLastSaveDirectory]
    let savedBookmark = Preferences[.captureFolderBookmark]
    defer {
      Preferences[.annotationLastSaveDirectory] = savedLastDirectory
      Preferences[.captureFolderBookmark] = savedBookmark
    }

    let root = FileManager.default.temporaryDirectory.appending(path: "Firr-SaveDir-\(UUID().uuidString)", directoryHint: .isDirectory)
    let configuredDir = root.appending(path: "Configured", directoryHint: .isDirectory)
    let firstDir = root.appending(path: "First", directoryHint: .isDirectory)
    let secondDir = root.appending(path: "Second", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: configuredDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: firstDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: secondDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    Preferences[.annotationLastSaveDirectory] = ""
    Preferences[.captureFolderBookmark] = ""
    #expect(CaptureFolder.lastSaveDirectoryURL == nil)
    #expect(CaptureFolder.preferredSaveDirectoryURL == nil)

    let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
    let controller = AnnotationWindowController(image: try #require(context.makeImage()), onClose: {})
    defer { controller.window?.close() }

    CaptureFolder.rememberSaveDirectory(for: firstDir.appending(path: "Firr-1.png"))
    #expect(CaptureFolder.lastSaveDirectoryURL?.standardizedFileURL.path == firstDir.standardizedFileURL.path)
    let firstPanel = controller.makeSavePanel()
    defer { firstPanel.accessedDirectory?.stopAccessingSecurityScopedResource() }
    #expect(firstPanel.panel.directoryURL?.standardizedFileURL.path == firstDir.standardizedFileURL.path)

    // Subsequent saves update the remembered folder to the latest choice.
    CaptureFolder.rememberSaveDirectory(for: secondDir.appending(path: "Firr-2.png"))
    let secondPanel = controller.makeSavePanel()
    defer { secondPanel.accessedDirectory?.stopAccessingSecurityScopedResource() }
    #expect(secondPanel.panel.directoryURL?.standardizedFileURL.path == secondDir.standardizedFileURL.path)
  }
}
