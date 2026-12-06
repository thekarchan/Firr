import AppKit
import SwiftUI

nonisolated enum ScreenHintPlacement {
  static let promptWidth: CGFloat = 250
  static let topInset: CGFloat = 60
  static func frame(size: CGSize, screenFrame: CGRect) -> CGRect {
    let width = min(size.width, max(1, screenFrame.width - 40))
    let height = min(size.height, max(1, screenFrame.height - topInset - 20))
    return CGRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - topInset - height, width: width, height: height)
  }
}

nonisolated struct ControlHintPlacement {
  let frame: CGRect
  let tipX: CGFloat
  let tipAtTop: Bool

  init(size: CGSize, anchor: CGRect, screenFrame: CGRect) {
    let available = screenFrame.insetBy(dx: 8, dy: 8)
    let width = min(size.width, available.width), height = min(size.height + 6, available.height)
    tipAtTop = anchor.minY - 4 - height >= available.minY || anchor.maxY + 4 + height > available.maxY
    let desiredY = tipAtTop ? anchor.minY - 4 - height : anchor.maxY + 4
    let x = floor(min(max(anchor.midX - width / 2, available.minX), available.maxX - width))
    let y = floor(min(max(desiredY, available.minY), available.maxY - height))
    frame = CGRect(x: x, y: y, width: width, height: height)
    tipX = min(max(anchor.midX - x, 12), width - 12)
  }
}

@MainActor final class AnnotationHelpBubble: NSView {
  static let shadowInset: CGFloat = 8
  static let shadowBlur: CGFloat = 6
  static let shadowOffset = CGSize(width: 0, height: -2)
  static let shadowOpacity: CGFloat = 0.22

  let placement: ControlHintPlacement

  var bodyRect: CGRect {
    CGRect(x: Self.shadowInset,
           y: placement.tipAtTop ? Self.shadowInset : 6,
           width: placement.frame.width,
           height: placement.frame.height - 6)
  }

  var cornerRadius: CGFloat { bodyRect.height / 2 }

  static func panelFrame(for placement: ControlHintPlacement) -> CGRect {
    CGRect(x: placement.frame.minX - shadowInset,
           y: placement.tipAtTop ? placement.frame.minY - shadowInset : placement.frame.minY,
           width: placement.frame.width + shadowInset * 2,
           height: placement.frame.height + shadowInset)
  }

  init(content: NSView, placement: ControlHintPlacement) {
    self.placement = placement
    let panelFrame = Self.panelFrame(for: placement)
    super.init(frame: CGRect(origin: .zero, size: panelFrame.size))
    content.setFrameOrigin(bodyRect.origin)
    addSubview(content)
  }
  required init?(coder: NSCoder) { nil }
  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    drawBubble(in: context)
  }

  func drawBubble(in context: CGContext) {
    let body = bodyRect
    let radius = cornerRadius
    let tipX = Self.shadowInset + placement.tipX
    let baseY = placement.tipAtTop ? body.maxY - 2 : body.minY + 2
    let apexY = placement.tipAtTop ? bounds.maxY : bounds.minY

    let bodyPath = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)
    let tipPath = CGMutablePath()
    tipPath.move(to: CGPoint(x: tipX - 5, y: baseY))
    tipPath.addLine(to: CGPoint(x: tipX, y: apexY))
    tipPath.addLine(to: CGPoint(x: tipX + 5, y: baseY))
    tipPath.closeSubpath()

    var fillColor = NSColor.windowBackgroundColor.cgColor
    effectiveAppearance.performAsCurrentDrawingAppearance {
      fillColor = NSColor.windowBackgroundColor.cgColor
    }

    context.saveGState()
    context.setShadow(offset: Self.shadowOffset, blur: Self.shadowBlur,
                      color: NSColor.black.withAlphaComponent(Self.shadowOpacity).cgColor)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.setFillColor(fillColor)
    context.addPath(bodyPath)
    context.fillPath()
    context.addPath(tipPath)
    context.fillPath()
    context.endTransparencyLayer()
    context.restoreGState()
  }
}

/// Tracking areas provide immediate feedback without the system tooltip delay.
struct AnnotationImmediateHelp: NSViewRepresentable {
  let text: String
  var anchorsToControl = true
  func makeNSView(context: Context) -> AnnotationHelpView { AnnotationHelpView() }
  func updateNSView(_ view: AnnotationHelpView, context: Context) {
    view.anchorsToControl = anchorsToControl; view.text = text
  }
  static func dismantleNSView(_ view: AnnotationHelpView, coordinator: ()) { view.hideHelp() }
}

@MainActor private final class NonActivatingHintPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

private struct AnnotationMessageContentView: View {
  let text: String
  let width: CGFloat
  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      FirrLogoBadge()
      Text(text)
        .font(.callout.weight(.medium))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(14)
    .frame(width: width)
    .fixedSize(horizontal: false, vertical: true)
    .background(OCRPopupMaterial())
    .firrTheme()
  }
}

