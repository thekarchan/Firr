
extension HotKeys.Name {
  static let pickColor = Self("firr.pickColor", initial: HotKeys.Shortcut(.p, modifiers: [.command, .control, .option]))
  static let captureScroll = Self("firr.captureScroll", initial: HotKeys.Shortcut(.x, modifiers: [.command, .control, .option]))
  static let captureScreen = Self("firr.captureScreen", initial: HotKeys.Shortcut(.s, modifiers: [.command, .control, .option]))
  static let captureWindow = Self("firr.captureWindow", initial: HotKeys.Shortcut(.w, modifiers: [.command, .control, .option]))
  static let captureRepeat = Self("firr.captureRepeat")
  static let captureRegion = Self("firr.captureRegion", initial: HotKeys.Shortcut(.a, modifiers: [.command, .control, .option]))
  static let recognizeRegion = Self("firr.recognizeRegion", initial: HotKeys.Shortcut(.o, modifiers: [.command, .control, .option]))
  static let translateRegion = Self("firr.translateRegion", initial: HotKeys.Shortcut(.t, modifiers: [.command, .control, .option]))
  static let popup = Self("popup", initial: HotKeys.Shortcut(.c, modifiers: [.command, .shift]))
  static let pin = Self("pin", initial: HotKeys.Shortcut(.p, modifiers: [.option]))
  static let delete = Self("delete", initial: HotKeys.Shortcut(.delete, modifiers: [.option]))
  static let togglePreview = Self("togglePreview", initial: HotKeys.Shortcut(.space, modifiers: [.control]))
}
