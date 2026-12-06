import AppKit
import SwiftUI

/// A lightweight, non-activating floating HUD shown during slow interactive OCR (>500ms).
@MainActor final class OCRProgressPanel: NSWindowController {
  init(anchor: CGRect? = nil, firstRecognition: Bool = false, cancel: @escaping () -> Void) {
    let visible = NSScreen.hintScreenFrame(for: anchor)
    let frame = Self.progressFrame(anchor: anchor, visibleFrame: visible)
    let panel = NSPanel(contentRect: frame,
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.title = NSLocalizedString("Recognizing text…", comment: "")
    panel.isReleasedWhenClosed = false
    panel.isFloatingPanel = true
    panel.hidesOnDeactivate = false
    panel.level = .statusBar
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isExcludedFromWindowsMenu = true
    panel.animationBehavior = .none
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    super.init(window: panel)
    let hosting = NSHostingController(rootView: OCRProgressView(firstRecognition: firstRecognition, cancel: cancel)
      .frame(width: frame.width)
      .fixedSize(horizontal: false, vertical: true))
    panel.contentViewController = hosting
    let height = ceil(hosting.view.fittingSize.height)
    panel.setFrame(ScreenHintPlacement.frame(size: CGSize(width: frame.width, height: height), screenFrame: visible), display: false)
  }
  required init?(coder: NSCoder) { nil }

  static func progressFrame(anchor: CGRect?, visibleFrame: CGRect) -> CGRect {
    ScreenHintPlacement.frame(size: CGSize(width: ScreenHintPlacement.promptWidth, height: 40), screenFrame: visibleFrame)
  }

  override func close() {
    window?.orderOut(nil)
    window?.contentViewController = nil
    super.close()
  }
}

private struct OCRProgressView: View {
  let firstRecognition: Bool
  let cancel: () -> Void
  var body: some View {
    HStack(spacing: 8) {
      FastSpinner().controlSize(.small)
      Text(NSLocalizedString(firstRecognition ? "First recognition may take longer. Still processing…" : "Recognizing text…", comment: ""))
        .font(.callout.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 2)
      Button(action: cancel) {
        Image(systemName: "xmark.circle.fill")
          .font(.body)
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .firrHelp(NSLocalizedString("Cancel recognition", comment: ""))
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity)
    .background(OCRPopupMaterial())
    .firrTheme()
  }
}

/// A native material view avoids SwiftUI's material-shape rim.
struct OCRPopupMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .hudWindow
    view.blendingMode = .behindWindow
    view.state = .active
    view.wantsLayer = true
    view.layer?.cornerRadius = 14
    view.layer?.masksToBounds = true
    return view
  }
  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

@MainActor final class OCRFirstRecognitionNotice {
  static let delay: Duration = .seconds(3)
  private var started = false
  private var task: Task<Void, Never>?
  private(set) var panel: OCRProgressPanel?
  private let delay: Duration
  init(delay: Duration = OCRFirstRecognitionNotice.delay) { self.delay = delay }

  func begin(interactive: Bool, anchor: CGRect?, onShow: @escaping () -> Void = {}, cancel: @escaping () -> Void) {
    guard interactive, !started else { return }
    started = true
    task = Task { [weak self, delay] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard let self, !Task.isCancelled else { return }
      onShow()
      let panel = OCRProgressPanel(anchor: anchor, firstRecognition: true, cancel: cancel)
      self.panel = panel
      panel.showWindow(nil)
    }
  }
  func finish() {
    task?.cancel(); task = nil
    panel?.close(); panel = nil
  }
}
