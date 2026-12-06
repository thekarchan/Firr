import AppKit.NSEvent

enum HistoryItemAction {
  case unknown
  case copy
  case paste
  case pasteWithoutFormatting

  init(_ modifierFlags: NSEvent.ModifierFlags) {  // swiftlint:disable:this cyclomatic_complexity
    switch modifierFlags {
    case .command where !Preferences[.pasteByDefault]:
      self = .copy
    case .command where Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      self = .paste
    case .command where Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      self = .pasteWithoutFormatting
    case .option where !Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      self = .paste
    case .option where !Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      self = .pasteWithoutFormatting
    case .option where Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      self = .copy
    case .option where Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      self = .copy
    case [.option, .shift] where !Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      self = .pasteWithoutFormatting
    case [.option, .shift] where !Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      self = .paste
    case [.command, .shift] where Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      self = .pasteWithoutFormatting
    case [.command, .shift] where Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      self = .paste
    default:
      self = .unknown
    }
  }

  var modifierFlags: NSEvent.ModifierFlags {
    switch self {
    case .copy where !Preferences[.pasteByDefault]:
      return .command
    case .paste where Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      return .command
    case .pasteWithoutFormatting where Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      return .command
    case .paste where !Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      return .option
    case .pasteWithoutFormatting where !Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      return .option
    case .copy where Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      return .option
    case .copy where Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      return .option
    case .pasteWithoutFormatting where !Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      return [.option, .shift]
    case .paste where !Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      return [.option, .shift]
    case .pasteWithoutFormatting where Preferences[.pasteByDefault] && !Preferences[.removeFormattingByDefault]:
      return [.command, .shift]
    case .paste where Preferences[.pasteByDefault] && Preferences[.removeFormattingByDefault]:
      return [.command, .shift]
    default:
      return []
    }
  }
}
