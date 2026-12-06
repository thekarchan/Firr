import ServiceManagement
import SwiftUI

struct SetupGuideView: View {
  let finish: (_ revealMenuBar: Bool) -> Void
  @State private var step = 0
  @State private var screenAllowed = CapturePermission.isGranted
  @State private var pasteAllowed = Accessibility.isGranted
  @State private var launchAtLogin = true

  private let totalSteps = 3

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      header

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 20) {
          switch step {
          case 0: welcome
          case 1: permissions
          default: shortcuts
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      footer
    }
    .padding(28)
    .frame(width: 650, height: 580)
    .firrTheme()
    .onAppear {
      refreshPermissions()
      if !AppEnvironment.current.isTesting {
        launchAtLogin = SMAppService.mainApp.status == .enabled || !Preferences[.setupGuideSeen]
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      refreshPermissions()
    }
  }

  // MARK: - Header

  private var header: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Firr")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.primary)
        Spacer()
        Text(String(format: NSLocalizedString("Step %lld of %lld", comment: ""), step + 1, totalSteps))
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }

      HStack(spacing: 12) {
        stepIndicator(index: 0, title: "Install")
        stepIndicator(index: 1, title: "Permissions")
        stepIndicator(index: 2, title: "Ready")
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("Setup progress"))
      .accessibilityValue(Text("\(step + 1) / \(totalSteps)"))
    }
  }

  private func stepIndicator(index: Int, title: String) -> some View {
    Button {
      withAnimation(FirrAnimation.quickSnappy) { step = index }
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        Capsule()
          .fill(index <= step ? FirrTheme.accent : Color.secondary.opacity(0.2))
          .frame(height: 3)
        Text(LocalizedStringKey(title))
          .font(.caption)
          .fontWeight(index == step ? .bold : .regular)
          .foregroundStyle(index == step ? Color.primary : Color.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .buttonStyle(.plain)
  }

  // MARK: - Step 1: Welcome

  private var welcome: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Copy, capture, annotate.")
          .font(.title2.bold())
          .foregroundStyle(.primary)
        Text("Firr processes your history and images on this Mac. No account, cloud upload or telemetry is required.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      VStack(spacing: 14) {
        featureRow(
          icon: "doc.on.clipboard",
          title: "Clipboard history",
          detail: "Find copied text and images in your clipboard history."
        )
        Divider().opacity(0.4)
        featureRow(
          icon: "camera.viewfinder",
          title: "Capture a region, a screen or a window, then edit or save it.",
          detail: ""
        )
        Divider().opacity(0.4)
        featureRow(
          icon: "text.viewfinder",
          title: "Copy text from images with on-device recognition.",
          detail: ""
        )
      }
      .padding(18)
      .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

      Text("Use the Firr menu bar icon to open history. Press ⌘Q to quit.")
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func featureRow(icon: String, title: String, detail: String) -> some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: icon)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(FirrTheme.accent)
        .frame(width: 32, height: 32)
        .background(FirrTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

      VStack(alignment: .leading, spacing: 3) {
        Text(LocalizedStringKey(title))
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
          .fixedSize(horizontal: false, vertical: true)
        if !detail.isEmpty {
          Text(LocalizedStringKey(detail))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer()
    }
  }

  // MARK: - Step 2: Permissions (Matching target design)

  private var permissions: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Choose your permissions")
          .font(.title2.bold())
          .foregroundStyle(.primary)
        Text("You can finish setup now and grant access when you first use a feature.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      VStack(spacing: 14) {
        screenRecordingCard
        accessibilityCard
      }
    }
  }

  private var screenRecordingCard: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        Image(systemName: "display")
          .font(.system(size: 15))
          .foregroundStyle(.secondary)
        Text("Screen recording")
          .font(.body.weight(.semibold))
          .foregroundStyle(.primary)

        if screenAllowed {
          badge(text: "Granted", color: .green)
        } else {
          badge(text: "Required", color: .orange)
        }
        Spacer()
      }

      (Text("Used only for screenshots and on-screen text. ")
        + Text("Firr does not record video.").bold().foregroundColor(.primary))
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

      HStack(spacing: 16) {
        Button {
          CapturePermission.requestAccess()
          refreshPermissions()
        } label: {
          Text("Allow screen recording")
            .font(.subheadline.weight(.medium))
        }
        .buttonStyle(CardActionButtonStyle())
        .disabled(screenAllowed)
        .opacity(screenAllowed ? 0.45 : 1.0)

        Button {
          CapturePermission.openSettings()
        } label: {
          Text("Open System Settings")
            .font(.subheadline)
        }
        .buttonStyle(TextLinkButtonStyle())
      }
    }
    .padding(18)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
  }

  private var accessibilityCard: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        Image(systemName: "doc.on.clipboard")
          .font(.system(size: 15))
          .foregroundStyle(.secondary)
        Text("Automatic paste")
          .font(.body.weight(.semibold))
          .foregroundStyle(.primary)

        if pasteAllowed {
          badge(text: "Granted", color: .green)
        } else {
          badge(text: "Optional", color: .secondary)
        }
        Spacer()
      }

      Text("Needs Accessibility access, which macOS only grants manually. Clipboard history and screenshots work without it.")
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

      HStack {
        Button {
          Accessibility.openSettings()
        } label: {
          Text("Open Accessibility Settings")
            .font(.subheadline.weight(.medium))
        }
        .buttonStyle(CardActionButtonStyle())
      }
    }
    .padding(18)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
  }

  private func badge(text: String, color: Color) -> some View {
    Text(LocalizedStringKey(text))
      .font(.caption2.weight(.semibold))
      .foregroundStyle(color)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(color.opacity(0.18), in: Capsule())
  }

  // MARK: - Step 3: Shortcuts

  private var shortcuts: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Make it yours")
          .font(.title2.bold())
          .foregroundStyle(.primary)
        Text("Press Escape to cancel recording or Delete to clear a shortcut. Screen and window shortcuts start unassigned.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      VStack(spacing: 10) {
        shortcutRow("Clipboard history", name: .popup)
        Divider().opacity(0.4)
        shortcutRow("Capture region", name: .captureRegion)
        shortcutRow("Capture current screen", name: .captureScreen)
        shortcutRow("Capture window", name: .captureWindow)
        Divider().opacity(0.4)
        shortcutRow("Recognize region", name: .recognizeRegion)
      }
      .padding(18)
      .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

      startupCard

      Text("Change capture output, language and module switches in Settings → Capture & OCR.")
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var startupCard: some View {
    HStack(alignment: .center, spacing: 14) {
      Image(systemName: "power")
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(FirrTheme.accent)
        .frame(width: 32, height: 32)
        .background(FirrTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

      VStack(alignment: .leading, spacing: 2) {
        Text("Launch at login")
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
        Text("Automatically starts Firr whenever you log in to your Mac.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      Spacer()

      Toggle("", isOn: $launchAtLogin)
        .labelsHidden()
        .toggleStyle(.switch)
    }
    .padding(14)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
  }

  private func shortcutRow(_ title: String, name: HotKeys.Name) -> some View {
    HStack {
      Text(LocalizedStringKey(title))
        .font(.body)
        .foregroundStyle(.primary)
      Spacer()
      HotKeys.Recorder(for: name)
        .accessibilityLabel(Text(LocalizedStringKey(title)))
    }
  }

  // MARK: - Footer

  private var footer: some View {
    VStack(spacing: 14) {
      Divider().opacity(0.4)

      HStack {
        Button {
          finish(false)
        } label: {
          Text("Later")
            .font(.body)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)

        Spacer()

        if step > 0 {
          Button {
            withAnimation(FirrAnimation.quickSnappy) { step -= 1 }
          } label: {
            Text("Back")
          }
          .buttonStyle(SecondaryNavigationButtonStyle())
        }

        Button {
          if step == totalSteps - 1 {
            completeSetup()
          } else {
            withAnimation(FirrAnimation.quickSnappy) { step += 1 }
          }
        } label: {
          Text(LocalizedStringKey(step == totalSteps - 1 ? "Start using Firr" : "Continue"))
        }
        .buttonStyle(PrimaryNavigationButtonStyle())
        .keyboardShortcut(.defaultAction)
      }
    }
  }

  private func completeSetup() {
    if !AppEnvironment.current.isTesting {
      if launchAtLogin {
        if SMAppService.mainApp.status != .enabled {
          try? SMAppService.mainApp.register()
        }
      } else {
        if SMAppService.mainApp.status == .enabled {
          Task { try? await SMAppService.mainApp.unregister() }
        }
      }
    }
    finish(true)
  }

  private func refreshPermissions() {
    screenAllowed = CapturePermission.isGranted
    pasteAllowed = Accessibility.isGranted
  }
}

// MARK: - Custom Button Styles

private struct CardActionButtonStyle: ButtonStyle {
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(FirrTheme.accent)
      .padding(.horizontal, 14)
      .padding(.vertical, 7)
      .background(FirrTheme.accent.opacity(configuration.isPressed ? 0.28 : (isHovered ? 0.22 : 0.15)), in: RoundedRectangle(cornerRadius: 8))
      .onHover { isHovered = $0 }
  }
}

private struct TextLinkButtonStyle: ButtonStyle {
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(isHovered ? Color.primary : Color.secondary)
      .padding(.vertical, 7)
      .onHover { isHovered = $0 }
  }
}

private struct SecondaryNavigationButtonStyle: ButtonStyle {
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.body.weight(.medium))
      .foregroundStyle(.primary)
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .background(Color.primary.opacity(configuration.isPressed ? 0.16 : (isHovered ? 0.12 : 0.08)), in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12), lineWidth: 1))
      .onHover { isHovered = $0 }
  }
}

private struct PrimaryNavigationButtonStyle: ButtonStyle {
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.body.weight(.semibold))
      .foregroundStyle(FirrTheme.onAccent)
      .padding(.horizontal, 20)
      .padding(.vertical, 8)
      .background(FirrTheme.accent.opacity(configuration.isPressed ? 0.8 : (isHovered ? 0.9 : 1.0)), in: RoundedRectangle(cornerRadius: 8))
      .onHover { isHovered = $0 }
  }
}
