import ServiceManagement
import SwiftUI

struct StartupHomeView: View {
  let initialLaunchAtLogin: Bool
  let onLaunchAtLoginToggled: ((Bool) -> Void)?
  let onFinish: (_ revealMenuBar: Bool) -> Void

  @State private var launchAtLogin: Bool

  init(
    initialLaunchAtLogin: Bool = false,
    onLaunchAtLoginToggled: ((Bool) -> Void)? = nil,
    onFinish: @escaping (_ revealMenuBar: Bool) -> Void
  ) {
    self.initialLaunchAtLogin = initialLaunchAtLogin
    self.onLaunchAtLoginToggled = onLaunchAtLoginToggled
    self.onFinish = onFinish
    _launchAtLogin = State(initialValue: initialLaunchAtLogin)
  }

  var body: some View {
    VStack(spacing: 22) {
      headerSection
      launchAtLoginCard
      featureBadges
      Spacer(minLength: 0)
      footerSection
    }
    .padding(.horizontal, 28)
    .padding(.top, 34)
    .padding(.bottom, 24)
    .frame(width: 460, height: 410)
    .firrTheme()
    .background {
      VisualEffectView(material: .underWindowBackground, blendingMode: .behindWindow)
        .ignoresSafeArea()
    }
    .onAppear {
      if !AppEnvironment.current.isTesting {
        launchAtLogin = SMAppService.mainApp.status == .enabled
      }
    }
  }

  // MARK: - Header & Hero Branding

  private var headerSection: some View {
    VStack(spacing: 8) {
      if let icon = NSApp.applicationIconImage {
        Image(nsImage: icon)
          .resizable()
          .scaledToFit()
          .frame(width: 60, height: 60)
          .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 4)
      } else {
        FirrLogoBadge()
      }

      Text("Firr")
        .font(.system(size: 24, weight: .bold, design: .rounded))
        .foregroundStyle(.primary)

      Text(LocalizedStringKey("Minimalist clipboard history and instant capture"))
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
  }

  // MARK: - Launch at Login Featured Card

  private var launchAtLoginCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 12) {
        Image(systemName: "wand.and.rays.inverse")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(FirrTheme.accent)
          .frame(width: 34, height: 34)
          .background(FirrTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

        VStack(alignment: .leading, spacing: 2) {
          Text(LocalizedStringKey("Launch at login"))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)

          Text(LocalizedStringKey("Runs silently in the background, ready whenever you need it."))
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: 8)

        if launchAtLogin {
          HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(FirrTheme.accent)
            Text(LocalizedStringKey("Enabled"))
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(.primary)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(FirrTheme.accent.opacity(0.10), in: Capsule())
          .transition(.scale(scale: 0.85).combined(with: .opacity))
        } else {
          Button {
            setLaunchAtLogin(true)
          } label: {
            Text(LocalizedStringKey("Enable"))
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(FirrTheme.onAccent)
              .padding(.horizontal, 14)
              .padding(.vertical, 5)
              .background(FirrTheme.accent, in: Capsule())
          }
          .buttonStyle(StartupActionButtonStyle(pointerCursor: true))
          .transition(.scale(scale: 0.85).combined(with: .opacity))
        }
      }

      if launchAtLogin {
        Text(LocalizedStringKey("Firr will start silently in the menu bar on login."))
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .padding(.leading, 46)
          .transition(.opacity)
      }
    }
    .padding(14)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    .overlay(
      RoundedRectangle(cornerRadius: 12)
        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
    )
  }

  // MARK: - Micro Feature Badges

  private var featureBadges: some View {
    HStack(spacing: 8) {
      featureBadge(icon: "doc.on.clipboard", title: "Clipboard History", subtitle: "⇧⌘V")
      featureBadge(icon: "camera.viewfinder", title: "Screen Capture", subtitle: "⌥C")
      featureBadge(icon: "lock.shield", title: "100% Local", subtitle: "On-device")
    }
  }

  private func featureBadge(icon: String, title: String, subtitle: String) -> some View {
    HStack(spacing: 7) {
      Image(systemName: icon)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(FirrTheme.accent)
        .frame(width: 16)
      VStack(alignment: .leading, spacing: 2) {
        Text(LocalizedStringKey(title))
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .minimumScaleFactor(0.82)
        Text(LocalizedStringKey(subtitle))
          .font(.system(size: 9.5, weight: .medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    .overlay(
      RoundedRectangle(cornerRadius: 8)
        .stroke(Color.primary.opacity(0.06), lineWidth: 1)
    )
  }

  // MARK: - Footer

  private var footerSection: some View {
    HStack(spacing: 12) {
      Button {
        onFinish(false)
      } label: {
        Text(LocalizedStringKey("Later"))
          .font(.system(size: 12.5))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
      }
      .buttonStyle(.plain)

      Spacer()

      Button {
        onFinish(true)
      } label: {
        HStack(spacing: 6) {
          Text(LocalizedStringKey("Try Firr"))
            .font(.system(size: 12.5, weight: .semibold))
          Image(systemName: "arrow.right")
            .font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(FirrTheme.onAccent)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(FirrTheme.accent, in: RoundedRectangle(cornerRadius: 8))
      }
      .buttonStyle(StartupActionButtonStyle())
      .keyboardShortcut(.defaultAction)
    }
  }

  // MARK: - Actions

  private func setLaunchAtLogin(_ enabled: Bool) {
    withAnimation(FirrAnimation.snappySpring) {
      launchAtLogin = enabled
    }
    onLaunchAtLoginToggled?(enabled)
  }
}

// MARK: - Button Style

private struct StartupActionButtonStyle: ButtonStyle {
  var pointerCursor: Bool = false
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? 0.75 : (isHovered ? 0.9 : 1.0))
      .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
      .onHover { hovered in
        isHovered = hovered
        if pointerCursor {
          if hovered {
            NSCursor.pointingHand.set()
          } else {
            NSCursor.arrow.set()
          }
        }
      }
      .onDisappear {
        if pointerCursor && isHovered {
          NSCursor.arrow.set()
        }
      }
  }
}
