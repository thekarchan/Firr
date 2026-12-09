import AppKit
import SwiftUI

/// A message remains owned by its source view while rendering in screen coordinates.
private struct AnnotationMessageView: NSViewRepresentable {
  let message: String
  func makeNSView(context: Context) -> AnnotationHelpView {
    let view = AnnotationHelpView(); view.isMessage = true; return view
  }
  func updateNSView(_ view: AnnotationHelpView, context: Context) {
    guard view.text != message || (!message.isEmpty && view.panel?.isVisible != true) else { return }
    view.text = message
    if message.isEmpty { view.hideHelp() } else if view.panel?.isVisible != true { view.showHelp() }
  }
  static func dismantleNSView(_ view: AnnotationHelpView, coordinator: ()) { view.hideHelp() }
}

private func annotationToolbarIcon(_ symbol: String, size: CGFloat = 13, weight: Font.Weight = .medium) -> some View {
  Image(systemName: symbol).font(.system(size: size, weight: weight))
}

@MainActor
private func annotationImageCornerStyleIcon(_ style: CaptureCornerStyle) -> some View {
  Canvas { context, size in
    let minX: CGFloat = 1.75, maxX = size.width - 1.75
    let minY: CGFloat = 1.75, maxY = size.height - 1.75
    let arm: CGFloat = 3.6
    let radius: CGFloat = style == .rounded ? 2.8 : 0
    let corners: [(CGPoint, CGPoint, CGPoint)] = [
      (CGPoint(x: minX, y: minY + arm), CGPoint(x: minX, y: minY), CGPoint(x: minX + arm, y: minY)),
      (CGPoint(x: maxX - arm, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: maxX, y: minY + arm)),
      (CGPoint(x: maxX, y: maxY - arm), CGPoint(x: maxX, y: maxY), CGPoint(x: maxX - arm, y: maxY)),
      (CGPoint(x: minX + arm, y: maxY), CGPoint(x: minX, y: maxY), CGPoint(x: minX, y: maxY - arm))
    ]
    let cgPath = CGMutablePath()
    for (start, vertex, end) in corners {
      cgPath.move(to: start)
      if radius > 0 {
        cgPath.addArc(tangent1End: vertex, tangent2End: end, radius: radius)
        cgPath.addLine(to: end)
      } else {
        cgPath.addLine(to: vertex)
        cgPath.addLine(to: end)
      }
    }
    context.stroke(
      Path(cgPath),
      with: .foreground,
      style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: style == .rounded ? .round : .miter, miterLimit: 4)
    )
  }
  .frame(width: 14, height: 14)
}

@MainActor
private func annotationArrowStyleIcon(_ style: AnnotationArrowStyle) -> some View {
  Group {
    if style == .line {
      annotationToolbarIcon("arrow.up.right")
    } else {
      Canvas { context, size in
        let w = size.width, h = size.height
        let p0 = CGPoint(x: w * 0.12, y: h * 0.88)
        let tip = CGPoint(x: w * 0.90, y: h * 0.10)
        let neck = CGPoint(x: w * 0.58, y: h * 0.42)
        let n = CGPoint(x: 0.70710678, y: 0.70710678)
        let rTail: CGFloat = 0.45
        let rNeck: CGFloat = 1.35
        let rWing: CGFloat = 3.85
        var path = Path()
        path.move(to: CGPoint(x: p0.x - n.x * rTail, y: p0.y - n.y * rTail))
        path.addLine(to: CGPoint(x: neck.x - n.x * rNeck, y: neck.y - n.y * rNeck))
        path.addLine(to: CGPoint(x: neck.x - n.x * rWing, y: neck.y - n.y * rWing))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: neck.x + n.x * rWing, y: neck.y + n.y * rWing))
        path.addLine(to: CGPoint(x: neck.x + n.x * rNeck, y: neck.y + n.y * rNeck))
        path.addLine(to: CGPoint(x: p0.x + n.x * rTail, y: p0.y + n.y * rTail))
        path.closeSubpath()
        context.fill(path, with: .foreground)
      }
      .frame(width: 14, height: 14)
    }
  }
}

private struct AnnotationRainbowStripeSwatch: View {
  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(AnnotationColor.rainbowBands.enumerated()), id: \.offset) { _, band in
        Rectangle().fill(Color(nsColor: band.nsColor))
      }
    }
  }
}

private struct AnnotationNoneColorSwatch: View {
  var body: some View {
    ZStack {
      Circle().fill(Color.primary.opacity(0.04))
      Path { path in
        path.move(to: CGPoint(x: 3.5, y: 14.5))
        path.addLine(to: CGPoint(x: 14.5, y: 3.5))
      }
      .stroke(Color.primary.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
      Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.75)
    }
  }
}

private struct AnnotationCustomColorWheelSwatch: View {
  var activeColor: AnnotationColor?

  var body: some View {
    ZStack {
      AngularGradient(
        colors: [
          Color(red: 1.0, green: 0.24, blue: 0.24),
          Color(red: 1.0, green: 0.62, blue: 0.14),
          Color(red: 1.0, green: 0.88, blue: 0.18),
          Color(red: 0.22, green: 0.80, blue: 0.36),
          Color(red: 0.16, green: 0.72, blue: 0.96),
          Color(red: 0.28, green: 0.44, blue: 0.98),
          Color(red: 0.68, green: 0.32, blue: 0.96),
          Color(red: 1.0, green: 0.26, blue: 0.62),
          Color(red: 1.0, green: 0.24, blue: 0.24)
        ],
        center: .center
      )
      if let activeColor {
        Circle()
          .fill(Color(nsColor: activeColor.nsColor))
          .frame(width: 8, height: 8)
          .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
      } else {
        RadialGradient(
          colors: [.white.opacity(0.45), .clear],
          center: .center,
          startRadius: 0,
          endRadius: 8
        )
      }
      Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 0.75)
    }
  }
}

private struct AnnotationColorSwatchStyle: ButtonStyle {
  let isSelected: Bool
  @State private var isHovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    let scale: CGFloat = configuration.isPressed ? 0.92 : ((isHovered && !isSelected) ? 1.08 : 1.0)
    configuration.label
      .frame(width: 18, height: 18)
      .clipShape(Circle())
      .scaleEffect(reduceMotion ? 1.0 : scale)
      .frame(width: 26, height: 26)
      .overlay {
        if isSelected {
          Circle()
            .strokeBorder(FirrTheme.accent, lineWidth: 1.75)
            .frame(width: 24, height: 24)
        } else if isHovered {
          Circle()
            .strokeBorder(.primary.opacity(0.22), lineWidth: 1.25)
            .frame(width: 24, height: 24)
        }
      }
      .contentShape(Circle())
      .onHover { isHovered = $0 }
      .animation(reduceMotion ? nil : FirrAnimation.quickSnappy, value: isHovered)
      .animation(reduceMotion ? nil : FirrAnimation.quickSnappy, value: configuration.isPressed)
  }
}

@MainActor final class AnnotationColorPanelRelay: NSObject {
  static let shared = AnnotationColorPanelRelay()

  private weak var ownerSession: AnnotationSession?
  private var onChange: ((AnnotationColor) -> Void)?
  private var isUpdatingProgrammatically = false
  private var closeObserver: NSObjectProtocol?

  func present(initialColor: NSColor, session: AnnotationSession, onChange: @escaping (AnnotationColor) -> Void) {
    ownerSession = session
    self.onChange = onChange

    let panel = NSColorPanel.shared
    panel.showsAlpha = false
    panel.isContinuous = true
    isUpdatingProgrammatically = true
    panel.color = initialColor
    isUpdatingProgrammatically = false
    panel.setTarget(self)
    panel.setAction(#selector(colorDidChange(_:)))
    installCloseObserver(for: panel)
    panel.orderFront(nil)
  }

  func syncColor(_ color: NSColor, for session: AnnotationSession) {
    guard ownerSession === session, NSColorPanel.sharedColorPanelExists else { return }
    let panel = NSColorPanel.shared
    guard panel.isVisible else { return }
    isUpdatingProgrammatically = true
    panel.color = color
    isUpdatingProgrammatically = false
  }

  func detach(for session: AnnotationSession) {
    guard ownerSession === session else { return }
    clear()
  }

  private func clear() {
    ownerSession = nil
    onChange = nil
    if let closeObserver {
      NotificationCenter.default.removeObserver(closeObserver)
      self.closeObserver = nil
    }
    if NSColorPanel.sharedColorPanelExists {
      let panel = NSColorPanel.shared
      panel.setTarget(nil)
      panel.setAction(nil)
    }
  }

  private func installCloseObserver(for panel: NSColorPanel) {
    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification,
      object: panel,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.clear() }
    }
  }

  @objc private func colorDidChange(_ sender: NSColorPanel) {
    guard !isUpdatingProgrammatically else { return }
    guard ownerSession != nil, let onChange else {
      clear()
      return
    }
    let resolved = AnnotationColor(sender.color)
    onChange(AnnotationColor(red: resolved.red, green: resolved.green, blue: resolved.blue, alpha: 1))
  }
}

private struct AnnotationControlStyle: ButtonStyle {
  var isSelected = false
  var isBusy = false
  var minWidth: CGFloat = 32
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .symbolRenderingMode(.monochrome)
      .frame(minWidth: minWidth, minHeight: 32)
      .foregroundStyle(isEnabled || isBusy ? (isSelected || isBusy ? FirrTheme.accent : Color.primary.opacity(0.85)) : Color.secondary.opacity(0.45))
      .background(background(isPressed: configuration.isPressed), in: RoundedRectangle(cornerRadius: 8))
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
  }

  private func background(isPressed: Bool) -> Color {
    guard isEnabled || isBusy else { return .clear }
    if isSelected || isBusy { return FirrTheme.accent.opacity(isPressed ? 0.22 : (isHovered ? 0.18 : 0.12)) }
    return .primary.opacity(isPressed ? 0.12 : (isHovered ? 0.06 : 0))
  }
}

