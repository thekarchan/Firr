import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Describes capabilities, not stored style values. Selection follows the existing property panel.
nonisolated struct AnnotationInlinePropertyProfile: Hashable {
  enum Control: String, Identifiable {
    case imageCornerStyle, shape, spotlightShape, arrowStyle, color, fillColor, width, fontSize, stepSize
    case magnifier, magnification, effectIntensity, spotlightMagnifier, spotlightMagnification
    var id: Self { self }
  }
  static let isMagnifierVisible = false
  let scopeTool: AnnotationTool
  let targetTool: AnnotationTool
  let controls: [Control]

  static func resolve(tool: AnnotationTool, selectedMarks: [AnnotationMark],
                      showsMagnifier: Bool = isMagnifierVisible) -> Self {
    let selected = tool == .select ? selectedMarks.first : selectedMarks.first(where: { $0.tool == tool })
    let target = selected?.tool ?? tool
    var controls: [Control] = []
    if target == .select { controls.append(.imageCornerStyle) }
    if tool.isShape { controls.append(.shape) }
    if showsMagnifier, selectedMarks.count == 1, let selected, target.isShape, selected.solidRedaction != true {
      controls.append(.magnifier)
      if selected.resolvedMagnification != nil { controls.append(.magnification) }
    }
    if target == .spotlight {
      controls.append(.spotlightShape)
      if tool == .spotlight || selectedMarks.count == 1 {
        controls += [.spotlightMagnifier, .spotlightMagnification]
      }
    }
    if tool == .arrow || (!selectedMarks.isEmpty && selectedMarks.allSatisfy { $0.tool == .arrow }) {
      controls.append(.arrowStyle)
    }
    if [.arrow, .text, .rectangle, .circle, .spotlight, .step, .line, .freeDraw, .highlighter].contains(target) {
      controls.append(.color)
    }
    if (tool.isShape && selected == nil) || selectedMarks.contains(where: {
      $0.supportsShapeFill && (tool == .select || $0.tool == tool)
    }) {
      controls.append(.fillColor)
    }
    switch target {
    case .text: controls.append(.fontSize)
    case .step: controls.append(.stepSize)
    case .arrow, .rectangle, .circle, .spotlight, .line, .freeDraw, .highlighter: controls.append(.width)
    case .blur, .pixelate, .erase: controls.append(.effectIntensity)
    default: break
    }
    return Self(scopeTool: tool, targetTool: target, controls: controls)
  }

  var estimatedWidth: CGFloat {
    guard !controls.isEmpty else { return 0 }
    let controlsWidth: CGFloat = controls.reduce(0) { total, control in
      total + controlWidth(for: control)
    }
    let spacing: CGFloat = 8
    let gaps = CGFloat(max(0, controls.count - 1)) * spacing
    return controlsWidth + gaps
  }

  private func controlWidth(for control: Control) -> CGFloat {
    switch control {
    case .imageCornerStyle, .color, .fillColor, .magnifier, .spotlightMagnifier:
      return 32
    case .shape, .spotlightShape, .arrowStyle:
      return 64
    case .width, .stepSize, .spotlightMagnification:
      return 104
    case .fontSize, .magnification, .effectIntensity:
      return 124
    }
  }
}

nonisolated struct AnnotationInlinePropertyMeasurement {
  let profile: AnnotationInlinePropertyProfile
  let width: CGFloat
}

/// Keeps native tracking, focus, keyboard adjustment, and accessibility; only the track is custom.
struct AnnotationWedgeSlider: NSViewRepresentable {
  @Binding var value: CGFloat
  let range: ClosedRange<CGFloat>
  var step: CGFloat = 1
  let label: String
  var valueDescription: String
  var identifier: String
  var onEditingChanged: (Bool) -> Void = { _ in }
  @Environment(\.isEnabled) private var isEnabled

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> AnnotationWedgeSliderView {
    let slider = AnnotationWedgeSliderView()
    slider.cell = AnnotationWedgeSliderCell()
    slider.isContinuous = true
    slider.target = context.coordinator
    slider.action = #selector(Coordinator.changed(_:))
    slider.editingChanged = { [weak coordinator = context.coordinator] in coordinator?.parent.onEditingChanged($0) }
    return slider
  }

