import SwiftUI

struct FooterView: View {
  @Bindable var footer: Footer

  @Environment(AppState.self) private var appState
  @Environment(ModifierFlags.self) private var modifierFlags
  @Preference(.showFooter) private var showFooter
  @State private var showClear = true
  @State private var showClearAll = false
  @State private var accessibilityGranted = Accessibility.isGranted

  var clearAllModifiersPressed: Bool {
    let clearModifiers = footer.items[0].shortcuts.first?.modifierFlags ?? []
    let clearAllModifiers = footer.items[1].shortcuts.first?.modifierFlags ?? []
    return !modifierFlags.flags.isEmpty
      && !modifierFlags.flags.isSubset(of: clearModifiers)
      && modifierFlags.flags.isSubset(of: clearAllModifiers)
  }

  var body: some View {
    VStack(spacing: 0) {
      Divider()
        .padding(.horizontal, Popup.horizontalSeparatorPadding)
        .padding(.bottom, Popup.verticalSeparatorPadding)

      ZStack {
        FooterItemView(item: footer.items[0])
          .invisible(!showClear)
        FooterItemView(item: footer.items[1])
          .invisible(!showClearAll)
      }
      .onChange(of: modifierFlags.flags) {
        if clearAllModifiersPressed {
          showClear = false
          showClearAll = true
          footer.items[0].isVisible = false
          footer.items[1].isVisible = true
          if appState.footer.selectedItem == footer.items[0] {
            appState.navigator.select(footerItem: footer.items[1])
          }
        } else {
          showClear = true
          showClearAll = false
          footer.items[0].isVisible = true
          footer.items[1].isVisible = false
          if appState.footer.selectedItem == footer.items[1] {
            appState.navigator.select(footerItem: footer.items[0])
          }
        }
      }

      ForEach(footer.items.suffix(from: 2).filter(\.isVisible)) { item in
        FooterItemView(item: item)
      }

      if !accessibilityGranted {
        Button {
          Accessibility.openSettings()
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "exclamationmark.triangle")
              .font(.caption2)
              .foregroundStyle(.secondary)
            Text(NSLocalizedString("Automatic paste not allowed. Paste manually with ⌘V.", comment: ""))
              .font(.caption)
              .lineLimit(1)
          }
          .foregroundStyle(.secondary)
          .padding(.vertical, 2)
          .padding(.horizontal, Popup.horizontalPadding)
        }
        .buttonStyle(.plain)
        .firrHelp(NSLocalizedString("Open Accessibility Settings", comment: ""))
      }
    }
    .onAppear {
      accessibilityGranted = Accessibility.isGranted
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      accessibilityGranted = Accessibility.isGranted
    }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { _ in
      accessibilityGranted = Accessibility.isGranted
    }
    .invisible(!showFooter)
    .frame(maxHeight: showFooter ? nil : 0)
    .padding(.bottom, showFooter ? Popup.verticalPadding : 0)
    .readHeight(appState, into: \.popup.footerHeight)
  }
}
