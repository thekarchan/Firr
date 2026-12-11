import AppKit
import Testing
import Vision
import os
@testable import Firr

@MainActor @Suite(.serialized) struct SensitiveTextTests {
  @Test func repreviewReusesOnlyTheUnchangedSuccessfulDetection() async throws {
    let session = AnnotationSession(image: try fixtureImage())
    session.sensitiveWindowActive = true
    defer { session.cancelPrivacyRedaction() }
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let detect: @Sendable (CGImage) async throws -> SensitiveTextDetection = { _ in
      calls.withLock { $0 += 1 }
      return .init(candidates: [.init(rect: CGRect(x: 20, y: 25, width: 50, height: 20), confidence: 0.75, isIncluded: true)])
    }
    session.startSensitiveRedaction(detect: detect)
    await session.privacyDetectionTask?.value
    let candidate = try #require(session.privacyReview?.candidates.first)
    session.togglePrivacyCandidate(candidate.id)
    #expect(session.sensitiveSelectedCount == 0)
    session.cancelPrivacyRedaction()
    session.startSensitiveRedaction(detect: detect)
    await session.privacyDetectionTask?.value
    #expect(calls.withLock { $0 } == 1)
    #expect(session.sensitiveState == .previewing && session.sensitiveSelectedCount == 1)
    #expect(session.privacyReview?.candidates.first?.rect == candidate.rect)
    #expect(session.privacyReview?.candidates.first?.confidence == candidate.confidence)
    #expect(session.sensitiveSecondsRemaining == 5 && session.marks.isEmpty)
  }

  @Test(arguments: ["document", "source", "disabled"])
  func sensitiveRepreviewInvalidatesWhenItsInputOrAvailabilityChanges(_ change: String) async throws {
    let session = AnnotationSession(image: try fixtureImage())
    defer { session.cancelPrivacyRedaction() }
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let detect: @Sendable (CGImage) async throws -> SensitiveTextDetection = { _ in
      calls.withLock { $0 += 1 }
      return .init(candidates: [.init(rect: CGRect(x: 20, y: 25, width: 50, height: 20), confidence: 1)])
    }
    session.startSensitiveRedaction(detect: detect)
    await session.privacyDetectionTask?.value
    session.cancelPrivacyRedaction()
    switch change {
    case "document": session.setBackground(.red)
    case "source": session.flipImage(horizontal: true)
    default: session.setOCRAvailability(false); session.setOCRAvailability(true)
    }
    session.startSensitiveRedaction(detect: detect)
    await session.privacyDetectionTask?.value
    #expect(calls.withLock { $0 } == 2)
    #expect(session.sensitiveState == .previewing && session.sensitiveSelectedCount == 1)
  }