private struct AnnotationPinControlStyle: ButtonStyle {
  var isPinned = false
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .symbolRenderingMode(.monochrome)
      .frame(width: 32, height: 32)
      .foregroundStyle(foreground(isPressed: configuration.isPressed))
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
  }

  private func foreground(isPressed: Bool) -> Color {
    guard isEnabled else { return Color.secondary.opacity(0.4) }
    if isPinned {
      return Color.primary.opacity(isPressed ? 0.85 : 0.75)
    }
    return Color.secondary.opacity(isHovered || isPressed ? 0.65 : 0.45)
  }
}

/// Keeps zoom actions and their keyboard equivalents in the same popover scope.
struct AnnotationZoomPopover: View {
  @Bindable var session: AnnotationSession

  private var zoomDisplay: String {
    session.zoom == 0 ? NSLocalizedString("Fit", comment: "") : "\(Int(round(session.currentZoom * 100)))%"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(NSLocalizedString("Zoom", comment: "")).font(.headline)
        Spacer()
        Text(zoomDisplay)
          .font(.system(size: 15, weight: .semibold, design: .monospaced))
          .monospacedDigit()
      }

      HStack(spacing: 8) {
        Button { session.zoomOut() } label: {
          stepLabel("Zoom Out", symbol: "minus.magnifyingglass", shortcut: "⌘−")
        }
        .keyboardShortcut("-", modifiers: .command)
        Button { session.zoomIn() } label: {
          stepLabel("Zoom In", symbol: "plus.magnifyingglass", shortcut: "⌘+")
        }
        .keyboardShortcut("=", modifiers: .command)
      }
      .buttonStyle(AnnotationControlStyle())

      Slider(value: Binding(
        get: { min(AnnotationSession.zoomRange.upperBound, max(AnnotationSession.zoomRange.lowerBound, session.currentZoom)) },
        set: { session.setExplicitZoom($0) }
      ), in: AnnotationSession.zoomRange)
      .accessibilityLabel(Text("Zoom"))
      .accessibilityValue(Text("\(Int(round(session.currentZoom * 100)))%"))

      Divider()

      VStack(spacing: 2) {
        Button { session.zoomToFit() } label: {
          actionLabel(NSLocalizedString("Fit window", comment: ""), symbol: "arrow.up.left.and.arrow.down.right",
                      shortcut: "⌘0", selected: session.zoom == 0)
        }
        .keyboardShortcut("0", modifiers: .command)
        .buttonStyle(AnnotationControlStyle(isSelected: session.zoom == 0))

        Button { session.zoomToActual() } label: {
          actionLabel("100%", symbol: "1.circle", shortcut: "⌘1", selected: abs(session.zoom - 1) < 0.005)
        }
        .keyboardShortcut("1", modifiers: .command)
        .buttonStyle(AnnotationControlStyle(isSelected: abs(session.zoom - 1) < 0.005))
      }

      Divider()

      Text(NSLocalizedString("Presets", comment: ""))
        .font(.caption)
        .foregroundStyle(.secondary)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
        ForEach([0.25, 0.5, 0.75, 1.0, 1.5, 2.0], id: \.self) { factor in
          Button("\(Int(factor * 100))%") { session.setExplicitZoom(CGFloat(factor)) }
            .font(.system(size: 12).monospacedDigit())
            .frame(maxWidth: .infinity)
            .buttonStyle(AnnotationControlStyle(isSelected: abs(session.zoom - factor) < 0.005))
        }
      }
    }
    .frame(width: 280)
    .padding(16)
  }

  private func shortcutLabel(_ shortcut: String) -> some View {
    Text(shortcut)
      .font(.system(size: 11, weight: .medium, design: .monospaced))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 5).padding(.vertical, 3)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 4))
      .accessibilityHidden(true)
  }

  private func stepLabel(_ title: String, symbol: String, shortcut: String) -> some View {
    HStack(spacing: 6) {
      Image(systemName: symbol)
      Text(NSLocalizedString(title, comment: "")).font(.system(size: 11, weight: .medium))
      Spacer(minLength: 0)
      shortcutLabel(shortcut)
    }
    .padding(.horizontal, 7)
    .frame(maxWidth: .infinity, minHeight: 32)
    .accessibilityElement(children: .combine)
  }

  private func actionLabel(_ title: String, symbol: String, shortcut: String, selected: Bool) -> some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).frame(width: 18)
      Text(title)
      Spacer()
      if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)) }
      shortcutLabel(shortcut)
    }
    .padding(.horizontal, 8)
    .frame(maxWidth: .infinity, minHeight: 32)
  }
}

struct AnnotationEditorView: View {
  @Bindable var session: AnnotationSession
  let renderer: AnnotationRenderer
  let copy: () -> Void
  let save: () -> Void
  let saveToPhotos: () -> Void
  let copyText: () -> Void
  let close: () -> Void
  let addScreenshot: () -> Void
  @Preference(.ocrModuleEnabled) private var ocrEnabled
  @Preference(.annotationAlwaysOnTop) private var annotationAlwaysOnTop
  @Preference(Preferences.Keys.annotationToolbarConfiguration) private var toolbarConfiguration
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var showsFrame = false
  @State private var showsZoom = false
  @State private var showsMore = false
  @State private var moreMenuPath: AnnotationToolMenuPath = .root
  @State private var showsToolbarEditor = false
  @State private var toolbarEditorEntries: [AnnotationToolbarEntry] = []
  @State private var toolbarEditorPresentationID = UUID()
  @State private var moreDismissTask: Task<Void, Never>?
  @State private var isHoveringMoreButton = false
  @State private var isHoveringMorePopover = false
  @State private var isMorePinnedByClick = false
  @State private var toast = ""
  @State private var fullStatusWidth: CGFloat?
  @State private var inlinePropertyMeasurement: AnnotationInlinePropertyMeasurement?
  @State private var showsInlineColors = false
  @State private var showsInlineFillColors = false
  private let colors: [(String, AnnotationColor)] = [
    ("Red", .red), ("Orange", .init(red: 1, green: 0.55, blue: 0)),
    ("Yellow", .init(red: 1, green: 0.85, blue: 0)), ("Green", .init(red: 0.15, green: 0.7, blue: 0.25)),
    ("Blue", .init(red: 0.05, green: 0.4, blue: 0.95)), ("Black", .init(red: 0, green: 0, blue: 0)),
    ("White", .init(red: 1, green: 1, blue: 1))
  ]

  init(session: AnnotationSession, renderer: AnnotationRenderer, copy: @escaping () -> Void,
       save: @escaping () -> Void, saveToPhotos: @escaping () -> Void = {}, copyText: @escaping () -> Void, close: @escaping () -> Void,
       addScreenshot: @escaping () -> Void = {}) {
    self.session = session; self.renderer = renderer
    self.copy = copy; self.save = save; self.saveToPhotos = saveToPhotos; self.copyText = copyText; self.close = close
    self.addScreenshot = addScreenshot
  }

