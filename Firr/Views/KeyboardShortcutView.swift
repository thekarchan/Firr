import SwiftUI

struct KeyboardShortcutView: View {
  var shortcut: KeyShortcut?

  var modifiers: String {
    guard let shortcut, !character.isEmpty else { return "" }
    return shortcut.modifierFlags.description
  }

  var character: String {
    return shortcut?.keyLabel ?? ""
  }

  var body: some View {
    HStack(spacing: 1) {
      ForEach(Array(modifiers.unicodeScalars), id: \.self) { scalar in
          Text(String(scalar))
      }
      Text(character)
        .frame(minWidth: 12, alignment: .center)
        .fixedSize(horizontal: true, vertical: false)
    }
    .lineLimit(1)
    .opacity(character.isEmpty ? 0 : 0.7)
  }
}

#Preview {
  List {
    KeyboardShortcutView(shortcut: KeyShortcut(key: .a, modifierFlags: [.command]))
    KeyboardShortcutView(shortcut: KeyShortcut(key: .w))
    KeyboardShortcutView(shortcut: KeyShortcut(key: .one, modifierFlags: [.command]))
    KeyboardShortcutView(shortcut: KeyShortcut(key: .two, modifierFlags: [.command]))
    KeyboardShortcutView()

    KeyboardShortcutView(shortcut: KeyShortcut(key: .delete, modifierFlags: [.command, .option, .control, .shift]))
    KeyboardShortcutView(shortcut: KeyShortcut(key: .c, modifierFlags: [.command, .option]))
  }
}
