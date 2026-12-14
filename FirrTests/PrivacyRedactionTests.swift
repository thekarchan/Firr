import AppKit
import Testing
@testable import Firr

extension NativeApplicationTests {

@MainActor struct PrivacyRedactionTests {
  @Test(arguments: PrivacyRedactionKind.allCases)
  func detectionTracksOnlyTheRunningFeatureAndCancellationClearsIt(_ kind: PrivacyRedactionKind) throws {
    let enabled = Preferences[.ocrModuleEnabled]
    Preferences[.ocrModuleEnabled] = true
    defer { Preferences[.ocrModuleEnabled] = enabled }
    let session = AnnotationSession(image: try checker())
    session.startPrivacyRedaction(kind)
    #expect(session.isDetectingPrivacy && session.privacyDetectionKind == kind)
    session.cancelPrivacyRedaction()
    #expect(!session.isDetectingPrivacy && session.privacyDetectionKind == nil)
  }

  @Test(arguments: [PrivacyRedactionKind.faces, .avatars])
  func automaticModeAppliesMixedConfidenceCandidatesInOneEditableBatch(_ kind: PrivacyRedactionKind) throws {
    let session = AnnotationSession(image: try checker())
    let original = session.document
    let candidates: [PrivacyRedactionCandidate] = [
      .init(rect: CGRect(x: 10, y: 20, width: 40, height: 40), confidence: 1),
      .init(rect: CGRect(x: 80, y: 100, width: 50, height: 45), confidence: 0.58)
    ]
    session.applyDetectedPrivacyCandidates(candidates, kind: kind, style: .blur, intensity: 20)
    #expect(session.privacyReview == nil && !session.hasPendingPrivacyRedaction)
    #expect(session.marks.count == 2 && session.timeline.count == 2)
    #expect(session.selectedIDs == Set(session.marks.map(\.id)))
    #expect(session.marks.map(\.rect) == candidates.map(\.rect))
    let restored = try AnnotationSession(archive: session.archive())
    #expect(restored.marks == session.marks)
    let output = try AnnotationRenderer.pngData(for: AnnotationRenderer().render(session: session))
    let source = try AnnotationRenderer.pngData(for: session.image)
    #expect(output != source)
    session.undoManager.undo()
    #expect(session.document == original)
    session.undoManager.redo()
    #expect(session.marks.count == 2)
    session.selectedIDs = Set(session.marks.map(\.id))
    session.deleteSelection()
    #expect(session.marks.isEmpty)
  }

  @Test func visionCoordinatesUseTopLeftAndOriginalPixelSize() {
    let rect = PrivacyRedactionDetector.pixelRect(CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.2), size: CGSize(width: 1000, height: 500))
    #expect(abs(rect.minY - 50) < 0.001)
    #expect(rect.minX == 100 && rect.width == 200 && rect.height == 100)
  }

  @Test(arguments: [CGSize(width: 1120, height: 540), CGSize(width: 2048, height: 1200),
                   CGSize(width: 720, height: 6000), CGSize(width: 6000, height: 320)])
  func faceTilesCoverEdgesAndOverlapAtSeams(_ size: CGSize) {
    let bounds = CGRect(origin: .zero, size: size)
    let tiles = PrivacyRedactionDetector.faceTiles(width: Int(size.width), height: Int(size.height))
    #expect(tiles.count > 1)
    #expect(tiles.allSatisfy { bounds.contains($0) && $0.width <= 768 && $0.height <= 768 })
    #expect(Set(tiles.map(\.origin.x)).count * Set(tiles.map(\.origin.y)).count == tiles.count)
    for point in [bounds.origin, CGPoint(x: size.width - 1, y: 0),
                  CGPoint(x: 0, y: size.height - 1), CGPoint(x: size.width - 1, y: size.height - 1)] {
      #expect(tiles.contains { $0.contains(point) })
    }
    for tile in tiles {
      if tile.maxX < bounds.maxX {
        #expect(tiles.contains { $0.minY == tile.minY && $0.minX > tile.minX && tile.maxX - $0.minX >= 192 })
      }
      if tile.maxY < bounds.maxY {
        #expect(tiles.contains { $0.minX == tile.minX && $0.minY > tile.minY && tile.maxY - $0.minY >= 192 })
      }
    }
    #expect(PrivacyRedactionDetector.faceTiles(width: 1024, height: 500).isEmpty)
  }

  @Test func overlappingFacePassesKeepFullCoverageAndDoNotMergeNeighbors() {
    let whole = CGRect(x: 0, y: 8, width: 62, height: 80)
    let partial = CGRect(x: 14, y: 12, width: 37, height: 58)
    let shifted = CGRect(x: 5, y: 6, width: 62, height: 80)
    let neighbor = CGRect(x: 50, y: 21, width: 64, height: 75)
    let outside = CGRect(x: 140, y: 40, width: 60, height: 50)
    let size = CGSize(width: 120, height: 100)
    let faces = PrivacyRedactionDetector.faceCandidates([
      (partial, 0.99), (whole, 0.82), (neighbor, 0.86), (shifted, 0.7), (outside, 1), (.null, 1)
    ], size: size)
    #expect(faces.count == 2)
    #expect(faces.contains { $0.rect.contains(whole.union(shifted)) && $0.confidence == 0.99 })
    #expect(faces.contains { $0.rect.contains(neighbor) && $0.confidence == 0.86 })
    #expect(faces.allSatisfy { CGRect(origin: .zero, size: size).contains($0.rect) })
  }

  @Test func squaresWithoutMessagesAreNotAvatars() {
    let rects = [CGRect(x: 20, y: 20, width: 40, height: 40), CGRect(x: 20, y: 100, width: 40, height: 40)]
    #expect(PrivacyRedactionDetector.avatarCandidates(contours: rects, text: [], size: CGSize(width: 600, height: 800), seed: nil).isEmpty)
  }

  @Test(arguments: [false, true])
  func alignedIconsWithLabelsNeedChatEvidence(_ onRight: Bool) {
    let icons = [50, 140, 230].map { CGRect(x: onRight ? 540 : 20, y: $0, width: 42, height: 42) }
    let labels = icons.map { CGRect(x: onRight ? 410 : 78, y: $0.minY + 12, width: 113, height: 16) }
    let result = PrivacyRedactionDetector.avatarCandidates(contours: icons + labels, text: labels,
      size: CGSize(width: 600, height: 380), seed: nil)
    #expect(result.isEmpty)
  }

  @Test(arguments: [false, true])
  func edgeClippedAvatarsRequireAFullPeerWithMessagesOnTheSameSide(_ onRight: Bool) {
    let size = CGSize(width: 600, height: 360)
    let x: CGFloat = onRight ? 552 : 8
    let full = CGRect(x: x, y: 95, width: 40, height: 40)
    let clipped = CGRect(x: x, y: 338, width: 40, height: 22)
    let bubbles = [full, clipped].map { CGRect(x: onRight ? 330 : 65, y: $0.minY - 6, width: 202, height: 34) }
    let text = bubbles.map { $0.insetBy(dx: 8, dy: 7) }
    let matches = PrivacyRedactionDetector.avatarCandidates(contours: [full, clipped] + bubbles,
      text: text, size: size, seed: nil)
    #expect(matches.count == 2)
    #expect(matches.contains { $0.rect.contains(clipped) && $0.rect.maxY == size.height })
    let noPeer = PrivacyRedactionDetector.avatarCandidates(contours: [clipped, bubbles[1]],
      text: [text[1]], size: size, seed: nil)
    #expect(noPeer.isEmpty)
  }

