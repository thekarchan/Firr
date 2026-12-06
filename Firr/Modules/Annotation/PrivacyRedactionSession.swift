import AppKit

nonisolated struct PrivacyRedactionReview: Sendable {
  let kind: PrivacyRedactionKind
  var candidates: [PrivacyRedactionCandidate]
  var activeID: UUID?
  var style: AnnotationTool
  var intensity: CGFloat
  var unlocatedCount = 0
}

extension AnnotationSession {
  var hasPendingPrivacyRedaction: Bool { isDetectingPrivacy || privacyReview != nil }

  func cancelPrivacyRedaction() {
    stopSensitiveCountdown()
    privacyHighlightTask?.cancel(); privacyHighlightTask = nil
    privacyHighlightRects = []; privacyHighlightOpacity = 0
    if [.scanning, .previewing, .applying].contains(sensitiveState) { sensitiveState = .cancelled }
    privacyDetectionTask?.cancel(); privacyDetectionTask = nil; privacyDetectionID = nil
    isDetectingPrivacy = false; privacyDetectionKind = nil
    if privacyReview != nil { selectionRegion = nil; privacyReview = nil }
  }

  func startPrivacyRedaction(_ kind: PrivacyRedactionKind, usingSelection: Bool = false) {
    if kind == .sensitiveText { startSensitiveRedaction(); return }
    commitPendingText?(); endImageEffectAdjustment()
    let seed = usingSelection ? selectionRegion : nil
    if usingSelection && seed == nil { return }
    cancelPrivacyRedaction()
    cancelTextDetection()
    let operationID = UUID(), startingRevision = revision
    let crop = document.geometry(for: bounds.size).crop.integral.intersection(bounds)
    guard crop.width >= 1, crop.height >= 1, let input = image.cropping(to: crop) else { return }
    let localSeed = seed.map { $0.intersection(crop).offsetBy(dx: -crop.minX, dy: -crop.minY) }
    let style: AnnotationTool = tool == .pixelate ? .pixelate : .blur
    let intensity = min(40, max(2, imageEffectIntensity))
    select(nil); tool = .select
    privacyDetectionID = operationID; isDetectingPrivacy = true; privacyDetectionKind = kind
    privacyDetectionTask = Task { [weak self] in
      do {
        let result = try await PrivacyRedactionDetector.shared.detect(image: input, kind: kind, seed: localSeed)
        try Task.checkCancellation()
        guard let self, self.privacyDetectionID == operationID, self.revision == startingRevision else { return }
        self.isDetectingPrivacy = false; self.privacyDetectionKind = nil
        self.privacyDetectionID = nil; self.privacyDetectionTask = nil
        let candidates = result.map { candidate in
          var candidate = candidate
          candidate.rect = candidate.rect.offsetBy(dx: crop.minX, dy: crop.minY).intersection(crop)
          return candidate
        }
        self.applyDetectedPrivacyCandidates(candidates, kind: kind, style: style, intensity: intensity)
      } catch {
        guard let self, self.privacyDetectionID == operationID else { return }
        self.cancelPrivacyRedaction()
        if !(error is CancellationError) { self.message = error.localizedDescription }
      }
    }
  }

  /// Direct automatic mode has no candidate checkbox UI. Every candidate that
  /// passed the detector's layout/context filter must reach the image effect.
  func applyDetectedPrivacyCandidates(_ candidates: [PrivacyRedactionCandidate], kind: PrivacyRedactionKind,
                                     style: AnnotationTool, intensity: CGFloat) {
    guard !candidates.isEmpty else {
      message = NSLocalizedString(kind.emptyResultMessage, comment: "")
      privacyNotificationID = UUID()
      return
    }
    let included = candidates.map { candidate in
      var candidate = candidate; candidate.isIncluded = true; return candidate
    }
    privacyReview = PrivacyRedactionReview(kind: kind, candidates: included, style: style, intensity: intensity)
    applyPrivacyRedaction()
  }

  func focusPrivacyCandidate(_ id: UUID) {
    guard let candidate = privacyReview?.candidates.first(where: { $0.id == id }) else { return }
    privacyReview?.activeID = id
    selectedID = nil; selectedIDs = []; selectedImageIDs = []
    selectionRegion = candidate.rect; tool = .select
  }

