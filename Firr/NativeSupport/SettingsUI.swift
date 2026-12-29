import AppKit
import SwiftUI

/// Native settings composition, independent from the feature services.
@MainActor enum SettingsUI {
  nonisolated struct PaneIdentifier: Hashable, Sendable {
    let rawValue: String
    init(_ rawValue: String) { self.rawValue = rawValue }
  }
  struct Pane: Identifiable {
    var id: PaneIdentifier { identifier }
    let identifier: PaneIdentifier
    let title: String
    let toolbarIcon: NSImage
    let content: () -> AnyView
    init<Content: View>(identifier: PaneIdentifier, title: String, toolbarIcon: NSImage,
                        @ViewBuilder content: @escaping () -> Content) {
      self.identifier = identifier
      self.title = title
      self.toolbarIcon = toolbarIcon
      self.content = { AnyView(content()) }
    }
  }
  static func standardPanes() -> [Pane] {
    let generalTitle = NSLocalizedString("Title", tableName: "GeneralSettings", comment: "")
    let storageTitle = NSLocalizedString("Title", tableName: "StorageSettings", comment: "")
    let appearanceTitle = NSLocalizedString("Title", tableName: "AppearanceSettings", comment: "")
    let ignoreTitle = NSLocalizedString("Title", tableName: "IgnoreSettings", comment: "")
    let advancedTitle = NSLocalizedString("Title", tableName: "AdvancedSettings", comment: "")
    let toolbarTitles = [generalTitle, storageTitle, appearanceTitle, ignoreTitle, advancedTitle]
    let titleAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
    let titleWidth = toolbarTitles.reduce(CGFloat.zero) {
      $0 + ($1 as NSString).size(withAttributes: titleAttributes).width
    }
    let toolbarItemSpacing: CGFloat = 24
    let toolbarEdgeSpacing: CGFloat = 40
    let toolbarWidth = titleWidth + CGFloat(toolbarTitles.count) * toolbarItemSpacing + toolbarEdgeSpacing
    let minimumWidth = max(500, ceil(toolbarWidth))
    return [
      SettingsUI.Pane(identifier: SettingsUI.PaneIdentifier("modules"),
                      title: NSLocalizedString("Capture & OCR", comment: ""),
                      toolbarIcon: NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil)!) {
        ModulesSettingsPane()
          .frame(minWidth: minimumWidth)
      },
      SettingsUI.Pane(
        identifier: SettingsUI.PaneIdentifier.general,
        title: generalTitle,
        toolbarIcon: NSImage.gearshape!
      ) {
        GeneralSettingsPane()
          .frame(minWidth: minimumWidth)
      },
      SettingsUI.Pane(
        identifier: SettingsUI.PaneIdentifier.storage,
        title: storageTitle,
        toolbarIcon: NSImage.externaldrive!
      ) {
        StorageSettingsPane()
          .frame(minWidth: minimumWidth)
      },
      SettingsUI.Pane(
        identifier: SettingsUI.PaneIdentifier.appearance,
        title: appearanceTitle,
        toolbarIcon: NSImage.paintpalette!
      ) {
        AppearanceSettingsPane()
          .frame(minWidth: minimumWidth)
      },
      SettingsUI.Pane(
        identifier: SettingsUI.PaneIdentifier.ignore,
        title: ignoreTitle,
        toolbarIcon: NSImage.nosign!
      ) {
        IgnoreSettingsPane()
          .frame(minWidth: minimumWidth)
      },
      SettingsUI.Pane(
        identifier: SettingsUI.PaneIdentifier.advanced,
        title: advancedTitle,
        toolbarIcon: NSImage.gearshape2!
      ) {
        AdvancedSettingsPane()
          .frame(minWidth: minimumWidth)
      }
    ]
  }

  struct Container<Content: View>: View {
    let contentWidth: CGFloat
    let content: Content
    init(contentWidth: CGFloat = 540, @ViewBuilder content: () -> Content) {
      self.contentWidth = contentWidth
      self.content = content()
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 14) { content }
        .frame(maxWidth: contentWidth, alignment: .leading)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .top)
    }
  }

  struct Card<Header: View, Content: View>: View {
    let header: Header
    let content: Content

    init(@ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) {
      self.header = header()
      self.content = content()
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        header
        Divider()
        content
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.12), lineWidth: 1))
    }
  }

  struct SimpleCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
      self.content = content()
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        content
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.12), lineWidth: 1))
    }
  }

  struct NumericStepperRow: View {
    let titleKey: LocalizedStringKey
    let tableName: String
    let tooltip: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    private let formatter: NumberFormatter

    init(
      _ titleKey: LocalizedStringKey,
      tableName: String,
      tooltip: String,
      value: Binding<Int>,
      range: ClosedRange<Int>,
      formatterRange: ClosedRange<Int>? = nil,
      step: Int = 1
    ) {
      self.titleKey = titleKey
      self.tableName = tableName
      self.tooltip = tooltip
      self._value = value
      self.range = range
      self.step = step
      let fmt = NumberFormatter()
      let bounds = formatterRange ?? range
      fmt.minimum = NSNumber(value: bounds.lowerBound)
      fmt.maximum = NSNumber(value: bounds.upperBound)
      self.formatter = fmt
    }

    var body: some View {
      SettingsUI.Row {
        Text(titleKey, tableName: tableName)
          .help(tooltip)
      } control: {
        HStack(spacing: 8) {
          TextField("", value: $value, formatter: formatter)
            .frame(width: 70, height: 24)
            .multilineTextAlignment(.trailing)
            .help(tooltip)
            .accessibilityLabel(Text(titleKey, tableName: tableName))
          Stepper("", value: $value, in: range, step: step)
            .labelsHidden()
            .frame(height: 24)
            .accessibilityLabel(Text(titleKey, tableName: tableName))
        }
        .frame(height: 24)
      }
    }
  }

  struct Row<Label: View, Control: View>: View {
    let label: Label
    let control: Control

    init(@ViewBuilder label: () -> Label, @ViewBuilder control: () -> Control) {
      self.label = label()
      self.control = control()
    }

    var body: some View {
      HStack(alignment: .center, spacing: 12) {
        label
        Spacer(minLength: 16)
        control
      }
    }
  }

  struct Section<Label: View, Content: View>: View {
    let bottomDivider: Bool
    let showLabel: Bool
    let label: Label
    let content: Content
    init(bottomDivider: Bool = false, @ViewBuilder label: () -> Label, @ViewBuilder content: () -> Content) {
      self.bottomDivider = bottomDivider
      showLabel = true
      self.label = label()
      self.content = content()
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
          if showLabel { label.frame(width: 120, alignment: .trailing) }
          VStack(alignment: .leading, spacing: 8) { content }
        }
        if bottomDivider { Divider() }
      }
    }
    init(title: String, bottomDivider: Bool = false, @ViewBuilder content: () -> Content) where Label == Text {
      self.bottomDivider = bottomDivider
      showLabel = !title.isEmpty
      label = Text(title)
      self.content = content()
    }
  }
}

