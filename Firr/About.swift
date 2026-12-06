import Cocoa
import SwiftUI

@MainActor final class About {
  var credits: NSAttributedString {
    let attributes: [NSAttributedString.Key: Any] = [
      .foregroundColor: NSColor.labelColor,
      .font: NSFont.systemFont(ofSize: 12, weight: .regular)
    ]
    let credits = NSMutableAttributedString(string: "Based on Maccy by Alex Rodionov\n", attributes: attributes)
    func appendLink(_ title: String, url: URL) {
      credits.append(NSAttributedString(string: title, attributes: attributes.merging([.link: url]) { _, link in link }))
    }
    if let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil) {
      appendLink("GPL-3.0", url: license)
    }
    if let notices = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: nil) {
      credits.append(NSAttributedString(string: " │ ", attributes: attributes))
      appendLink("Third-party notices", url: notices)
    }
    credits.append(NSAttributedString(string: "\n\nIncludes fuse-swift code by Kirollos Risk", attributes: attributes))
    credits.setAlignment(.center, range: NSRange(location: 0, length: credits.length))
    return credits
  }

  @objc
  func openAbout(_ sender: NSMenuItem?) {
    let visible = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
    NSApp.activate(ignoringOtherApps: true)
    NSApp.orderFrontStandardAboutPanel(options: [NSApplication.AboutPanelOptionKey.credits: credits])
    if let window = NSApp.windows.first(where: { $0.isVisible && !visible.contains($0.windowNumber) }) ?? NSApp.keyWindow {
      installIconCard(in: window)
    }
  }

  private func installIconCard(in window: NSWindow) {
    guard let content = window.contentView else { return }
    func descendants(_ view: NSView) -> [NSView] {
      [view] + view.subviews.flatMap(descendants)
    }
    let views = descendants(content)
    guard !views.contains(where: { $0.identifier?.rawValue == "about.iconCard" }),
          let icon = views.compactMap({ $0 as? NSImageView }).first(where: { $0.image != nil }),
          let image = icon.image, let parent = icon.superview else { return }
    let host = NSHostingView(rootView: AboutIconCard(image: image, size: icon.bounds.size))
    host.identifier = NSUserInterfaceItemIdentifier("about.iconCard")
    host.sizingOptions = []
    host.frame = icon.frame
    host.autoresizingMask = icon.autoresizingMask
    // Preserve the system panel's icon layout and all of its text/link views.
    icon.alphaValue = 0
    parent.addSubview(host, positioned: .above, relativeTo: icon)
  }
}

private struct AboutIconCard: View {
  let image: NSImage
  let size: CGSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var pointer = CGPoint.zero
  @State private var isHovering = false
  @State private var isPressed = false

  private var tilt: CGPoint { reduceMotion || !isHovering ? .zero : pointer }
  private var scale: CGFloat { reduceMotion ? 1 : (isPressed ? 0.98 : (isHovering ? 1.045 : 1)) }
  private var spring: Animation { FirrAnimation.snappySpring }

  var body: some View {
    Image(nsImage: image)
      .resizable().scaledToFit()
      .overlay {
        LinearGradient(colors: [.white.opacity(0.65), .white.opacity(0.05), .clear],
          startPoint: UnitPoint(x: 0.2 + tilt.x * 0.2, y: 0.1 + tilt.y * 0.2),
          endPoint: .bottomTrailing)
        .mask(Image(nsImage: image).resizable().scaledToFit())
        .opacity(isHovering ? (isPressed ? 0.10 : 0.22) : 0)
        .allowsHitTesting(false)
      }
    .frame(width: size.width, height: size.height)
    .rotation3DEffect(.degrees(-tilt.y * 7), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
    .rotation3DEffect(.degrees(tilt.x * 7), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
    .scaleEffect(scale)
    .offset(y: reduceMotion ? 0 : (isPressed ? 0.5 : (isHovering ? -2 : 0)))
    .frame(width: size.width, height: size.height)
    .contentShape(Rectangle())
    .onContinuousHover { phase in
      switch phase {
      case .active(let location):
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : spring) {
          isHovering = true
          updatePointer(location)
        }
      case .ended: reset()
      }
    }
    .gesture(DragGesture(minimumDistance: 0)
      .onChanged { value in
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.12)) {
          isHovering = true
          isPressed = true
          updatePointer(value.location)
        }
      }
      .onEnded { _ in
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : spring) { isPressed = false }
      })
    .onDisappear { pointer = .zero; isHovering = false; isPressed = false }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in reset() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in reset() }
    .accessibilityHidden(true)
  }

  private func updatePointer(_ location: CGPoint) {
    pointer = CGPoint(x: min(1, max(-1, location.x / max(1, size.width) * 2 - 1)),
                      y: min(1, max(-1, location.y / max(1, size.height) * 2 - 1)))
  }

  private func reset() {
    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : spring) {
      pointer = .zero
      isHovering = false
      isPressed = false
    }
  }
}