  func togglePrivacyCandidate(_ id: UUID) {
    guard let index = privacyReview?.candidates.firstIndex(where: { $0.id == id }) else { return }
    privacyReview?.candidates[index].isIncluded.toggle()
    refreshSensitiveCountdown()
  }

  func addManualPrivacyRegion() {
    guard privacyReview != nil, let rect = selectionRegion?.intersection(bounds), rect.width >= 1, rect.height >= 1 else { return }
    let candidate = PrivacyRedactionCandidate(rect: rect, confidence: 1)
    privacyReview?.candidates.append(candidate)
    focusPrivacyCandidate(candidate.id)
  }

  func applyPrivacyRedaction() {
    guard let review = privacyReview else { return }
    if review.kind == .sensitiveText {
      guard sensitiveState == .previewing, tool == .select else { return }
      sensitiveState = .applying
    }
    let additions = privacyMarks(for: review)
    if additions.isEmpty {
      if review.kind == .sensitiveText { cancelPrivacyRedaction(); sensitiveState = .completed }
      return
    }
    cancelPrivacyRedaction()
    var updated = document; updated.marks += additions
    replaceDocument(updated, name: NSLocalizedString(review.kind.title, comment: ""))
    selectedIDs = Set(additions.map(\.id)); selectedImageIDs = []
    selectedID = additions.count == 1 ? additions[0].id : nil
    selectionRegion = nil; tool = .select
    if review.kind == .sensitiveText { sensitiveState = .completed }
    triggerPrivacyHighlight(rects: additions.map(\.rect))
  }

  func triggerPrivacyHighlight(rects: [CGRect]) {
    privacyHighlightTask?.cancel()
    guard !rects.isEmpty else {
      privacyHighlightRects = []; privacyHighlightOpacity = 0; privacyHighlightTask = nil
      return
    }
    privacyHighlightRects = rects
    privacyHighlightID = UUID()
    privacyHighlightOpacity = 1
    privacyHighlightTask = Task { [weak self] in
      // Core Animation owns the frames; avoid re-rendering image effects every tick.
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      guard let self, !Task.isCancelled else { return }
      self.privacyHighlightRects = []
      self.privacyHighlightOpacity = 0
      self.privacyHighlightTask = nil
    }
  }

  func privacyMarks(for review: PrivacyRedactionReview) -> [AnnotationMark] {
    review.candidates.filter(\.isIncluded).compactMap { candidate -> AnnotationMark? in
      let rect = candidate.rect.integral.intersection(bounds)
      guard rect.width >= 1, rect.height >= 1 else { return nil }
      var mark = AnnotationMark(tool: review.style, points: [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)], width: review.intensity, id: candidate.id)
      if review.kind == .sensitiveText {
        mark = AnnotationMark(tool: .rectangle, points: mark.points, color: .init(red: 0, green: 0, blue: 0), width: 0, roundedCorners: false, id: candidate.id)
        mark.solidRedaction = true
        // Canvas-space overlay above all image layers, including rotated and overlapping images.
      } else {
        mark.imageID = imageLayers.last(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) })?.id
      }
      return mark
    }
  }
}

extension AnnotationSession {
  var isSensitivePreview: Bool { privacyReview?.kind == .sensitiveText && sensitiveState == .previewing }
  var sensitiveSelectedCount: Int { privacyReview?.candidates.filter(\.isIncluded).count ?? 0 }

