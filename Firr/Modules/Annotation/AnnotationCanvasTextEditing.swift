import AppKit

/// A private field editor reports composition boundaries, including unmarking without a text change.
@MainActor final class AnnotationBubbleFieldEditor: NSTextView {
  var compositionChanged: (() -> Void)?
  private(set) var isUpdatingComposition = false
  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    isUpdatingComposition = true
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    isUpdatingComposition = false
    compositionChanged?()
  }
  override func unmarkText() { super.unmarkText(); compositionChanged?() }
  override func insertText(_ string: Any, replacementRange: NSRange) {
    super.insertText(string, replacementRange: replacementRange)
    compositionChanged?()
  }
}

@MainActor final class AnnotationBubbleFieldCell: NSTextFieldCell {
  let editor = AnnotationBubbleFieldEditor(frame: .zero)
  override func fieldEditor(for controlView: NSView) -> NSTextView? {
    editor.isFieldEditor = true
    return editor
  }
}

/// Numeric labels do not need spelling services or changes to the window's
/// shared editor, which ordinary annotation text continues to use.
@MainActor private final class AnnotationNumberFieldCell: NSTextFieldCell {
  private let editor = NSTextView(frame: .zero)
  override func fieldEditor(for controlView: NSView) -> NSTextView? {
    editor.isFieldEditor = true
    editor.isRichText = false
    editor.isContinuousSpellCheckingEnabled = false
    editor.isGrammarCheckingEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticTextCompletionEnabled = false
    return editor
  }
}

extension AnnotationCanvas: NSTextFieldDelegate {
  func currentActiveText(for field: NSTextField) -> String {
    if let textView = field.currentEditor() as? NSTextView {
      return textView.string
    }
    if let bubbleCell = field.cell as? AnnotationBubbleFieldCell, !bubbleCell.editor.string.isEmpty {
      return bubbleCell.editor.string
    }
    return field.stringValue
  }

