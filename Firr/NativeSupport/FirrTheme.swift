import AppKit
import SwiftUI

nonisolated enum AppAppearance: String, CaseIterable, Identifiable, CustomStringConvertible, Preferences.Serializable {
  case system
  case light
  case dark

  var id: Self { self }

  var description: String {
    switch self {
    case .system:
      return NSLocalizedString("AppearanceSystem", tableName: "AppearanceSettings", comment: "")
    case .light:
      return NSLocalizedString("AppearanceLight", tableName: "AppearanceSettings", comment: "")
    case .dark:
      return NSLocalizedString("AppearanceDark", tableName: "AppearanceSettings", comment: "")
    }
  }

  var nsAppearance: NSAppearance? {
    switch self {
    case .system:
      return nil
    case .light:
      return NSAppearance(named: .aqua)
    case .dark:
      return NSAppearance(named: .darkAqua)
    }
  }

  @MainActor
  func apply(to application: NSApplication? = NSApp) {
    application?.appearance = nsAppearance
  }
}

/// The charcoal and off-white pair used by AppIcon.icon, inverted for dark appearance.
@MainActor enum FirrTheme {
  static let nativeAccent = NSColor(name: "FirrAccent") { appearance in
    let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    return NSColor(srgbRed: dark ? 248 / 255 : 32 / 255,
                   green: dark ? 248 / 255 : 32 / 255,
                   blue: dark ? 248 / 255 : 32 / 255, alpha: 1)
  }
  static let nativeOnAccent = NSColor(name: "FirrOnAccent") { appearance in
    let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    return NSColor(srgbRed: dark ? 32 / 255 : 248 / 255,
                   green: dark ? 32 / 255 : 248 / 255,
                   blue: dark ? 32 / 255 : 248 / 255, alpha: 1)
  }
  // List selection stays neutral instead of using the inverted accent pair.
  static let nativeSelectionBackground = NSColor(name: "FirrSelectionBackground") { appearance in
    let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let component = (dark ? 52.0 : 230.0) / 255
    return NSColor(srgbRed: component, green: component, blue: component, alpha: 1)
  }
  static let accent = Color(nsColor: nativeAccent)
  static let onAccent = Color(nsColor: nativeOnAccent)
  static let selectionBackground = Color(nsColor: nativeSelectionBackground)
}

extension View {
  func firrTheme() -> some View {
    tint(FirrTheme.accent)
      .accentColor(FirrTheme.accent)
      .progressViewStyle(.fastSpinner)
  }
}

/// Central design tokens for UI animations, keeping transitions snappy (<= 180ms),
/// using custom ease-out curves instead of ease-in for immediate feedback.
@MainActor enum FirrAnimation {
  /// Standard duration for UI micro-interactions, panel transitions, and reveals (180ms).
  static let defaultDuration: Double = 0.18
  /// Quick interaction duration for tight toggles and state changes (150ms).
  static let quickDuration: Double = 0.15

  /// Custom ease-out curve control points: (0.16, 1.0, 0.3, 1.0) - fast start with smooth landing.
  static let easeOutControlPoints = (c0x: 0.16, c0y: 1.0, c1x: 0.3, c1y: 1.0)

  /// Snappy ease-out animation (180ms) providing instant feedback without ease-in lag.
  static var snappy: Animation {
    .timingCurve(easeOutControlPoints.c0x,
                 easeOutControlPoints.c0y,
                 easeOutControlPoints.c1x,
                 easeOutControlPoints.c1y,
                 duration: defaultDuration)
  }

  /// Quick snappy ease-out animation (150ms).
  static var quickSnappy: Animation {
    .timingCurve(easeOutControlPoints.c0x,
                 easeOutControlPoints.c0y,
                 easeOutControlPoints.c1x,
                 easeOutControlPoints.c1y,
                 duration: quickDuration)
  }

  /// Snappy spring animation with 180ms duration and crisp damping.
  static var snappySpring: Animation {
    .spring(duration: defaultDuration, bounce: 0.15)
  }

  /// AppKit / CoreAnimation CAMediaTimingFunction using the custom ease-out curve.
  static var customEaseOutMedia: CAMediaTimingFunction {
    CAMediaTimingFunction(controlPoints: Float(easeOutControlPoints.c0x),
                                         Float(easeOutControlPoints.c0y),
                                         Float(easeOutControlPoints.c1x),
                                         Float(easeOutControlPoints.c1y))
  }
}

extension Animation {
  static var snappyFirr: Animation { FirrAnimation.snappy }
  static var quickSnappyFirr: Animation { FirrAnimation.quickSnappy }
}

/// An energetic, fast-spinning loading indicator (~0.55s per revolution) that makes
/// operations feel significantly faster than the default ~1.1s system progress indicator.
struct FastSpinner: View {
  var size: CGFloat?
  var color: Color = .secondary
  var speed: Double = 0.55

  @Environment(\.controlSize) private var controlSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isSpinning = false

  init(size: CGFloat? = nil, color: Color = .secondary, speed: Double = 0.55) {
    self.size = size
    self.color = color
    self.speed = speed
  }

  private var resolvedSize: CGFloat {
    if let size { return size }
    switch controlSize {
    case .mini: return 12
    case .small: return 14
    case .regular: return 18
    case .large, .extraLarge: return 24
    @unknown default: return 14
    }
  }

  private let rayCount = 8

  var body: some View {
    ZStack {
      ForEach(0..<rayCount, id: \.self) { i in
        RoundedRectangle(cornerRadius: 1)
          .fill(color.opacity(0.18 + 0.82 * Double(i + 1) / Double(rayCount)))
          .frame(width: max(1.5, resolvedSize * 0.12), height: resolvedSize * 0.28)
          .offset(y: -resolvedSize * 0.32)
          .rotationEffect(.degrees(Double(i) * (360.0 / Double(rayCount))))
      }
    }
    .frame(width: resolvedSize, height: resolvedSize)
    .rotationEffect(.degrees(isSpinning ? 360 : 0))
    .animation(
      reduceMotion
        ? .linear(duration: 1.1).repeatForever(autoreverses: false)
        : .linear(duration: speed).repeatForever(autoreverses: false),
      value: isSpinning
    )
    .onAppear {
      isSpinning = true
    }
    .onDisappear {
      isSpinning = false
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("Loading…"))
  }
}

/// ProgressViewStyle using FastSpinner for indeterminate progress indicators.
struct FastSpinnerProgressViewStyle: ProgressViewStyle {
  var speed: Double = 0.55

  init(speed: Double = 0.55) {
    self.speed = speed
  }

  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 6) {
      FastSpinner(speed: speed)
      configuration.label
    }
  }
}

extension ProgressViewStyle where Self == FastSpinnerProgressViewStyle {
  static var fastSpinner: FastSpinnerProgressViewStyle {
    FastSpinnerProgressViewStyle()
  }
  static func fastSpinner(speed: Double = 0.55) -> FastSpinnerProgressViewStyle {
    FastSpinnerProgressViewStyle(speed: speed)
  }
}

struct FirrLogoBadge: View {
  var body: some View {
    Image("FirrLogo")
      .renderingMode(.template)
      .resizable().scaledToFit().frame(width: 20, height: 20)
      .foregroundStyle(FirrTheme.onAccent)
      .padding(4)
      .background(FirrTheme.accent, in: RoundedRectangle(cornerRadius: 8))
      .accessibilityHidden(true)
  }
}
