import AppKit
import SwiftUI

struct PreviewItemView: View {
  @Preference(.annotationModuleEnabled) private var annotationEnabled
  @State private var isHoveringImage = false
  private static let largeTextThreshold = 1_000

  var item: HistoryItemDecorator

  @ViewBuilder
  func previewImage(content: () -> some View) -> some View {
    content()
      .aspectRatio(contentMode: .fit)
      .clipShape(.rect(cornerRadius: 5))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if item.hasImage {
        Button {
          if annotationEnabled {
            AnnotationEditorCoordinator.shared.open(item: item.item)
          }
        } label: {
          PreviewImageView(item: item)
            .frame(maxWidth: .infinity, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .disabled(!annotationEnabled)
        .firrHelp(annotationEnabled ? NSLocalizedString("EditAnnotations", tableName: "PreviewItemView", comment: "") : "")
        .onHover { inside in
          if inside && annotationEnabled {
            NSCursor.pointingHand.set()
            isHoveringImage = true
          } else if isHoveringImage {
            NSCursor.arrow.set()
            isHoveringImage = false
          }
        }
        .onDisappear {
          if isHoveringImage {
            NSCursor.arrow.set()
            isHoveringImage = false
          }
        }
      } else {
        if item.previewText.byteCount >= Self.largeTextThreshold {
          LargeTextView(text: item.previewText.string)
            .id("textpreview-\(item.id)")
        } else {
          ScrollView {
            Text(item.previewText.string)
              .font(.body)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxWidth: .infinity)
        }
      }

      Spacer(minLength: 0)

      Divider()
        .padding(.bottom)

      if let application = item.application {
        HStack(spacing: 3) {
          Text("Application", tableName: "PreviewItemView")
          AppImageView(
            appImage: item.applicationImage,
            size: NSSize(width: 11, height: 11)
          )
          Text(application)
        }
      }

      if item.hasImage, let pixelSize = item.item.imagePixelSize {
        HStack(spacing: 3) {
          Text("Dimensions", tableName: "PreviewItemView")
          Text("\(Int(pixelSize.width))×\(Int(pixelSize.height))")
        }
      }

      HStack(spacing: 3) {
        Text("FirstCopyTime", tableName: "PreviewItemView")
        Text(item.item.firstCopiedAt, style: .date)
        Text(item.item.firstCopiedAt, style: .time)
      }

      HStack(spacing: 3) {
        Text("LastCopyTime", tableName: "PreviewItemView")
        Text(item.item.lastCopiedAt, style: .date)
        Text(item.item.lastCopiedAt, style: .time)
      }

      HStack(spacing: 3) {
        Text("NumberOfCopies", tableName: "PreviewItemView")
        Text(String(item.item.numberOfCopies))
      }
    }
    .controlSize(.small)
  }
}

private struct PreviewImageView: View {
  var item: HistoryItemDecorator
  @State private var image: NSImage?
  @State private var isFailed = false
  @State private var loadTask: Task<Void, Never>?

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: .fit)
      } else if isFailed {
        ZStack {
          Color.gray.opacity(0.2)
            .frame(
              idealWidth: HistoryItemDecorator.previewImageSize.width,
              idealHeight: HistoryItemDecorator.previewImageSize.height
            )
          Image(systemName: "photo.badge.exclamationmark")
            .symbolRenderingMode(.multicolor)
            .frame(alignment: .center)
        }
        .aspectRatio(contentMode: .fit)
      } else {
        ZStack {
          Color.gray.opacity(0.15)
            .frame(
              idealWidth: HistoryItemDecorator.previewImageSize.width,
              idealHeight: HistoryItemDecorator.previewImageSize.height
            )
          FastSpinner()
            .controlSize(.small)
        }
        .aspectRatio(contentMode: .fit)
      }
    }
    .clipShape(.rect(cornerRadius: 5))
    .onAppear {
      load()
    }
    .onChange(of: item.id) { _, _ in
      load()
    }
    .onDisappear {
      loadTask?.cancel()
      loadTask = nil
    }
  }

  private func load() {
    loadTask?.cancel()
    isFailed = false

    // 1. Instant cache check (0ms synchronous - cached high-res preview)
    if let cached = PreviewImageCache.shared.image(for: item.id) ?? item.previewImage {
      self.image = cached
      return
    }

    // 2. Instant thumbnail fallback (0ms synchronous - thumbnail already rendered in list)
    if let thumbnail = item.thumbnailImage ?? item.item.image {
      self.image = thumbnail
    } else {
      self.image = nil
    }

    // 3. Asynchronously load high-resolution preview in background
    loadTask = Task { @MainActor in
      let highRes = await item.asyncGetPreviewImage()
      guard !Task.isCancelled else { return }
      if let highRes {
        withAnimation(.easeOut(duration: 0.12)) {
          self.image = highRes
        }
      } else if self.image == nil {
        self.isFailed = true
      }
    }
  }
}