  func commitText() {
    guard let field = textField, let point = textOrigin else { return }
    if let textView = field.currentEditor() as? NSTextView, textView.hasMarkedText() {
      textView.unmarkText()
    }
    let text = currentActiveText(for: field)
    field.stringValue = text
    if let id = editingRulerID {
      guard let mark = session.marks.first(where: { $0.id == id }) else { cancelMeasurementEditing(); return }
      guard let measurement = AnnotationMark.parsedMeasurement(text, defaultUnit: mark.resolvedMeasurementUnit) else {
        session.message = NSLocalizedString("Enter a non-negative distance and unit, e.g. 12.5 cm.", comment: "")
        window?.makeFirstResponder(field)
        return
      }
      if measurement.value != Double(mark.measurementValueText)
          || measurement.unit != mark.resolvedMeasurementUnit {
        session.editMeasurement(id: id, value: measurement.value, unit: measurement.unit)
      }
      cancelMeasurementEditing()
      return
    }
    let newBubble = currentEditingBubble()
    if editingStepID != nil, Int(text).map({ $0 > 0 && $0 < Int.max }) != true {
      session.message = NSLocalizedString("Enter a positive step number.", comment: ""); return
    }
    textField = nil; textOrigin = nil; session.isEditingAnnotation = false
    field.delegate = nil
    field.removeFromSuperview()
    if let id = editingStepID, let number = Int(text) { session.editStep(id: id, number: number); editingStepID = nil }
    else if let id = editingTextID { session.editText(id: id, text: text); editingTextID = nil }
    else { session.add(newBubble ?? session.makeTextBubble(text: text, at: point, wrapWidth: editorWrapWidth)) }
    editorWrapWidth = nil; editingBubbleTemplate = nil; editingBubbleContentWidth = nil
    session.tool = .select
    needsDisplay = true
  }
  func cancelMeasurementEditing() {
    let field = textField
    field?.delegate = nil
    textField = nil; textOrigin = nil; editingRulerID = nil; session.isEditingAnnotation = false
    field?.removeFromSuperview()
    window?.makeFirstResponder(self)
    needsDisplay = true
  }
  func beginMeasurementEditing(_ mark: AnnotationMark) {
    let rect = mark.measurementEditorRect, origin = viewPoint(rect.origin)
    let field = NSTextField(frame: CGRect(origin: origin, size: CGSize(width: max(80, rect.width * scale), height: max(24, rect.height * scale))))
    field.cell = AnnotationNumberFieldCell(textCell: "")
    field.isEditable = true; field.isSelectable = true
    field.font = .monospacedDigitSystemFont(ofSize: max(1, mark.measurementFontSize * scale), weight: .regular)
    field.stringValue = mark.measurementText
    field.usesSingleLineMode = true
    field.isBordered = false; field.isBezeled = false; field.focusRingType = .none
    field.drawsBackground = true; field.backgroundColor = mark.color.nsColor; field.textColor = .white
    field.wantsLayer = true; field.layer?.cornerRadius = mark.measurementLabelCornerRadius * scale; field.layer?.masksToBounds = true
    field.setAccessibilityLabel(NSLocalizedString("Distance and unit", comment: ""))
    field.delegate = self
    textField = field; textOrigin = rect.origin; editingRulerID = mark.id; session.isEditingAnnotation = true
    addSubview(field)
    window?.makeFirstResponder(field)
    (field.currentEditor() as? NSTextView)?.selectAll(nil)
    needsDisplay = true
  }
  func beginText(at point: CGPoint, mark: AnnotationMark? = nil) {
    editingTextID = mark?.tool == .text ? mark?.id : nil
    editingStepID = mark?.tool == .step ? mark?.id : nil
    if let mark { session.syncDisplayedStyle(from: mark) }
    editingBubbleTemplate = mark?.isTextBubble == true ? mark : (mark == nil ? session.makeTextBubble(text: "", at: point) : nil)
    editingBubbleContentWidth = nil
    editorWrapWidth = editingBubbleTemplate?.textWrapWidth
    let origin = CGPoint(x: imageRect.minX + (point.x - geometry.crop.minX + geometry.inset) * scale,
                         y: imageRect.minY + (point.y - geometry.crop.minY + geometry.inset) * scale)
    let width = max(40, min(300, bounds.maxX - origin.x))
    let field = NSTextField(frame: CGRect(x: origin.x, y: origin.y, width: width, height: max(30, session.fontSize * scale + 10)))
    if editingBubbleTemplate != nil {
      let cell = AnnotationBubbleFieldCell(textCell: "")
      cell.editor.compositionChanged = { [weak self, weak field] in
        guard let self, let field else { return }
        field.stringValue = self.currentActiveText(for: field)
        self.resizeTextField()
      }
      field.cell = cell
      field.isEditable = true; field.isSelectable = true
    }
    field.font = .systemFont(ofSize: max(1, session.fontSize * scale), weight: .regular)
    if editingBubbleTemplate != nil {
      field.isBordered = false; field.isBezeled = false; field.drawsBackground = false; field.focusRingType = .none
    }
    field.usesSingleLineMode = false
    field.maximumNumberOfLines = 0
    field.lineBreakMode = .byWordWrapping
    let activeTextColor = editingBubbleTemplate != nil ? session.color(for: .text).bubbleForegroundColor : session.color(for: .text).nsColor
    field.textColor = activeTextColor
    // Bubble placeholders share the canvas renderer and its wrapping geometry.
    if editingBubbleTemplate == nil {
      let placeholder = NSLocalizedString("Enter annotation text", comment: "")
      let isDarkAppearance = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      let placeholderColor = isDarkAppearance ? NSColor.white.withAlphaComponent(0.65) : NSColor.secondaryLabelColor
      field.placeholderAttributedString = NSAttributedString(
        string: placeholder,
        attributes: [.font: field.font as Any, .foregroundColor: placeholderColor]
      )
    } else {
      field.placeholderString = nil
    }
    field.setAccessibilityLabel(NSLocalizedString("Annotation text", comment: ""))
    field.stringValue = mark?.tool == .step ? String(mark?.number ?? 1) : (mark?.text ?? "")
    field.delegate = self
    textField = field; textOrigin = point; session.isEditingAnnotation = true
    addSubview(field)
    window?.makeFirstResponder(field)
    (field.currentEditor() as? NSTextView)?.insertionPointColor = activeTextColor
    resizeTextField()
  }
  @discardableResult
  func insertTextNewline() -> Bool {
    guard let field = textField, editingRulerID == nil, editingStepID == nil else { return false }
    if let textView = field.currentEditor() as? NSTextView {
      textView.insertNewlineIgnoringFieldEditor(nil)
      field.stringValue = textView.string
    } else {
      field.stringValue.append("\n")
    }
    resizeTextField()
    return true
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if editingRulerID != nil {
      if commandSelector == #selector(NSResponder.cancelOperation(_:)) { cancelMeasurementEditing(); return true }
      if commandSelector == #selector(NSResponder.insertNewline(_:)) { commitText(); return true }
    }
    if commandSelector == #selector(NSResponder.insertNewline(_:)) {
      if editingStepID == nil && NSApp.currentEvent?.modifierFlags.contains(.command) == true {
        textView.insertNewlineIgnoringFieldEditor(nil)
        (control as? NSTextField)?.stringValue = textView.string
        resizeTextField()
      } else {
        commitText(); window?.makeFirstResponder(self)
      }
      return true
    }
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
      commitText(); session.select(nil); session.tool = .select; window?.makeFirstResponder(self); return true
    }
    return false
  }
  func controlTextDidEndEditing(_ obj: Notification) { commitText() }
  func controlTextDidChange(_ obj: Notification) {
    if let field = textField {
      field.stringValue = currentActiveText(for: field)
    }
    if editingRulerID == nil { resizeTextField() }
  }
  func bubblePlaceholderColor(for mark: AnnotationMark) -> NSColor {
    let isDarkAppearance = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    if mark.color.luminance > 0.65 {
      return NSColor.black.withAlphaComponent(isDarkAppearance ? 0.62 : 0.55)
    }
    return NSColor.white.withAlphaComponent(isDarkAppearance ? 0.88 : 0.82)
  }
  func currentEditingBubble(includePlaceholder: Bool = false) -> AnnotationMark? {
    guard let field = textField, textOrigin != nil, var mark = editingBubbleTemplate else { return nil }
    let text = currentActiveText(for: field)
    let displayText = includePlaceholder && text.isEmpty ? NSLocalizedString("Enter annotation text", comment: "") : text
    let originalRect = mark.textBubbleRect
    let originalAnchor = mark.resolvedTextBubbleTailAnchor
    let originalBase = mark.textBubbleTailBase(in: originalRect, anchor: originalAnchor)
    mark.text = displayText
    if editingTextID == nil {
      mark.color = session.color(for: .text); mark.fontSize = session.fontSize
      let newRect = editingBubbleContentRect(for: mark).insetBy(dx: -mark.fontSize * 0.4, dy: -mark.fontSize * 0.3)
      let base = mark.textBubbleTailBase(in: newRect, anchor: originalAnchor)
      if mark.points.count > 1 { mark.points[1].x += base.x - originalBase.x; mark.points[1].y += base.y - originalBase.y }
    } else if mark.points.count > 1 {
      let newRect = editingBubbleContentRect(for: mark).insetBy(dx: -mark.fontSize * 0.4, dy: -mark.fontSize * 0.3)
      let delta = AnnotationMark.textBubbleEdgeDisplacement(from: originalRect, to: newRect, edge: originalAnchor.edge)
      mark.points[1].x += delta.dx
      mark.points[1].y += delta.dy
    }
    return mark
  }
  func editingBubbleContentRect(for bubble: AnnotationMark) -> CGRect {
    var rect = bubble.textContentRect
    if (textField?.currentEditor() as? NSTextView)?.hasMarkedText() == true,
      let width = editingBubbleContentWidth { rect.size.width = width }
    return rect
  }
  func resizeTextField() {
    guard let field = textField, let font = field.font else { return }
    if (field.currentEditor() as? AnnotationBubbleFieldEditor)?.isUpdatingComposition == true { return }
    if let bubble = currentEditingBubble(includePlaceholder: true) {
      let fg = bubble.color.bubbleForegroundColor
      field.textColor = fg
      (field.currentEditor() as? NSTextView)?.insertionPointColor = fg
      let rect = editingBubbleContentRect(for: bubble), point = viewPoint(rect.origin)
      if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true { editingBubbleContentWidth = rect.width }
      field.setFrameOrigin(CGPoint(x: point.x - 2, y: point.y - 2))
      // Match the renderer's wrapping width, allowing for the native field editor's text insets.
      let width = rect.width * scale + 14
      field.setFrameSize(CGSize(width: max(40, width), height: max(24, rect.height * scale + 8)))
      needsDisplay = true; return
    }
    let text = currentActiveText(for: field)
    let size = ((text + "\n ") as NSString).boundingRect(with: CGSize(width: max(20, field.frame.width - 8), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).size
    field.setFrameSize(CGSize(width: field.frame.width, height: max(30, ceil(size.height) + 8)))
  }
}
