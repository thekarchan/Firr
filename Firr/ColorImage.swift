import AppKit

class ColorImage {
  private static func parse(_ string: String) -> NSColor? {
    var value = string.hasPrefix("#") ? String(string.dropFirst()) : string
    guard [3, 4, 6, 8].contains(value.count), value.unicodeScalars.allSatisfy({
      CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
    }) else { return nil }
    if value.count <= 4 { value = value.map { "\($0)\($0)" }.joined() }
    guard let hex = UInt64(value, radix: 16) else { return nil }
    let hasAlpha = value.count == 8
    let rgb = hasAlpha ? hex >> 8 : hex
    return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                   green: CGFloat((rgb >> 8) & 255) / 255,
                   blue: CGFloat(rgb & 255) / 255,
                   alpha: hasAlpha ? CGFloat(hex & 255) / 255 : 1)
  }

  static func from(_ colorHex: String) -> NSImage? {
    guard let color = parse(colorHex) else {
      return nil
    }

    let image = NSImage(size: NSSize(width: 12, height: 12))
    image.lockFocus()
    color.drawSwatch(in: NSRect(x: 0, y: 0, width: 12, height: 12))
    image.unlockFocus()

    return image
  }
}
