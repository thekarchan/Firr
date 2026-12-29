import AppKit
import SwiftUI
import Observation

@MainActor enum ScrollingStitcher {
  enum Failure: LocalizedError {
    case cannotAlign
    var errorDescription: String? { NSLocalizedString("Unable to align these frames. Scroll less and try again.", comment: "") }
  }
  /// Compare the previous frame, not the whole growing document. Ambiguous/blank overlap fails closed.
  static func overlap(previous: CGImage, next: CGImage) throws -> Int {
    guard previous.width == next.width, previous.height == next.height, previous.height >= 40 else { throw Failure.cannotAlign }
    let height = previous.height, width = 48
    func pixels(_ image: CGImage) throws -> [UInt8] {
      guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = context.data else { throw Failure.cannotAlign }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
    }
    let a = try pixels(previous), b = try pixels(next)
    var unchanged = 0.0, count = 0
    for y in stride(from: 0, to: height, by: max(1, height / 80)) {
      for x in stride(from: 2, to: width - 2, by: 2) { unchanged += abs(Double(a[y * width + x]) - Double(b[y * width + x])); count += 1 }
    }
    if unchanged / Double(count) < 0.4 { return height }
    var best = Double.greatestFiniteMagnitude, bestOverlap = 0
    for overlap in max(20, height / 8)...(height - 4) {
      var error = 0.0, total = 0, low = 255, high = 0
      for y in stride(from: 0, to: overlap, by: max(1, overlap / 40)) {
        for x in stride(from: 2, to: width - 2, by: 2) {
          let lhs = Int(a[(height - overlap + y) * width + x]), rhs = Int(b[y * width + x])
          error += Double(abs(lhs - rhs)); total += 1; low = min(low, rhs); high = max(high, rhs)
        }
      }
      guard high - low >= 24 else { continue }
      let score = error / Double(total)
      if score < best { best = score; bestOverlap = overlap }
    }
    guard best < 2.5, bestOverlap > 0 else { throw Failure.cannotAlign }
    return bestOverlap
  }
  static func append(existing: CGImage, previous: CGImage, next: CGImage) throws -> CGImage {
    let overlap = try overlap(previous: previous, next: next)
    if overlap == next.height { return existing }
    let extra = next.height - overlap, height = existing.height + extra
    try AnnotationRenderer.validateSize(CGSize(width: existing.width, height: height))
    guard let tail = next.cropping(to: CGRect(x: 0, y: overlap, width: next.width, height: extra)),
      let context = CGContext.makeSRGB(width: existing.width, height: height) else { throw Failure.cannotAlign }
    context.draw(existing, in: CGRect(x: 0, y: extra, width: existing.width, height: existing.height))
    context.draw(tail, in: CGRect(x: 0, y: 0, width: tail.width, height: tail.height))
    guard let image = context.makeImage() else { throw Failure.cannotAlign }
    return image
  }
}

@MainActor @Observable private final class ScrollingCaptureState {
  var busy = false
  var frames = 0
  var message = ""
}
@MainActor final class ScrollingCaptureController: NSWindowController, NSWindowDelegate {
  private let plan: CapturePlan
  private let excluded: Set<UInt32>
  private var completion: ((Result<CGImage, Error>?) -> Void)?
  private let state = ScrollingCaptureState()
  private var previous: CGImage?
  private var combined: CGImage?
  private var task: Task<Void, Never>?
  private var surfaceStyleObservation: Preferences.Observation?
  init(plan: CapturePlan, excluding: Set<UInt32>, completion: @escaping (Result<CGImage, Error>?) -> Void) {
    self.plan = plan; self.excluded = excluding; self.completion = completion
    let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 470, height: 140), styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
    panel.title = NSLocalizedString("Scrolling capture", comment: ""); panel.isReleasedWhenClosed = false
    panel.isFloatingPanel = true; panel.hidesOnDeactivate = false; panel.level = .floating; panel.applyFirrPanelSurfaceStyle(); panel.center()
    super.init(window: panel)
    panel.delegate = self
    surfaceStyleObservation = Preferences.observe(.translucentPanelBackground) { [weak self] change in
      self?.window?.applyFirrPanelSurfaceStyle(translucent: change.newValue)
    }
    panel.contentViewController = NSHostingController(rootView: ScrollingCaptureView(state: state,
      add: { [weak self] in self?.addFrame() }, done: { [weak self] in self?.finish() }, cancel: { [weak self] in self?.cancel() }))
    addFrame()
  }
  required init?(coder: NSCoder) { nil }
  func addFrame() {
    guard !state.busy else { return }
    state.busy = true; window?.orderOut(nil)
    task = Task { [weak self] in
      guard let self else { return }
      defer { self.state.busy = false; self.task = nil; if self.completion != nil { self.window?.orderFrontRegardless() } }
      do {
        try await SettingsHostClient.shared.waitUntilHiddenForCapture()
        try await Task.sleep(for: .milliseconds(150))
        let next = try await ScreenCaptureService.capture(plan: self.plan, excluding: self.excluded)
        try Task.checkCancellation()
        if let previous = self.previous, let existing = self.combined {
          let result = try ScrollingStitcher.append(existing: existing, previous: previous, next: next)
          if result === existing { self.state.message = NSLocalizedString("No new content. Scroll down and add another frame.", comment: ""); return }
          self.combined = result
        } else { self.combined = next }
        self.previous = next; self.state.frames += 1; self.state.message = ""
      } catch is CancellationError { }
      catch { self.state.message = error.localizedDescription }
    }
  }
  func finish() { if let combined, !state.busy { resolve(.success(combined)) } }
  func cancel() { resolve(nil) }
  func windowShouldClose(_ sender: NSWindow) -> Bool { cancel(); return false }
  private func resolve(_ result: Result<CGImage, Error>?) {
    guard let callback = completion else { return }
    completion = nil; task?.cancel(); task = nil
    surfaceStyleObservation?.invalidate(); surfaceStyleObservation = nil
    window?.orderOut(nil); window?.delegate = nil; window?.contentViewController = nil; window?.close()
    combined = nil; previous = nil; callback(result)
  }
}
private struct ScrollingCaptureView: View {
  @Bindable var state: ScrollingCaptureState
  let add: () -> Void
  let done: () -> Void
  let cancel: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Scroll down in the selected area, then add a frame. Keep some previous content visible.").font(.callout)
      if !state.message.isEmpty { Text(state.message).font(.caption).foregroundStyle(.red) }
      HStack {
        Text("\(state.frames)")
        if state.busy { FastSpinner().controlSize(.small) }
        Spacer()
        Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
        Button("Add frame", action: add).disabled(state.busy)
        Button("Done", action: done).disabled(state.busy || state.frames == 0)
      }
    }.padding(16)
      .background(FirrPanelBackground())
      .firrTheme()
  }
}
