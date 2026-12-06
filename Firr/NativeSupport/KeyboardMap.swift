import AppKit
import Carbon

nonisolated struct Key: Hashable, Sendable {
  let rawValue: Int
  var QWERTYKeyCode: CGKeyCode { CGKeyCode(rawValue) }
  init?(QWERTYKeyCode: Int) {
    guard (0...127).contains(QWERTYKeyCode) else { return nil }
    rawValue = QWERTYKeyCode
  }
  init?(character: String, virtualKeyCode: Int?) {
    guard let code = Self.characters[character.lowercased()] ?? virtualKeyCode else { return nil }
    rawValue = code
  }
  private init(_ code: Int) { rawValue = code }
  static let characters: [String: Int] = [
    "a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,
    "q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,"4":21,
    "6":22,"5":23,"=":24,"9":25,"7":26,"-":27,"8":28,"0":29,
    "]":30,"o":31,"u":32,"[":33,"i":34,"p":35,"l":37,"j":38,"'":39,"k":40,
    ";":41,"\\":42,",":43,"/":44,"n":45,"m":46,".":47," ":49,"`":50
  ]
  static let one=Key(18), two=Key(19), three=Key(20), four=Key(21), five=Key(23), six=Key(22)
  static let seven=Key(26), eight=Key(28), nine=Key(25), zero=Key(29)
  static let a=Key(0), s=Key(1), d=Key(2), f=Key(3), h=Key(4), g=Key(5), z=Key(6), x=Key(7)
  static let c=Key(8), v=Key(9), b=Key(11), q=Key(12), w=Key(13), e=Key(14), r=Key(15)
  static let y=Key(16), t=Key(17), o=Key(31), u=Key(32), i=Key(34), p=Key(35), l=Key(37)
  static let j=Key(38), k=Key(40), n=Key(45), m=Key(46), comma=Key(43), space=Key(49)
  static let `return`=Key(36), legacyEnter=Key(52), keypadEnter=Key(76), tab=Key(48), delete=Key(51), escape=Key(53)
  static let upArrow=Key(126), downArrow=Key(125), leftArrow=Key(123), rightArrow=Key(124)
  static let pageUp=Key(116), pageDown=Key(121), home=Key(115), end=Key(119)
}

@MainActor final class KeyboardMap {
  static let shared = KeyboardMap()
  enum Modifiers { case cocoa(NSEvent.ModifierFlags) }

  func key(for code: Int) -> Key? {
    if let character = character(for: code, modifiers: .cocoa([])),
       let key = Key(character: character, virtualKeyCode: nil) { return key }
    if let character = currentASCIICapableCharacter(for: code, modifiers: .cocoa([])),
       let key = Key(character: character, virtualKeyCode: nil) { return key }
    return Key(QWERTYKeyCode: code)
  }
  func keyCode(for key: Key) -> CGKeyCode {
    guard let character = Key.characters.first(where: { $0.value == key.rawValue })?.key else {
      return key.QWERTYKeyCode
    }
    let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
    for code in 0..<128 where translate(code, source: source, modifiers: .cocoa([]))?.lowercased() == character {
      return CGKeyCode(code)
    }
    return key.QWERTYKeyCode
  }
  func character(for code: Int, modifiers: Modifiers) -> String? {
    translate(code, source: TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue(), modifiers: modifiers)
  }
  func currentASCIICapableCharacter(for code: Int, modifiers: Modifiers) -> String? {
    translate(code, source: TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue(), modifiers: modifiers)
  }
  private func translate(_ code: Int, source: TISInputSource, modifiers: Modifiers) -> String? {
    guard let value = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(value).takeUnretainedValue()
    guard let bytes = CFDataGetBytePtr(data) else { return nil }
    let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
    let flags: NSEvent.ModifierFlags
    switch modifiers { case .cocoa(let value): flags = value }
    var deadKeyState: UInt32 = 0
    var count = 0
    var characters = [UniChar](repeating: 0, count: 8)
    let carbonFlags = UInt32(flags.rawValue >> 16)
    let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), carbonFlags,
                                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                &deadKeyState, characters.count, &count, &characters)
    guard status == noErr, count > 0 else { return nil }
    return String(utf16CodeUnits: characters, count: count)
  }
}

extension NSMenuItem {
  var key: Key? { Key(character: keyEquivalent, virtualKeyCode: nil) }
}
