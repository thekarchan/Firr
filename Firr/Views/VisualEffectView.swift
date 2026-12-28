import SwiftUI

struct VisualEffectView: NSViewRepresentable {
  let visualEffectView = NSVisualEffectView()

  var material: NSVisualEffectView.Material = .popover
  var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

  func makeNSView(context: Context) -> NSVisualEffectView {
    return visualEffectView
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {
    visualEffectView.material = material
    visualEffectView.blendingMode = blendingMode
  }
}

@available(macOS 26.0, *)
struct GlassEffectView: NSViewRepresentable {
  let glassEffectView = NSGlassEffectView()

  var style: NSGlassEffectView.Style = .regular

  func makeNSView(context: Context) -> NSGlassEffectView {
    return glassEffectView
  }

  func updateNSView(_ view: NSGlassEffectView, context: Context) {
    glassEffectView.style = style
  }
}

/// Shared panel background that follows the user's translucent glass setting across all Firr windows.
struct FirrPanelBackground: View {
  @Preference(.translucentPanelBackground) private var translucentBackground
  var cornerRadius: CGFloat = 0

  var body: some View {
    Group {
      if translucentBackground {
        if #available(macOS 26.0, *) {
          GlassEffectView()
        } else {
          VisualEffectView(material: .popover, blendingMode: .behindWindow)
        }
      } else {
        Color(nsColor: .windowBackgroundColor)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    .ignoresSafeArea()
  }
}

extension NSWindow {
  @MainActor func applyFirrPanelSurfaceStyle(
    translucent: Bool = Preferences[.translucentPanelBackground],
    transparentTitlebar: Bool = true
  ) {
    if transparentTitlebar {
      titlebarAppearsTransparent = translucent
    }
    isOpaque = !translucent
    backgroundColor = translucent ? .clear : .windowBackgroundColor
  }
}

#Preview {
  VisualEffectView(
    material: .popover,
    blendingMode: .behindWindow
  )
}
