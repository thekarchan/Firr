import SwiftUI

struct ModulesSettingsPane: View {
  @Preference(.clipboardModuleEnabled) private var clipboardEnabled
  @Preference(.captureModuleEnabled) private var captureEnabled
  @Preference(.captureDelay) private var captureDelay
  @Preference(.ocrModuleEnabled) private var ocrEnabled
  @Preference(.annotationModuleEnabled) private var annotationEnabled
  @Preference(.annotationAlwaysOnTop) private var annotationAlwaysOnTop
  @Preference(.invertZoomScrollDirection) private var invertZoomScrollDirection
  @Preference(.editAfterCapture) private var editAfterCapture
  @Preference(.saveAfterCapture) private var saveAfterCapture
  @Preference(.ocrLanguages) private var languages
  @Preference(.ocrRemoveLineBreaks) private var ocrRemoveLineBreaks
  @Preference(.ocrLineBreakMode) private var ocrLineBreakMode
  @Preference(.translationTargetLanguage) private var translationTargetLanguage
  private let modules = SettingsServices.shared

  var body: some View {
    SettingsUI.Container(contentWidth: 540) {
      // 1. Screenshots Section
        SettingsCard {
          VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $captureEnabled) {
              Label("Screenshots", systemImage: "camera.viewfinder")
                .font(.headline)
            }
            Text("Screen capture uses the display under the pointer. Window capture uses the macOS window picker.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        } content: {
          VStack(alignment: .leading, spacing: 14) {
            // Shortcuts & Actions
            VStack(alignment: .leading, spacing: 8) {
              Text("Shortcuts & Actions")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

              Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                shortcutRow(
                  title: "Capture region",
                  icon: "crop",
                  name: .captureRegion,
                  buttonTitle: "Capture region now",
                  disabled: !captureEnabled
                ) {
                  modules.begin(.image)
                }

                shortcutRow(
                  title: "Capture current screen",
                  icon: "display",
                  name: .captureScreen,
                  buttonTitle: "Capture screen now",
                  disabled: !captureEnabled
                ) {
                  modules.begin(.image, mode: .screen)
                }

                shortcutRow(
                  title: "Capture window",
                  icon: "macwindow",
                  name: .captureWindow,
                  buttonTitle: "Capture window now",
                  disabled: !captureEnabled
                ) {
                  modules.begin(.image, mode: .window)
                }

                shortcutRow(
                  title: "Repeat last capture",
                  icon: "arrow.clockwise",
                  name: .captureRepeat,
                  buttonTitle: "Repeat last capture now",
                  disabled: !captureEnabled
                ) {
                  modules.begin(.image, mode: .repeatLast)
                }

                shortcutRow(
                  title: "Scrolling capture",
                  icon: "arrow.up.and.down.text.horizontal",
                  name: .captureScroll,
                  buttonTitle: "Scrolling capture",
                  disabled: !captureEnabled
                ) {
                  modules.begin(.image, mode: .scrolling)
                }

                shortcutRow(
                  title: "Pick color from screen",
                  icon: "eyedropper",
                  name: .pickColor,
                  buttonTitle: "Pick color from screen",
                  disabled: !captureEnabled
                ) {
                  modules.pickColor()
                }
              }
            }

            Divider()

            // Capture Options
            VStack(alignment: .leading, spacing: 10) {
              Text("Capture Options")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

              HStack {
                Label("Capture delay", systemImage: "timer")
                Spacer()
                Picker("", selection: $captureDelay) {
                  ForEach(CaptureDelay.allCases) { delay in
                    Text(LocalizedStringKey(delay.title)).tag(delay.rawValue)
                  }
                }
                .labelsHidden()
                .fixedSize()
              }
              .disabled(!captureEnabled)

              HStack {
                Label("After screenshot", systemImage: "arrow.forward.square")
                Spacer()
                Picker("", selection: Binding(
                  get: { saveAfterCapture ? CaptureOutput.file : .editor },
                  set: { CaptureOutput.configured = $0 }
                )) {
                  ForEach(CaptureOutput.allCases) { output in
                    Text(LocalizedStringKey(output.title)).tag(output).disabled(output == .editor && !annotationEnabled)
                  }
                }
                .labelsHidden()
                .fixedSize()
              }
              .disabled(!captureEnabled)

              HStack(spacing: 8) {
                Label("Screenshot folder", systemImage: "folder")
                Spacer()
                Text(modules.captureFolderPath.isEmpty ? NSLocalizedString("Not selected", comment: "") : modules.captureFolderPath)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .frame(maxWidth: 180, alignment: .trailing)
                Button("Choose folder…") { modules.chooseCaptureFolder() }
              }

              if modules.hasPendingScreenshot {
                HStack {
                  Spacer()
                  Button("Retry saving screenshot") { modules.retryPendingScreenshot() }
                    .disabled(modules.isCapturing)
                  Button("Open editor") { modules.openPendingScreenshot() }
                    .disabled(!annotationEnabled)
                }
              }

              if !modules.captureFolderError.isEmpty {
                Text(modules.captureFolderError)
                  .font(.caption)
                  .foregroundStyle(.red)
              }

              Text("Editor captures enter history only when exported. Taking a new capture opens a new canvas.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }

        // 2. Text Recognition (OCR) Section
        SettingsCard {
          VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $ocrEnabled) {
              Label("Text recognition (OCR)", systemImage: "text.viewfinder")
                .font(.headline)
            }
            Text("Recognition runs locally on demand. Screenshot text is indexed for history search.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        } content: {
          VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
              shortcutRow(
                title: "Recognize region",
                icon: "viewfinder",
                name: .recognizeRegion,
                buttonTitle: "Recognize region now",
                disabled: !ocrEnabled
              ) {
                modules.begin(.text)
              }

              shortcutRow(
                title: "Translate region",
                icon: "character.bubble",
                name: .translateRegion,
                buttonTitle: "Translate region now",
                disabled: !ocrEnabled
              ) {
                modules.begin(.translation)
              }
            }

            HStack {
              Label("Recognition language", systemImage: "globe")
              Spacer()
              Picker("", selection: Binding(
                get: { languages.first ?? "auto" },
                set: { languages = $0 == "auto" ? [] : [$0] }
              )) {
                Text("Automatic").tag("auto")
                Text("English").tag("en-US")
                Text("简体中文").tag("zh-Hans")
                Text("繁體中文").tag("zh-Hant")
                Text("日本語").tag("ja-JP")
                Text("한국어").tag("ko-KR")
              }
              .labelsHidden()
              .fixedSize()
            }
            .disabled(!ocrEnabled)

            HStack {
              Label("Line break mode", systemImage: "text.alignleft")
              Spacer()
              Picker("Line break mode", selection: $ocrLineBreakMode) {
                Text("Auto").tag("auto")
                Text("Keep physical lines").tag("physical")
                Text("Natural flow").tag("natural")
              }
              .labelsHidden()
              .fixedSize()
            }
            .disabled(!ocrEnabled)

            HStack {
              Label("OCR line breaks", systemImage: "return")
              Spacer()
              Picker("OCR line breaks", selection: $ocrRemoveLineBreaks) {
                Text("Keep line breaks").tag(false)
                Text("Remove line breaks").tag(true)
              }
              .labelsHidden()
              .fixedSize()
            }
            .disabled(!ocrEnabled)

            HStack {
              Label("Translation target language", systemImage: "character.book.closed")
              Spacer()
              Picker("", selection: $translationTargetLanguage) {
                Text("Automatic (Chinese ↔ English)").tag("auto")
                Text("简体中文").tag("zh-Hans")
                Text("繁體中文").tag("zh-Hant")
                Text("English").tag("en-US")
                Text("日本語").tag("ja-JP")
                Text("한국어").tag("ko-KR")
              }
              .labelsHidden()
              .fixedSize()
            }
            .disabled(!ocrEnabled)

            if modules.isRecognizing {
              HStack {
                FastSpinner().controlSize(.small)
                Text("Recognizing text…")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { modules.cancelOCR() }
              }
            }
          }
        }

        // 3. Image Annotation Section
        VStack(alignment: .leading, spacing: 6) {
          Toggle(isOn: $annotationEnabled) {
            Label("Image annotation", systemImage: "pencil.tip.crop.circle")
              .font(.headline)
          }
          Text("Edit images from their history menu or preview. Copied images never open the editor automatically.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          HStack {
            Label("Window on top", systemImage: "pin")
            Spacer()
            Picker("Window on top", selection: $annotationAlwaysOnTop) {
              Text("While using Firr").tag(false)
              Text("Always on top").tag(true)
            }
            .labelsHidden()
            .fixedSize()
          }
          .disabled(!annotationEnabled)

          HStack {
            Label("Zoom scroll direction", systemImage: "arrow.up.and.down")
            Spacer()
            Picker("Zoom scroll direction", selection: $invertZoomScrollDirection) {
              Text("Scroll up to zoom in").tag(false)
              Text("Scroll up to zoom out").tag(true)
            }
            .labelsHidden()
            .fixedSize()
          }
          .disabled(!annotationEnabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.12), lineWidth: 1))

        // 4. Clipboard History Section
        VStack(alignment: .leading, spacing: 6) {
          Toggle(isOn: $clipboardEnabled) {
            Label("Clipboard history", systemImage: "doc.on.clipboard")
              .font(.headline)
          }
          Text("Turning this off stops monitoring external copies. Screenshots you take in Firr are still saved and copied.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.12), lineWidth: 1))

        // 5. Permissions & Setup Section
        SettingsCard {
          Label("Permissions & Setup", systemImage: "shield.lefthalf.filled")
            .font(.headline)
        } content: {
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Label(
                LocalizedStringKey(modules.recordingAllowed ? "Screen Recording allowed" : "Screen Recording required"),
                systemImage: modules.recordingAllowed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
              )
              .foregroundStyle(modules.recordingAllowed ? .green : .orange)
              Spacer()
              Button("Open System Settings") { modules.openScreenRecordingSettings() }
            }

            HStack {
              Label(
                LocalizedStringKey(modules.pasteAllowed ? "Automatic paste allowed" : "Automatic paste not allowed"),
                systemImage: modules.pasteAllowed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
              )
              .foregroundStyle(modules.pasteAllowed ? .green : .secondary)
              Spacer()
              Button("Open Accessibility Settings") { modules.openAccessibilitySettings() }
            }

            HStack {
              Label("Setup Guide", systemImage: "sparkles")
              Spacer()
              Button("Set up Firr") { modules.showSetup() }
            }

            if !modules.message.isEmpty {
              Text(modules.message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            }
          }
        }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      modules.refreshStatus()
    }
    .onAppear { modules.refreshStatus() }
  }

  @ViewBuilder
  private func shortcutRow(
    title: LocalizedStringKey,
    icon: String,
    name: HotKeys.Name,
    buttonTitle: LocalizedStringKey,
    disabled: Bool,
    action: @escaping () -> Void
  ) -> some View {
    GridRow {
      Label(title, systemImage: icon)
        .gridColumnAlignment(.leading)
      HotKeys.Recorder(for: name)
        .accessibilityLabel(Text(title))
        .frame(width: 130)
        .gridColumnAlignment(.trailing)
      Button(buttonTitle, action: action)
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .disabled(disabled || modules.isSelecting || modules.isCapturing)
        .gridColumnAlignment(.trailing)
    }
    .disabled(disabled)
  }
}

private typealias SettingsCard = SettingsUI.Card