  @Test func alignedShapesWithMessagesOnOppositeSidesAreNotPeers() {
    let first = CGRect(x: 270, y: 65, width: 40, height: 40)
    let second = first.offsetBy(dx: 0, dy: 100)
    let bubbles = [CGRect(x: 330, y: 60, width: 190, height: 49),
                   CGRect(x: 60, y: 160, width: 190, height: 49)]
    let result = PrivacyRedactionDetector.avatarCandidates(contours: [first, second] + bubbles,
      text: bubbles.map { $0.insetBy(dx: 10, dy: 12) }, size: CGSize(width: 600, height: 300), seed: nil)
    #expect(result.isEmpty)
  }

  @Test func confirmedChatColumnRecoversCompactAndTallBubblesByTheirTops() {
    let size = CGSize(width: 1000, height: 700)
    let avatars = [
      CGRect(x: 953, y: 48, width: 36, height: 24),
      CGRect(x: 953, y: 118, width: 36, height: 36),
      CGRect(x: 953, y: 520, width: 36, height: 36),
      CGRect(x: 953, y: 600, width: 36, height: 36)
    ]
    let compact = CGRect(x: 916, y: 48, width: 29, height: 24)
    let tall = CGRect(x: 475, y: 118, width: 470, height: 350)
    let regular = avatars.suffix(2).map { CGRect(x: 805, y: $0.minY, width: 140, height: 38) }
    let text = [CGRect(x: 488, y: 130, width: 120, height: 15)] +
      regular.map { $0.insetBy(dx: 12, dy: 9) }
    let unrelated = CGRect(x: 953, y: 320, width: 36, height: 36)
    let result = PrivacyRedactionDetector.avatarCandidates(
      contours: avatars + [compact, tall, unrelated] + regular, text: text, size: size, seed: nil)
    #expect(result.count == avatars.count)
    for avatar in avatars { #expect(result.contains { $0.rect.contains(avatar) }) }

    let withoutConfirmedColumn = PrivacyRedactionDetector.avatarCandidates(
      contours: Array(avatars.prefix(2)) + [compact, tall], text: text, size: size, seed: nil)
    #expect(withoutConfirmedColumn.isEmpty)
  }

  @Test func twoSidedChatRecoversImageAttachmentsOppositeReplyAndHeaderClippedAvatar() {
    let size = CGSize(width: 1024, height: 669)
    let incomingAvatars = [
      CGRect(x: 255, y: 79, width: 33, height: 33),
      CGRect(x: 255, y: 120, width: 33, height: 33),
      CGRect(x: 255, y: 163, width: 33, height: 32),
      CGRect(x: 255, y: 204, width: 33, height: 32),
      CGRect(x: 256, y: 464, width: 32, height: 31)
    ]
    let outgoingAvatars = [
      CGRect(x: 980, y: 26, width: 32, height: 12),
      CGRect(x: 982, y: 247, width: 30, height: 33),
      CGRect(x: 981, y: 320, width: 31, height: 32)
    ]
    let incomingBubbles = [
      CGRect(x: 291, y: 80, width: 61, height: 32),
      CGRect(x: 291, y: 123, width: 42, height: 28),
      CGRect(x: 291, y: 165, width: 83, height: 28),
      CGRect(x: 291, y: 207, width: 107, height: 30),
      CGRect(x: 292, y: 464, width: 83, height: 100)
    ]
    let outgoingBubbles = [
      CGRect(x: 899, y: 25, width: 77, height: 15),
      CGRect(x: 848, y: 248, width: 129, height: 32),
      CGRect(x: 873, y: 320, width: 103, height: 102)
    ]
    let text = [
      CGRect(x: 302, y: 131.8, width: 24, height: 12),
      CGRect(x: 301.9, y: 173.1, width: 64.2, height: 13.2),
      CGRect(x: 302, y: 215.7, width: 88, height: 14),
      CGRect(x: 858, y: 257.6, width: 108, height: 14)
    ]
    let expected = incomingAvatars + outgoingAvatars
    let result = PrivacyRedactionDetector.avatarCandidates(
      contours: expected + incomingBubbles + outgoingBubbles, text: text, size: size, seed: nil)
    #expect(result.count == expected.count)
    for avatar in expected { #expect(result.contains { $0.rect.contains(avatar) }) }
  }

  @Test func conversationListNeedsChatAndRecoversAccountAndClippedFirstRow() {
    let size = CGSize(width: 1000, height: 700)
    let chat = [230, 360].map { CGRect(x: 280, y: $0, width: 38, height: 38) }
    let bubbles = chat.map { CGRect(x: 328, y: $0.minY, width: 130, height: 40) }
    let list = [113, 178, 243, 308, 373].map { CGRect(x: 55, y: $0, width: 36, height: 36) }
    let account = CGRect(x: 4, y: 58, width: 36, height: 36)
    let railButton = account.offsetBy(dx: 0, dy: 140)
    let clipped = CGRect(x: 55, y: 58, width: 36, height: 26)
    let labels = list.enumerated().flatMap { index, row in
      let title = CGRect(x: 101, y: row.minY + 1, width: 80, height: 14)
      return index == 2 ? [title] : [title, title.offsetBy(dx: 0, dy: 20)]
    } + [CGRect(x: 101, y: 67, width: 110, height: 14)]
    let contours = list + [account, railButton]
    let result = PrivacyRedactionDetector.avatarCandidates(
      contours: contours + chat + bubbles, text: labels + bubbles.map { $0.insetBy(dx: 10, dy: 8) },
      size: size, seed: nil)
    let expected = list + chat + [account, clipped]
    #expect(result.count == expected.count)
    for avatar in expected { #expect(result.contains { $0.rect.contains(avatar) }) }

    let withoutChat = PrivacyRedactionDetector.avatarCandidates(
      contours: contours, text: labels, size: size, seed: nil)
    #expect(withoutChat.isEmpty)
  }

  @Test func insetOCRBoxesStillExcludeSquareTextContours() {
    let glyphs = [60, 180].map { CGRect(x: 90, y: $0, width: 18, height: 18) }
    let messages = glyphs.map { CGRect(x: 120, y: $0.minY, width: 120, height: 30) }
    let text = glyphs.map { $0.insetBy(dx: 2, dy: 2) } + messages.map { $0.insetBy(dx: 4, dy: 4) }
    let result = PrivacyRedactionDetector.avatarCandidates(contours: glyphs + messages, text: text,
      size: CGSize(width: 600, height: 800), seed: nil)
    #expect(result.isEmpty, "Antialiased text outlines must not become avatar redactions")
  }

  @Test func recognizedTextCannotSupplyAnAvatarPeerColumn() {
    let avatar = CGRect(x: 20, y: 60, width: 40, height: 40)
    let glyph = avatar.offsetBy(dx: 0, dy: 120)
    let message = CGRect(x: 76, y: 60, width: 220, height: 55)
    let text = [glyph, message.insetBy(dx: 10, dy: 12)]
    let contours = [avatar, glyph, message]
    let size = CGSize(width: 600, height: 800)
    #expect(PrivacyRedactionDetector.avatarCandidates(contours: contours, text: text, size: size, seed: nil).isEmpty)
    let seeded = PrivacyRedactionDetector.avatarCandidates(contours: contours, text: text, size: size, seed: avatar)
    #expect(seeded.count == 1 && seeded[0].rect.contains(avatar))
    let textSeeded = PrivacyRedactionDetector.avatarCandidates(contours: contours, text: text, size: size, seed: glyph)
    #expect(textSeeded.contains { $0.rect.contains(glyph) }, "An explicit sample remains authoritative")
  }

  @Test func textInsideAvatarsDoesNotRemoveTheirOuterBoundaries() {
    let avatars = [60, 180].map { CGRect(x: 20, y: $0, width: 40, height: 40) }
    let bubbles = avatars.map { CGRect(x: 76, y: $0.minY, width: 220, height: 55) }
    let text = avatars.map { $0.insetBy(dx: 10, dy: 10) } + bubbles.map { $0.insetBy(dx: 10, dy: 12) }
    let result = PrivacyRedactionDetector.avatarCandidates(contours: avatars + bubbles, text: text,
      size: CGSize(width: 600, height: 800), seed: nil)
    #expect(result.count == avatars.count)
    for avatar in avatars { #expect(result.contains { $0.rect.contains(avatar) }) }
  }

  @Test func chineseNamesProvideContextForImageAndTextMessages() async throws {
    let width = 734, height = 347
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
    context.setFillColor(CGColor(gray: 0.98, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let avatars = [64, 274].map { CGRect(x: 22, y: $0, width: 36, height: 36) }
    for avatar in avatars {
      context.setFillColor(NSColor.systemOrange.cgColor); context.fill(avatar)
    }
    // The first message is an image, with only its Chinese nickname as text context.
    context.setFillColor(CGColor(gray: 0.8, alpha: 1)); context.fill(CGRect(x: 74, y: 87, width: 158, height: 166))
    context.setFillColor(CGColor(gray: 0.93, alpha: 1)); context.fill(CGRect(x: 74, y: 298, width: 470, height: 49))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    for avatar in avatars {
      ("小林（斯理小）" as NSString).draw(at: CGPoint(x: 74, y: avatar.minY),
        withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.gray])
    }
    ("所有人 我已经劝很多人转行了" as NSString).draw(at: CGPoint(x: 84, y: 306),
      withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    let candidates = try await PrivacyRedactionDetector.shared.detect(image: #require(context.makeImage()), kind: .avatars)
    #expect(candidates.count == avatars.count * 2)
    for avatar in avatars {
      #expect(candidates.contains { $0.rect.contains(avatar) })
      // Sender nickname beside the top of each avatar should also be redacted.
      #expect(candidates.contains { $0.rect.minX > avatar.maxX && $0.rect.intersects(CGRect(x: 74, y: avatar.minY, width: 80, height: 16)) })
    }
    // Message body inside the bubble at y=306 must remain unredacted.
    #expect(!candidates.contains { $0.rect.intersects(CGRect(x: 84, y: 306, width: 200, height: 18)) },
      "Message text inside chat bubbles must remain outside redactions")
  }

  @Test func coloredAvatarsDoNotSuppressFaintAvatarBoundaries() async throws {
    let width = 640, height = 480
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
    context.setFillColor(CGColor(gray: 0.95, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let avatars = [60, 180, 300].map { CGRect(x: 24, y: $0, width: 46, height: 46) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    for (index, avatar) in avatars.enumerated() {
      context.setFillColor(index == 2 ? CGColor(gray: 0.92, alpha: 1) : NSColor.systemBlue.cgColor)
      context.fillEllipse(in: avatar)
      let bubble = CGRect(x: 88, y: avatar.minY, width: 280, height: 55)
      context.setFillColor(NSColor.white.cgColor); context.fill(bubble)
      ("Message ready 4827" as NSString).draw(at: CGPoint(x: 100, y: avatar.minY + 15),
        withAttributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: NSColor.black])
    }
    NSGraphicsContext.restoreGraphicsState()
    let image = try #require(context.makeImage())
    let candidates = try await PrivacyRedactionDetector.shared.detect(image: image, kind: .avatars)
    for avatar in avatars {
      #expect(candidates.contains { $0.rect.contains(CGPoint(x: avatar.midX, y: avatar.midY)) })
    }
  }

  @Test func longChatLayoutKeepsCandidatesAcrossSpatialIndexBoundaries() {
    let avatars = (0..<160).map { CGRect(x: $0 % 2 == 0 ? 20 : 540, y: $0 * 90 + 104, width: 40, height: 40) }
    let bubbles = avatars.map { CGRect(x: $0.minX < 300 ? 76 : 300, y: $0.minY, width: 220, height: 55) }
    let text = bubbles.map { $0.insetBy(dx: 10, dy: 12) }
    let result = PrivacyRedactionDetector.avatarCandidates(contours: avatars + bubbles, text: text,
      size: CGSize(width: 600, height: 15000), seed: nil)
    #expect(result.count == avatars.count)
    #expect(result.allSatisfy { $0.isIncluded })
    for (candidate, avatar) in zip(result, avatars) { #expect(candidate.rect.contains(avatar)) }
    // A text observation can span several index rows and must still exclude glyphs.
    let coveringText = CGRect(x: 0, y: 0, width: 600, height: 15000)
    #expect(PrivacyRedactionDetector.avatarCandidates(contours: avatars + bubbles, text: [coveringText],
      size: CGSize(width: 600, height: 15000), seed: nil).isEmpty)
  }

  @Test(arguments: [false, true])
  func textOnlyChatRecognizesMessageRowsWithWrapping(_ onRight: Bool) {
    let size = CGSize(width: 900, height: 490)
    func mirrored(_ rect: CGRect) -> CGRect {
      onRight ? CGRect(x: size.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height) : rect
    }
    let chat = [60, 118, 196, 254].map { CGRect(x: 24, y: $0, width: 40, height: 40) }
    let unrelated = CGRect(x: 24, y: 410, width: 40, height: 40)
    let avatars = chat.map(mirrored)
    let lines = (chat + [unrelated]).flatMap { avatar in
      [CGRect(x: 77, y: avatar.minY + 2, width: 85, height: 14),
       CGRect(x: 77, y: avatar.minY + 23, width: 260, height: 16)]
    } + [CGRect(x: 77, y: 161, width: 180, height: 16)]
    let text = lines.map(mirrored)
    let result = PrivacyRedactionDetector.avatarCandidates(contours: avatars + [mirrored(unrelated)] + text,
      text: text, size: size, seed: nil)
    #expect(result.count == avatars.count)
    for avatar in avatars { #expect(result.contains { $0.rect.contains(avatar) }) }

    // A description wrapping within a fixed-height settings row does not
    // move its neighboring rows in the way a wrapped chat message does.
    let settings = [50, 128, 206, 284].map { CGRect(x: 24, y: $0, width: 40, height: 40) }
    let labels = settings.flatMap { icon in
      [CGRect(x: 77, y: icon.minY + 2, width: 85, height: 14),
       CGRect(x: 77, y: icon.minY + 23, width: 260, height: 16)]
    } + [CGRect(x: 77, y: 171, width: 180, height: 16)]
    #expect(PrivacyRedactionDetector.avatarCandidates(contours: (settings + labels).map(mirrored),
      text: labels.map(mirrored), size: size, seed: nil).isEmpty)
  }

  @Test func textOnlyChatUsesRecognizedSenderAndWrappedMessage() async throws {
    let width = 690, height = 380
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
    context.setFillColor(CGColor(gray: 0.95, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let avatars = [40, 98, 178, 236].map { CGRect(x: 28, y: $0, width: 40, height: 40) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    let names = ["Robin", "Casey", "Dana", "Taylor"]
    for (index, avatar) in avatars.enumerated() {
      context.setFillColor(NSColor.systemBlue.cgColor); context.fillEllipse(in: avatar)
      (names[index] as NSString).draw(at: CGPoint(x: 82, y: avatar.minY),
        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.black])
      ("We can send the draft over after the meeting." as NSString).draw(at: CGPoint(x: 82, y: avatar.minY + 21),
        withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black])
    }
    ("Please add the notes from yesterday." as NSString).draw(at: CGPoint(x: 82, y: avatars[1].minY + 43),
      withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    let image = try #require(context.makeImage())
    let candidates = try await PrivacyRedactionDetector.shared.detect(image: image, kind: .avatars)
    #expect(candidates.count == avatars.count * 2)
    for avatar in avatars {
      #expect(candidates.contains { $0.rect.contains(avatar) })
      // Sender name on the top line beside each avatar should also be redacted.
      #expect(candidates.contains { $0.rect.minX >= 76 && $0.rect.minY <= avatar.minY + 10 && $0.rect.maxY < avatar.minY + 22 })
      // Message body below the sender name must remain unredacted.
      #expect(!candidates.contains { $0.rect.intersects(CGRect(x: 150, y: avatar.minY + 24, width: 160, height: 14)) })
    }
  }

  @Test func longScreenshotDetectsSmallAvatarsAcrossOverlappingStrips() async throws {
    let width = 520, height = 16000
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
    context.setFillColor(CGColor(gray: 0.89, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let avatars = [60, 1480, 2034, 3690, 15950].map { CGRect(x: 18, y: $0, width: 18, height: 18) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    for avatar in avatars {
      context.setFillColor(CGColor(gray: 0.91, alpha: 1)); context.fillEllipse(in: avatar)
      let bubble = CGRect(x: 46, y: avatar.minY, width: 180, height: 26)
      context.setFillColor(NSColor.white.cgColor); context.fill(bubble)
      ("Message ready 4827" as NSString).draw(at: CGPoint(x: 52, y: avatar.minY + 4),
        withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
    }
    NSGraphicsContext.restoreGraphicsState()
    let image = try #require(context.makeImage())
    let candidates = try await PrivacyRedactionDetector.shared.detect(image: image, kind: .avatars)
    #expect(candidates.count == avatars.count)
    for avatar in avatars { #expect(candidates.contains { $0.rect.contains(avatar) }) }
  }

  @Test func avatarLayoutUsesContextAndSeedRatherThanImageIdentity() {
    let avatars = [CGRect(x: 20, y: 60, width: 40, height: 40), CGRect(x: 20, y: 180, width: 42, height: 40), CGRect(x: 540, y: 300, width: 40, height: 40)]
    let messages = [CGRect(x: 76, y: 62, width: 220, height: 55), CGRect(x: 76, y: 182, width: 220, height: 55), CGRect(x: 300, y: 302, width: 220, height: 55)]
    let words = messages.map { $0.insetBy(dx: 10, dy: 12) }
    let results = PrivacyRedactionDetector.avatarCandidates(contours: avatars + messages, text: words, size: CGSize(width: 600, height: 800), seed: avatars[0])
    #expect(results.count == 3)
    #expect(results[0].isIncluded && results[1].isIncluded)
    #expect(!results[2].isIncluded, "A lone opposite-column candidate must be confirmed")
  }

  @Test func reviewAdjustCancelBatchUndoAndArchive() throws {
    let session = AnnotationSession(image: try checker())
    let original = session.document
    let candidate = PrivacyRedactionCandidate(rect: CGRect(x: 20, y: 30, width: 50, height: 40), confidence: 0.9)
    session.privacyReview = .init(kind: .faces, candidates: [candidate], style: .pixelate, intensity: 20)
    session.focusPrivacyCandidate(candidate.id)
    let moved = candidate.rect.offsetBy(dx: 10, dy: 15)
    session.moveSelectionRegion(to: moved)
    #expect(session.document == original)
    #expect(session.privacyReview?.candidates.first?.rect == moved)
    #expect(throws: AnnotationRenderer.Failure.pendingPrivacyReview) { try AnnotationRenderer().render(session: session) }
    session.cancelPrivacyRedaction()
    #expect(session.document == original && !session.hasPendingPrivacyRedaction)
    session.privacyReview = .init(kind: .avatars, candidates: [candidate], style: .pixelate, intensity: 20)
    session.selectRegion(CGRect(x: 100, y: 90, width: 35, height: 35)); session.addManualPrivacyRegion()
    session.applyPrivacyRedaction()
    #expect(session.marks.count == 2 && session.timeline.count == 2)
    let archive = try session.archive()
    let reopened = try AnnotationSession(archive: archive)
    #expect(reopened.marks == session.marks)
    session.undoManager.undo()
    #expect(session.document == original)
    session.undoManager.redo()
    #expect(session.marks.count == 2)
  }

  @Test func exportBakesBothStylesIntoPixelsAndPreservesOutside() throws {
    for style in [AnnotationTool.blur, .pixelate] {
      let session = AnnotationSession(image: try checker())
      let before = try AnnotationRenderer.pngData(for: session.image)
      session.privacyReview = .init(kind: .faces, candidates: [
        .init(rect: CGRect(x: 20, y: 25, width: 60, height: 70), confidence: 0.9)
      ], style: style, intensity: 20)
      session.applyPrivacyRedaction()
      let renderer = AnnotationRenderer()
      let output = try renderer.render(session: session)
      #expect(try AnnotationRenderer.pngData(for: output) != before)
      #expect(ColorSampling.hex(image: output, point: CGPoint(x: 150, y: 150)) == ColorSampling.hex(image: session.image, point: CGPoint(x: 150, y: 150)))
      let changed = (30..<60).contains { x in
        ColorSampling.hex(image: output, point: CGPoint(x: x, y: 42)) != ColorSampling.hex(image: session.image, point: CGPoint(x: x, y: 42))
      }
      #expect(changed)
    }
  }

  @Test func consecutiveFeaturesAndExcludedCandidate() throws {
    let session = AnnotationSession(image: try checker())
    for kind in [PrivacyRedactionKind.faces, .avatars] {
      session.privacyReview = .init(kind: kind, candidates: [
        .init(rect: CGRect(x: 10, y: kind == .faces ? 10 : 100, width: 30, height: 30), confidence: 1),
        .init(rect: CGRect(x: 100, y: 20, width: 30, height: 30), confidence: 0.58)
      ], style: .pixelate, intensity: 16)
      session.applyPrivacyRedaction()
    }
    #expect(session.marks.count == 2 && session.timeline.count == 3)
    session.undoManager.undo(); #expect(session.marks.count == 1)
    session.undoManager.undo(); #expect(session.marks.isEmpty)
  }

  @Test func fileExportRejectsPendingReviewThenWritesFlattenedPNG() throws {
    let controller = AnnotationWindowController(image: try checker(), onClose: {})
    let session = controller.session
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("privacy-redaction-\(UUID().uuidString).png")
    defer { session.cancelPrivacyRedaction(); controller.window?.close(); try? FileManager.default.removeItem(at: url) }
    session.privacyReview = .init(kind: .faces, candidates: [
      .init(rect: CGRect(x: 20, y: 20, width: 70, height: 60), confidence: 1)
    ], style: .blur, intensity: 24)
    #expect(throws: AnnotationRenderer.Failure.pendingPrivacyReview) { try controller.writePNG(to: url) }
    #expect(!FileManager.default.fileExists(atPath: url.path))
    session.applyPrivacyRedaction()
    let item = try controller.writePNG(to: url)
    defer { History.shared.delete(History.shared.items.first(where: { $0.item.persistentModelID == item.persistentModelID })) }
    let png = try AnnotationEditorCoordinator.decode(Data(contentsOf: url))
    #expect(png.width == 240 && png.height == 200)
    #expect(ColorSampling.hex(image: png, point: CGPoint(x: 40, y: 40)) != ColorSampling.hex(image: session.image, point: CGPoint(x: 40, y: 40)))
  }

  @Test func cancellationAndChangedDocumentNeverApplyStaleResults() async throws {
    let session = AnnotationSession(image: try checker())
    session.startPrivacyRedaction(.faces)
    session.cancelPrivacyRedaction()
    #expect(!session.hasPendingPrivacyRedaction)
    session.startPrivacyRedaction(.avatars)
    session.setBackground(.red)
    #expect(!session.hasPendingPrivacyRedaction)
    try await Task.sleep(for: .milliseconds(100))
    #expect(session.privacyReview == nil && session.marks.isEmpty)
  }

  @Test(arguments: [CGFloat(0.5), 1, 2, 4])
  func candidateDraggingUsesImageCoordinatesThroughCropPaddingAndZoom(_ zoom: CGFloat) throws {
    let session = AnnotationSession(image: try checker())
    var document = session.document
    document.crop = CGRect(x: 10, y: 15, width: 210, height: 170); document.padding = 10
    session.replaceDocument(document, name: "Fixture")
    let candidate = PrivacyRedactionCandidate(rect: CGRect(x: 40, y: 50, width: 50, height: 45), confidence: 1)
    session.privacyReview = .init(kind: .avatars, candidates: [candidate], style: .pixelate, intensity: 16)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { session.cancelPrivacyRedaction(); window.close() }
    session.updateViewport(size: canvas.bounds.size, backingScale: 2)
    session.setExplicitZoom(zoom)
    let geometry = document.geometry(for: session.bounds.size)
    func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
      let scale = canvas.imageRect.width / geometry.size.width
      let local = CGPoint(x: canvas.imageRect.minX + (point.x - geometry.crop.minX + geometry.inset) * scale,
        y: canvas.imageRect.minY + (point.y - geometry.crop.minY + geometry.inset) * scale)
      return try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(local, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    let start = CGPoint(x: candidate.rect.midX, y: candidate.rect.midY)
    let end = CGPoint(x: start.x + 12, y: start.y + 8)
    canvas.mouseDown(with: try event(.leftMouseDown, start))
    canvas.mouseDragged(with: try event(.leftMouseDragged, end))
    canvas.mouseUp(with: try event(.leftMouseUp, end))
    let rect = try #require(session.privacyReview?.candidates.first?.rect)
    #expect(abs(rect.minX - 52) < 0.001 && abs(rect.minY - 58) < 0.001)
    #expect(session.document == document)
    session.applyPrivacyRedaction()
    #expect(session.marks.first?.rect == rect)
  }

  @Test(arguments: PrivacyRedactionKind.allCases)
  func emptyResultsNameTheFeatureAndNotifyAgainOnEveryAttempt(_ kind: PrivacyRedactionKind) throws {
    let session = AnnotationSession(image: try checker())
    let original = session.document
    let firstID = session.privacyNotificationID
    session.applyDetectedPrivacyCandidates([], kind: kind, style: .blur, intensity: 16)
    #expect(session.message == NSLocalizedString(kind.emptyResultMessage, comment: ""))
    #expect(session.privacyNotificationID != firstID)
    let secondID = session.privacyNotificationID
    session.applyDetectedPrivacyCandidates([], kind: kind, style: .blur, intensity: 16)
    #expect(session.privacyNotificationID != secondID)
    #expect(session.document == original && session.privacyHighlightRects.isEmpty)
  }

  @Test func sensitiveEmptyResultsNotifyAgainAndUnlocatedTextKeepsItsWarning() async throws {
    let enabled = Preferences[.ocrModuleEnabled]
    Preferences[.ocrModuleEnabled] = true
    defer { Preferences[.ocrModuleEnabled] = enabled }
    let session = AnnotationSession(image: try checker())
    for _ in 0..<2 {
      let previous = session.privacyNotificationID
      session.startSensitiveRedaction { _ in .init() }
      await session.privacyDetectionTask?.value
      #expect(session.message == NSLocalizedString("No sensitive information found.", comment: ""))
      #expect(session.privacyNotificationID != previous)
      #expect(session.marks.isEmpty && session.privacyReview == nil)
    }
    session.startSensitiveRedaction { _ in .init(unlocatedCount: 1) }
    await session.privacyDetectionTask?.value
    #expect(session.message == NSLocalizedString("Sensitive text could not be located safely. Please redact it manually.", comment: ""))
  }

  @Test(arguments: PrivacyRedactionKind.allCases)
  func appliedRedactionsStartCompletionFeedbackWithoutChangingExports(_ kind: PrivacyRedactionKind) async throws {
    let session = AnnotationSession(image: try checker())
    let rect = CGRect(x: 40, y: 20, width: 50, height: 40)
    session.privacyReview = .init(kind: kind, candidates: [.init(rect: rect, confidence: 1)], style: .blur, intensity: 16)
    if kind == .sensitiveText { session.sensitiveState = .previewing; session.tool = .select }
    session.applyPrivacyRedaction()
    #expect(session.privacyHighlightRects == [rect] && session.privacyHighlightOpacity == 1)
    let before = try AnnotationRenderer.pngData(for: AnnotationRenderer().render(session: session))
    session.cancelPrivacyRedaction()
    let after = try AnnotationRenderer.pngData(for: AnnotationRenderer().render(session: session))
    #expect(before == after)
    #expect(session.privacyHighlightTask == nil && session.privacyHighlightRects.isEmpty)
    session.triggerPrivacyHighlight(rects: [rect])
    await session.privacyHighlightTask?.value
    #expect(session.privacyHighlightRects.isEmpty && session.privacyHighlightTask == nil)
  }

  @Test func newerCompletionFeedbackSurvivesThePreviousCleanupDeadline() async throws {
    let session = AnnotationSession(image: try checker())
    let first = CGRect(x: 10, y: 20, width: 30, height: 40)
    let second = CGRect(x: 90, y: 30, width: 40, height: 50)
    session.triggerPrivacyHighlight(rects: [first])
    let firstID = session.privacyHighlightID
    try await Task.sleep(for: .milliseconds(120))
    session.triggerPrivacyHighlight(rects: [second])
    #expect(session.privacyHighlightID != firstID)
    try await Task.sleep(for: .milliseconds(220))
    #expect(session.privacyHighlightRects == [second])
    session.cancelPrivacyRedaction()
    #expect(session.privacyHighlightTask == nil && session.privacyHighlightOpacity == 0)
  }

  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func rippleLayersUseExpansionAndFadeWithAnOpacityOnlyReducedMotionVariant(_ appearance: NSAppearance.Name) throws {
    let ripple = PrivacyCompletionRipple(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    ripple.appearance = NSAppearance(named: appearance)
    let rect = CGRect(x: 40, y: 50, width: 60, height: 40)
    ripple.show(id: UUID(), regions: [rect], reduceMotion: false)
    #expect(ripple.layer?.sublayers?.count == 2 && ripple.hitTest(.zero) == nil)
    let ring = try #require(ripple.layer?.sublayers?.first as? CAShapeLayer)
    ripple.effectiveAppearance.performAsCurrentDrawingAppearance {
      #expect(ring.strokeColor == FirrTheme.nativeAccent.cgColor)
    }
    #expect(ring.position == CGPoint(x: rect.midX, y: rect.midY))
    let group = try #require(ring.animation(forKey: "privacy-completion") as? CAAnimationGroup)
    let paths = group.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath } ?? []
    #expect(paths == ["opacity", "transform.scale"])
    let id = try #require(ripple.feedbackID)
    ripple.show(id: id, regions: [rect.offsetBy(dx: 20, dy: 10)], reduceMotion: false)
    #expect(ripple.layer?.sublayers?.first === ring)
    #expect(ring.position == CGPoint(x: rect.midX + 20, y: rect.midY + 10))
    ripple.show(id: UUID(), regions: [rect], reduceMotion: true)
    let reducedRing = try #require(ripple.layer?.sublayers?.first)
    let reduced = try #require(reducedRing.animation(forKey: "privacy-completion") as? CAAnimationGroup)
    #expect(ripple.layer?.sublayers?.count == 1)
    #expect(reduced.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath } == ["opacity"])
    ripple.clear()
    #expect(ripple.feedbackID == nil && ripple.layer?.sublayers?.isEmpty != false)
  }

  @Test(arguments: [CGFloat(0.5), 1, 2])
  func completionRegionsFollowCropPaddingAndZoom(_ zoom: CGFloat) throws {
    let session = AnnotationSession(image: try checker())
    var document = session.document
    document.crop = CGRect(x: 10, y: 15, width: 210, height: 170); document.padding = 12
    session.replaceDocument(document, name: "Fixture")
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    canvas.setFrameSize(CGSize(width: 600, height: 450))
    session.setExplicitZoom(zoom)
    let rect = CGRect(x: 40, y: 50, width: 60, height: 40)
    session.triggerPrivacyHighlight(rects: [rect])
    defer { session.cancelPrivacyRedaction() }
    canvas.synchronizePrivacyFeedback()
    let geometry = document.geometry(for: session.bounds.size)
    let scale = canvas.imageRect.width / geometry.size.width
    let mapped = try #require(canvas.privacyRipple.regions.first)
    #expect(abs(mapped.minX - (canvas.imageRect.minX + (rect.minX - geometry.crop.minX + geometry.inset) * scale)) < 0.01)
    #expect(abs(mapped.minY - (canvas.imageRect.minY + (rect.minY - geometry.crop.minY + geometry.inset) * scale)) < 0.01)
    #expect(abs(mapped.width - rect.width * scale) < 0.01 && abs(mapped.height - rect.height * scale) < 0.01)
  }

  @Test func universalAvatarsDetectStandaloneListSingleCardHorizontalStripAndCornerAvatar() async throws {
    func drawRichCircularAvatar(_ rect: CGRect, in context: CGContext, seed: Int) {
      context.saveGState()
      context.addEllipse(in: rect)
      context.clip()
      let palette: [NSColor] = [.systemTeal, .systemOrange, .systemPink, .systemIndigo, .systemGreen, .systemYellow]
      context.setFillColor(palette[seed % palette.count].cgColor)
      context.fill(rect)
      context.setFillColor(palette[(seed + 2) % palette.count].cgColor)
      context.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.18,
                                     width: rect.width * 0.5, height: rect.height * 0.42))
      context.setFillColor(palette[(seed + 4) % palette.count].cgColor)
      context.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.1, y: rect.minY + rect.height * 0.58,
                                     width: rect.width * 0.8, height: rect.height * 0.55))
      context.restoreGState()
    }

    // 1. Standalone comment/contact list on split dark-sidebar + white-card background (no chat bubbles).
    do {
      let width = 760, height = 420
      let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
      ctx.setFillColor(CGColor(red: 0.15, green: 0.16, blue: 0.20, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: 180, height: height))
      ctx.setFillColor(NSColor.white.cgColor)
      ctx.fill(CGRect(x: 180, y: 0, width: width - 180, height: height))
      let avatars = [60, 150, 240].map { CGRect(x: 210, y: $0, width: 44, height: 44) }
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
      for (index, avatar) in avatars.enumerated() {
        drawRichCircularAvatar(avatar, in: ctx, seed: index)
        ("User \(index + 1)" as NSString).draw(at: CGPoint(x: 268, y: avatar.minY + 2),
          withAttributes: [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.black])
        ("Comment body line for review" as NSString).draw(at: CGPoint(x: 268, y: avatar.minY + 23),
          withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.darkGray])
      }
      NSGraphicsContext.restoreGraphicsState()
      let detected = try await PrivacyRedactionDetector.shared.detect(image: #require(ctx.makeImage()), kind: .avatars)
      for avatar in avatars {
        #expect(detected.contains { $0.rect.contains(CGPoint(x: avatar.midX, y: avatar.midY)) })
      }
    }

    // 2. Single profile card (only 1 avatar) + top-right navbar avatar.
    do {
      let width = 760, height = 360
      let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
      ctx.setFillColor(CGColor(gray: 0.96, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
      // Top navigation bar
      ctx.setFillColor(CGColor(red: 0.14, green: 0.16, blue: 0.22, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: 56))
      let cornerAvatar = CGRect(x: 700, y: 10, width: 36, height: 36)
      drawRichCircularAvatar(cornerAvatar, in: ctx, seed: 3)
      // Single profile card
      ctx.setFillColor(NSColor.white.cgColor)
      ctx.fill(CGRect(x: 60, y: 110, width: 520, height: 140))
      let profileAvatar = CGRect(x: 86, y: 142, width: 58, height: 58)
      drawRichCircularAvatar(profileAvatar, in: ctx, seed: 1)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
      ("Alex Chen" as NSString).draw(at: CGPoint(x: 162, y: 146),
        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: NSColor.black])
      ("Product Designer based in Shanghai" as NSString).draw(at: CGPoint(x: 162, y: 174),
        withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.gray])
      NSGraphicsContext.restoreGraphicsState()
      let detected = try await PrivacyRedactionDetector.shared.detect(image: #require(ctx.makeImage()), kind: .avatars)
      #expect(detected.contains { $0.rect.contains(CGPoint(x: profileAvatar.midX, y: profileAvatar.midY)) })
      #expect(detected.contains { $0.rect.contains(CGPoint(x: cornerAvatar.midX, y: cornerAvatar.midY)) })
      // Profile display name ("Alex Chen") beside the avatar should also be redacted.
      #expect(detected.contains { $0.rect.intersects(CGRect(x: 162, y: 146, width: 90, height: 22)) })
    }

    // 3. Horizontal avatar row (group members / reaction strip).
    do {
      let width = 640, height = 240
      let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
      ctx.setFillColor(NSColor.white.cgColor)
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
      let rowAvatars = [80, 150, 220, 290].map { CGRect(x: $0, y: 90, width: 44, height: 44) }
      for (index, avatar) in rowAvatars.enumerated() {
        drawRichCircularAvatar(avatar, in: ctx, seed: index)
      }
      let detected = try await PrivacyRedactionDetector.shared.detect(image: #require(ctx.makeImage()), kind: .avatars)
      for avatar in rowAvatars {
        #expect(detected.contains { $0.rect.contains(CGPoint(x: avatar.midX, y: avatar.midY)) })
      }
    }
  }

  @Test func avatarRedactionCoversSmallPortraitAvatarWithoutRedactingLargePhoto() async throws {
    let fixtureURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .appendingPathComponent("Fixtures/guy.jpeg")
    let source = try #require(NSImage(contentsOf: fixtureURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let width = 820, height = 560
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    // Draw small circular portrait avatar near top-left (CGContext y is bottom-up here).
    let avatarTopLeft = CGRect(x: 40, y: 36, width: 52, height: 52)
    let avatarCG = CGRect(x: avatarTopLeft.minX, y: CGFloat(height) - avatarTopLeft.maxY,
                          width: avatarTopLeft.width, height: avatarTopLeft.height)
    ctx.saveGState()
    ctx.addEllipse(in: avatarCG)
    ctx.clip()
    ctx.draw(source, in: avatarCG)
    ctx.restoreGState()

    // Draw a large article photo with the same person below (should NOT be redacted by .avatars).
    let largeTopLeft = CGRect(x: 110, y: 140, width: 420, height: 360)
    let largeCG = CGRect(x: largeTopLeft.minX, y: CGFloat(height) - largeTopLeft.maxY,
                         width: largeTopLeft.width, height: largeTopLeft.height)
    ctx.draw(source, in: largeCG)

    ctx.saveGState()
    ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    ("Daniel Wu" as NSString).draw(at: CGPoint(x: 108, y: 42),
      withAttributes: [.font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: NSColor.black])
    ("Shared a new photo" as NSString).draw(at: CGPoint(x: 108, y: 66),
      withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.gray])
    NSGraphicsContext.restoreGraphicsState()
    ctx.restoreGState()

    let detected = try await PrivacyRedactionDetector.shared.detect(image: #require(ctx.makeImage()), kind: .avatars)
    #expect(detected.contains { $0.rect.contains(CGPoint(x: avatarTopLeft.midX, y: avatarTopLeft.midY)) })
    #expect(!detected.contains { candidate in
      let overlap = candidate.rect.intersection(largeTopLeft)
      return !overlap.isNull && overlap.width * overlap.height > largeTopLeft.width * largeTopLeft.height * 0.25
    }, "Large article photo must be left to Redact faces, not Redact chat avatars")
  }

  @Test func nicknameFilteringStripsTimestampsAndRejectsNonNicknames() {
    let stripped = PrivacyRedactionDetector.nicknamePrefixRange(in: "Robin  10:30")
    #expect(stripped.map { String("Robin  10:30"[$0]) } == "Robin")
    let relative = PrivacyRedactionDetector.nicknamePrefixRange(in: "小林 · 5分钟前")
    #expect(relative.map { String("小林 · 5分钟前"[$0]) } == "小林")
    #expect(PrivacyRedactionDetector.looksLikeNickname("小林（斯理小）"))
    #expect(PrivacyRedactionDetector.looksLikeNickname("Alex Chen"))
    #expect(PrivacyRedactionDetector.looksLikeNickname("Robin 10:30"))
    #expect(!PrivacyRedactionDetector.looksLikeNickname("14:32"))
    #expect(!PrivacyRedactionDetector.looksLikeNickname("昨天"))
    #expect(!PrivacyRedactionDetector.looksLikeNickname("We can send the draft over after the meeting."))
  }

  @Test func conversationPreviewSenderPrefixesAndMentionsAreNames() {
    func sender(_ text: String) -> String? {
      PrivacyRedactionDetector.senderPrefixRange(in: text).map { String(text[$0]) }
    }
    #expect(sender("[9]林：不准就对了") == "[9]林")
    #expect(sender("[20]雪莉-客服-售后：请稍等") == "[20]雪莉-客服-售后")
    #expect(sender("20］雪莉-客服-售后：请稍等") == "20］雪莉-客服-售后")
    #expect(sender("香氛生产厂家ally：财叔坐车回来") == "香氛生产厂家ally")
    #expect(sender("薇薇: 今天用muse把社媒串联了") == "薇薇")
    #expect(sender("Robin: see you") == "Robin")
    for text in ["17:48", "这就不清楚了。这个人是专业做这个的", "时间：明天下午", "https://example.com",
                 "Re: weekly sync", "可", "[9]：空"] {
      #expect(sender(text) == nil, "\(text)")
    }
    let text = "[9]王志豪: @锦铭 ok ＠麦声鑫-方案8部 alice@example.com"
    #expect(PrivacyRedactionDetector.mentionRanges(in: text).map { String(text[$0]) } == ["@锦铭", "＠麦声鑫-方案8部"])
  }

  @Test func conversationListRedactsPreviewSendersAndRecoversMissedRows() {
    // Geometry from a WeChat conversation list: avatar 42 px, rows every 65 px.
    let size = CGSize(width: 401, height: 650)
    typealias Line = PrivacyRedactionDetector.RecognizedTextLine
    func line(_ text: String, x: CGFloat = 62, y: CGFloat, width: CGFloat, height: CGFloat = 16) -> Line {
      let rect = CGRect(x: x, y: y, width: width, height: height)
      func part(_ range: Range<String.Index>?) -> CGRect? {
        range.map { PrivacyRedactionDetector.proportionalRect(text: text, range: $0, in: rect) }
      }
      return Line(rect: rect, nicknameRect: rect, text: text,
                  senderRect: part(PrivacyRedactionDetector.senderPrefixRange(in: text)),
                  mentionRects: PrivacyRedactionDetector.mentionRanges(in: text).compactMap(part))
    }
    let tops: [CGFloat] = [128, 193, 258, 323, 388, 453]
    let titles = ["[工作]售后沟通", "[其它]珠江壹城接驳车", "[工作]主销一家亲", "Jant Early", "运营群", "亢世贝"]
    let previews = ["[20]雪莉-客服-售后：请稍等", "香氛生产厂家ally：财叔坐车回来", "[11]赖惠聪：@麦声鑫 方案",
                    "薇薇：今天用muse把社媒串联了", "[9]王志豪: @锦铭 收到请回复一下谢谢大家好的", "亢世贝可：现在倒这个也差不多"]
    var lines: [Line] = []
    for (index, top) in tops.enumerated() {
      lines.append(line(titles[index], y: top + 5, width: 120, height: 18))
      lines.append(line(previews[index], y: top + 28, width: 250))
      lines.append(line("17:4\(index)", x: 309, y: top + 8, width: 30, height: 10))
    }
    let avatarRects = tops.map { CGRect(x: 15, y: $0, width: 42, height: 42) }
    // Rows 0 and 3 (group grid / photo) were missed by the avatar detector.
    let detected = avatarRects.enumerated().filter { ![0, 3].contains($0.offset) }.map(\.element)
    let recovered = PrivacyRedactionDetector.listRowAvatars(avatars: detected, textLines: lines,
      contours: avatarRects, size: size)
    #expect(recovered.count == 2)
    for index in [0, 3] { #expect(recovered.contains { $0.contains(avatarRects[index].insetBy(dx: 2, dy: 2)) }) }

    let names = PrivacyRedactionDetector.nicknameCandidates(avatars: detected + recovered, textLines: lines,
      contours: avatarRects, size: size)
    for (index, top) in tops.enumerated() {
      // Title and preview sender are covered; times stay visible.
      #expect(names.contains { $0.rect.intersects(CGRect(x: 70, y: top + 8, width: 20, height: 10)) })
      #expect(names.contains { $0.rect.contains(CGPoint(x: 66, y: top + 36)) }, "sender row \(index)")
      #expect(!names.contains { $0.rect.intersects(CGRect(x: 309, y: top + 8, width: 30, height: 10)) })
      // The message tail after the sender is never covered.
      #expect(!names.contains { $0.rect.contains(CGPoint(x: 300, y: top + 36)) }, "message row \(index)")
    }
    // @mentions in previews are covered.
    #expect(names.filter { abs($0.rect.midY - (tops[4] + 36)) < 6 }.count == 2)
    #expect(names.filter { abs($0.rect.midY - (tops[2] + 36)) < 6 }.count == 2)
  }

  @Test(arguments: [false, true])
  func compactGroupRowRedactsThumbnailAndTitleWithoutPreview(_ ocrMergesThumbnail: Bool) {
    typealias Line = PrivacyRedactionDetector.RecognizedTextLine
    let avatars = [7.0, 72, 137].map { CGRect(x: 10, y: $0, width: 48, height: 48) }
    let size = CGSize(width: 350, height: 228)
    let times = [16.0, 81, 146].map { y -> Line in
      let rect = CGRect(x: 310, y: y, width: 26, height: 10)
      return Line(rect: rect, nicknameRect: rect, text: "16:42")
    }
    let thumbnail = CGRect(x: 16, y: 207, width: 36, height: 13)
    let visibleTitle = CGRect(x: 61, y: 209, width: 165, height: 14)
    let observedTitle = ocrMergesThumbnail ? visibleTitle.union(thumbnail) : visibleTitle
    let time = CGRect(x: 310, y: 211, width: 26, height: 10)
    let title = Line(rect: observedTitle, nicknameRect: observedTitle, text: "工程協作群")
    let row = times + [title, .init(rect: time, nicknameRect: time, text: "16:18")]
    let candidates = PrivacyRedactionDetector.compactListRowCandidates(
      avatars: avatars, textLines: row, contours: [thumbnail], size: size
    )
    #expect(candidates.count == 2)
    #expect(candidates.contains { $0.rect.contains(thumbnail) })
    #expect(candidates.contains { $0.rect.contains(visibleTitle) })
    #expect(candidates.allSatisfy { !$0.rect.intersects(time) })

    #expect(PrivacyRedactionDetector.compactListRowCandidates(
      avatars: avatars, textLines: row, contours: [], size: size
    ).isEmpty)
    #expect(PrivacyRedactionDetector.compactListRowCandidates(
      avatars: Array(avatars.dropLast()), textLines: row, contours: [thumbnail], size: size
    ).isEmpty)
    let offGrid = CGAffineTransform(translationX: 0, y: -21)
    let displacedTime = time.applying(offGrid)
    let displacedTitle = observedTitle.applying(offGrid)
    #expect(PrivacyRedactionDetector.compactListRowCandidates(
      avatars: avatars, textLines: times + [
        .init(rect: displacedTitle, nicknameRect: displacedTitle, text: title.text),
        .init(rect: displacedTime, nicknameRect: displacedTime, text: "16:18")
      ], contours: [thumbnail.applying(offGrid)], size: size
    ).isEmpty)
  }

  @Test func horizontalStripLabelsSmallCardAuthorsAndEdgeClippedRowsAreRedacted() {
    typealias Line = PrivacyRedactionDetector.RecognizedTextLine
    let size = CGSize(width: 781, height: 839)
    func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> Line {
      let rect = CGRect(x: x, y: y, width: width, height: height)
      return Line(rect: rect, nicknameRect: rect, text: text)
    }

    // 1. Top-right horizontal avatar strip with labels centered below each avatar.
    let stripAvatars = [482.0, 562, 642, 722].map { CGRect(x: $0, y: 52, width: 42, height: 42) }
    let stripLabels = [
      line("● 方伟看十年", x: 465, y: 100, width: 74, height: 16),
      line("• 哥飞", x: 559, y: 100, width: 44, height: 14),
      line("走路带风的.", x: 607, y: 100, width: 90, height: 14),
      line("产品犬舍", x: 709, y: 100, width: 52, height: 16)
    ]
    let sectionHeader = line("常看的号", x: 465, y: 28, width: 52, height: 16)

    // 2. Vertical column of small inline feed-card avatars (20x20) with ~16-18 px author names.
    let cardAvatars = [160.0, 290, 420, 548, 676].map { CGRect(x: 488, y: $0, width: 20, height: 20) }
    let cardAuthors = [
      line("小众消息", x: 511, y: 162, width: 58, height: 18),
      line("方伟看十年", x: 511, y: 292, width: 70, height: 16),
      line("哥飞", x: 511, y: 422, width: 30, height: 14),
      line("水云山之书舍", x: 511, y: 547, width: 86, height: 18),
      line("不解难题", x: 513, y: 677, width: 56, height: 16)
    ]
    let cardHeadlines = [
      line("拼多多行业回款最快？自动收货缩短到8天", x: 485, y: 188, width: 290, height: 18),
      line("投机是会上瘾的", x: 485, y: 316, width: 102, height: 18),
      line("年入1030万元的开源公司，没有销售团队", x: 485, y: 444, width: 260, height: 22),
      line("投资者最稀缺的自由，可能不是财富自由", x: 485, y: 573, width: 256, height: 20),
      line("“优势已被替代、资本尚未收回”", x: 485, y: 701, width: 200, height: 20)
    ]
    let allAvatars = stripAvatars + cardAvatars
    let allLines = [sectionHeader] + stripLabels + cardAuthors + cardHeadlines
    let nicknames = PrivacyRedactionDetector.nicknameCandidates(
      avatars: allAvatars, textLines: allLines, contours: allAvatars, size: size
    )

    for label in stripLabels {
      #expect(nicknames.contains { $0.rect.intersects(label.rect) }, "Expected strip label '\(label.text)' to be redacted")
    }
    #expect(!nicknames.contains { $0.rect.intersects(sectionHeader.rect) }, "Section header above strip must stay visible")

    for author in cardAuthors {
      #expect(nicknames.contains { $0.rect.intersects(author.rect) }, "Expected card author '\(author.text)' to be redacted")
    }
    for headline in cardHeadlines {
      #expect(!nicknames.contains { $0.rect.intersects(headline.rect) }, "Article headline '\(headline.text)' must stay visible")
    }

    // 3. Bottom-edge-clipped feed-card avatar (20x7) continuing the vertical column + clipped name sliver.
    let clippedAvatar = CGRect(x: 488, y: 804, width: 20, height: 7)
    let offGridFragment = CGRect(x: 488, y: 760, width: 20, height: 7)
    let edgeClipped = PrivacyRedactionDetector.edgeClippedColumnCandidates(
      avatars: allAvatars, nicknames: nicknames.map(\.rect),
      contours: allAvatars + [clippedAvatar, offGridFragment], size: size
    )
    #expect(edgeClipped.count == 2)
    #expect(edgeClipped.contains { $0.rect.contains(clippedAvatar) })
    #expect(edgeClipped.contains { $0.rect.minX >= clippedAvatar.maxX && $0.rect.minY <= clippedAvatar.minY && $0.rect.width >= 30 })
    #expect(!edgeClipped.contains { $0.rect.intersects(offGridFragment) })
  }

  private func checker() throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 240, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for y in stride(from: 0, to: 200, by: 4) {
      for x in stride(from: 0, to: 240, by: 4) {
        context.setFillColor((x / 4 + y / 4) % 2 == 0 ? NSColor.white.cgColor : NSColor.black.cgColor)
        context.fill(CGRect(x: x, y: y, width: 4, height: 4))
      }
    }
    return try #require(context.makeImage())
  }
}

}