  func startSensitiveRedaction(detect: @escaping @Sendable (CGImage) async throws -> SensitiveTextDetection = OCRWorkerClient.detectSensitive) {
    // Repeated activation cannot create another OCR task or timer.
    guard !hasPendingPrivacyRedaction, textDetectionEnabled else { return }
    let startedAt = ContinuousClock.now
    commitPendingText?(); endImageEffectAdjustment(); cancelTextDetection()
    select(nil); tool = .select
    let operationID = UUID(), startingRevision = revision
    var inputDocument = renderingDocument
    inputDocument.padding = 0; inputDocument.shadow = false; inputDocument.border = false
    let crop = inputDocument.geometry(for: bounds.size).crop
    if let snapshot = sensitivePreviewSnapshot, snapshot.revision == startingRevision, snapshot.crop == crop {
      presentSensitiveDetection(snapshot.detection)
      ActionTiming.record("privacy.sensitive.previewCache", from: startedAt)
      return
    }
    sensitivePreviewSnapshot = nil
    let input: CGImage
    do { input = try AnnotationRenderer().render(image: image, document: inputDocument, images: sourceImages) }
    catch { sensitiveState = .failed; message = error.localizedDescription; return }
    privacyDetectionID = operationID; isDetectingPrivacy = true; privacyDetectionKind = .sensitiveText; sensitiveState = .scanning
    privacyDetectionTask = Task { [weak self] in
      do {
        let result = try await detect(input)
        try Task.checkCancellation()
        guard let self, self.privacyDetectionID == operationID else { return }
        guard self.revision == startingRevision else { self.cancelPrivacyRedaction(); return }
        self.privacyDetectionID = nil; self.privacyDetectionTask = nil; self.isDetectingPrivacy = false
        self.privacyDetectionKind = nil
        var candidates = result.candidates
        for index in candidates.indices {
          candidates[index].rect = candidates[index].rect.offsetBy(dx: crop.minX, dy: crop.minY).intersection(crop)
        }
        let mapped = SensitiveTextDetection(candidates: candidates, unlocatedCount: result.unlocatedCount)
        // Do not reuse negative, incomplete, cancelled or oversized detections.
        // The bound applies only to reuse; every returned candidate still reaches review.
        if !candidates.isEmpty, candidates.count <= 1024, result.unlocatedCount == 0 {
          self.sensitivePreviewSnapshot = (startingRevision, crop, mapped)
        }
        self.presentSensitiveDetection(mapped)
      } catch {
        guard let self, self.privacyDetectionID == operationID else { return }
        self.cancelPrivacyRedaction()
        if !(error is CancellationError) { self.sensitiveState = .failed; self.message = error.localizedDescription }
      }
    }
  }

  private func presentSensitiveDetection(_ result: SensitiveTextDetection) {
    if result.candidates.isEmpty {
      sensitiveState = .completed
      message = NSLocalizedString(result.unlocatedCount > 0 ?
        "Sensitive text could not be located safely. Please redact it manually." : PrivacyRedactionKind.sensitiveText.emptyResultMessage, comment: "")
      privacyNotificationID = UUID()
      return
    }
    privacyReview = .init(kind: .sensitiveText, candidates: result.candidates, style: .rectangle, intensity: 0,
      unlocatedCount: result.unlocatedCount)
    sensitiveState = .previewing
    refreshSensitiveCountdown()
  }

  func stopSensitiveCountdown() {
    sensitiveCountdownTask?.cancel(); sensitiveCountdownTask = nil
    sensitiveDeadline = nil; sensitiveSecondsRemaining = nil
  }

  /// An absolute monotonic deadline avoids drift and duplicate execution. A held pointer pauses even without drag events.
  func refreshSensitiveCountdown(now: ContinuousClock.Instant = .now) {
    stopSensitiveCountdown()
    guard isSensitivePreview, sensitiveWindowActive, tool == .select, !sensitiveInteractionHeld,
      sensitiveSelectedCount > 0 else { return }
    let deadline = now.advanced(by: .seconds(5))
    sensitiveDeadline = deadline; sensitiveSecondsRemaining = 5
    sensitiveCountdownTask = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        guard let self, self.sensitiveDeadline == deadline else { return }
        self.tickSensitiveCountdown()
        if self.sensitiveDeadline == nil { return }
      }
    }
  }

  func tickSensitiveCountdown(now: ContinuousClock.Instant = .now) {
    guard isSensitivePreview, sensitiveWindowActive, tool == .select, !sensitiveInteractionHeld,
      let deadline = sensitiveDeadline else { stopSensitiveCountdown(); return }
    if now >= deadline {
      stopSensitiveCountdown()
      applyPrivacyRedaction()
    } else {
      let remaining = now.duration(to: deadline).components
      sensitiveSecondsRemaining = max(1, Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0))
    }
  }

  func setSensitiveWindowActive(_ active: Bool) {
    sensitiveWindowActive = active
    if !active { sensitiveInteractionHeld = false }
    refreshSensitiveCountdown()
  }

  func sensitiveInteraction(began: Bool? = nil) {
    if let began { sensitiveInteractionHeld = began }
    if isSensitivePreview { refreshSensitiveCountdown() }
  }
}