  var body: some View {
    VStack(spacing: 0) {
      if session.selectionRegion != nil && session.privacyReview == nil {
        selectionToolbar
          .transition(.opacity)
          .zIndex(1)
      } else {
        mainToolbar
          .transition(.opacity)
          .zIndex(1)
      }

      Color.primary.opacity(0.08).frame(height: 1)
        .zIndex(1)

      AnnotationCanvasView(session: session, renderer: renderer)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .zIndex(0)

      if session.isSensitivePreview {
        sensitiveReviewControls
      } else if session.sensitiveState == .completed && canUndoSensitiveBatch {
        HStack {
          Text(NSLocalizedString(PrivacyRedactionKind.sensitiveText.title, comment: "")).font(.caption)
          Spacer()
          Button("Undo") { session.undoManager.undo() }
            .disabled(session.undoManager.undoActionName != NSLocalizedString(PrivacyRedactionKind.sensitiveText.title, comment: ""))
          Button("Redo") { session.undoManager.redo() }
            .disabled(session.undoManager.redoActionName != NSLocalizedString(PrivacyRedactionKind.sensitiveText.title, comment: ""))
        }
        .padding(8).background(.bar)
      }
    }
    .firrTheme()
    .onChange(of: session.tool) { _, tool in
      if tool != .select, session.privacyReview?.kind != .sensitiveText, session.sensitiveState != .scanning {
        session.cancelPrivacyRedaction()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
      session.setSensitiveWindowActive(false)
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      session.setSensitiveWindowActive(NSApp.keyWindow?.windowController is AnnotationWindowController &&
        (NSApp.keyWindow?.windowController as? AnnotationWindowController)?.session === session)
    }
    .animation(FirrAnimation.quickSnappy, value: session.selectionRegion != nil)
    .background(AnnotationMessageView(message: toast))
    .onAppear {
      session.dismissStylePanel = {
        let panels = [$showsMore, $showsFrame, $showsZoom, $showsInlineColors, $showsInlineFillColors]
        guard panels.contains(where: { $0.wrappedValue }) else { return false }
        panels.forEach { $0.wrappedValue = false }
        return true
      }
    }
    .onDisappear { session.dismissStylePanel = nil; moreDismissTask?.cancel() }
    .sheet(isPresented: $showsToolbarEditor) {
      AnnotationToolbarCustomizationView(configuration: $toolbarConfiguration, visibleEntries: toolbarEditorEntries)
        .id(toolbarEditorPresentationID)
    }
    .task(id: [session.message, session.messageNotificationID.uuidString, session.privacyNotificationID.uuidString]) {
      toast = session.message == NSLocalizedString("Text saved and copied.", comment: "") ? "" : session.message
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      toast = ""
    }

  }

  private func stylePanelBinding(_ value: Binding<Bool>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue }, set: { presented in
      // AppKit may dismiss a transient popover before forwarding this same Escape
      // to its owner window. Consume that event once instead of closing the canvas.
      if !presented, value.wrappedValue, let event = NSApp.currentEvent,
         event.type == .keyDown, event.keyCode == 53 {
        session.dismissedStylePanelEscapeTimestamp = event.timestamp
      }
      if !presented {
        isMorePinnedByClick = false
        isHoveringMoreButton = false
        isHoveringMorePopover = false
        moreDismissTask?.cancel()
      }
      value.wrappedValue = presented
    })
  }

  // MARK: - Main Toolbar

  var inlinePropertyProfile: AnnotationInlinePropertyProfile {
    .resolve(tool: session.tool, selectedMarks: session.selectedMarks)
  }

  private func inlinePropertiesWidth(for profile: AnnotationInlinePropertyProfile) -> CGFloat? {
    guard !profile.controls.isEmpty else { return nil }
    if let measurement = inlinePropertyMeasurement, measurement.profile == profile {
      return measurement.width
    }
    return profile.estimatedWidth
  }

  func inlineToolProperties(isVisible: Bool) -> some View {
    let profile = inlinePropertyProfile
    return HStack(alignment: .center, spacing: 8) {
      ForEach(profile.controls) { control in
        inlinePropertyControl(control, profile: profile)
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .frame(height: 32, alignment: .center)
    .onGeometryChange(for: CGFloat.self) { ceil($0.size.width) } action: { width in
      inlinePropertyMeasurement = .init(profile: profile, width: width)
    }
    .id(profile)
    .opacity(isVisible ? 1 : 0)
    .allowsHitTesting(isVisible)
    .disabled(!isVisible)
    .accessibilityHidden(!isVisible)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("annotation.inlineProperties")
    .onChange(of: isVisible) { _, visible in
      if !visible {
        showsInlineColors = false
        showsInlineFillColors = false
        session.endImageEffectAdjustment()
        session.endSpotlightMagnificationAdjustment()
      }
    }
    .onChange(of: profile) { _, _ in
      showsInlineColors = false
      showsInlineFillColors = false
    }
  }

  @ViewBuilder
  private func inlinePropertyControl(_ control: AnnotationInlinePropertyProfile.Control,
                                     profile: AnnotationInlinePropertyProfile) -> some View {
    let tool = profile.scopeTool
    let selected = tool == .select ? session.selectedMarks.first : session.selectedMarks.first(where: { $0.tool == tool })
    switch control {
    case .color, .fillColor:
      let isFill = control == .fillColor
      let target = profile.targetTool
      let (currentColor, isMixed) = displayedToolColor(for: tool, isFill: isFill)
      let isNoBorder = !isFill && target.isShape && !(tool == .select && session.hasMixedWidths) && session.strokeWidth(for: target) == 0
      let isRainbow = !isMixed && currentColor?.isRainbow == true
      let label = NSLocalizedString(isFill ? "Fill color" : "Annotation color", comment: "")
      let value = isMixed ? NSLocalizedString("Multiple", comment: "")
        : isNoBorder ? NSLocalizedString("No border", comment: "")
        : isRainbow ? NSLocalizedString("Rainbow", comment: "")
        : currentColor?.hexString ?? NSLocalizedString("No fill", comment: "")
      let presented = isFill ? $showsInlineFillColors : $showsInlineColors
      Button { presented.wrappedValue.toggle() } label: {
        RoundedRectangle(cornerRadius: 6)
          .fill(isMixed ? Color.secondary.opacity(0.25) : ((isRainbow || isNoBorder) ? .clear : currentColor.map { Color(nsColor: $0.nsColor) } ?? .clear))
          .background {
            if isRainbow {
              AnnotationRainbowStripeSwatch().clipShape(RoundedRectangle(cornerRadius: 6))
            }
          }
          .overlay {
            RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.2), lineWidth: 0.5)
            if isMixed { Text("—").foregroundStyle(.primary) }
            else if isNoBorder {
              Image(systemName: "line.diagonal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            } else if isFill {
              Image(systemName: currentColor == nil ? "line.diagonal" : "paintbrush.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isRainbow ? .white : currentColor.map { Color(nsColor: $0.bubbleForegroundColor) } ?? .secondary)
                .shadow(color: .black.opacity(isRainbow ? 0.45 : 0), radius: 1, y: 0.5)
            }
          }
          .frame(width: 24, height: 24).frame(width: 32, height: 32)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(label))
      .accessibilityValue(Text(value))
      .accessibilityIdentifier("annotation.inline.\(control.rawValue)")
      .annotationHelp(label)
      .popover(isPresented: stylePanelBinding(presented)) {
        toolColorPopover(for: tool, isFill: isFill) {
          presented.wrappedValue = false
        }
      }
    case .imageCornerStyle:
      let activeStyle = session.imageCornerStyle
      Button {
        session.toggleImageCornerStyle()
      } label: {
        annotationImageCornerStyleIcon(activeStyle).frame(width: 32, height: 32)
      }
      .buttonStyle(AnnotationControlStyle())
      .accessibilityLabel(Text(NSLocalizedString("Image corners", comment: "")))
      .accessibilityValue(Text(NSLocalizedString(activeStyle.title, comment: "")))
      .annotationHelp(NSLocalizedString(activeStyle.title, comment: ""))
      .accessibilityIdentifier("annotation.inline.imageCornerStyle")
    case .shape:
      HStack(spacing: 0) {
        ForEach([AnnotationTool.rectangle, .circle]) { shape in
          Button {
            session.commitPendingText?(); session.tool = shape
          } label: { annotationToolbarIcon(shape.symbol).frame(width: 32, height: 32) }
          .buttonStyle(AnnotationControlStyle(isSelected: session.shapeTool == shape))
          .accessibilityAddTraits(session.shapeTool == shape ? .isSelected : [])
          .accessibilityLabel(Text(NSLocalizedString(shape.title, comment: "")))
          .annotationHelp(shape.tooltip)
          .accessibilityIdentifier("annotation.inline.shape.\(shape.rawValue)")
        }
      }
    case .spotlightShape:
      HStack(spacing: 0) {
        ForEach(AnnotationSpotlightShape.allCases) { shape in
          Button {
            session.spotlightShape = shape
            if let selected { session.setSpotlightShape(shape, for: selected.id) }
            else { prepareToolPropertyEdit(for: tool) }
          } label: { annotationToolbarIcon(shape.tool.symbol).frame(width: 32, height: 32) }
          .buttonStyle(AnnotationControlStyle(isSelected: (selected?.spotlightShape ?? session.spotlightShape) == shape))
          .accessibilityAddTraits((selected?.spotlightShape ?? session.spotlightShape) == shape ? .isSelected : [])
          .accessibilityLabel(Text(NSLocalizedString(shape.tool.title, comment: "")))
          .annotationHelp(NSLocalizedString(shape.tool.title, comment: ""))
          .accessibilityIdentifier("annotation.inline.spotlightShape.\(shape.rawValue)")
        }
      }
    case .arrowStyle:
      let activeStyle = selected?.tool == .arrow ? selected!.resolvedArrowStyle : session.arrowStyle
      HStack(spacing: 0) {
        ForEach(AnnotationArrowStyle.allCases) { style in
          Button {
            prepareToolPropertyEdit(for: tool)
            session.setArrowStyle(style)
          } label: { annotationArrowStyleIcon(style).frame(width: 32, height: 32) }
          .buttonStyle(AnnotationControlStyle(isSelected: activeStyle == style))
          .accessibilityAddTraits(activeStyle == style ? .isSelected : [])
          .accessibilityLabel(Text(NSLocalizedString(style.title, comment: "")))
          .annotationHelp(NSLocalizedString(style.title, comment: ""))
          .accessibilityIdentifier("annotation.inline.arrowStyle.\(style.rawValue)")
        }
      }
    case .magnifier:
      if let selected {
        let enabled = selected.resolvedMagnification != nil
        Button { session.setMagnification(enabled ? nil : 2, for: selected.id) } label: {
          annotationToolbarIcon("plus.magnifyingglass").frame(width: 32, height: 32)
        }
        .buttonStyle(AnnotationControlStyle(isSelected: enabled))
        .accessibilityAddTraits(enabled ? .isSelected : [])
        .accessibilityLabel(Text("Magnifier"))
        .accessibilityValue(Text(enabled ? "On" : "Off"))
        .accessibilityIdentifier("annotation.inline.magnifier")
        .annotationHelp(NSLocalizedString("Magnifier", comment: ""))
      }
    case .magnification:
      if let selected, let scale = selected.resolvedMagnification {
        inlineSlider(.init(get: { scale }, set: { session.setMagnification($0, for: selected.id) }),
          range: 1.5...4, step: 0.1, label: "Magnification", value: String(format: "%.1f×", Double(scale)),
          control: control, symbol: "plus.magnifyingglass")
      }
    case .spotlightMagnifier:
      let id = session.editableSpotlight(for: tool)?.id
      let enabled = session.spotlightMagnification(for: id) > 0
      Button {
        prepareToolPropertyEdit(for: tool)
        session.setSpotlightMagnification(enabled ? 0 : 50, for: id)
      } label: {
        annotationToolbarIcon("plus.magnifyingglass").frame(width: 32, height: 32)
      }
      .buttonStyle(AnnotationControlStyle(isSelected: enabled))
      .accessibilityAddTraits(enabled ? .isSelected : [])
      .accessibilityLabel(Text("Magnifier"))
      .accessibilityValue(Text(enabled ? "On" : "Off"))
      .accessibilityIdentifier("annotation.inline.spotlightMagnifier")
      .annotationHelp(NSLocalizedString("Magnifier", comment: ""))
      .disabled(tool == .select && id == nil)
    case .spotlightMagnification:
      let id = session.editableSpotlight(for: tool)?.id
      let percent = session.spotlightMagnification(for: id)
      inlineSlider(spotlightMagnificationBinding(for: id, scope: tool), range: 0...100, label: "Magnification",
        value: Double(percent).formatted(.percent.scale(1)), control: control,
        editing: { spotlightMagnificationEditing($0, for: id, scope: tool) })
        .disabled(tool == .select && id == nil)
    case .width, .stepSize:
      let target = profile.targetTool
      let strokeWidth = session.strokeWidth(for: target)
      let size = control == .stepSize ? max(7, strokeWidth * 3) * 2 : strokeWidth
      let baseRange = session.strokeWidthRange(for: target)
      let lowerBound: CGFloat = control == .width && target.isShape ? 0 : 1
      let sliderRange = min(lowerBound, strokeWidth)...max(baseRange.upperBound, strokeWidth)
      let description = (tool == .select && session.hasMixedWidths)
        ? NSLocalizedString("Multiple", comment: "")
        : (control == .width && target.isShape && size == 0 ? NSLocalizedString("No border", comment: "") : "\(Int(size)) px")
      inlineSlider(.init(get: { session.strokeWidth(for: target) }, set: { prepareToolPropertyEdit(for: tool); session.setStrokeWidth($0, for: target) }),
        range: sliderRange, label: "Stroke width",
        value: description, control: control)
    case .fontSize:
      let baseRange = session.fontSizeRange
      let sliderRange = min(baseRange.lowerBound, session.fontSize)...max(baseRange.upperBound, session.fontSize)
      inlineSlider(.init(get: { session.fontSize }, set: { prepareToolPropertyEdit(for: tool); session.setFontSize($0) }),
        range: sliderRange, label: "Font size",
        value: session.hasMixedFontSizes ? NSLocalizedString("Multiple", comment: "") : "\(Int(session.fontSize)) pt",
        control: control, symbol: "textformat.size")
    case .effectIntensity:
      inlineSlider(.init(get: { displayedEffectIntensity(for: profile.targetTool, scopeTool: tool) }, set: {
        prepareToolPropertyEdit(for: tool); session.setImageEffectIntensity($0)
      }), range: 2...40, label: "Intensity",
        value: "\(Int(displayedEffectIntensity(for: profile.targetTool, scopeTool: tool))) px", control: control,
        symbol: profile.targetTool.symbol, editing: { editing in
          if editing { prepareToolPropertyEdit(for: tool); session.beginImageEffectAdjustment() }
          else { session.endImageEffectAdjustment() }
        })
    }
  }

  private func inlineSlider(_ value: Binding<CGFloat>, range: ClosedRange<CGFloat>, step: CGFloat = 1,
                            label: String, value description: String, control: AnnotationInlinePropertyProfile.Control,
                            symbol: String? = nil, editing: @escaping (Bool) -> Void = { _ in }) -> some View {
    HStack(spacing: 4) {
      if let symbol {
        annotationToolbarIcon(symbol, size: 12, weight: .regular).foregroundStyle(.secondary)
          .frame(width: 16).accessibilityHidden(true)
      }
      AnnotationWedgeSlider(value: value, range: range, step: step, label: NSLocalizedString(label, comment: ""),
        valueDescription: description, identifier: "annotation.inline.\(control.rawValue)", onEditingChanged: editing)
        .frame(width: 104, height: 32)
    }
  }

  private func spotlightMagnificationBinding(for id: UUID?, scope: AnnotationTool) -> Binding<CGFloat> {
    Binding(get: { CGFloat(session.spotlightMagnification(for: id)) }, set: { value in
      prepareToolPropertyEdit(for: scope)
      session.setSpotlightMagnification(Int(value.rounded()), for: id)
    })
  }

  private func spotlightMagnificationEditing(_ editing: Bool, for id: UUID?, scope: AnnotationTool) {
    if editing {
      prepareToolPropertyEdit(for: scope)
      session.beginSpotlightMagnificationAdjustment(for: id)
    } else {
      session.endSpotlightMagnificationAdjustment()
    }
  }

  private var canUndoSensitiveBatch: Bool {
    let name = NSLocalizedString(PrivacyRedactionKind.sensitiveText.title, comment: "")
    let _ = session.revision
    return session.undoManager.undoActionName == name || session.undoManager.redoActionName == name
  }

  private var sensitiveReviewControls: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 10) {
        Text(String(format: NSLocalizedString("%d sensitive regions selected", comment: ""), session.sensitiveSelectedCount))
          .font(.caption)
        if let seconds = session.sensitiveSecondsRemaining {
          Text(String(format: NSLocalizedString("Redacting in %d s", comment: ""), seconds)).monospacedDigit().font(.caption)
        } else {
          Text(session.sensitiveSelectedCount == 0 ? "No regions selected" : "Countdown paused").font(.caption)
        }
        Spacer(minLength: 0)
        if session.tool != .select {
          Button("Resume sensitive review") { session.tool = .select }
        }
        Button("Redact now") { session.applyPrivacyRedaction() }
          .disabled(session.sensitiveSelectedCount == 0 || session.tool != .select)
        Button("Cancel") { session.cancelPrivacyRedaction() }
      }
      Text("Click orange regions to exclude or restore them. Activity restarts the five-second countdown.")
        .font(.caption).foregroundStyle(.secondary)
      if let count = session.privacyReview?.unlocatedCount, count > 0 {
        Text(String(format: NSLocalizedString("%d text fragments could not be located safely. Redact them manually.", comment: ""), count))
          .font(.caption).foregroundStyle(.orange)
      }
    }
    .padding(8).background(.bar)
  }

  @ViewBuilder
  private var mainToolbar: some View {
    GeometryReader { proxy in
      let profile = inlinePropertyProfile
      let layout = AnnotationToolbarLayout.resolve(width: proxy.size.width,
        fullStatusWidth: fullStatusWidth, activeTool: session.tool, isRecognizing: isRecognitionBusy, isOCRRecognizing: session.isRecognizing,
        configuration: toolbarConfiguration,
        inlinePropertiesWidth: inlinePropertiesWidth(for: profile))
      toolbarLayout(layout)
      .frame(width: proxy.size.width, height: 48, alignment: .leading)
    }
    .frame(height: 48)
    .focusEffectDisabled()
    .background(.bar)
    .background(alignment: .trailing) {
      // Measure labels only: no duplicate buttons, shortcuts, or popover anchors.
      fullStatusMeasurement
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { ceil($0.size.width) } action: { fullStatusWidth = $0 }
        .hidden()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
  }

  @ViewBuilder
  private func toolbarLayout(_ layout: AnnotationToolbarLayout) -> some View {
    HStack(alignment: .center, spacing: AnnotationToolbarLayout.spacing) {
      ForEach(layout.entries) { entry in
        if let item = entry.item {
          switch item {
          case .action(let action): actionButton(for: action)
          case .tool(let tool): toolButton(for: tool)
          case .shape: toolButton(for: session.shapeTool)
          case .privacy(let kind): privacyButton(for: kind)
          }
        } else { toolbarSeparator }
      }

      moreToolsMenu(overflowItems: layout.overflowItems, displayedEntries: layout.entries,
                    showsInlineProperties: layout.showsInlineProperties)
        .fixedSize()

      Spacer(minLength: AnnotationToolbarLayout.spacing)
        .overlay(alignment: .trailing) {
          inlineToolProperties(isVisible: layout.showsInlineProperties)
        }

      recognitionActivity

      if layout.hasStatusSeparator { toolbarSeparator }

      rightStatusView(ultraCompact: layout.usesCompactStatus)
        .fixedSize()
    }
    .frame(height: 32, alignment: .center)
    .padding(.horizontal, AnnotationToolbarLayout.horizontalPadding)
  }

  private var toolbarSeparator: some View {
    Divider().frame(width: 1, height: 18).padding(.horizontal, AnnotationToolbarLayout.spacing)
  }

  @ViewBuilder
  private func actionButton(for action: AnnotationToolbarAction) -> some View {
    switch action {
    case .save:
      Button(action: save) {
        annotationToolbarIcon(action.symbol).frame(width: 32, height: 32)
      }
      .buttonStyle(AnnotationControlStyle())
      .focusEffectDisabled()
      .keyboardShortcut("s", modifiers: .command)
      .annotationHelp("\(NSLocalizedString("Save", comment: ""))(⌘S)")
      .accessibilityLabel(Text(NSLocalizedString("Save", comment: "")))

    case .saveToPhotos:
      Button(action: saveToPhotos) {
        annotationToolbarIcon(action.symbol).frame(width: 32, height: 32)
      }
      .buttonStyle(AnnotationControlStyle())
      .focusEffectDisabled()
      .disabled(session.isSavingToPhotos)
      .annotationHelp(NSLocalizedString("Save to Photos", comment: ""))
      .accessibilityLabel(Text(NSLocalizedString("Save to Photos", comment: "")))
      .accessibilityIdentifier("annotation.saveToPhotos")

    case .copy:
      Button(action: copy) {
        annotationToolbarIcon(action.symbol).frame(width: 32, height: 32)
      }
      .buttonStyle(AnnotationControlStyle())
      .focusEffectDisabled()
      .keyboardShortcut("c", modifiers: [.command, .shift])
      .annotationHelp("\(NSLocalizedString("Copy", comment: ""))(⌘C)")
      .accessibilityLabel(Text(NSLocalizedString("Copy", comment: "")))
    }
  }

  private func performToolbarAction(_ action: AnnotationToolbarAction) {
    switch action {
    case .save: save()
    case .saveToPhotos: saveToPhotos()
    case .copy: copy()
    }
  }

  func hasConfigurableProperties(_ tool: AnnotationTool) -> Bool {
    switch tool {
    case .select, .arrow, .text, .rectangle, .circle, .spotlight, .step, .line, .freeDraw, .highlighter, .blur, .pixelate:
      return true
    default:
      return false
    }
  }

  private func prepareToolPropertyEdit(for tool: AnnotationTool) {
    if tool != .select && session.tool != tool { session.activateTool(tool) }
  }

  private func displayedEffectIntensity(for target: AnnotationTool, scopeTool: AnnotationTool) -> CGFloat {
    scopeTool == .select || session.tool == target ? session.imageEffectIntensity : session.preferredEffectIntensity(target)
  }

  private func displayedToolColor(for tool: AnnotationTool, isFill: Bool) -> (AnnotationColor?, Bool) {
    if isFill {
      let marks = session.selectedShapeFillTargets(for: tool)
      guard let first = marks.first else { return (session.preferredShapeFill(for: tool), false) }
      return (first.fillColor, marks.contains { $0.fillColor != first.fillColor })
    }
    let target = (tool == .select ? session.selectedMarks.first?.tool : nil) ?? tool
    return (session.color(for: target), tool == .select && session.hasMixedColors)
  }

  private func toolColorSwatches(for tool: AnnotationTool, isFill: Bool, compactRows: Bool,
                                 onOpenCustomColor: (() -> Void)? = nil) -> some View {
    let target = (tool == .select ? session.selectedMarks.first?.tool : nil) ?? tool
    let (currentColor, isMixed) = displayedToolColor(for: tool, isFill: isFill)
    let isNoBorder = !isFill && target.isShape && !(tool == .select && session.hasMixedWidths) && session.strokeWidth(for: target) == 0
    let isNoFill = isFill && !isMixed && currentColor == nil
    let isRainbowSelected = isFill && !isMixed && currentColor?.isRainbow == true
    let activeCustomColor: AnnotationColor? = {
      guard !isMixed, !isNoBorder, let currentColor, currentColor.isRainbow != true else { return nil }
      return colors.contains(where: { $0.1 == currentColor }) ? nil : currentColor
    }()

    func apply(_ color: AnnotationColor) {
      prepareToolPropertyEdit(for: tool)
      if isFill { session.setShapeFill(color, for: tool) }
      else {
        if target.isShape && session.strokeWidth(for: target) == 0 {
          session.setStrokeWidth(session.defaultStrokeWidth(for: target), for: target)
        }
        session.setColor(color, for: target)
      }
      if color.isRainbow != true {
        AnnotationColorPanelRelay.shared.syncColor(color.nsColor, for: session)
      }
    }

    let noneButton = Group {
      if isFill {
        Button {
          prepareToolPropertyEdit(for: tool)
          session.setShapeFill(nil, for: tool)
        } label: {
          AnnotationNoneColorSwatch()
        }
        .buttonStyle(AnnotationColorSwatchStyle(isSelected: isNoFill))
        .focusEffectDisabled()
        .annotationHelp(NSLocalizedString("No fill", comment: ""))
        .accessibilityLabel(Text(LocalizedStringKey("No fill")))
        .accessibilityIdentifier("annotation.fillColor.none")
        .accessibilityAddTraits(isNoFill ? .isSelected : [])
      } else if target.isShape {
        Button {
          prepareToolPropertyEdit(for: tool)
          session.setStrokeWidth(0, for: target)
        } label: {
          AnnotationNoneColorSwatch()
        }
        .buttonStyle(AnnotationColorSwatchStyle(isSelected: isNoBorder))
        .focusEffectDisabled()
        .annotationHelp(NSLocalizedString("No border", comment: ""))
        .accessibilityLabel(Text(LocalizedStringKey("No border")))
        .accessibilityIdentifier("annotation.color.noBorder")
        .accessibilityAddTraits(isNoBorder ? .isSelected : [])
      }
    }

    let presetButtons = ForEach(Array(colors.enumerated()), id: \.offset) { _, entry in
      let selected = !isMixed && !isNoBorder && currentColor == entry.1
      Button {
        apply(entry.1)
      } label: {
        Circle()
          .fill(Color(nsColor: entry.1.nsColor))
          .overlay(Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 0.75))
      }
      .buttonStyle(AnnotationColorSwatchStyle(isSelected: selected))
      .focusEffectDisabled()
      .accessibilityLabel(Text(LocalizedStringKey(entry.0)))
      .accessibilityAddTraits(selected ? .isSelected : [])
    }

    let rainbowButton = Group {
      if isFill {
        Button {
          apply(.rainbow)
        } label: {
          AnnotationRainbowStripeSwatch()
            .overlay(Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 0.75))
        }
        .buttonStyle(AnnotationColorSwatchStyle(isSelected: isRainbowSelected))
        .focusEffectDisabled()
        .annotationHelp(NSLocalizedString("Rainbow", comment: ""))
        .accessibilityLabel(Text(LocalizedStringKey("Rainbow")))
        .accessibilityIdentifier("annotation.fillColor.rainbow")
        .accessibilityAddTraits(isRainbowSelected ? .isSelected : [])
      }
    }

    let customColorButton = Button {
      let initialNSColor = ((currentColor?.isRainbow == true ? nil : currentColor) ?? session.color(for: target)).nsColor
      let scopeTool = tool
      let targetTool = target
      let fill = isFill
      onOpenCustomColor?()
      AnnotationColorPanelRelay.shared.present(initialColor: initialNSColor, session: session) { [weak session] picked in
        guard let session else { return }
        if scopeTool != .select && session.tool != scopeTool { session.activateTool(scopeTool) }
        if fill {
          session.setShapeFill(picked, for: scopeTool)
        } else {
          if targetTool.isShape && session.strokeWidth(for: targetTool) == 0 {
            session.setStrokeWidth(session.defaultStrokeWidth(for: targetTool), for: targetTool)
          }
          session.setColor(picked, for: targetTool)
        }
      }
    } label: {
      AnnotationCustomColorWheelSwatch(activeColor: activeCustomColor)
    }
    .buttonStyle(AnnotationColorSwatchStyle(isSelected: activeCustomColor != nil))
    .focusEffectDisabled()
    .annotationHelp(NSLocalizedString("Custom color…", comment: ""))
    .accessibilityLabel(Text(LocalizedStringKey("Custom color…")))
    .accessibilityIdentifier(isFill ? "annotation.fillColor.custom" : "annotation.color.custom")
    .accessibilityAddTraits(activeCustomColor != nil ? .isSelected : [])

    return Group {
      if compactRows && isFill {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 10), count: 5), alignment: .leading, spacing: 8) {
          noneButton
          presetButtons
          rainbowButton
          customColorButton
        }
      } else {
        HStack(alignment: .center, spacing: compactRows && target.isShape ? 2 : 4) {
          noneButton
          presetButtons
          rainbowButton
          Color.primary.opacity(0.12)
            .frame(width: 1, height: 14)
            .padding(.horizontal, compactRows && target.isShape ? 1 : 2)
            .accessibilityHidden(true)
          customColorButton
        }
      }
    }
  }

  func toolColorPopover(for tool: AnnotationTool, isFill: Bool = false, onOpenCustomColor: (() -> Void)? = nil) -> some View {
    toolColorSwatches(for: tool, isFill: isFill, compactRows: false, onOpenCustomColor: onOpenCustomColor)
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(isFill ? "annotation.popover.fillColor" : "annotation.popover.color")
      .firrTheme()
  }

  private func toolColorSection(for tool: AnnotationTool, isFill: Bool = false) -> some View {
    let (_, isMixed) = displayedToolColor(for: tool, isFill: isFill)
    let label = NSLocalizedString(isFill ? "Fill color" : "Annotation color", comment: "")
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(label).font(.subheadline).foregroundStyle(.secondary)
        if isMixed {
          Spacer()
          Text(NSLocalizedString("Multiple", comment: "")).font(.caption2).foregroundStyle(.secondary)
        }
      }
      toolColorSwatches(for: tool, isFill: isFill, compactRows: true)
    }
  }

  @ViewBuilder
  private func toolTextSection(for tool: AnnotationTool) -> some View {
    let baseRange = session.fontSizeRange
    let sliderRange = min(baseRange.lowerBound, session.fontSize)...max(baseRange.upperBound, session.fontSize)
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(NSLocalizedString("Font size", comment: "")).font(.subheadline).foregroundStyle(.secondary)
        Spacer()
        Text(session.hasMixedFontSizes ? NSLocalizedString("Multiple", comment: "") : "\(Int(session.fontSize)) pt")
          .font(.system(size: 11, weight: .semibold, design: .monospaced))
          .foregroundStyle(.secondary)
      }
      HStack(spacing: 4) {
        ForEach(session.scaleMetrics.fontSizePresets, id: \.self) { size in
          Button {
            prepareToolPropertyEdit(for: tool); session.setFontSize(CGFloat(size))
          } label: {
            Text("\(size)")
              .monospacedDigit()
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(AnnotationControlStyle(isSelected: !session.hasMixedFontSizes && session.fontSize == CGFloat(size)))
        }
      }
      Slider(value: Binding(get: { session.fontSize }, set: { prepareToolPropertyEdit(for: tool); session.setFontSize($0) }), in: sliderRange, step: 1)
        .frame(maxWidth: .infinity)
      Text(NSLocalizedString("⌘Return: new line · Return / Esc: submit", comment: "")).font(.caption2).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder
  private func toolStepSection(for tool: AnnotationTool) -> some View {
    let target = (tool == .select ? session.selectedMarks.first?.tool : nil) ?? tool
    let currentWidth = session.strokeWidth(for: target)
    let isMixed = tool == .select && session.hasMixedWidths
    let baseRange = session.strokeWidthRange(for: target)
    let sliderRange = min(baseRange.lowerBound, currentWidth)...max(baseRange.upperBound, currentWidth)
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(NSLocalizedString("Stroke width", comment: "")).font(.subheadline).foregroundStyle(.secondary)
        Spacer()
        let radius = max(7, currentWidth * 3)
        Text(isMixed ? NSLocalizedString("Multiple", comment: "") : "\(Int(radius * 2)) px")
          .font(.system(size: 11, weight: .semibold, design: .monospaced))
          .foregroundStyle(.secondary)
      }
      HStack(spacing: 8) {
        ForEach(session.scaleMetrics.stepWidthPresets, id: \.pixelWidth) { item in
          let diameter = Int(max(7, CGFloat(item.pixelWidth) * 3) * 2)
          Button {
            prepareToolPropertyEdit(for: tool); session.setStrokeWidth(CGFloat(item.pixelWidth), for: target)
          } label: {
            VStack(spacing: 2) {
              Circle()
                .fill(.primary)
                .frame(width: item.previewDiameter, height: item.previewDiameter)
                .frame(width: 22, height: 22)
              Text("\(diameter)")
                .font(.system(size: 9))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
          }
          .buttonStyle(AnnotationControlStyle(isSelected: !isMixed && currentWidth == CGFloat(item.pixelWidth)))
        }
      }
      Slider(value: Binding(get: { session.strokeWidth(for: target) }, set: { prepareToolPropertyEdit(for: tool); session.setStrokeWidth($0, for: target) }), in: sliderRange, step: 1)
        .frame(maxWidth: .infinity)
    }
  }

  @ViewBuilder
  private func toolStrokeWidthSection(for tool: AnnotationTool) -> some View {
    let target = (tool == .select ? session.selectedMarks.first?.tool : nil) ?? tool
    let currentWidth = session.strokeWidth(for: target)
    let currentColor = session.color(for: target)
    let isMixed = tool == .select && session.hasMixedWidths
    let baseRange = session.strokeWidthRange(for: target)
    let sliderRange = min(baseRange.lowerBound, currentWidth)...max(baseRange.upperBound, currentWidth)
    let previewHeight = min(32, max(1, currentWidth / session.scaleMetrics.scale))
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(NSLocalizedString("Stroke width", comment: "")).font(.subheadline).foregroundStyle(.secondary)
        Spacer()
        if target.isShape && currentWidth == 0 {
          Text(NSLocalizedString("No border", comment: ""))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(height: 40)
        } else {
          Capsule().fill(Color(nsColor: currentColor.nsColor))
            .frame(width: 48, height: previewHeight)
            .frame(height: 40)
            .accessibilityLabel("\(NSLocalizedString("Stroke width", comment: "")): \(Int(currentWidth)) px")
        }
      }
      HStack(spacing: 8) {
        if target.isShape {
          Button { prepareToolPropertyEdit(for: tool); session.setStrokeWidth(0, for: target) } label: {
            Image(systemName: "line.diagonal")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, minHeight: 40)
          }
          .buttonStyle(AnnotationControlStyle(isSelected: !isMixed && currentWidth == 0))
          .focusEffectDisabled()
          .annotationHelp(NSLocalizedString("No border", comment: ""))
          .accessibilityLabel(Text(LocalizedStringKey("No border")))
        }
        ForEach(session.scaleMetrics.strokeWidthPresets, id: \.pixelWidth) { preset in
          Button { prepareToolPropertyEdit(for: tool); session.setStrokeWidth(CGFloat(preset.pixelWidth), for: target) } label: {
            Capsule().fill(Color(nsColor: currentColor.nsColor))
              .frame(width: target.isShape ? 26 : 34, height: preset.previewHeight)
              .frame(maxWidth: .infinity, minHeight: 40)
          }
          .buttonStyle(AnnotationControlStyle(isSelected: !isMixed && currentWidth == CGFloat(preset.pixelWidth)))
          .focusEffectDisabled()
          .accessibilityLabel("\(NSLocalizedString("Stroke width", comment: "")): \(preset.pixelWidth) px")
        }
      }
      Slider(value: Binding(get: { session.strokeWidth(for: target) }, set: { prepareToolPropertyEdit(for: tool); session.setStrokeWidth($0, for: target) }), in: sliderRange, step: 1)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(Text("Stroke width"))
    }
  }

  @ViewBuilder
  private func toolBlurPixelateSection(for targetTool: AnnotationTool, scopeTool tool: AnnotationTool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(NSLocalizedString(targetTool.title, comment: "")).font(.subheadline).foregroundStyle(.secondary)
        Spacer()
        Text("\(Int(displayedEffectIntensity(for: targetTool, scopeTool: tool))) px")
          .font(.system(size: 11, weight: .semibold, design: .monospaced))
          .foregroundStyle(.secondary)
      }
      Slider(value: Binding(get: { displayedEffectIntensity(for: targetTool, scopeTool: tool) }, set: { prepareToolPropertyEdit(for: tool); session.setImageEffectIntensity($0) }), in: 2...40, step: 1) { editing in
        if editing { prepareToolPropertyEdit(for: tool); session.beginImageEffectAdjustment() } else { session.endImageEffectAdjustment() }
      }
        .accessibilityLabel(Text(String(format: NSLocalizedString("Intensity: %d", comment: ""), Int(displayedEffectIntensity(for: targetTool, scopeTool: tool)))))
        .frame(maxWidth: .infinity)
    }
  }

  @ViewBuilder
  func toolPropertiesPopover(for tool: AnnotationTool, showsShapePicker: Bool = true) -> some View {
    let selectedMark = tool == .select ? session.selectedMarks.first : session.selectedMarks.first(where: { $0.tool == tool })
    let targetTool = selectedMark?.tool ?? tool
    let targetTitle = selectedMark?.tool == .rectangle && selectedMark?.roundedCorners != true ? "Rectangle" : targetTool.title
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Label { Text(NSLocalizedString(targetTitle, comment: "")) } icon: { annotationToolIcon(targetTool) }
          .font(.headline)
        Spacer()
      }

      if tool.isShape && showsShapePicker {
        Picker("Shape", selection: Binding(get: { session.shapeTool }, set: {
          session.commitPendingText?()
          session.tool = $0
        })) {
          ForEach([AnnotationTool.rectangle, .circle]) { shape in
            Label(NSLocalizedString(shape.title, comment: ""), systemImage: shape.symbol).tag(shape)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel(Text("Shape"))
        Divider()
      }

      if AnnotationInlinePropertyProfile.isMagnifierVisible,
         session.selectedMarks.count == 1, let selectedMark, targetTool.isShape, selectedMark.solidRedaction != true {
        Toggle(isOn: Binding(get: { selectedMark.resolvedMagnification != nil }, set: {
          session.setMagnification($0 ? 2 : nil, for: selectedMark.id)
        })) { Label("Magnifier", systemImage: "plus.magnifyingglass") }
        if let scale = selectedMark.resolvedMagnification {
          HStack {
            Text("Magnification")
            Spacer()
            Text(String(format: "%.1f×", Double(scale))).monospacedDigit()
          }
          Slider(value: Binding(get: { scale }, set: {
            session.setMagnification($0, for: selectedMark.id)
          }), in: 1.5...4, step: 0.1)
            .accessibilityLabel(Text("Magnification"))
        }
        Divider()
      }

      if targetTool == .spotlight {
        Picker("Shape", selection: Binding(get: {
          selectedMark?.spotlightShape ?? session.spotlightShape
        }, set: { shape in
          session.spotlightShape = shape
          if let selectedMark {
            session.setSpotlightShape(shape, for: selectedMark.id)
          } else {
            prepareToolPropertyEdit(for: tool)
          }
        })) {
          ForEach(AnnotationSpotlightShape.allCases) { shape in
            Label(NSLocalizedString(shape.tool.title, comment: ""), systemImage: shape.tool.symbol).tag(shape)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel(Text("Shape"))
        if tool == .spotlight || session.editableSpotlight(for: tool) != nil {
          let id = session.editableSpotlight(for: tool)?.id
          let enabled = session.spotlightMagnification(for: id) > 0
          Toggle(isOn: Binding(get: { enabled }, set: { enabled in
            prepareToolPropertyEdit(for: tool)
            session.setSpotlightMagnification(enabled ? 50 : 0, for: id)
          })) {
            Label("Magnifier", systemImage: "plus.magnifyingglass")
          }
          .accessibilityIdentifier("annotation.popover.spotlightMagnifier")
          Slider(value: spotlightMagnificationBinding(for: id, scope: tool), in: 0...100, step: 1) {
            spotlightMagnificationEditing($0, for: id, scope: tool)
          }
          .accessibilityLabel(Text("Magnification"))
          .accessibilityIdentifier("annotation.popover.spotlightMagnification")
        }
        Divider()
      }

      if targetTool == .select {
        let activeStyle = session.imageCornerStyle
        VStack(alignment: .leading, spacing: 8) {
          Text(NSLocalizedString("Image corners", comment: "")).font(.subheadline).foregroundStyle(.secondary)
          Button {
            session.toggleImageCornerStyle()
          } label: {
            HStack(spacing: 8) {
              annotationImageCornerStyleIcon(activeStyle)
              Text(NSLocalizedString(activeStyle.title, comment: "")).font(.system(size: 11, weight: .medium)).lineLimit(1)
              Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 32)
          }
          .buttonStyle(AnnotationControlStyle())
          .accessibilityLabel(Text(NSLocalizedString("Image corners", comment: "")))
          .accessibilityValue(Text(NSLocalizedString(activeStyle.title, comment: "")))
          .accessibilityIdentifier("annotation.popover.imageCornerStyle")
        }
      }

      if targetTool == .arrow {
        let activeStyle = selectedMark?.tool == .arrow ? selectedMark!.resolvedArrowStyle : session.arrowStyle
        VStack(alignment: .leading, spacing: 8) {
          Text(NSLocalizedString("Arrow style", comment: "")).font(.subheadline).foregroundStyle(.secondary)
          HStack(spacing: 8) {
            ForEach(AnnotationArrowStyle.allCases) { style in
              Button {
                prepareToolPropertyEdit(for: tool)
                session.setArrowStyle(style)
              } label: {
                HStack(spacing: 6) {
                  annotationArrowStyleIcon(style)
                  Text(NSLocalizedString(style.title, comment: "")).font(.system(size: 11, weight: .medium)).lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 32)
              }
              .buttonStyle(AnnotationControlStyle(isSelected: activeStyle == style))
              .accessibilityAddTraits(activeStyle == style ? .isSelected : [])
              .accessibilityLabel(Text(NSLocalizedString(style.title, comment: "")))
              .accessibilityIdentifier("annotation.popover.arrowStyle.\(style.rawValue)")
            }
          }
        }
        Divider()
      }

      if [.arrow, .text, .rectangle, .circle, .spotlight, .step, .line, .freeDraw, .highlighter].contains(targetTool) {
        toolColorSection(for: tool)
      }

      if AnnotationInlinePropertyProfile.resolve(tool: tool, selectedMarks: session.selectedMarks).controls.contains(.fillColor) {
        Divider()
        toolColorSection(for: tool, isFill: true)
      }

      if targetTool == .text {
        Divider()
        toolTextSection(for: tool)
      } else if targetTool == .step {
        Divider()
        toolStepSection(for: tool)
      } else if [.arrow, .rectangle, .circle, .spotlight, .line, .freeDraw, .highlighter].contains(targetTool) {
        Divider()
        toolStrokeWidthSection(for: tool)
      } else if [.blur, .pixelate, .erase].contains(targetTool) {
        toolBlurPixelateSection(for: targetTool, scopeTool: tool)
      }
    }
    .frame(width: 256)
    .padding(16)
  }

  private static func isAttachedToEditorWindow(_ window: NSWindow) -> Bool {
    var current = window.parent
    while let parent = current {
      if parent is AnnotationEditorWindow { return true }
      current = parent.parent
    }
    return false
  }

  private func isMouseInsideMoreScope() -> Bool {
    if isHoveringMoreButton || isHoveringMorePopover { return true }
    let mouse = NSEvent.mouseLocation
    for window in NSApp.windows where window.isVisible && !(window is AnnotationEditorWindow) {
      if Self.isAttachedToEditorWindow(window) || window.level >= .popUpMenu {
        if window.frame.insetBy(dx: -10, dy: -10).contains(mouse) {
          return true
        }
      }
    }
    return false
  }

  private func openMoreTools() {
    moreDismissTask?.cancel()
    if !showsMore { moreMenuPath = .root }
    showsMore = true
  }

  private func toggleMoreToolsByClick() {
    moreDismissTask?.cancel()
    if showsMore {
      isMorePinnedByClick = false
      showsMore = false
    } else {
      isMorePinnedByClick = true
      openMoreTools()
    }
  }

  private func openMoreToolsByHover() {
    moreDismissTask?.cancel()
    if !showsMore {
      isMorePinnedByClick = false
      openMoreTools()
    }
  }

  private func scheduleMoreDismissIfNeeded() {
    moreDismissTask?.cancel()
    guard !isMorePinnedByClick else { return }
    guard !isHoveringMoreButton && !isHoveringMorePopover else { return }
    moreDismissTask = Task { @MainActor in
      do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
      while NSEvent.pressedMouseButtons != 0 {
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
      }
      if isMouseInsideMoreScope() { return }
      showsMore = false
    }
  }

  private func moreItemEnabled(_ item: AnnotationToolbarItem) -> Bool {
    switch item {
    case .action(.saveToPhotos): !session.isSavingToPhotos
    case .tool(.capture): !ModuleCoordinator.shared.isCapturing
    case .tool(.ocr): ocrEnabled && !session.isRecognizing
    case .privacy(let kind): !session.hasPendingPrivacyRedaction && (kind != .sensitiveText || (ocrEnabled && session.textDetectionEnabled))
    default: true
    }
  }

  private func performMoreAction(_ action: () -> Void) {
    moreDismissTask?.cancel()
    isMorePinnedByClick = false
    showsMore = false
    session.commitPendingText?()
    action()
  }

  private func moreToolsMenu(overflowItems: [AnnotationToolbarItem], displayedEntries: [AnnotationToolbarEntry],
                             showsInlineProperties: Bool) -> some View {
    let spotlightSettingsScope = !showsInlineProperties && inlinePropertyProfile.controls.contains(.spotlightMagnification)
      ? session.tool : nil
    return Button(action: toggleMoreToolsByClick) {
      annotationToolbarIcon("ellipsis").frame(width: 32, height: 32)
    }
    .buttonStyle(AnnotationControlStyle(isSelected: showsMore))
    .annotationHelp(NSLocalizedString("More", comment: ""))
    .accessibilityLabel(Text("More"))
    .accessibilityIdentifier("annotation.more")
    .onHover { inside in
      isHoveringMoreButton = inside
      if inside {
        openMoreToolsByHover()
      } else {
        scheduleMoreDismissIfNeeded()
      }
    }
    .popover(isPresented: stylePanelBinding($showsMore), arrowEdge: .top) {
      AnnotationMoreToolsContent(path: $moreMenuPath, items: overflowItems, activeTool: session.tool,
        hasProperties: hasConfigurableProperties, isEnabled: moreItemEnabled,
        selectAction: { action in performMoreAction { performToolbarAction(action) } },
        selectTool: { tool in
          if hasConfigurableProperties(tool), NSApp.currentEvent?.modifierFlags.contains(.command) == true {
            moreDismissTask?.cancel()
            moreMenuPath = tool.isShape ? .shapes(tool) : .properties(tool)
          } else {
            performMoreAction {
              if tool == .capture { addScreenshot() } else if tool == .ocr { copyText() } else { session.activateTool(tool) }
            }
          }
        },
        selectPrivacy: { kind in performMoreAction { session.startPrivacyRedaction(kind) } },
        customize: {
          toolbarEditorEntries = displayedEntries
          toolbarEditorPresentationID = UUID()
          performMoreAction { }
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            showsToolbarEditor = true
          }
        }, dismiss: {
          isMorePinnedByClick = false
          showsMore = false
        }, spotlightSettingsScope: spotlightSettingsScope,
        properties: { tool in toolPropertiesPopover(for: tool, showsShapePicker: false) },
        actions: { moreCanvasActions })
        .onMouseMove {
          isHoveringMorePopover = true
          moreDismissTask?.cancel()
        }
        .onHover { inside in
          isHoveringMorePopover = inside
          if inside {
            moreDismissTask?.cancel()
          } else {
            scheduleMoreDismissIfNeeded()
          }
        }
    }
    .popover(isPresented: stylePanelBinding($showsFrame)) { canvasFramePopover }
  }

  private var moreCanvasActions: some View {
    VStack(spacing: 2) {
      Text("Canvas").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(8)
      AnnotationToolMenuRow(title: "Image frame", symbol: "photo.artframe") {
        performMoreAction { }
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(150))
          showsFrame = true
        }
      }
      AnnotationToolMenuRow(title: "Fill canvas", symbol: "arrow.up.left.and.arrow.down.right") { performMoreAction { session.fillCanvas(aspectFill: true) } }
      AnnotationToolMenuRow(title: "Fit canvas to image", symbol: "arrow.down.right.and.arrow.up.left") { performMoreAction { session.fitCanvasToImage() } }
      Divider().padding(.vertical, 4)
      Text("Selection actions").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(8)
      AnnotationToolMenuRow(title: "Duplicate editable objects", symbol: "plus.square.on.square", enabled: session.hasEditableSelection) { performMoreAction { session.onCopyAndPaste?() } }
      AnnotationToolMenuRow(title: "Enlarge selection", symbol: "plus.magnifyingglass", enabled: session.hasEditableSelection) { performMoreAction { session.transformSelection(scale: 1.1) } }
      AnnotationToolMenuRow(title: "Shrink selection", symbol: "minus.magnifyingglass", enabled: session.hasEditableSelection) { performMoreAction { session.transformSelection(scale: 1 / 1.1) } }
    }
  }

  @ViewBuilder
  private func privacyButton(for kind: PrivacyRedactionKind) -> some View {
    let localizedTitle = NSLocalizedString(kind.title, comment: "")
    let busy = session.isDetectingPrivacy && session.privacyDetectionKind == kind
    Button {
      session.startPrivacyRedaction(kind)
    } label: {
      privacyIcon(for: kind)
        .frame(width: 32, height: 32)
    }
    .buttonStyle(AnnotationControlStyle(isBusy: busy))
    .disabled(session.hasPendingPrivacyRedaction || (kind == .sensitiveText && (!ocrEnabled || !session.textDetectionEnabled)))
    .annotationHelp(localizedTitle)
    .accessibilityLabel(localizedTitle)
    .accessibilityValue(busy ? Text("Detecting…") : Text(""))
    .focusEffectDisabled()
  }

  private func privacyIcon(for kind: PrivacyRedactionKind) -> some View {
    annotationToolbarIcon(kind.symbol)
      .symbolEffect(.pulse, options: .repeating,
                    isActive: session.isDetectingPrivacy && session.privacyDetectionKind == kind && !reduceMotion)
  }

  @ViewBuilder
  private var canvasFramePopover: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Image frame").font(.headline)
      Picker("Padding", selection: Binding(get: { session.document.padding }, set: { session.setFrame(padding: $0) })) {
        ForEach([0, 16, 32, 64, 128], id: \.self) { Text("\($0) px").tag($0) }
      }
      Toggle("Transparent background", isOn: Binding(get: { session.document.background == nil && session.document.transparentPadding }, set: { session.setBackground($0 ? nil : .init(red: 1, green: 1, blue: 1)) }))
      ColorPicker("Canvas background", selection: Binding(get: { Color(nsColor: session.document.background?.nsColor ?? .white) }, set: { session.setBackground(AnnotationColor(NSColor($0))) }), supportsOpacity: true)
      Toggle("Image border", isOn: Binding(get: { session.document.border }, set: { session.setFrame(border: $0) }))
      Toggle("Image shadow", isOn: Binding(get: { session.document.shadow || session.document.hasBackgroundImageShadow }, set: { session.setFrame(shadow: $0) }))
        .disabled(session.document.hasBackgroundImageShadow)
      Button("Reset crop") { session.setCrop(nil); session.tool = .select }
        .disabled(session.document.crop == nil)
      Divider()
      HStack(spacing: 8) {
        Button(NSLocalizedString("Fill canvas", comment: "")) {
          session.commitPendingText?()
          session.fillCanvas(aspectFill: true)
        }
        Button(NSLocalizedString("Fit canvas to image", comment: "")) {
          session.commitPendingText?()
          session.fitCanvasToImage()
        }
      }
    }
    .frame(width: 256)
    .padding(16)
  }

  // MARK: - Selection Contextual Toolbar

  @ViewBuilder
  private var selectionToolbar: some View {
    GeometryReader { proxy in
      HStack(alignment: .center, spacing: 4) {
        ScrollView(.horizontal) {
          selectionToolbarActions
            .fixedSize(horizontal: true, vertical: false)
            .frame(height: 32, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity)
        .frame(height: 32, alignment: .center)

        recognitionActivity
        toolbarSeparator
        rightStatusView(ultraCompact: proxy.size.width < 1100)
          .fixedSize()
          .layoutPriority(1)
      }
      .padding(.horizontal, 8)
      .frame(width: proxy.size.width, height: 48)
    }
    .frame(height: 48)
    .focusEffectDisabled()
    .background(.bar)
  }

  private var selectionToolbarActions: some View {
    HStack(alignment: .center, spacing: 4) {
      Button {
        session.endImageEffectAdjustment()
        session.select(nil); session.tool = .select
      } label: {
        annotationToolbarIcon("chevron.left").frame(width: 32, height: 32)
      }
      .buttonStyle(AnnotationControlStyle())
      .annotationHelp(NSLocalizedString("Back to tools", comment: ""))
      .accessibilityLabel(Text("Back to tools"))

      HStack(spacing: 8) {
        Image(systemName: "slider.horizontal.below.rectangle").font(.caption2).foregroundStyle(.secondary)
        Slider(value: Binding(get: { session.imageEffectIntensity }, set: { session.setImageEffectIntensity($0) }), in: 2...40, step: 1) { editing in
          if editing { session.beginImageEffectAdjustment() } else { session.endImageEffectAdjustment() }
        }
        .accessibilityLabel(Text(String(format: NSLocalizedString("Intensity: %d", comment: ""), Int(session.imageEffectIntensity))))
        .frame(width: 80)
        Text("\(Int(session.imageEffectIntensity))")
          .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
          .frame(width: 18, alignment: .leading)
      }
      .annotationHelp(String(format: NSLocalizedString("Intensity: %d", comment: ""), Int(session.imageEffectIntensity)))

      selectionEffectButton(.blur)
      selectionEffectButton(.erase)
      selectionEffectButton(.blur, textOnly: true)
      selectionEffectButton(.erase, textOnly: true)
      selectionEffectButton(.pixelate)

      toolbarSeparator

      Button(action: copyText) {
        selectionActionLabel("OCR", symbol: AnnotationTool.ocr.symbol)
      }
      .buttonStyle(AnnotationControlStyle(isBusy: session.isRecognizing))
      .disabled(!ocrEnabled || session.isRecognizing)
      .annotationHelp(AnnotationTool.ocr.tooltip)
      .accessibilityLabel(Text("OCR"))

      Button(action: copy) {
        selectionActionLabel("Copy", symbol: "doc.on.doc")
      }
      .buttonStyle(AnnotationControlStyle())
      .keyboardShortcut("c", modifiers: [.command, .shift])
      .annotationHelp("\(NSLocalizedString("Copy", comment: ""))(⌘C)")
      .accessibilityLabel(Text("Copy"))

      Menu {
        Button(NSLocalizedString("Find avatars using selected example", comment: "")) {
          session.startPrivacyRedaction(.avatars, usingSelection: true)
        }
        .disabled(session.selectionRegion == nil || session.hasPendingPrivacyRedaction)
        Button(NSLocalizedString("Duplicate editable objects", comment: "")) { session.onCopyAndPaste?() }
          .disabled(!session.hasEditableSelection)
      } label: { annotationToolbarIcon("ellipsis").frame(width: 32, height: 32) }
      .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AnnotationControlStyle())
      .annotationHelp(NSLocalizedString("More", comment: ""))
      .accessibilityLabel(Text("More"))

    }
  }

  private func selectionEffectButton(_ tool: AnnotationTool, textOnly: Bool = false) -> some View {
    let title = textOnly ? (tool == .blur ? "Blur Text" : "Erase Text") : tool.shortTitle
    let symbol = textOnly ? (tool == .blur ? "textformat.abc.dottedunderline" : "character.cursor.ibeam") : tool.symbol
    let effect = session.selectedRegionEffect
    let selected = effect?.tool == tool && (effect?.textEffectRects != nil) == textOnly
    return Button {
      session.commitPendingText?()
      if textOnly {
        if tool == .blur { session.applyBlurTextToSelection(intensity: session.preferredEffectIntensity(.blur, textOnly: true)) }
        else { session.applyEraseTextToSelection(intensity: session.preferredEffectIntensity(.erase, textOnly: true)) }
      } else { session.activateTool(tool) }
    } label: {
      selectionActionLabel(title, symbol: symbol)
    }
    .buttonStyle(AnnotationControlStyle(isSelected: selected))
    .disabled(textOnly && (!ocrEnabled || session.isDetectingText))
    .annotationHelp(textOnly ? NSLocalizedString(title, comment: "") : tool.tooltip)
    .accessibilityLabel(Text(NSLocalizedString(title, comment: "")))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func selectionActionLabel(_ title: String, symbol: String) -> some View {
    Label {
      Text(NSLocalizedString(title, comment: ""))
    } icon: {
      annotationToolbarIcon(symbol)
    }
      .labelStyle(.titleAndIcon)
      .padding(.horizontal, 8)
      .fixedSize()
  }

  // MARK: - Right Status View (Size, Zoom)

  private var isRecognitionBusy: Bool { session.isRecognizing || session.isDetectingText || session.isDetectingPrivacy || session.isRepairingImage }

  @ViewBuilder
  private var recognitionActivity: some View {
    if isRecognitionBusy {
      HStack(alignment: .center, spacing: AnnotationToolbarLayout.spacing) {
        FastSpinner(size: 16)
          .accessibilityLabel(Text(NSLocalizedString(session.isRepairingImage ? "Erase" : session.privacyDetectionKind?.title ?? "Detecting…", comment: "")))
        Button {
          session.cancelRecognition(); ModuleCoordinator.shared.cancelOCR(); session.cancelTextDetection(); session.cancelPrivacyRedaction()
          session.cancelImageRepair()
        } label: { annotationToolbarIcon("xmark").frame(width: 32, height: 32) }
        .buttonStyle(AnnotationControlStyle())
        .annotationHelp(NSLocalizedString("Cancel all recognition", comment: ""))
        .accessibilityLabel(Text("Cancel all recognition"))
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("annotation.recognitionActivity")
      .fixedSize()
      .frame(height: 32, alignment: .center)
    }
  }

  private var fullStatusMeasurement: some View {
    HStack(alignment: .center, spacing: 4) {
      Color.clear.frame(width: 32, height: 32)
      imageSizeStatusLabel
      zoomStatusLabel(ultraCompact: false).frame(minWidth: 32, minHeight: 32)
    }
  }

  private func rightStatusView(ultraCompact: Bool) -> some View {
    HStack(alignment: .center, spacing: 4) {
      Button { annotationAlwaysOnTop.toggle() } label: {
        annotationToolbarIcon("pin", size: 10, weight: .regular)
          .rotationEffect(.degrees(45))
          .frame(width: 32, height: 32)
      }
      .buttonStyle(AnnotationPinControlStyle(isPinned: annotationAlwaysOnTop))
      .focusEffectDisabled()
      .annotationHelp(NSLocalizedString(annotationAlwaysOnTop ? "Stop keeping window on top" : "Keep window on top", comment: ""))
      .accessibilityLabel(Text("Keep window on top"))
      .accessibilityValue(Text(annotationAlwaysOnTop ? "On" : "Off"))
      .accessibilityAddTraits(annotationAlwaysOnTop ? .isSelected : [])
      .accessibilityIdentifier("annotation.pin")
      if !ultraCompact { imageSizeStatusLabel }
      zoomControlButton(ultraCompact: ultraCompact)
    }
    .frame(height: 32, alignment: .center)
  }

  private var imageSizeStatusLabel: some View {
    VStack(alignment: .trailing, spacing: 1) {
      Text(session.outputPixelSizeText)
        .font(.system(size: 11, weight: .regular, design: .monospaced))
        .lineLimit(1)
      Text(NSLocalizedString("Image size", comment: ""))
        .font(.system(size: 9))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .fixedSize()
    .padding(.horizontal, 8)
    .frame(height: 32, alignment: .center)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("annotation.imageSize")
    .annotationHelp("\(NSLocalizedString("Image size", comment: "")): \(session.outputPixelSizeText)")
  }

  @ViewBuilder
  private func zoomStatusLabel(ultraCompact: Bool) -> some View {
    if ultraCompact {
      Text(zoomDisplay)
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .monospacedDigit()
        .lineLimit(1)
        .frame(width: 48, height: 32)
    } else {
      VStack(alignment: .trailing, spacing: 1) {
        Text(zoomDisplay)
          .font(.system(size: 11, weight: .semibold, design: .monospaced))
          .monospacedDigit()
          .lineLimit(1)
        Text(NSLocalizedString("Zoom", comment: ""))
          .font(.system(size: 9))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .frame(minWidth: 44)
      .fixedSize()
      .padding(.horizontal, 8)
      .frame(height: 32, alignment: .center)
    }
  }

  private func zoomControlButton(ultraCompact: Bool) -> some View {
    Button { showsZoom.toggle() } label: { zoomStatusLabel(ultraCompact: ultraCompact) }
    .buttonStyle(AnnotationControlStyle(isSelected: showsZoom))
    .accessibilityLabel(Text("Zoom"))
    .accessibilityIdentifier("annotation.zoom")
    .accessibilityValue(Text(zoomDisplay))
    .annotationHelp(showsZoom ? "" : "\(NSLocalizedString("Zoom", comment: "")): \(zoomDisplay) (⌘0 / ⌘1 / ⌘+ / ⌘-)")
    .popover(isPresented: stylePanelBinding($showsZoom)) {
      zoomPopoverContent
    }
  }

  private var zoomPopoverContent: some View {
    AnnotationZoomPopover(session: session)
  }

  // MARK: - Helpers

  @ViewBuilder
  private func toolButton(for tool: AnnotationTool) -> some View {
    let localizedShortTitle = NSLocalizedString(tool.shortTitle, comment: "")
    let isActive = session.tool == tool
    let busy = tool == .ocr && session.isRecognizing

    Button {
      if tool == .capture { addScreenshot() } else if tool == .ocr { copyText() } else { session.activateTool(tool) }
    } label: {
      annotationToolbarIcon(tool.symbol).frame(width: 32, height: 32)
        .symbolEffect(.pulse, options: .repeating, isActive: busy && !reduceMotion)
    }
    .buttonStyle(AnnotationControlStyle(isSelected: isActive, isBusy: busy))
    .disabled((tool == .ocr && (!ocrEnabled || session.isRecognizing)) || (tool == .capture && ModuleCoordinator.shared.isCapturing))
    .annotationHelp(tool.tooltip)
    .accessibilityLabel(localizedShortTitle)
    .accessibilityValue(busy ? Text("Recognizing…") : Text(""))
    .accessibilityAddTraits(isActive ? .isSelected : [])
    .focusEffectDisabled()
  }

  private func annotationToolIcon(_ tool: AnnotationTool) -> some View {
    Image(systemName: tool.symbol)
  }

  private var zoomDisplay: String {
    if session.zoom <= 0.05 {
      return NSLocalizedString("Fit", comment: "")
    } else if abs(session.zoom - 1.0) < 0.01 {
      return "100%"
    } else {
      return "\(Int(round(session.zoom * 100)))%"
    }
  }

}