  func updateNSView(_ slider: AnnotationWedgeSliderView, context: Context) {
    context.coordinator.parent = self
    slider.minValue = Double(range.lowerBound)
    slider.maxValue = Double(range.upperBound)
    slider.doubleValue = Double(value)
    slider.altIncrementValue = Double(step)
    slider.adjustmentStep = Double(step)
    slider.isEnabled = isEnabled
    slider.setAccessibilityLabel(label)
    slider.setAccessibilityValueDescription(valueDescription)
    slider.setAccessibilityIdentifier(identifier)
    slider.toolTip = "\(label): \(valueDescription)"
  }

  final class Coordinator: NSObject {
    var parent: AnnotationWedgeSlider
    init(_ parent: AnnotationWedgeSlider) { self.parent = parent }
    @objc func changed(_ slider: NSSlider) {
      let rounded = parent.range.lowerBound
        + ((CGFloat(slider.doubleValue) - parent.range.lowerBound) / parent.step).rounded() * parent.step
      let value = min(parent.range.upperBound, max(parent.range.lowerBound, rounded))
      slider.doubleValue = Double(value)
      parent.value = value
    }
  }
}

final class AnnotationWedgeSliderView: NSSlider {
  var editingChanged: (Bool) -> Void = { _ in }
  var adjustmentStep: Double = 1

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 123, 125: adjust(by: -adjustmentStep)
    case 124, 126: adjust(by: adjustmentStep)
    default: super.keyDown(with: event)
    }
  }

  override func accessibilityPerformIncrement() -> Bool { adjust(by: adjustmentStep) }
  override func accessibilityPerformDecrement() -> Bool { adjust(by: -adjustmentStep) }

  @discardableResult private func adjust(by amount: Double) -> Bool {
    guard isEnabled else { return false }
    doubleValue = min(maxValue, max(minValue, doubleValue + amount))
    sendAction(action, to: target)
    return true
  }

  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    editingChanged(true)
    defer { editingChanged(false) }
    super.mouseDown(with: event)
  }
}

final class AnnotationWedgeSliderCell: NSSliderCell {
  override func knobRect(flipped: Bool) -> NSRect {
    let native = super.knobRect(flipped: flipped)
    return NSRect(x: native.midX - 10, y: native.midY - 10, width: 20, height: 20)
  }

  override func drawKnob(_ knobRect: NSRect) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(isEnabled ? 0.2 : 0.05)
    shadow.shadowBlurRadius = 4
    shadow.shadowOffset = NSSize(width: 0, height: -1)
    shadow.set()
    NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.5).setFill()
    NSBezierPath(ovalIn: knobRect).fill()
    NSGraphicsContext.restoreGraphicsState()
  }

  override func drawBar(inside rect: NSRect, flipped: Bool) {
    let height: CGFloat = 12
    let track = NSBezierPath()
    track.move(to: NSPoint(x: rect.minX, y: rect.midY - 1))
    track.line(to: NSPoint(x: rect.maxX, y: rect.midY - height / 2))
    track.line(to: NSPoint(x: rect.maxX, y: rect.midY + height / 2))
    track.line(to: NSPoint(x: rect.minX, y: rect.midY + 1))
    track.close()
    NSColor.controlTextColor.withAlphaComponent(isEnabled ? 0.04 : 0.02).setFill()
    track.fill()
    NSColor.secondaryLabelColor.withAlphaComponent(isEnabled ? 0.55 : 0.25).setStroke()
    track.lineWidth = 1
    track.stroke()
  }
}

struct AnnotationToolbarCustomizationView: View {
  @Binding var configuration: AnnotationToolbarConfiguration
  @Environment(\.dismiss) private var dismiss
  @State private var draft: AnnotationToolbarConfiguration
  @State private var draggedID: String?