  @Test(arguments: ["empty", "incomplete", "large", "failed", "cancelled"])
  func sensitiveRepreviewNeverReusesUncertainOrUnboundedResults(_ outcome: String) async throws {
    let session = AnnotationSession(image: try fixtureImage())
    defer { session.cancelPrivacyRedaction() }
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let detect: @Sendable (CGImage) async throws -> SensitiveTextDetection = { _ in
      calls.withLock { $0 += 1 }
      if outcome == "failed" { throw CocoaError(.fileReadCorruptFile) }
      if outcome == "cancelled" { throw CancellationError() }
      if outcome == "empty" { return .init() }
      let count = outcome == "large" ? 1025 : 1
      return .init(candidates: (0..<count).map { _ in
        .init(rect: CGRect(x: 20, y: 25, width: 50, height: 20), confidence: 1)
      }, unlocatedCount: outcome == "incomplete" ? 1 : 0)
    }
    for _ in 0..<2 {
      session.startSensitiveRedaction(detect: detect)
      await session.privacyDetectionTask?.value
      if outcome == "large" { #expect(session.privacyReview?.candidates.count == 1025) }
      if outcome == "incomplete" { #expect(session.privacyReview?.unlocatedCount == 1) }
      session.cancelPrivacyRedaction()
    }
    #expect(calls.withLock { $0 } == 2)
  }

  @Test func cachedSensitiveGeometryKeepsItsCropMappingAndReleasesWithTheCanvas() async throws {
    weak var released: AnnotationSession?
    do {
      let session = AnnotationSession(image: try fixtureImage())
      released = session
      var document = session.document
      document.crop = CGRect(x: 10, y: 15, width: 180, height: 130)
      session.replaceDocument(document, name: "Crop fixture")
      let calls = OSAllocatedUnfairLock(initialState: 0)
      let detect: @Sendable (CGImage) async throws -> SensitiveTextDetection = { _ in
        calls.withLock { $0 += 1 }
        return .init(candidates: [.init(rect: CGRect(x: 20, y: 25, width: 50, height: 20), confidence: 1)])
      }
      for _ in 0..<2 {
        session.startSensitiveRedaction(detect: detect)
        await session.privacyDetectionTask?.value
        #expect(session.privacyReview?.candidates.first?.rect == CGRect(x: 30, y: 40, width: 50, height: 20))
        session.cancelPrivacyRedaction()
      }
      #expect(calls.withLock { $0 } == 1)
    }
    #expect(released == nil)
  }

  @Test func workerGeometryPreservesExactRegionsAndUnlocatedCount() throws {
    let response = OCRWorkerResponse(text: nil, sensitiveRegions: [
      .init(box: .init(x: 14, y: 27, width: 38, height: 19), confidence: 0.5)
    ], unlocatedCount: 2)
    let decoded = try JSONDecoder().decode(OCRWorkerResponse.self, from: JSONEncoder().encode(response))
    let result = try OCRWorkerClient.sensitiveDetection(from: decoded, size: CGSize(width: 100, height: 100))
    #expect(result.unlocatedCount == 2)
    let candidate = try #require(result.candidates.first)
    #expect(candidate.rect == CGRect(x: 14, y: 27, width: 38, height: 19))
    #expect(candidate.confidence == 0.5 && candidate.isIncluded)
    let empty = try OCRWorkerClient.sensitiveDetection(from: .init(text: nil, sensitiveRegions: [], unlocatedCount: 0), size: CGSize(width: 100, height: 100))
    #expect(empty.candidates.isEmpty && empty.unlocatedCount == 0)
  }

  @Test func workerCannotTurnMissingOrInvalidGeometryIntoSuccess() {
    let size = CGSize(width: 100, height: 100)
    for response in [OCRWorkerResponse(text: "ordinary OCR"),
      .init(text: nil, failed: true, sensitiveRegions: [], unlocatedCount: 0),
      .init(text: nil, sensitiveRegions: [], unlocatedCount: -1)] {
      #expect(throws: OCRWorkerFailure.invalidResponse) { try OCRWorkerClient.sensitiveDetection(from: response, size: size) }
    }
    for box in [TextBoundingBox(x: -1, y: 0, width: 10, height: 10),
      .init(x: 99, y: 0, width: 10, height: 10), .init(x: 0, y: 0, width: 0, height: 10),
      .init(x: .nan, y: 0, width: 10, height: 10)] {
      let response = OCRWorkerResponse(text: nil, sensitiveRegions: [.init(box: box, confidence: 1)], unlocatedCount: 0)
      #expect(throws: OCRWorkerFailure.invalidResponse) { try OCRWorkerClient.sensitiveDetection(from: response, size: size) }
    }
  }

  @Test(arguments: [
    ("手机：13800138000 请联系", "13800138000"),
    ("电话：010-88886666 下班后", "010-88886666"),
    ("Call +1 (415) 555-0123 tomorrow", "+1 (415) 555-0123"),
    ("邮箱 alice@example.com，姓名张三", "alice@example.com"),
    ("身份证 11010519491231002X 仅验证", "11010519491231002X"),
    ("卡号 4111 1111 1111 1111 请核对", "4111 1111 1111 1111"),
    ("广东省深圳市南山区科技路100号3栋201室 收件人张三", "广东省深圳市南山区科技路100号3栋201室"),
    ("地址：中山路88号 姓名张三", "中山路88号"),
    ("北京市朝阳区建国路88号 电话", "北京市朝阳区建国路88号"),
    ("地址：臺北市信義區信義路5號", "臺北市信義區信義路5號"),
    ("地址：浙江省\n杭州市西湖区文三路90号 请查收", "浙江省\n杭州市西湖区文三路90号"),
    ("Ship to 123 Main Street Apt 4B, thanks", "123 Main Street Apt 4B")
  ]) func matchesOnlySensitiveSubstring(_ fixture: (String, String)) {
    let values = SensitiveTextMatcher.matches(in: fixture.0).map { (fixture.0 as NSString).substring(with: $0.range) }
    #expect(values.contains(fixture.1), "Matches: \(values)")
  }

  @Test func identifierValidationAndNegativeExamples() {
    #expect(SensitiveTextMatcher.validIdentity("11010519491231002X"))
    #expect(!SensitiveTextMatcher.validIdentity("11010519490231002X"))
    #expect(!SensitiveTextMatcher.validIdentity("110105194912310021"))
    #expect(SensitiveTextMatcher.validLuhn("4111111111111111"))
    #expect(!SensitiveTextMatcher.validLuhn("4111111111111112"))
    for text in ["订单号 ABC12345", "版本 2026.10.23", "Release 2026.10.31", "金额 123.45", "金额 1998元", "0000000000000000", "普通文字，没有个人信息", "1岁 3岁 18岁 30岁 40岁 50岁 60岁", "生成 10 条", "提交"] {
      #expect(SensitiveTextMatcher.matches(in: text).isEmpty, "\(text)")
    }
    let identity = SensitiveTextMatcher.matches(in: "11010519491231002X")
    #expect(identity.count == 1 && identity.first?.kind == .identity)
  }

  @Test(arguments: [
    // Addresses & address-like fields (without house numbers, rural, expanded labels, multi-line, English)
    ("北京市朝阳区望京SOHO", "北京市朝阳区望京SOHO"),
    ("广东省深圳市南山区粤海街道科技园", "广东省深圳市南山区粤海街道科技园"),
    ("户籍地址：浙江省杭州市余杭区文一西路", "浙江省杭州市余杭区文一西路"),
    ("通讯地址：上海市浦东新区陆家嘴环路", "上海市浦东新区陆家嘴环路"),
    ("籍贯：江苏省南京市玄武区", "江苏省南京市玄武区"),
    ("住址：浙江省杭州市西湖区\n文三路90号3栋201室", "浙江省杭州市西湖区\n文三路90号3栋201室"),
    ("Mailing address: 742 Evergreen Terrace", "742 Evergreen Terrace"),
    ("Send mail to P.O. Box 12345 today", "P.O. Box 12345"),
    ("Located in San Francisco, CA 94105", "San Francisco, CA 94105"),
    // Years, dates & birth dates
    ("入学日期 2026年09月01日", "2026年09月01日"),
    ("预计毕业日期 2029年01月31日", "2029年01月31日"),
    ("出生年月：1995年8月", "1995年8月"),
    ("DOB: 04/08/1995", "04/08/1995"),
    ("Born on Aug 4, 1995", "Aug 4, 1995"),
    ("毕业于 2018年", "2018年"),
    ("工作经历 2019-2023", "2019-2023"),
    ("成立于 2024 总部", "2024"),
    // Phone numbers (parenthesized area code, dot-separated, HK/TW, 400 hotline, labeled)
    ("座机：(010) 88886666", "(010) 88886666"),
    ("电话：138.0013.8000", "138.0013.8000"),
    ("香港电话 +852 9123 4567", "+852 9123 4567"),
    ("客服热线 400-123-4567", "400-123-4567"),
    ("传真：021-62345678", "021-62345678"),
    // Names (expanded Chinese/English labels, minority separator, phone-adjacent, unlabeled NLTagger)
    ("收件人：王小明", "王小明"),
    ("联系人：李建国", "李建国"),
    ("户名：赵敏", "赵敏"),
    ("患者：买买提·艾力", "买买提·艾力"),
    ("Passenger: John Smith", "John Smith"),
    ("张三 13800138000", "张三"),
    ("13800138000 李四", "李四"),
    ("Please ask Michael Jordan to review this", "Michael Jordan")
  ]) func matchesExpandedAddressesYearsDatesPhonesAndNames(_ fixture: (String, String)) {
    let values = SensitiveTextMatcher.matches(in: fixture.0).map { (fixture.0 as NSString).substring(with: $0.range) }
    #expect(values.contains(fixture.1), "Expected '\(fixture.1)' in matches: \(values) for '\(fixture.0)'")
  }

  @Test(arguments: [
    ("💬 邮箱：ａｌｉｃｅ＠ｅｘａｍｐｌｅ．ｃｏｍ", "ａｌｉｃｅ＠ｅｘａｍｐｌｅ．ｃｏｍ", SensitiveTextMatcher.Kind.email),
    ("手機：１３８００１３８０００", "１３８００１３８０００", .phone),
    ("护照号：E12345678 | 状态：已签发", "E12345678", .identity),
    ("SSN: 987-65-4320; status pending", "987-65-4320", .identity),
    ("Full name: Zoë O’Neill  Status: active", "Zoë O’Neill", .identity),
    ("微信號：sample_user01", "sample_user01", .account),
    ("銀行帳號：０１２３４５６７８９", "０１２３４５６７８９", .bankCard),
    ("IBAN: GB82 WEST 1234 5698 7654 32", "GB82 WEST 1234 5698 7654 32", .bankCard),
    ("IBAN: GB82WEST12345698765432; pending", "GB82WEST12345698765432", .bankCard),
    ("一次性密碼：０１２３４５", "０１２３４５", .secret),
    ("CVV: 123", "123", .secret),
    ("API key: test_token.4-Z", "test_token.4-Z", .secret),
    ("Password: example#four", "example#four", .secret)
  ]) func labeledPrivateFieldsPreserveExactOriginalRanges(_ fixture: (String, String, SensitiveTextMatcher.Kind)) {
    let matches = SensitiveTextMatcher.matches(in: fixture.0)
    #expect(matches.map { (fixture.0 as NSString).substring(with: $0.range) } == [fixture.1])
    #expect(matches.first?.kind == fixture.2)
  }

  @Test(arguments: [
    "订单号：13800138000", "Tracking number: 4111111111111111", "Invoice ID: 62258068940569410",
    "版本号：１３８００１３８０００", "SKU ABC13800138000Z", "Build: 4155550123",
    "Log entry: 123456", "Reference: E12345678", "Password: required", "API key: hidden",
    "Passport: pending", "Password:\nRequired to continue", "IBAN: GB83WEST12345698765432",
    "IBAN: GB82 WEST 1234 5698 7654 33"
  ]) func businessReferencesAndPlaceholderValuesAreNotSensitive(_ text: String) {
    #expect(SensitiveTextMatcher.matches(in: text).isEmpty)
  }

  @Test(arguments: [
    ("姓名：陈瑞 男 民族 汉", "陈瑞"),
    ("姓名 陈瑞", "陈瑞"),
    ("Mx 陈瑞", "陈瑞"),
    ("出生 1995年8月4日", "1995年8月4日"),
    ("比生 1995年8月4日", "1995年8月4日"),
    ("有效期限 2018.06.26 - 2028.06.26", "2018.06.26 - 2028.06.26"),
    ("签发机关 广州市公安局海珠区分局", "广州市公安局海珠区分局"),
    ("62258068940569410", "62258068940569410"),
    ("招商银行(一卡通(借记卡))\n62258098958850610", "62258098958850610"),
    ("住址 C座18层盛世创富技术部", "C座18层盛世创富技术部"),
    ("A栋3单元502室", "A栋3单元502室"),
    ("苏启亮\n男\n1992年09月18日", "苏启亮"),
    ("苏启亮\n男\n1992年09月18日", "1992年09月18日"),
    ("苏启亮\n男 1992年09月18日", "苏启亮"),
    ("苏启亮 男 1992年09月18日", "苏启亮"),
    ("男 1992年09月18日", "1992年09月18日"),
    ("女 汉族 1995年8月4日", "1995年8月4日"),
    ("性别：男 1992年09月18日", "1992年09月18日"),
    ("陈瑞\n男 民族 汉\n1995年8月4日", "陈瑞")
  ]) func matchesIDCardFieldsAndExpandedCards(_ fixture: (String, String)) {
    let values = SensitiveTextMatcher.matches(in: fixture.0).map { (fixture.0 as NSString).substring(with: $0.range) }
    #expect(values.contains(fixture.1), "Matches: \(values)")
  }

  @Test(arguments: ["身份证 ", "身份证号码：", "身份證號：", "National identity number: "])
  func explicitIdentityLabelsProtectNumbersWithAnInvalidChecksum(_ label: String) {
    let number = "110101199003071234"
    #expect(!SensitiveTextMatcher.validIdentity(number))
    let text = "请核对 " + label + number + "，谢谢"
    let matches = SensitiveTextMatcher.matches(in: text)
    #expect(matches.count == 1)
    #expect(matches.first?.kind == .identity)
    if let match = matches.first { #expect((text as NSString).substring(with: match.range) == number) }
  }

  @Test(arguments: ["", "订单号：", "业务 ID：", "手机号："])
  func unlabelledInvalidIdentityNumbersDoNotBecomeIdentityMatches(_ label: String) {
    #expect(SensitiveTextMatcher.matches(in: label + "110101199003071234").isEmpty)
  }

  @Test func selectionUndoRedoAndOpaquePNG() throws {
    let session = AnnotationSession(image: try fixtureImage())
    let original = try AnnotationRenderer.pngData(for: session.image)
    prepare(session)
    let excluded = try #require(session.privacyReview?.candidates.last?.id)
    session.togglePrivacyCandidate(excluded)
    #expect(session.sensitiveSelectedCount == 1)
    #expect(session.marks.isEmpty)
    #expect(throws: AnnotationRenderer.Failure.pendingPrivacyReview) { try AnnotationRenderer().render(session: session) }
    session.applyPrivacyRedaction()
    #expect(session.sensitiveState == .completed && session.marks.count == 1)
    let output = try AnnotationRenderer().render(session: session)
    for point in [CGPoint(x: 25, y: 25), CGPoint(x: 59, y: 39)] {
      #expect(ColorSampling.hex(image: output, point: point) == "#000000")
    }
    #expect(ColorSampling.hex(image: output, point: CGPoint(x: 110, y: 25)) == "#FFFFFF")
    #expect(try AnnotationRenderer.pngData(for: session.image) == original)
    let data = try AnnotationRenderer.pngData(for: output)
    let png = try #require(NSBitmapImageRep(data: data))
    #expect(png.colorAt(x: 25, y: 25)?.alphaComponent == 1)
    #expect(png.colorAt(x: 25, y: 25)?.redComponent == 0)
    let reopened = try AnnotationSession(archive: session.archive())
    #expect(reopened.marks.first?.solidRedaction == true)
    session.undoManager.undo(); #expect(session.marks.isEmpty)
    session.undoManager.redo(); #expect(session.marks.count == 1)
    session.applyPrivacyRedaction(); #expect(session.marks.count == 1)
  }

  @Test func deadlineResetsPausesAndAppliesOnce() throws {
    let session = AnnotationSession(image: try fixtureImage())
    prepare(session)
    defer { session.cancelPrivacyRedaction() }
    let start = ContinuousClock.now
    session.sensitiveWindowActive = true
    session.refreshSensitiveCountdown(now: start)
    session.tickSensitiveCountdown(now: start.advanced(by: .seconds(4.9)))
    #expect(session.marks.isEmpty && session.sensitiveSecondsRemaining == 1)
    session.refreshSensitiveCountdown(now: start.advanced(by: .seconds(4.9)))
    session.tickSensitiveCountdown(now: start.advanced(by: .seconds(5.1)))
    #expect(session.marks.isEmpty)
    session.sensitiveInteraction(began: true)
    session.tickSensitiveCountdown(now: start.advanced(by: .seconds(100)))
    #expect(session.sensitiveDeadline == nil && session.marks.isEmpty)
    session.sensitiveInteraction(began: false)
    session.setSensitiveWindowActive(false)
    #expect(session.sensitiveDeadline == nil)
    session.setSensitiveWindowActive(true)
    session.tool = .text
    #expect(session.sensitiveDeadline == nil && session.privacyReview != nil)
    session.tool = .select
    let deadline = try #require(session.sensitiveDeadline)
    session.tickSensitiveCountdown(now: deadline)
    #expect(session.sensitiveState == .completed && session.marks.count == 2)
    session.tickSensitiveCountdown(now: deadline.advanced(by: .seconds(20)))
    #expect(session.marks.count == 2 && session.timeline.count == 2)
  }

  @Test func excludingEveryRegionNeverAppliesAndCanBeRestored() throws {
    let session = AnnotationSession(image: try fixtureImage())
    prepare(session); session.sensitiveWindowActive = true
    for candidate in try #require(session.privacyReview).candidates { session.togglePrivacyCandidate(candidate.id) }
    #expect(session.sensitiveSelectedCount == 0 && session.sensitiveDeadline == nil)
    session.tickSensitiveCountdown(now: .now.advanced(by: .seconds(100)))
    #expect(session.marks.isEmpty && session.sensitiveState == .previewing)
    let first = try #require(session.privacyReview?.candidates.first?.id)
    session.togglePrivacyCandidate(first)
    #expect(session.sensitiveSecondsRemaining == 5)
    session.applyPrivacyRedaction()
    #expect(session.marks.count == 1)
  }

  @Test func solidMaskIgnoresLaterAlphaAndStyleChanges() throws {
    let session = AnnotationSession(image: try fixtureImage())
    prepare(session); session.applyPrivacyRedaction()
    var document = session.document
    document.marks[0].color = .init(red: 1, green: 1, blue: 1, alpha: 0.1)
    document.marks[0].roundedCorners = true; document.marks[0].width = 10
    let image = try AnnotationRenderer().render(image: session.image, document: document)
    #expect(ColorSampling.hex(image: image, point: CGPoint(x: 20, y: 20)) == "#000000")
  }

  @Test(arguments: [false, true], [AnnotationTool.blur, .pixelate])
  func laterImageEffectsCannotReplaceAnOpaqueMask(_ layered: Bool, _ tool: AnnotationTool) throws {
    let session = AnnotationSession(image: try fixtureImage())
    prepare(session)
    session.applyPrivacyRedaction()
    var document = session.document
    var effect = AnnotationMark(tool: tool, points: [CGPoint(x: 0, y: 0), CGPoint(x: 115, y: 78)])
    if layered {
      document.layers = session.imageLayers
      document.canvasSize = session.bounds.size
      effect.imageID = session.primaryID
    }
    document.marks.append(effect)
    let renderer = AnnotationRenderer()
    let image = try renderer.render(image: session.image, document: document, images: session.sourceImages)
    #expect(ColorSampling.hex(image: image, point: CGPoint(x: 40, y: 30)) == "#000000")
    #expect(ColorSampling.hex(image: image, point: CGPoint(x: 15, y: 25)) == "#FFFFFF")
  }

  @Test func exportingOnlyTheSelectedImageStillIncludesItsOpaqueMask() throws {
    let session = AnnotationSession(image: try fixtureImage())
    prepare(session)
    session.applyPrivacyRedaction()
    session.select(nil)
    session.selectedImageIDs = [session.primaryID]
    let renderer = AnnotationRenderer()
    let image = try renderer.render(session: session, selection: true, objectsOnly: true)
    let flattened = try AnnotationEditorCoordinator.decode(AnnotationRenderer.pngData(for: image))
    #expect(ColorSampling.hex(image: flattened, point: CGPoint(x: 40, y: 30)) == "#000000")
    #expect(ColorSampling.hex(image: flattened, point: CGPoint(x: 15, y: 25)) == "#FFFFFF")
  }

  @Test func realTimerStartsOnlyAfterPreview() async throws {
    let session = AnnotationSession(image: try fixtureImage())
    session.sensitiveWindowActive = true
    session.startSensitiveRedaction { _ in
      try await Task.sleep(for: .milliseconds(100))
      return .init(candidates: [
        .init(rect: CGRect(x: 20, y: 20, width: 60, height: 20), confidence: 1),
        .init(rect: CGRect(x: 100, y: 20, width: 60, height: 20), confidence: 1)
      ])
    }
    #expect(session.sensitiveState == .scanning && session.sensitiveDeadline == nil)
    try await waitUntil { session.sensitiveState == .previewing }
    #expect(session.sensitiveSecondsRemaining == 5 && session.marks.isEmpty)
    // A held pointer pauses the deadline even if another suite occupies the main actor.
    session.sensitiveInteraction(began: true)
    for _ in 0..<6 {
      try await Task.sleep(for: .seconds(1))
      session.sensitiveInteraction()
      #expect(session.marks.isEmpty)
    }
    session.sensitiveInteraction(began: false)
    await session.sensitiveCountdownTask?.value
    #expect(session.sensitiveState == .completed && session.marks.count == 2)
  }

  @Test func cancelEmptyFailureRepeatedAndExpiredTasks() async throws {
    let session = AnnotationSession(image: try fixtureImage())
    session.startSensitiveRedaction { _ in
      try? await Task.sleep(for: .milliseconds(150))
      return .init(candidates: [.init(rect: CGRect(x: 20, y: 20, width: 50, height: 20), confidence: 1)])
    }
    let operation = session.privacyDetectionID
    #expect(session.privacyDetectionKind == .sensitiveText)
    session.startSensitiveRedaction()
    #expect(session.privacyDetectionID == operation)
    session.cancelPrivacyRedaction()
    #expect(session.privacyDetectionKind == nil)
    session.startSensitiveRedaction { _ in .init() }
    try await waitUntil { session.sensitiveState == .completed }
    #expect(session.privacyDetectionKind == nil)
    try await Task.sleep(for: .milliseconds(250))
    #expect(session.privacyReview == nil && session.sensitiveDeadline == nil && session.marks.isEmpty)
    session.startSensitiveRedaction { _ in throw CocoaError(.fileReadCorruptFile) }
    try await waitUntil { session.sensitiveState == .failed }
    #expect(session.privacyDetectionKind == nil)
    session.startSensitiveRedaction { _ in
      try? await Task.sleep(for: .milliseconds(100))
      return .init(candidates: [.init(rect: CGRect(x: 20, y: 20, width: 50, height: 20), confidence: 1)])
    }
    session.setBackground(.red)
    try await Task.sleep(for: .milliseconds(200))
    #expect(session.sensitiveState == .cancelled && !session.hasPendingPrivacyRedaction)
    session.startSensitiveRedaction { _ in .init(unlocatedCount: 1) }
    try await waitUntil { session.sensitiveState == .completed }
    #expect(session.privacyReview == nil && session.sensitiveDeadline == nil)
  }

  @Test(arguments: [CGFloat(0.1), 0.5, 1, 2, 4, 8])
  func clickingUsesCropPaddingRetinaAndZoom(_ zoom: CGFloat) throws {
    let session = AnnotationSession(image: try fixtureImage())
    var document = session.document
    document.crop = CGRect(x: 10, y: 15, width: 210, height: 170); document.padding = 10
    session.replaceDocument(document, name: "Fixture")
    prepare(session)
    let canvas = AnnotationCanvas(session: session, renderer: AnnotationRenderer())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    defer { session.cancelPrivacyRedaction(); window.close() }
    session.updateViewport(size: canvas.bounds.size, backingScale: 2); session.setExplicitZoom(zoom)
    let geometry = document.geometry(for: session.bounds.size)
    let scale = canvas.imageRect.width / geometry.size.width
    let local = CGPoint(x: canvas.imageRect.minX + (40 - geometry.crop.minX + geometry.inset) * scale,
      y: canvas.imageRect.minY + (30 - geometry.crop.minY + geometry.inset) * scale)
    func click(_ type: NSEvent.EventType) throws {
      let event = try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(local, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
    }
    try click(.leftMouseDown); try click(.leftMouseUp)
    #expect(session.sensitiveSelectedCount == 1 && session.document == document)
    try click(.leftMouseDown); try click(.leftMouseUp)
    #expect(session.sensitiveSelectedCount == 2)
    try click(.leftMouseDown); try click(.leftMouseUp)
    session.applyPrivacyRedaction()
    #expect(session.marks.first?.rect == CGRect(x: 100, y: 20, width: 60, height: 20))
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["FIRR_SENSITIVE_CACHE_BENCHMARK"] == "1"))
  func realSensitivePreviewReusePreservesGeometryWithoutStartingAnotherWorker() async throws {
    let image = try textImage(["Name Alice   alice@example.com   Status Active", "联系电话：13800138000  姓名张三",
      "Ship to 123 Main Street Apt 4B", "地址：广东省深圳市南山区科技路100号"])
    let session = AnnotationSession(image: image)
    defer { session.cancelPrivacyRedaction() }
    let firstStart = ContinuousClock.now
    session.startSensitiveRedaction()
    await session.privacyDetectionTask?.value
    let firstMs = ActionTiming.milliseconds(since: firstStart)
    let initial = try #require(session.privacyReview?.candidates)
    #expect(initial.count >= 4 && initial.allSatisfy(\.isIncluded))
    #expect(session.privacyReview?.unlocatedCount == 0)
    session.cancelPrivacyRedaction()
    let repeatStart = ContinuousClock.now
    session.startSensitiveRedaction()
    let repeatMs = ActionTiming.milliseconds(since: repeatStart)
    #expect(session.sensitiveState == .previewing && session.privacyDetectionTask == nil)
    let repeated = try #require(session.privacyReview?.candidates)
    #expect(repeated.map(\.rect) == initial.map(\.rect))
    #expect(repeated.map(\.confidence) == initial.map(\.confidence))
    if let directory = ProcessInfo.processInfo.environment["FIRR_SENSITIVE_CACHE_EVIDENCE_DIR"] {
      let folder = URL(fileURLWithPath: directory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let row: [String: Any] = ["firstPreviewMs": firstMs, "cachedPreviewMs": repeatMs,
        "candidateCount": initial.count, "sameGeometry": repeated.map(\.rect) == initial.map(\.rect),
        "sameConfidence": repeated.map(\.confidence) == initial.map(\.confidence),
        "workerTaskOnRepeat": session.privacyDetectionTask != nil,
        "rectangles": initial.map { ["x": $0.rect.minX, "y": $0.rect.minY, "width": $0.rect.width, "height": $0.rect.height] }]
      try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .prettyPrinted])
        .write(to: folder.appendingPathComponent("real-preview-result.json"))
    }
  }

  @Test func localVisionMixedTextLocatesOnlyEmailAndPhone() async throws {
    let image = try textImage(["User   alice@example.com   Status Active", "联系电话：13800138000  姓名张三", "Ship to 123 Main Street Apt 4B", "地址：广东省深圳市南山区科技路100号"])
    let result = try await OCRWorkerClient.detectSensitive(image: image)
    #expect(result.candidates.count >= 4)
    #expect(result.candidates.allSatisfy { $0.isIncluded })
    // First line starts at y=20. Neither its User prefix nor its Status suffix may be covered.
    let firstLine = result.candidates.filter { $0.rect.minY < 65 }
    #expect(!firstLine.isEmpty)
    #expect(firstLine.allSatisfy { $0.rect.minX > 80 && $0.rect.maxX < 800 })
  }

  @Test func visionLocatesExpandedChineseNameAddressYearBirthDateAndPhone() async throws {
    let image = try textImage([
      "收件人：王小明   出生年月：1995年8月",
      "户籍地址：北京市朝阳区望京SOHO",
      "联系电话：(010) 88886666   2024年"
    ], fontSize: 28)
    let result = try await SensitiveTextDetector.detect(image: image)
    #expect(result.candidates.count >= 5)
    #expect(result.unlocatedCount == 0)
  }

  @Test func visionLocatesLabeledCredentialsAndDocumentNumbersWithinTheirOwnRows() async throws {
    let image = try textImage([
      "Passport: E12345678", "Verification code: 482719", "WeChat ID: test_user12",
      "Order ID: 13800138000"
    ], fontSize: 32)
    let result = try await SensitiveTextDetector.detect(image: image)
    #expect(result.candidates.count == 3 && result.unlocatedCount == 0)
    for (index, minimumX) in [140.0, 260.0, 170.0].enumerated() {
      let top = CGFloat(index * 70)
      #expect(result.candidates.contains { $0.rect.midY > top && $0.rect.midY < top + 70 && $0.rect.minX > minimumX })
    }
  }

  @Test func multipleBoxesForOneFieldDoNotHideAnotherUnlocatedField() async throws {
    let lines = ["地址：浙江省", "杭州市西湖区文三路90号"]
    let image = try textImage(lines, fontSize: 32)
    let transcript = (lines + ["Password: example#four"]).joined(separator: "\n")
    let result = try await SensitiveTextDetector.detect(image: image, transcript: transcript)
    #expect(result.candidates.count == 2)
    #expect(result.unlocatedCount == 1)
  }

  @Test func nonSensitiveTextStillRunsVisionAccurateAndBlankImagesSkipAllRecognition() async throws {
    let noSensitive = try textImage(["Firr — 普通中英文混排说明文档", "Release 2026.10.31   Order ABC12345   Status Ready"])
    let first = try await SensitiveTextDetector.detect(image: noSensitive)
    #expect(first.candidates.isEmpty && first.unlocatedCount == 0)
    #expect(first.diagnostics == .init(primary: .liveText, engine: .vision))
    // An empty Live Text match is not proof of absence; Vision Accurate must still run.
    #expect(first.timings?["accurate"] != nil)
    let cached = try await SensitiveTextDetector.detect(image: noSensitive)
    #expect(cached.candidates.isEmpty && cached.unlocatedCount == 0)
    #expect(cached.timings?["liveTextReused"] != nil && cached.timings?["accurate"] != nil)

    let blank = try fixtureImage()
    let uniformResult = try await SensitiveTextDetector.detect(image: blank)
    #expect(uniformResult.candidates.isEmpty && uniformResult.unlocatedCount == 0)
    #expect(uniformResult.diagnostics == .init(primary: .uniform, engine: .uniform))
    #expect(uniformResult.timings?["accurate"] == nil && uniformResult.timings?["liveText"] == nil)
  }

  /// Regression: Live Text dropped the dot in a 12 pt email ("alice@examole com"), the
  /// transcript gate returned zero candidates and the email stayed visible on the canvas.
  @Test(arguments: ["Email: alice@examole com", "Emall: alice examp1e.com", ""])
  func corruptedLiveTextTranscriptDoesNotSuppressSmallPrintEmail(_ liveTranscript: String) async throws {
    let image = try smallPrintImage("Email: alice@example.com", fontSize: 12)
    let result = try await SensitiveTextDetector.detect(image: image, transcript: liveTranscript)
    #expect(result.timings?["accurate"] != nil)
    #expect(result.unlocatedCount == 0)
    let email = try #require(result.candidates.first)
    #expect(result.candidates.count == 1)
    // "Email: " occupies roughly x 40...80 at 12 pt; the box must cover the address only.
    #expect(email.rect.minX > 70 && email.rect.maxX > 150 && email.rect.maxX < 260)
    #expect(email.rect.minY > 60 && email.rect.maxY < 120)
  }

  @Test(arguments: [CGFloat(12), CGFloat(14)])
  func smallPrintEmailIsRedactedThroughWorker(_ fontSize: CGFloat) async throws {
    let image = try smallPrintImage("Email: alice@example.com", fontSize: fontSize)
    let result = try await OCRWorkerClient.detectSensitive(image: image)
    #expect(result.candidates.count == 1 && result.unlocatedCount == 0)
  }

  @Test(arguments: ["日本語の連絡先", "한국어 연락처"])
  func sensitiveTokensBesideJapaneseAndKoreanRetainTheirGeometry(_ label: String) async throws {
    let image = try textImage(["\(label) alice@example.com", "13800138000"], fontSize: 28)
    let result = try await SensitiveTextDetector.detect(image: image)
    #expect(result.candidates.count == 2 && result.unlocatedCount == 0)
    #expect(result.candidates.allSatisfy { $0.rect.width > 100 && $0.rect.height > 10 })
  }

  @Test(arguments: [CGFloat(18), CGFloat(28), CGFloat(38)], [false, true])
  func regressionAcrossFontSizesAndTexturedBackgroundPreservesPrecision(_ fontSize: CGFloat, _ texturedBackground: Bool) async throws {
    let image = try textImage(["User   alice@example.com   Status Active",
      "联系电话：13800138000  姓名张三",
      "Ship to 123 Main Street Apt 4B",
      "地址：广东省深圳市南山区科技路100号"], fontSize: fontSize, textured: texturedBackground)
    let result = try await SensitiveTextDetector.detect(image: image)
    #expect(result.candidates.count >= 4 && result.unlocatedCount == 0)
    #expect(result.candidates.allSatisfy { $0.isIncluded })
    let firstLine = result.candidates.filter { $0.rect.minY < 70 }
    #expect(!firstLine.isEmpty)
    // Even at varied font sizes or textured backgrounds, the email box must not cover "User" or "Status Active".
    #expect(firstLine.allSatisfy { $0.rect.minX > 60 && $0.rect.maxX < 1100 })
  }

  @Test func scanningTransformedCompositionMapsBackToCanvas() async throws {
    let session = AnnotationSession(image: try fixtureImage())
    var document = session.document
    document.crop = CGRect(x: 10, y: 15, width: 180, height: 130); document.padding = 20
    document.layers = [CanvasImageLayer(id: session.primaryID, frame: CGRect(x: 5, y: 10, width: 200, height: 150), rotation: 15)]
    document.canvasSize = session.bounds.size
    session.replaceDocument(document, name: "Transform")
    session.startSensitiveRedaction { image in
      #expect(image.width == 180 && image.height == 130)
      return .init(candidates: [.init(rect: CGRect(x: 20, y: 25, width: 50, height: 20), confidence: 1)])
    }
    try await waitUntil { session.sensitiveState == .previewing }
    #expect(session.privacyReview?.candidates.first?.rect == CGRect(x: 30, y: 40, width: 50, height: 20))
    session.applyPrivacyRedaction()
    let mark = try #require(session.marks.first)
    #expect(mark.rect == CGRect(x: 30, y: 40, width: 50, height: 20))
    #expect(mark.imageID == nil && mark.solidRedaction == true)
    let image = try AnnotationRenderer().render(session: session)
    #expect(ColorSampling.hex(image: image, point: CGPoint(x: 45, y: 50)) == "#000000")
  }

  private func prepare(_ session: AnnotationSession) {
    session.privacyReview = .init(kind: .sensitiveText, candidates: [
      .init(rect: CGRect(x: 20, y: 20, width: 60, height: 20), confidence: 0.2, isIncluded: true),
      .init(rect: CGRect(x: 100, y: 20, width: 60, height: 20), confidence: 0.9, isIncluded: true)
    ], style: .rectangle, intensity: 0)
    session.sensitiveState = .previewing
  }
  private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<100 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(condition())
  }
  private func fixtureImage() throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 240, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(x: 0, y: 0, width: 240, height: 200))
    return try #require(context.makeImage())
  }
  /// 1000×180 1x bitmap with one line of system-font text at (40, ~80 from top).
  private func smallPrintImage(_ text: String, fontSize: CGFloat) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 1000, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(x: 0, y: 0, width: 1000, height: 180))
    context.translateBy(x: 0, y: 180); context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    (text as NSString).draw(at: CGPoint(x: 40, y: 80), withAttributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black])
    return try #require(context.makeImage())
  }
  private func textImage(_ lines: [String], fontSize: CGFloat = 28, textured: Bool = false) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 1500, height: 340, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(x: 0, y: 0, width: 1500, height: 340))
    if textured {
      for y in stride(from: 0, to: 340, by: 12) {
        for x in stride(from: 0, to: 1500, by: 24) {
          let tone = CGFloat(232 + ((x + y) % 16)) / 255.0
          context.setFillColor(CGColor(srgbRed: tone, green: tone * 0.98, blue: tone * 0.95, alpha: 1))
          context.fill(CGRect(x: x, y: y, width: 24, height: 12))
        }
      }
    }
    context.translateBy(x: 0, y: 340); context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    for (index, text) in lines.enumerated() {
      (text as NSString).draw(at: CGPoint(x: 20, y: 20 + index * 70), withAttributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black])
    }
    return try #require(context.makeImage())
  }
}