extension Label where Title == Text, Icon == Image {
  init(_ title: Text, systemImage: String) {
    self.init {
      title
    } icon: {
      Image(systemName: systemImage)
    }
  }
}

@MainActor final class NativeSettingsWindowController: NSWindowController, NSWindowDelegate {
  var onClose: (() -> Void)?
  private(set) var closingFrame: CGRect?
  private var surfaceStyleObservation: Preferences.Observation?
  init(panes: [SettingsUI.Pane], reusing window: NSWindow? = nil) {
    let window = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 610),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    window.title = NSLocalizedString("preferences", comment: "")
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 720, height: 460)
    window.applyFirrPanelSurfaceStyle()
    let tabs = NSTabViewController()
    tabs.tabStyle = .toolbar
    tabs.transitionOptions = []
    for pane in panes {
      let host = DeferredSettingsPaneController(pane: pane)
      let item = NSTabViewItem(viewController: host)
      item.identifier = pane.identifier.rawValue
      item.label = pane.title
      item.image = pane.toolbarIcon
      tabs.addTabViewItem(item)
    }
    window.contentViewController = tabs
    window.toolbar?.displayMode = .iconAndLabel
    window.center()
    super.init(window: window)
    window.delegate = self
    surfaceStyleObservation = Preferences.observe(.translucentPanelBackground) { [weak self] change in
      self?.window?.applyFirrPanelSurfaceStyle(translucent: change.newValue)
    }
  }
  required init?(coder: NSCoder) { nil }
  func restoreFrame(_ frame: CGRect) {
    let screens = NSScreen.screens
    guard let window, let screen = screens.max(by: {
      let left = $0.visibleFrame.intersection(frame), right = $1.visibleFrame.intersection(frame)
      return (left.isNull ? 0 : left.width * left.height) < (right.isNull ? 0 : right.width * right.height)
    }) else { return }
    var frame = frame
    let minimum = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).size
    frame.size.width = max(frame.width, minimum.width)
    frame.size.height = max(frame.height, minimum.height)
    let desktop = screens.reduce(CGRect.null) { $0.union($1.frame) }
    frame.size.width = min(frame.width, max(minimum.width, desktop.width))
    frame.size.height = min(frame.height, max(minimum.height, desktop.height))
    let titlebar = CGRect(x: frame.minX, y: frame.maxY - 32, width: frame.width, height: 32)
    let reachable = screens.contains {
      let overlap = $0.visibleFrame.intersection(titlebar)
      return !overlap.isNull && overlap.width >= 64 && overlap.height > 0
    }
    window.setFrame(reachable ? frame : window.constrainFrameRect(frame, to: screen), display: false)
  }
  func show() { showWindow(nil); NSApp.activate(ignoringOtherApps: true) }
  func windowWillClose(_ notification: Notification) {
    closingFrame = window?.frame
    surfaceStyleObservation?.invalidate(); surfaceStyleObservation = nil
    // AppKit can retain a closed window; release its SwiftUI graphs immediately.
    if let tabs = window?.contentViewController as? NSTabViewController {
      for item in tabs.tabViewItems {
        (item.viewController as? DeferredSettingsPaneController)?.tearDown()
      }
    }
    window?.contentViewController = nil
    window?.contentView = nil
    window?.delegate = nil
    onClose?()
    onClose = nil
    IdleMemoryReclaimer.shared.scheduleAfterClose()
  }
}

@MainActor private final class DeferredSettingsPaneController: NSViewController {
  private let pane: SettingsUI.Pane
  init(pane: SettingsUI.Pane) {
    self.pane = pane
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }

  func tearDown() {
    for child in children {
      child.view.removeFromSuperview()
      child.removeFromParent()
    }
  }

  override func loadView() {
    let container = NSView()
    let host = NSHostingController(rootView: SettingsPaneHost(pane: pane))
    addChild(host)
    host.view.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(host.view)
    NSLayoutConstraint.activate([
      host.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      host.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      host.view.topAnchor.constraint(equalTo: container.topAnchor),
      host.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
    ])
    view = container
  }
}

@MainActor private struct SettingsPaneHost: View {
  let pane: SettingsUI.Pane
  var body: some View {
    ScrollView { pane.content().frame(maxWidth: .infinity, alignment: .top) }
      .padding(12)
      .background(FirrPanelBackground())
  }
}