  init(configuration: Binding<AnnotationToolbarConfiguration>, visibleEntries: [AnnotationToolbarEntry]? = nil) {
    _configuration = configuration
    _draft = State(initialValue: visibleEntries.map { configuration.wrappedValue.editingConfiguration(visibleEntries: $0) }
      ?? configuration.wrappedValue.normalized)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Edit toolbar").font(.title2)
      Text("Choose resident tools. Drag rows to reorder tools and separators.")
        .font(.callout).foregroundStyle(.secondary)
      ScrollView {
        LazyVStack(spacing: 2) {
          ForEach(draft.entries) { entry in
            HStack(spacing: 10) {
              Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                .accessibilityHidden(true)
              if let item = entry.item {
                Image(systemName: item.symbol).frame(width: 22)
                Text(NSLocalizedString(item.title, comment: ""))
                Spacer()
                Toggle("Keep in toolbar", isOn: Binding(get: { !draft.hidden.contains(entry.id) }, set: {
                  draft.setResident($0, for: entry.id)
                }))
                .toggleStyle(.checkbox)
                .accessibilityLabel(Text(String(format: NSLocalizedString("Keep %@ in toolbar", comment: ""), NSLocalizedString(item.title, comment: ""))))
              } else {
                Text("Separator").foregroundStyle(.secondary)
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
              }
              Button {
                if let index = draft.order.firstIndex(of: entry.id), index > 0 {
                  draft.move(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
                }
              } label: { Image(systemName: "chevron.up") }
                .disabled(draft.order.first == entry.id).accessibilityLabel(Text("Move up"))
              Button {
                if let index = draft.order.firstIndex(of: entry.id), index + 1 < draft.order.count {
                  draft.move(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
                }
              } label: { Image(systemName: "chevron.down") }
                .disabled(draft.order.last == entry.id).accessibilityLabel(Text("Move down"))
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10).frame(height: 36)
            .background(Color.primary.opacity(draggedID == entry.id ? 0.1 : 0.035), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .onDrag { draggedID = entry.id; return NSItemProvider(object: entry.id as NSString) }
            .onDrop(of: [UTType.utf8PlainText], delegate: AnnotationToolbarRowDrop(
              destination: entry.id, draft: $draft, draggedID: $draggedID))
            .accessibilityIdentifier("annotation.toolbarEditor.\(entry.id)")
          }
        }
      }
      Divider()
      HStack {
        Button("Restore defaults") { draft = .default }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Done") { configuration = draft.normalized; dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(20).frame(width: 540, height: 620)
    .onHover { if $0 && NSEvent.pressedMouseButtons == 0 { draggedID = nil } }
    .firrTheme()
  }
}

private struct AnnotationToolbarRowDrop: DropDelegate {
  let destination: String
  @Binding var draft: AnnotationToolbarConfiguration
  @Binding var draggedID: String?
  func validateDrop(info: DropInfo) -> Bool { draggedID != nil }
  func dropEntered(info: DropInfo) {
    guard let id = draggedID, id != destination,
      let source = draft.order.firstIndex(of: id), let target = draft.order.firstIndex(of: destination) else { return }
    draft.move(fromOffsets: IndexSet(integer: source), toOffset: target > source ? target + 1 : target)
  }
  func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
  func performDrop(info: DropInfo) -> Bool { draggedID = nil; return true }
}

/// A hover path changes presentation only. Commands are invoked by buttons.
nonisolated enum AnnotationToolMenuPath: Equatable {
  case root, shapes(AnnotationTool?), properties(AnnotationTool)
  var showsShapes: Bool { if case .shapes = self { return true }; return false }
  var propertyTool: AnnotationTool? {
    switch self {
    case .root: nil
    case .shapes(let tool): tool
    case .properties(let tool): tool
    }
  }
}

struct AnnotationMoreToolsContent<Properties: View, Actions: View>: View {
  @Binding var path: AnnotationToolMenuPath
  let items: [AnnotationToolbarItem]
  let activeTool: AnnotationTool
  let hasProperties: (AnnotationTool) -> Bool
  let isEnabled: (AnnotationToolbarItem) -> Bool
  var selectAction: (AnnotationToolbarAction) -> Void = { _ in }
  let selectTool: (AnnotationTool) -> Void
  let selectPrivacy: (PrivacyRedactionKind) -> Void
  let customize: () -> Void
  let dismiss: () -> Void
  var spotlightSettingsScope: AnnotationTool? = nil
  @ViewBuilder let properties: (AnnotationTool) -> Properties
  @ViewBuilder let actions: () -> Actions

  @State private var hoverIntentTask: Task<Void, Never>?

  private var maximumHeight: CGFloat { min(560, (NSScreen.main?.visibleFrame.height ?? 800) - 120) }

  private func schedulePath(_ target: AnnotationToolMenuPath) {
    hoverIntentTask?.cancel()
    guard target != path else { return }
    hoverIntentTask = Task { @MainActor in
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      path = target
    }
  }

  private func setPathImmediately(_ target: AnnotationToolMenuPath) {
    hoverIntentTask?.cancel()
    path = target
  }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      ScrollView {
        VStack(spacing: 2) {
          if let scope = spotlightSettingsScope {
            AnnotationToolMenuRow(title: "Magnification", symbol: "plus.magnifyingglass", hasSubmenu: true,
              hover: { schedulePath(.properties(scope)) }, action: { setPathImmediately(.properties(scope)) })
          }
          ForEach(items) { item in
            switch item {
            case .action(let action):
              AnnotationToolMenuRow(title: action.title, symbol: action.symbol, enabled: isEnabled(item),
                hover: { schedulePath(.root) }, action: { selectAction(action) })
            case .tool(let tool):
              AnnotationToolMenuRow(title: tool.title, symbol: tool.symbol,
                selected: activeTool == tool, hasSubmenu: hasProperties(tool), enabled: isEnabled(item),
                hover: { schedulePath(hasProperties(tool) ? .properties(tool) : .root) }, action: { selectTool(tool) })
            case .shape:
              AnnotationToolMenuRow(title: "Shapes", symbol: "square.on.circle", selected: activeTool.isShape,
                hasSubmenu: true, hover: { schedulePath(.shapes(nil)) }, action: { setPathImmediately(.shapes(nil)) })
            case .privacy(let kind):
              AnnotationToolMenuRow(title: kind.title, symbol: kind.symbol, enabled: isEnabled(item),
                hover: { schedulePath(.root) }, action: { selectPrivacy(kind) })
            }
          }
          if !items.isEmpty { Divider().padding(.vertical, 4) }
          VStack(spacing: 2) { actions() }.onHover { if $0 { schedulePath(.root) } }
          Divider().padding(.vertical, 4)
          AnnotationToolMenuRow(title: "Edit toolbar", symbol: "slider.horizontal.3",
            hover: { schedulePath(.root) }, action: customize)
        }
        .padding(6)
      }
      .frame(width: 236, height: min(maximumHeight, CGFloat(items.count * 32 + 390)))

      if path.showsShapes {
        Divider()
        VStack(spacing: 2) {
          ForEach([AnnotationTool.rectangle, .circle]) { tool in
            AnnotationToolMenuRow(title: tool.title, symbol: tool.symbol, selected: activeTool == tool,
              hasSubmenu: true, hover: { schedulePath(.shapes(tool)) }, action: { selectTool(tool) })
          }
        }
        .padding(6).frame(width: 212)
      }
      if let tool = path.propertyTool {
        Divider()
        ScrollView { properties(tool) }
          .scrollBounceBehavior(.basedOnSize)
          .frame(width: 288, height: min(maximumHeight, 460))
          .accessibilityIdentifier("annotation.more.properties.\(tool.rawValue)")
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .onKeyPress(.leftArrow) {
      switch path {
      case .shapes(.some): setPathImmediately(.shapes(nil))
      case .shapes(nil), .properties: setPathImmediately(.root)
      case .root: return .ignored
      }
      return .handled
    }
    .onExitCommand(perform: dismiss)
    .onDisappear { hoverIntentTask?.cancel() }
    .firrTheme()
  }
}

struct AnnotationToolMenuRow: View {
  let title: String
  let symbol: String
  var selected = false
  var hasSubmenu = false
  var enabled = true
  var hover: () -> Void = {}
  let action: () -> Void
  @State private var isHovered = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: symbol).frame(width: 20)
        Text(NSLocalizedString(title, comment: "")).lineLimit(1)
        Spacer(minLength: 4)
        if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)) }
        if hasSubmenu { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary) }
      }
      .font(.system(size: 12))
      .padding(.horizontal, 8).frame(height: 30)
      .contentShape(Rectangle())
      .background(Color.primary.opacity(isHovered && enabled ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6))
    }
    .buttonStyle(.plain).disabled(!enabled)
    .onHover { isHovered = $0; if $0 { hover() } }
    .onKeyPress(.rightArrow) { guard hasSubmenu else { return .ignored }; hover(); return .handled }
    .accessibilityValue(selected ? Text("Selected") : Text(""))
  }
}