@MainActor final class AnnotationHelpView: NSView {
  var text = "" { didSet { if panel != nil, text != oldValue { showHelp() } } }
  var isMessage = false
  var anchorsToControl = true
  var richText: Text? { didSet { if panel != nil, richText != oldValue { showHelp() } } }
  private var tracking: NSTrackingArea?
  private(set) var panel: NSPanel?
  private var eventMonitor: Any?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard !isMessage else { return }
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area); tracking = area
    if panel != nil { hideHelp() }
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    hideHelp(); super.viewWillMove(toWindow: newWindow)
  }
  override func mouseEntered(with event: NSEvent) { showHelp() }
  override func mouseExited(with event: NSEvent) { hideHelp() }
  func showHelp() {
    guard let window, (!text.isEmpty || richText != nil), window.isVisible else {
      hideHelp()
      return
    }
    let anchored = anchorsToControl && !isMessage
    let windowAnchor = window.convertToScreen(window.contentLayoutRect)
    let screen = anchored
      ? (window.screen?.visibleFrame ?? NSScreen.visibleFrame(for: windowAnchor))
      : NSScreen.hintScreenFrame(for: windowAnchor)
    let content: NSView
    if isMessage {
      let messageWidth = min(ScreenHintPlacement.promptWidth, max(1, screen.width - 40))
      let maximumHeight = max(1, screen.height - ScreenHintPlacement.topInset - 20)
      if let hint = panel, hint.isVisible, let hosting = hint.contentView as? NSHostingView<AnnotationMessageContentView> {
        hosting.sizingOptions = .standardBounds
        hosting.rootView = AnnotationMessageContentView(text: text, width: messageWidth)
        let fitting = hosting.fittingSize
        let height = min(ceil(fitting.height), maximumHeight)
        hosting.sizingOptions = []
        hosting.setFrameSize(CGSize(width: messageWidth, height: height))
        let frame = ScreenHintPlacement.frame(size: CGSize(width: messageWidth, height: height), screenFrame: screen)
        hint.setFrame(frame, display: true)
        return
      }
      hideHelp()
      let hosting = NSHostingView(rootView: AnnotationMessageContentView(text: text, width: messageWidth))
      let fitting = hosting.fittingSize
      let height = min(ceil(fitting.height), maximumHeight)
      hosting.sizingOptions = []
      hosting.setFrameSize(CGSize(width: messageWidth, height: height))
      content = hosting
    } else if let richText {
      hideHelp()
      let hosting = NSHostingView(rootView: richText.font(.system(size: 11, weight: .medium)).fixedSize().padding(.horizontal, 12).padding(.vertical, 6))
      hosting.setFrameSize(hosting.fittingSize)
      content = hosting
    } else {
      hideHelp()
      let label = NSTextField(wrappingLabelWithString: text)
      label.font = .systemFont(ofSize: 11, weight: .medium)
      label.textColor = .labelColor
      let maxWidth = min(480, screen.width - 60)
      let measured = label.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: maxWidth, height: 10000))
      let labelHeight = measured.height
      label.frame = CGRect(x: 12, y: 6, width: min(maxWidth, measured.width), height: labelHeight)
      let surface = NSView(frame: CGRect(x: 0, y: 0, width: label.frame.width + 24, height: label.frame.height + 12))
      surface.addSubview(label); content = surface
    }
    // AppKit rounds panel origins to whole points. Match the display width parity
    // so centering remains exact after the panel is shown.
    let width = ceil(content.frame.width)
    let centeredWidth = width + abs((screen.width - width).truncatingRemainder(dividingBy: 2))
    let size = CGSize(width: isMessage || anchored ? width : centeredWidth, height: ceil(content.frame.height))
    let placement = ControlHintPlacement(size: size, anchor: window.convertToScreen(convert(bounds, to: nil)), screenFrame: screen)
    let frame = anchored ? AnnotationHelpBubble.panelFrame(for: placement) : ScreenHintPlacement.frame(size: size, screenFrame: screen)
    let hint = NonActivatingHintPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    hint.isReleasedWhenClosed = false; hint.isFloatingPanel = true; hint.isOpaque = false; hint.backgroundColor = .clear
    hint.hasShadow = !anchored; hint.ignoresMouseEvents = true; hint.hidesOnDeactivate = !isMessage
    hint.isExcludedFromWindowsMenu = true; hint.animationBehavior = .none
    if anchored {
      hint.contentView = AnnotationHelpBubble(content: content, placement: placement)
    } else if isMessage {
      hint.contentView = content
    } else {
      content.wantsLayer = true; content.layer?.cornerRadius = size.height / 2
      effectiveAppearance.performAsCurrentDrawingAppearance { content.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
      hint.contentView = content
    }
    hint.appearance = effectiveAppearance
    hint.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    hint.setFrame(frame, display: false)
    hint.level = .statusBar
    if anchored { window.addChildWindow(hint, ordered: .above) }
    panel = hint; hint.orderFrontRegardless()
    guard !isMessage else { return }
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
      self?.hideHelp(); return event
    }
  }
  func hideHelp() {
    if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
    if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil); panel.close(); self.panel = nil }
  }
}

private struct AnnotationRichHelp: NSViewRepresentable {
  let text: Text?
  func makeNSView(context: Context) -> AnnotationHelpView { AnnotationHelpView() }
  func updateNSView(_ view: AnnotationHelpView, context: Context) { view.richText = text }
  static func dismantleNSView(_ view: AnnotationHelpView, coordinator: ()) { view.hideHelp() }
}

extension View {
  func firrHelp(_ text: Text?) -> some View {
    background(AnnotationRichHelp(text: text)).accessibilityHint(text ?? Text(""))
  }

  func firrHelp(_ text: String) -> some View {
    background(AnnotationImmediateHelp(text: text)).accessibilityHint(text)
  }

  func annotationHelp(_ text: String) -> some View {
    background(AnnotationImmediateHelp(text: text, anchorsToControl: true)).accessibilityHint(text)
  }
}
