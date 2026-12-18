import Foundation
import NaturalLanguage
import Vision
import VisionKit
import os

nonisolated enum SensitiveRedactionState: Equatable {
  case idle, scanning, previewing, applying, completed, cancelled, failed
}

/// UTF-16 ranges are retained only while mapping OCR results; recognized strings never leave this task.
nonisolated enum SensitiveTextMatcher {
  enum Kind: Sendable { case phone, address, email, identity, bankCard, account, secret, date }
  struct Match: Sendable { let range: NSRange; let kind: Kind }

  private static let nonNameTokens: Set<String> = [
    // Common UI, document, and status words that NLTagger may tag as names
    "status", "active", "ready", "order", "release", "build", "name", "email", "phone",
    "address", "password", "pending", "hidden", "required", "redacted", "firr", "null",
    "none", "true", "false", "submit", "cancel", "save", "copy", "delete", "edit", "user",
    "admin", "guest", "system", "version", "invoice", "tracking", "reference", "contact",
    "account", "passport", "license", "shipping", "billing", "mailing", "location", "total",
    "amount", "price", "date", "birth", "birthday", "gender", "male", "female", "street",
    "avenue", "road", "suite", "floor", "unit", "city", "state", "country", "china",
    "点击", "确定", "取消", "提交", "登录", "注册", "设置", "系统", "版本", "状态", "订单",
    "普通", "消息", "文件", "图片", "先生", "女士", "小姐", "本人", "客服", "微信", "电话",
    "手机", "地址", "住址", "姓名", "性别", "民族", "出生", "日期", "年龄", "学历", "专业",
    "学校", "公司", "部门", "职位", "邮箱", "账号", "密码", "备注", "说明", "文档", "信息",
    "个人", "隐私", "安全", "验证", "核对", "查收", "联系", "收件", "寄件", "发货", "退货",
    "签发", "机关", "有效", "期限", "长期", "汉族", "中国", "银行", "中国银行", "招商银行",
    "工商银行", "建设银行", "农业银行", "交通银行", "邮储银行", "平安银行", "中信银行",
    "入学", "毕业", "预计", "生成", "金额", "合计", "总计", "单号", "编号", "卡号"
  ]

  // Keys are the fixed patterns below, never OCR content. Matching is safe on
  // immutable NSRegularExpression instances; only first-use construction locks.
  private static let expressions = OSAllocatedUnfairLock(initialState: [String: NSRegularExpression]())
  private static let dataDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue |
    NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

  private static func expression(_ pattern: String) -> NSRegularExpression? {
    expressions.withLock { cache in
      if let existing = cache[pattern] { return existing }
      guard let value = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
      cache[pattern] = value
      return value
    }
  }

  static func matches(in text: String) -> [Match] {
    // Preserve UTF-16 offsets so Vision still receives ranges in the original text.
    let text = String(decoding: text.utf16.map { unit in
      switch unit {
      case 0xFF01...0xFF5E: unit - 0xFEE0
      case 0x00A0, 0x2007, 0x202F, 0x3000: 0x20
      case 0x2010...0x2013, 0x2212: 0x2D
      default: unit
      }
    }, as: UTF16.self)
    let string = text as NSString
    let full = NSRange(location: 0, length: string.length)
    var found: [Match] = []
    func add(_ range: NSRange, _ kind: Kind) {
      guard range.length > 0, NSMaxRange(range) <= string.length else { return }
      found.append(Match(range: range, kind: kind))
    }
    func scan(_ pattern: String, kind: Kind, group: Int = 0, validate: (String, NSRange) -> Bool = { _, _ in true }) {
      guard let regex = expression(pattern) else { return }
      for match in regex.matches(in: text, range: full) {
        let range = match.range(at: group)
        guard range.location != NSNotFound else { continue }
        if validate(string.substring(with: range), range) { add(range, kind) }
      }
    }
    func prefix(before range: NSRange, limit: Int = 64) -> String {
      let start = max(0, range.location - limit)
      return string.substring(with: NSRange(location: start, length: range.location - start))
    }
    func suffix(after range: NSRange, limit: Int = 24) -> String {
      let start = NSMaxRange(range)
      guard start < string.length else { return "" }
      return string.substring(with: NSRange(location: start, length: min(limit, string.length - start)))
    }
    func hasNonPrivateNumberLabel(_ range: NSRange) -> Bool {
      let prefix = prefix(before: range)
      let label = expression(#"(?:订单(?:号|编号)|訂單(?:號|編號)|(?:物流|快递|快遞)单号|(?:物流|快遞)單號|版本(?:号|號)?|业务\s*ID|業務\s*ID|\b(?:order|tracking|invoice|reference|build|version|release)(?:\h*(?:ID|no\.?|number))?)\h*[:#]?\h*$"#)
      return label?.firstMatch(in: prefix, range: NSRange(location: 0, length: prefix.utf16.count)) != nil
    }
    func hasVersionOrNonDateContext(_ range: NSRange, isBareYear: Bool) -> Bool {
      let before = prefix(before: range, limit: 48)
      let versionOrRef = expression(#"(?:版本(?:号|號)?|发行版|發佈版|订单(?:号|编号)?|訂單(?:號|編號)?|(?:物流|快递|快遞)单号|流水号|单号|编号|編號|金额|金額|价格|價格|总计|合計|端口|\b(?:version|ver\.?|release|build|rev\.?|order|invoice|tracking|reference|sku|port|price|amount|total|v))\h*[:#¥￥$]?\h*$"#)
      if versionOrRef?.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) != nil {
        return true
      }
      if isBareYear {
        if let last = before.last, ["v", "V", "¥", "￥", "$", ":"].contains(last) { return true }
        let after = suffix(after: range, limit: 12)
        let nonYearUnit = expression(#"^\h*(?:元|块|塊|美元|港币|日元|条|條|个|個|人|次|份|件|岁|歲|px|pt|ms|mb|gb|kb|%|‰)"#)
        if nonYearUnit?.firstMatch(in: after, range: NSRange(location: 0, length: (after as NSString).length)) != nil {
          return true
        }
      }
      return false
    }

    // Match complete identifiers before phone/date detectors can claim a prefix.
    scan(#"(?<![0-9A-Za-z])[1-9][0-9]{5}(?:19|20)[0-9]{9}[0-9X](?![0-9A-Za-z])"#, kind: .identity) { value, range in
      if validIdentity(value) { return true }
      // OCR can corrupt a check digit. An explicit identity label still makes
      // the full number sensitive; unlabelled numbers retain strict validation.
      let prefix = prefix(before: range, limit: 48)
      let label = expression(#"(?:(?:身份证|身份證)(?:号(?:码)?|號(?:碼)?)?|(?:national|resident)\s+(?:id|identity)(?:\s*(?:no\.?|number))?)\s*[:：#]?\s*$"#)
      return label?.firstMatch(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)) != nil
    }

    // Names (comprehensive Chinese & English labels on ID cards, orders, forms, and medical/travel records)
    let cnNameLabels = #"(?:姓名|姓\s*名|真实姓名|真實姓名|中文名|名字|收件人|收货人|收貨人|寄件人|发件人|發件人|联系人(?:姓名)?|聯繫人(?:姓名)?|户名|戶名|开户名|開戶名|持卡人|申请人|申請人|签字|簽字|签名|簽名|经办人|經辦人|法人|法定代表人|患者|病人|学生|學生|家长|家長|员工|員工|候选人|候選人|投保人|被保险人|被保險人|受益人|乘机人|乘機人|乘客|旅客|住客|入住人|购票人|購票人|预订人|預訂人|甲方|乙方|负责人|負責人|(?<![A-Za-z])Mx)"#
    scan(cnNameLabels + #"\h*[:：]?\h*([\p{Han}]{2,4}(?:[·•.][\p{Han}]{2,6}){0,2})(?![0-9A-Za-z\p{Han}])"#, kind: .identity, group: 1) { value, _ in
      !nonNameTokens.contains(value)
    }
    let nameWord = #"\p{Latin}+(?:[-'’]\p{Latin}+)*"#
    let enNameLabels = #"\b(?:full\h+name|legal\h+name|recipient\h+name|contact\h+name|account\h+holder|cardholder|passenger|patient|applicant|recipient|sender|signed\h+by|first\h+name|last\h+name|given\h+name|surname|name)\h*:\h*"#
    scan(enNameLabels + #"("# + nameWord + #"(?:\h"# + nameWord + #"){0,3})(?![\p{Latin}0-9'-])"#,
      kind: .identity, group: 1) { value, _ in
      !nonNameTokens.contains(value.lowercased())
    }
    // Names (followed by gender and birth date / nationality on personal cards)
    scan(#"(?<![\p{Han}A-Za-z0-9])([\p{Han}]{2,4})\s*(?:\n|\s+)(?:(?<![\p{Han}A-Za-z0-9])(?:(?:性别|性\s*別)\s*[:：]?\s*)?[男女](?:[\s/|｜\n]+(?:民族\s*[:：]?\s*)?[\p{Han}]{1,5}族?)?)\s*(?:\n|\s+)(?:(?:出生(?:日期|年月)?|生\s*日|birth(?:day|date)?\b|比生)\s*[:：]?\s*)?(?:(?:19|20)[0-9]{2}\s*(?:年|4)\s*[0-9]{1,2}\s*月|(?:19|20)[0-9]{2}[-/.][0-9]{1,2})"#, kind: .identity, group: 1)

    // Birth dates (labeled or preceded by gender/nationality on personal cards, supporting YMD, YM, and English formats)
    let enMonth = #"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)"#
    let birthDateLabels = #"(?:(?:\b(?:出生(?:日期|年月|年份)?|生\s*日|生于|生於|阳历生日|阴历生日|农历生日|birth(?:day|date|\h*year)?|date\h+of\h+birth|d\.?o\.?b\.?|born(?:\h+on)?)\b|比生|出身|(?<![\p{Han}A-Za-z0-9])(?:(?:性别|性\s*別)\s*[:：]?\s*)?[男女](?:[\s/|｜]+(?:民族\s*[:：]?\s*)?[\p{Han}]{1,5}族?)?)\s*[:：/|｜\s]*)"#
    let birthDateValue = #"(?:(?:19|20)[0-9]{2}\s*(?:年|4)\s*(?:0?[1-9]|1[0-2])\s*月(?:\s*(?:0?[1-9]|[12][0-9]|3[01])\s*[日号號])?|(?:19|20)[0-9]{2}[-/.](?:0?[1-9]|1[0-2])(?:[-/.](?:0?[1-9]|[12][0-9]|3[01]))?|(?:0?[1-9]|1[0-2])[-/.](?:0?[1-9]|[12][0-9]|3[01])[-/.](?:19|20)[0-9]{2}|"# + enMonth + #"\.?\h+(?:0?[1-9]|[12][0-9]|3[01])(?:st|nd|rd|th)?,?\h+(?:19|20)[0-9]{2}|(?:0?[1-9]|[12][0-9]|3[01])\h+"# + enMonth + #"\.?,?\h+(?:19|20)[0-9]{2}|(?:19|20)[0-9]{2}\s*年?)"#
    scan(birthDateLabels + "(" + birthDateValue + ")", kind: .date, group: 1)

    // Validity periods (labeled)
    scan(#"(?:(?:有效(?:期限|期|鯖度)?)\s*[:：]?\s*)([0-9]{4}[-/.][0-9]{1,2}[-/.][0-9]{1,2}\s*[-~至到-]\s*(?:[0-9]{4}[-/.][0-9]{1,2}[-/.][0-9]{1,2}|长期|長期))"#, kind: .identity, group: 1)

    // General dates & years (broad coverage while excluding version/release/price/order numbers)
    scan(#"(?:19|20)[0-9]{2}\s*年\s*(?:0?[1-9]|1[0-2])\s*月(?:\s*(?:0?[1-9]|[12][0-9]|3[01])\s*[日号號])?"#, kind: .date) { _, range in
      !hasVersionOrNonDateContext(range, isBareYear: false)
    }
    scan(#"(?<![0-9A-Za-z])(?:19|20)[0-9]{2}[-/.](?:0?[1-9]|1[0-2])(?:[-/.](?:0?[1-9]|[12][0-9]|3[01]))?(?![0-9A-Za-z])"#, kind: .date) { _, range in
      !hasVersionOrNonDateContext(range, isBareYear: false)
    }
    scan(#"(?<![0-9A-Za-z])(?:0?[1-9]|1[0-2])[-/.](?:0?[1-9]|[12][0-9]|3[01])[-/.](?:19|20)[0-9]{2}(?![0-9A-Za-z])"#, kind: .date) { _, range in
      !hasVersionOrNonDateContext(range, isBareYear: false)
    }
    scan(#"\b"# + enMonth + #"\.?\h+(?:0?[1-9]|[12][0-9]|3[01])(?:st|nd|rd|th)?,?\h+(?:19|20)[0-9]{2}\b"#, kind: .date) { _, range in
      !hasVersionOrNonDateContext(range, isBareYear: false)
    }
    scan(#"\b(?:0?[1-9]|[12][0-9]|3[01])\h+"# + enMonth + #"\.?,?\h+(?:19|20)[0-9]{2}\b"#, kind: .date) { _, range in
      !hasVersionOrNonDateContext(range, isBareYear: false)
    }
    // Year ranges (e.g. 2018-2022, 2019年-至今)
    scan(#"(?<![0-9A-Za-z])(?:19[0-9]{2}|20[0-3][0-9])\s*年?\s*[-~至到–—]\s*(?:(?:19[0-9]{2}|20[0-3][0-9])\s*年?|今|至今|present|now)(?![0-9A-Za-z])"#, kind: .date) { _, range in
      !hasVersionOrNonDateContext(range, isBareYear: false)
    }
    // Standalone Chinese year (e.g. 1995年, 2024年)
    scan(#"(?<![0-9])(?:19[0-9]{2}|20[0-3][0-9])\s*年"#, kind: .date) { _, range in
      !hasVersionOrNonDateContext(range, isBareYear: false)
    }
    // Standalone 4-digit year (e.g. 1995, 2024)
    scan(#"(?<![0-9A-Za-z.#vV:/])(?:19[0-9]{2}|20[0-3][0-9])(?![0-9A-Za-z.])"#, kind: .date) { _, range in
      !hasVersionOrNonDateContext(range, isBareYear: true)
    }

    // Issuing authority (labeled)
    scan(#"(?:(?:签发机关|簽發機關|签发机构|簽發機構)\s*[:：]?\s*)([\p{Han}]{4,30})"#, kind: .identity, group: 1)

    // Labels distinguish personal document numbers and credentials from ordinary references.
    scan(#"(?:护照(?:号码|号)|護照(?:號碼|號)|駕照(?:號碼|號)|驾驶证(?:号码|号)|居住证(?:号码|号)|居住證(?:號碼|號)|\b(?:passport|driver'?s?\h+licen[cs]e|residence\h+permit|social\h+security)(?:\h*(?:no\.?|number|ID))?|\bSSN)\h*[:#]\h*([A-Z0-9][A-Z0-9-]{3,19})(?![A-Z0-9-])"#,
      kind: .identity, group: 1) { value, _ in value.contains(where: \.isNumber) }
    scan(#"(?:银行账号|銀行帳號|银行账户|銀行帳戶|\bbank\h+account(?:\h+(?:number|no\.?))?)\h*[:#]\h*([0-9]{6,24})(?![A-Z0-9])"#,
      kind: .bankCard, group: 1)
    scan(#"(?:微信号|微信號|账号|帳號|账户名|帳戶名|\b(?:WeChat\h*ID|user\h*ID|username|account\h*ID))\h*[:#]\h*(@?[A-Z0-9][A-Z0-9_.-]{2,39})(?![A-Z0-9_.-])"#,
      kind: .account, group: 1)
    scan(#"\bIBAN\h*[:#]\h*([A-Z]{2}[0-9]{2}(?:[A-Z0-9]{11,30}|(?:\h[A-Z0-9]{4}){2,7}(?:\h[A-Z0-9]{1,3})?))(?![A-Z0-9]|\h[A-Z0-9])"#,
      kind: .bankCard, group: 1) { value, _ in validIBAN(value) }
    scan(#"(?:验证码|驗證碼|动态码|動態碼|一次性密码|一次性密碼|\b(?:OTP|verification\h+code|one[-\h]time\h+(?:code|passcode)|PIN|CVV|CVC))\h*[:#]\h*([0-9]{3,8})(?![A-Z0-9])"#,
      kind: .secret, group: 1)
    scan(#"(?:密码|密碼|\b(?:password|passphrase|API\h*key|access\h+token|refresh\h+token))\h*:\h*([A-Z0-9!@#$%&*+=./_~?-]{4,256})(?![A-Z0-9!@#$%&*+=./_~?-])"#,
      kind: .secret, group: 1) { value, _ in
      !["none", "null", "hidden", "required", "redacted", "password"].contains(value.lowercased()) &&
        value.contains(where: { $0.isLetter || $0.isNumber })
    }

    scan(#"(?<![0-9A-Za-z])(?<![0-9][ -])(?:[0-9][ -]?){12,18}[0-9](?![0-9A-Za-z]|[ -][0-9])"#, kind: .bankCard) { value, range in
      guard !hasNonPrivateNumberLabel(range) else { return false }
      let digits = value.filter(\.isNumber)
      let prefix = prefix(before: range)
      let label = expression(#"(?:银行卡|銀行卡|卡号|卡號|借记卡|借記卡|信用卡|储蓄卡|儲蓄卡|一卡通|金卡|普卡|白金卡|银行|銀行|bank\s*(?:card|account)?|card\s*(?:no\.?|number)?)"#)
      let labelled = label?.firstMatch(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)) != nil
      let isUnionPay = digits.hasPrefix("62") && (16...19).contains(digits.count)
      let isCardPrefix = isUnionPay || (digits.hasPrefix("4") && (digits.count == 13 || digits.count == 16)) || ((51...55).contains(Int(digits.prefix(2)) ?? 0) && digits.count == 16)
      return (13...19).contains(digits.count) && (validLuhn(digits) || labelled || isCardPrefix)
    }
    scan(#"(?<![A-Z0-9.!#$%&'*+/=?^_`{|}~-])[A-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?(?:\.[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?)+(?![A-Z0-9-])"#, kind: .email)

    // Phone numbers: CN mobile (with space/hyphen/dot separators), CN landline (with/without parens),
    // HK/MO/TW numbers, 400/800 hotlines, and labeled phone/fax numbers.
    scan(#"(?<![0-9A-Za-z])(?:\+?86[ -.]?)?1[3-9][0-9](?:[ -.·]?[0-9]){8}(?![0-9A-Za-z])"#, kind: .phone) {
      !hasNonPrivateNumberLabel($1)
    }
    scan(#"(?<![0-9A-Za-z])(?:\+?86[ -]?)?(?:[(（]0[0-9]{2,3}[)）][ -]?[0-9]{7,8}|0[0-9]{2,3}[ -.][0-9]{7,8}|0[0-9]{9,11})(?:[ -]*(?:转|轉|ext\.?|x)[ -]*[0-9]{1,6})?(?![0-9A-Za-z])"#, kind: .phone) {
      !hasNonPrivateNumberLabel($1)
    }
    scan(#"(?<![0-9A-Za-z])(?:\+?85[23][ -]?[0-9]{4}[ -]?[0-9]{4}|\+?886[ -]?0?9[0-9]{2}[ -]?[0-9]{3}[ -]?[0-9]{3})(?![0-9A-Za-z])"#, kind: .phone) {
      !hasNonPrivateNumberLabel($1)
    }
    scan(#"(?<![0-9A-Za-z])[48]00[ -]?[0-9]{3}[ -]?[0-9]{4}(?![0-9A-Za-z])"#, kind: .phone) {
      !hasNonPrivateNumberLabel($1)
    }
    scan(#"(?:电话|電話|手机|手機|座机|座機|固话|固話|传真|傳真|联系方式|聯繫方式|联系电话|聯繫電話|\b(?:tel|telephone|phone|mobile|cell|fax))\h*[:：#]?\h*([+]?(?:[(（]0[0-9]{2,3}[)）][ \-.]?[0-9]{7,8}|[(（][0-9]{2,4}[)）][ \-.]?[0-9]{3,4}[ \-.]?[0-9]{3,4}|[0-9][0-9]?(?:[ \-.·]?[0-9]){5,13}))(?![0-9A-Za-z年])"#, kind: .phone, group: 1) { value, range in
      let digits = value.filter(\.isNumber)
      return (7...15).contains(digits.count) && !hasNonPrivateNumberLabel(range)
    }

    // Names adjacent to a Chinese mobile number (e.g. "张三 13800138000" or "13800138000 李四")
    scan(#"(?<![\p{Han}A-Za-z0-9])([\p{Han}]{2,3})\h+(?=(?:\+?86[ -.]?)?1[3-9][0-9](?:[ -.·]?[0-9]){8}(?![0-9A-Za-z]))"#, kind: .identity, group: 1) { value, _ in
      !nonNameTokens.contains(value)
    }
    scan(#"(?<=(?<![0-9A-Za-z])1[3-9][0-9]{9})\h+([\p{Han}]{2,3})(?![\p{Han}A-Za-z0-9])"#, kind: .identity, group: 1) { value, _ in
      !nonNameTokens.contains(value)
    }

    // Addresses: structured Chinese (with or without house numbers), rural/village, building/unit,
    // comprehensive Chinese/English labeled addresses (including multi-line continuations), and English addresses.
    let han = #"[\p{Han}]{2,12}?"#
    let province = #"(?:北京市|上海市|天津市|重庆市|重慶市|香港|澳门|澳門|"# + han + #"(?:省|自治区|自治區))"#
    let city = han + #"(?:市|自治州|地区|地區|盟)"#
    let district = han + #"(?:区|區|县|縣|镇|鎮|乡|鄉|旗)"#
    let street = han + #"(?:街道|大道|大街|路|街|巷|弄|胡同|里|坊|广场|廣場|大厦|大廈|园区|園區|科技园|科技園|工业园|工業園|软件园|軟件園|小区|小區|花园|花園|公寓|中心|写字楼|寫字樓|新村|社区|社區|村)"#
    let number = #"[0-9一二三四五六七八九十百零〇-]+\s*(?:号|號)(?:\s*[0-9A-Za-z一二三四五六七八九十-]+(?:栋|棟|幢|座|单元|單元|楼|樓|室|层|層|房|期|区|區))*"#
    let placeTail = #"(?:[\p{Han}A-Za-z0-9-]{1,18}(?:街道|大道|大街|路|街|巷|弄|胡同|广场|廣場|大厦|大廈|园区|園區|科技园|科技園|工业园|工業園|软件园|軟件園|小区|小區|花园|花園|公寓|中心|写字楼|寫字樓|新村|社区|社區|村|组|組|屯|庄|莊|大学|大學|学院|學院|医院|醫院|SOHO|CBD)(?:\s*[A-Za-z0-9一二三四五六七八九十-]+(?:期|区|區|号|號|栋|棟|幢|座|单元|單元|楼|樓|层|層|室|房))*)"#

    // Full Chinese address with house number
    scan(#"(?:"# + province + #"\s*(?:"# + city + #"\s*)?(?:"# + district + #"\s*){0,2}|"# + city + #"\s*(?:"# + district + #"\s*){0,2}|"# + district + #"\s*)"# + street + #"\s*"# + number, kind: .address)
    // Chinese address without house number (e.g. 北京市朝阳区望京SOHO, 广东省深圳市南山区粤海街道科技园, 某省某市某区)
    scan(#"(?:"# + province + #"\s*(?:"# + city + #"\s*)?(?:"# + district + #"\s*){1,2}|"# + city + #"\s*(?:"# + district + #"\s*){1,2})(?:"# + placeTail + #")*"#, kind: .address)
    scan(#"(?:"# + province + #"\s*(?:"# + city + #"\s*)?(?:"# + district + #"\s*){0,2}|"# + city + #"\s*(?:"# + district + #"\s*){0,2}|"# + district + #"\s*)"# + placeTail, kind: .address)
    // Labeled Chinese addresses (comprehensive labels, punctuation-tolerant, multi-line continuation)
    let cnAddrLabels = #"(?:地址|住址|家庭地址|家庭住址|现住址|現住址|现居地|現居地|居住地址|居住地|常住地址|常住地|户籍地址|戶籍地址|户籍地|戶籍地|联系地址|聯繫地址|通讯地址|通訊地址|通信地址|收货地址|收貨地址|收件地址|寄件地址|发货地址|發貨地址|退货地址|退貨地址|邮寄地址|郵寄地址|办公地址|辦公地址|公司地址|工作地址|详细地址|詳細地址|籍贯|籍貫|所在地)"#
    let nextFieldStop = #"(?=\s*(?:姓名|电话|電話|手機|手机|邮编|郵編|收件人|联系人|聯繫人|性别|性別|民族|出生|身份证|身份證|签发|簽發|有效|邮箱|郵箱|$|\n))"#
    scan(cnAddrLabels + #"\h*[:：]?\h*([\p{Han}A-Za-z0-9_.,·/()（）\- ]+?(?:号|號|栋|棟|幢|座|室|楼|樓|层|層|房|户|戶|村|镇|鎮|区|區|市|省|园|園|厦|廈))"# + nextFieldStop, kind: .address, group: 1)
    let fieldLabelGuard = #"(?!(?:姓名|电话|電話|手機|手机|邮编|郵編|收件人|联系人|聯繫人|性别|性別|民族|出生|身份证|身份證|签发|簽發|有效|邮箱|郵箱))"#
    scan(cnAddrLabels + #"\h*[:：]?\s*("# + fieldLabelGuard + #"[\p{Han}A-Za-z0-9_.,·/()（）\-]+(?:\h+"# + fieldLabelGuard + #"[\p{Han}A-Za-z0-9_.,·/()（）\-]+){0,3})"# + nextFieldStop, kind: .address, group: 1) { value, range in
      let trimmed = value.trimmingCharacters(in: .whitespaces)
      guard trimmed.count >= 4, trimmed.count <= 80 else { return false }
      return !nonNameTokens.contains(trimmed)
    }
    // Building / unit / room shorthand (with optional compound prefix)
    scan(#"(?<![0-9A-Za-z\p{Han}])(?:[\p{Han}]{2,10}(?:小区|小區|花园|花園|公寓|大厦|大廈|广场|廣場|新村|中心|园区|園區)\s*)?[A-Za-z0-9一二三四五六七八九十-]+\s*(?:栋|棟|幢|座|号楼|號樓|单元|單元)(?:\s*[0-9A-Za-z一二三四五六七八九十-]+\s*(?:单元|單元|楼|樓|层|層))*\s*[0-9A-Za-z一二三四五六七八九十-]+\s*(?:层|層|楼|樓|室|房)[\p{Han}A-Za-z0-9_-]*"#, kind: .address)

    // English addresses: street + suffix, PO Box, City + State + ZIP, and labeled English addresses
    scan(#"\b[0-9]{1,6}\s+(?:(?:N|S|E|W|North|South|East|West)\.?\s+)?(?:[A-Z0-9][A-Z0-9.'’-]*\s+){1,6}(?:Street|St\.?|Road|Rd\.?|Avenue|Ave\.?|Boulevard|Blvd\.?|Lane|Ln\.?|Drive|Dr\.?|Court|Ct\.?|Way|Place|Pl\.?|Parkway|Pkwy\.?|Circle|Cir\.?|Terrace|Ter\.?|Highway|Hwy\.?|Square|Sq\.?|Loop|Trail|Trl\.?)\b(?:[ ,]+(?:Apt\.?|Suite|Ste\.?|Unit|Floor|Fl\.?|#)\s*[A-Z0-9-]+)?"#, kind: .address)
    scan(#"\bP\.?\h*O\.?\h*Box\h+[0-9A-Z-]{1,12}\b"#, kind: .address)
    scan(#"(?-i:\b[A-Z][a-zA-Z.'-]+(?:\h+[A-Z][a-zA-Z.'-]+){0,2},\h*[A-Z]{2}\h+[0-9]{5}(?:-[0-9]{4})?\b)"#, kind: .address)
    scan(#"\b(?:home\h+address|mailing\h+address|shipping\h+address|billing\h+address|street\h+address|address|residence)\h*:\h*([A-Z0-9][A-Za-z0-9\h,.'’#/-]{5,90})(?=\n|$)"#, kind: .address, group: 1)

    if let detector = dataDetector {
      for result in detector.matches(in: text, range: full) {
        if result.resultType == .address { add(result.range, .address) }
        else {
          let value = string.substring(with: result.range)
          let digits = value.filter(\.isNumber)
          guard (7...15).contains(digits.count), !hasNonPrivateNumberLabel(result.range), !found.contains(where: {
            NSIntersectionRange($0.range, result.range).length > 0 && $0.kind != .phone
          }) else { continue }
          // Detector sometimes accepts a 7-digit prefix of a longer identifier.
          let before = result.range.location > 0 ? string.character(at: result.range.location - 1) : 0
          let after = NSMaxRange(result.range) < string.length ? string.character(at: NSMaxRange(result.range)) : 0
          func isIdentifierCharacter(_ unit: UInt16) -> Bool {
            (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit)
          }
          if !isIdentifierCharacter(before) && !isIdentifierCharacter(after) { add(result.range, .phone) }
        }
      }
    }

    // NaturalLanguage NLTagger for unlabeled Chinese & English personal names
    let tagger = NLTagger(tagSchemes: [.nameType])
    tagger.string = text
    let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
    tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options) { tag, tokenRange in
      guard tag == .personalName else { return true }
      let range = NSRange(tokenRange, in: text)
      guard range.length > 0,
            !found.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else { return true }
      let value = string.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
      guard value.count >= 2 else { return true }
      let lower = value.lowercased()
      guard !nonNameTokens.contains(lower), !nonNameTokens.contains(value) else { return true }
      // Reject all-caps acronyms/codes and numeric tokens.
      guard !value.contains(where: \.isNumber) else { return true }
      let hasHan = value.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
      if hasHan {
        guard (2...4).contains(value.count) || value.contains("·") else { return true }
      } else {
        guard value.count >= 2, value != value.uppercased() else { return true }
        // Avoid tagging a value after a non-person status/reference label (e.g. "Status: Active", "Order: Foo").
        let before = prefix(before: range, limit: 32)
        let nonPersonLabel = expression(#"(?:\b(?:status|order|release|build|version|type|mode|category|state|label|title|subject|topic)\h*[:：#]?\h*)$"#)
        if nonPersonLabel?.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) != nil {
          return true
        }
      }
      add(range, .identity)
      return true
    }

    // Extend labeled Chinese addresses across one continuation line when wrapped (e.g. ID cards/forms).
    let fieldStartPattern = expression(#"^\h*(?:姓名|性别|性別|民族|出生|住址|地址|电话|電話|手机|手機|邮编|郵編|身份证|身份證|公民身份|签发|簽發|有效|邮箱|郵箱|订单|訂單|卡号|卡號|账号|帳號|密码|密碼|Name|Phone|Tel|Email|Address|DOB|Date|Status|Order|Release|Password)\b"#)
    let addrContinuationPattern = expression(#"^[\p{Han}A-Za-z0-9_.,·/()（）\-]{2,40}(?:号|號|栋|棟|幢|座|单元|單元|楼|樓|层|層|室|房|户|戶|村|组|組|街|路|巷|弄|区|區|县|縣|市|园|園|厦|廈|场|場)[\p{Han}A-Za-z0-9_.,·/()（）\-]*$"#)
    for index in found.indices where found[index].kind == .address {
      let current = found[index].range
      let end = NSMaxRange(current)
      guard end < string.length, string.character(at: end) == 0x0A else { continue }
      let nextStart = end + 1
      guard nextStart < string.length else { continue }
      let rest = NSRange(location: nextStart, length: string.length - nextStart)
      let nextNewline = string.range(of: "\n", range: rest)
      let nextEnd = nextNewline.location == NSNotFound ? string.length : nextNewline.location
      let nextRange = NSRange(location: nextStart, length: nextEnd - nextStart)
      guard nextRange.length >= 2, nextRange.length <= 50 else { continue }
      let nextLine = string.substring(with: nextRange).trimmingCharacters(in: .whitespaces)
      guard !nextLine.isEmpty else { continue }
      let nextNS = nextLine as NSString
      let fullNext = NSRange(location: 0, length: nextNS.length)
      if fieldStartPattern?.firstMatch(in: nextLine, range: fullNext) == nil,
         addrContinuationPattern?.firstMatch(in: nextLine, range: fullNext) != nil {
        found[index] = Match(range: NSRange(location: current.location, length: nextEnd - current.location), kind: .address)
      }
    }

    // Prefer complete identifiers/addresses over nested phone-like or year substrings. Do not join disjoint matches.
    let sorted = found.sorted { $0.range.length == $1.range.length ? $0.range.location < $1.range.location : $0.range.length > $1.range.length }
    var unique: [Match] = []
    for match in sorted where !unique.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) {
      unique.append(match)
    }
    return unique.sorted { $0.range.location < $1.range.location }
  }

  static func validLuhn(_ value: String) -> Bool {
    guard let first = value.first, first != "0", Set(value).count > 1 else { return false }
    let digits = value.compactMap(\.wholeNumberValue)
    guard digits.count == value.count else { return false }
    return digits.reversed().enumerated().reduce(0) { total, pair in
      let digit = pair.element * (pair.offset % 2 == 1 ? 2 : 1)
      return total + (digit > 9 ? digit - 9 : digit)
    } % 10 == 0
  }

  private static func validIBAN(_ value: String) -> Bool {
    let characters = Array(value.uppercased().utf8.filter { $0 != 32 })
    guard (15...34).contains(characters.count) else { return false }
    var remainder = 0
    for character in characters.dropFirst(4) + characters.prefix(4) {
      switch character {
      case 48...57: remainder = (remainder * 10 + Int(character - 48)) % 97
      case 65...90: remainder = (remainder * 100 + Int(character - 55)) % 97
      default: return false
      }
    }
    return remainder == 1
  }

  private static let gregorianCalendar = Calendar(identifier: .gregorian)
  private static let identityWeights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
  private static let identityCheckDigits: [Character] = Array("10X98765432")

  static func validIdentity(_ value: String) -> Bool {
    let chars = Array(value.uppercased())
    guard chars.count == 18 else { return false }
    let digits = chars.prefix(17).compactMap(\.wholeNumberValue)
    guard digits.count == 17 else { return false }
    let year = digits[6] * 1000 + digits[7] * 100 + digits[8] * 10 + digits[9]
    let month = digits[10] * 10 + digits[11], day = digits[12] * 10 + digits[13]
    let parts = DateComponents(year: year, month: month, day: day)
    guard let date = gregorianCalendar.date(from: parts),
          gregorianCalendar.dateComponents([.year, .month, .day], from: date) == parts else { return false }
    let sum = zip(digits, identityWeights).reduce(0) { $0 + $1.0 * $1.1 }
    return chars[17] == identityCheckDigits[sum % 11]
  }
}

nonisolated struct SensitiveTextDetection: Sendable {
  var candidates: [PrivacyRedactionCandidate] = []
  var unlocatedCount = 0
  var diagnostics: OCRRecognitionDiagnostics? = nil
  var timings: [String: Double]? = nil
}

/// Separates text recognition (Live Text first), sensitive pattern matching, and
/// Vision coordinate positioning. Only uniform images skip Vision Accurate; Live Text
/// matches serve as an independent recall cross-check that surfaces unlocated items.
nonisolated enum SensitiveTextDetector {
  /// Metal's archiveUsage.db has a fixed 1 MiB LMDB mapsize. Reset our own cache
  /// directory before Vision initializes Metal if prior runs filled the map.
  private static let metalCachePrepared: Void = {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 else { return }
    let cachePath = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    let root = URL(fileURLWithPath: cachePath, isDirectory: true)
    let id = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    let candidates = [
      root.appending(path: "\(id)/com.apple.metal/archiveUsage.db", directoryHint: .isDirectory),
      root.appending(path: "\(id)/\(id)/com.apple.metal/archiveUsage.db", directoryHint: .isDirectory)
    ]
    for dir in candidates {
      let dataFile = dir.appending(path: "data.mdb")
      if let size = (try? dataFile.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size >= 768 * 1024 {
        try? FileManager.default.removeItem(at: dir)
      }
    }
  }()

  static func prepareMetalArchiveCacheIfNeeded() {
    _ = metalCachePrepared
  }

  private struct TranscriptCacheEntry: Sendable {
    let signature: UInt64
    let transcript: String
  }

  private static let transcriptCache = OSAllocatedUnfairLock(initialState: [TranscriptCacheEntry]())

  static func cachedTranscript(for image: CGImage) -> String? {
    guard let signature = imageSignature(image) else { return nil }
    return cachedTranscript(forSignature: signature)
  }

  private static func cachedTranscript(forSignature signature: UInt64) -> String? {
    transcriptCache.withLock { entries in
      entries.last(where: { $0.signature == signature })?.transcript
    }
  }

  static func cacheTranscript(_ transcript: String, for image: CGImage) {
    guard let signature = imageSignature(image) else { return }
    cacheTranscript(transcript, forSignature: signature)
  }

  private static func cacheTranscript(_ transcript: String, forSignature signature: UInt64) {
    transcriptCache.withLock { entries in
      entries.removeAll { $0.signature == signature }
      if entries.count >= 8 { entries.removeFirst(entries.count - 7) }
      entries.append(.init(signature: signature, transcript: transcript))
    }
  }

  private static func imageSignature(_ image: CGImage, data: CFData? = nil) -> UInt64? {
    guard image.width > 0, image.height > 0,
          let data = data ?? image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
    let length = CFDataGetLength(data)
    guard length > 0 else { return nil }
    var hash: UInt64 = 14_695_981_039_346_656_037
    func mix(_ value: UInt64) {
      hash ^= value
      hash &*= 1_099_511_628_211
    }
    mix(UInt64(image.width))
    mix(UInt64(image.height))
    mix(UInt64(image.bytesPerRow))
    mix(UInt64(length))
    let step = max(1, length / 512)
    var index = 0
    while index < length {
      mix(UInt64(bytes[index]))
      index += step
    }
    mix(UInt64(bytes[length - 1]))
    return hash
  }

  static func isUniform(_ image: CGImage) throws -> Bool {
    try isUniform(image, data: image.dataProvider?.data)
  }

  private static func isUniform(_ image: CGImage, data: CFData?) throws -> Bool {
    guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
          image.colorSpace?.model == .rgb, image.width > 0, image.height > 0,
          let data, let bytes = CFDataGetBytePtr(data),
          image.bytesPerRow >= image.width * 4,
          CFDataGetLength(data) >= image.bytesPerRow * image.height else { return false }
    let firstPixel = UnsafeRawPointer(bytes).loadUnaligned(as: UInt32.self)
    for y in 0..<image.height {
      try Task.checkCancellation()
      let row = bytes.advanced(by: y * image.bytesPerRow)
      if y == 0 {
        for x in 1..<image.width {
          if UnsafeRawPointer(row.advanced(by: x * 4)).loadUnaligned(as: UInt32.self) != firstPixel { return false }
        }
      } else if memcmp(bytes, row, image.width * 4) != 0 { return false }
    }
    return true
  }

  private struct TranscriptStageResult: Sendable {
    let transcript: String
    let fromLiveText: Bool
    let isUniform: Bool
  }

  @concurrent private static func recognizeTranscript(image: CGImage, existingTranscript: String?,
                                                      timings: inout [String: Double]) async throws -> TranscriptStageResult {
    let blankStart = ContinuousClock.now
    let pixelData = image.dataProvider?.data
    let uniform = try isUniform(image, data: pixelData)
    timings["blankCheck"] = ActionTiming.milliseconds(since: blankStart)
    if uniform {
      return .init(transcript: "", fromLiveText: true, isUniform: true)
    }
    if let existingTranscript {
      timings["liveTextReused"] = 0
      return .init(transcript: existingTranscript, fromLiveText: true, isUniform: false)
    }
    let signature = imageSignature(image, data: pixelData)
    if let signature, let cached = cachedTranscript(forSignature: signature) {
      timings["liveTextReused"] = 0
      return .init(transcript: cached, fromLiveText: true, isUniform: false)
    }
    guard ImageAnalyzer.isSupported else {
      return .init(transcript: "", fromLiveText: false, isUniform: false)
    }
    let liveStart = ContinuousClock.now
    do {
      let analyzer = ImageAnalyzer()
      var configuration = ImageAnalyzer.Configuration([.text])
      configuration.locales = OCRLanguagePreferences.resolved([], supported: ImageAnalyzer.supportedTextRecognitionLanguages)
      let analysis = try await analyzer.analyze(image, orientation: .up, configuration: configuration)
      try Task.checkCancellation()
      let transcript = analysis.transcript
      if let signature { cacheTranscript(transcript, forSignature: signature) }
      let elapsed = ActionTiming.milliseconds(since: liveStart)
      timings["liveText"] = elapsed
      ActionTiming.record("privacy.sensitive.liveText", from: liveStart)
      return .init(transcript: transcript, fromLiveText: true, isUniform: false)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try Task.checkCancellation()
      timings["liveTextFailed"] = ActionTiming.milliseconds(since: liveStart)
      return .init(transcript: "", fromLiveText: false, isUniform: false)
    }
  }

  @concurrent static func detect(image: CGImage, transcript existingTranscript: String? = nil) async throws -> SensitiveTextDetection {
    let startedAt = ContinuousClock.now
    defer { ActionTiming.record("privacy.sensitive.total", from: startedAt) }
    try Task.checkCancellation()
    prepareMetalArchiveCacheIfNeeded()
    var timings: [String: Double] = [:]

    // Stage 1: Text recognition (prioritize VisionKit / cached transcript).
    let stage1 = try await recognizeTranscript(image: image, existingTranscript: existingTranscript, timings: &timings)
    if stage1.isUniform {
      return SensitiveTextDetection(candidates: [], unlocatedCount: 0,
        diagnostics: .init(primary: .uniform, engine: .uniform), timings: timings)
    }

    // Stage 2: Sensitive pattern matching on the Live Text transcript. This is a recall
    // cross-check only, never a negative gate: Live Text regularly drops or substitutes a
    // single `@`, `.` or digit in small print (e.g. "alice@examole com"), and an empty match
    // here must not be treated as proof that the image contains no sensitive text.
    var liveMatches: [SensitiveTextMatcher.Match] = []
    if stage1.fromLiveText {
      let matchStart = ContinuousClock.now
      liveMatches = SensitiveTextMatcher.matches(in: stage1.transcript)
      timings["match"] = ActionTiming.milliseconds(since: matchStart)
    }

    // Stage 3: Recognition and coordinate positioning. VisionKit (ImageAnalysis) exposes only
    // `transcript` without glyph/substring coordinates on macOS, and Vision `.fast` does not
    // provide character-range sub-boxes inside multi-word lines or CJK text. Vision `.accurate`
    // (with `.fast` refinement for mixed CJK/ASCII tokens) runs for every non-uniform image so
    // detection recall never depends on a single engine's character-level output.
    let size = CGSize(width: image.width, height: image.height)
    let recognitionStart = ContinuousClock.now
    let accurate = try await recognize(image: image, level: .accurate)
    timings["accurate"] = ActionTiming.milliseconds(since: recognitionStart)
    ActionTiming.record("privacy.sensitive.accurate", from: recognitionStart)
    var (located, observationMatchCount) = try await locateInObservations(accurate, image: image, size: size, timings: &timings)
    located.unlocatedCount += max(0, liveMatches.count - observationMatchCount)
    located.diagnostics = .init(primary: stage1.fromLiveText ? .liveText : .vision, engine: .vision)
    located.timings = timings
    return located
  }

  @concurrent private static func locateInObservations(_ observations: [VNRecognizedTextObservation],
                                                       image: CGImage, size: CGSize,
                                                       timings: inout [String: Double]) async throws -> (SensitiveTextDetection, Int) {
    let ordered = observations.sorted {
      abs($0.boundingBox.midY - $1.boundingBox.midY) > min($0.boundingBox.height, $1.boundingBox.height) * 0.5
        ? $0.boundingBox.midY > $1.boundingBox.midY : $0.boundingBox.minX < $1.boundingBox.minX
    }
    var lines: [(text: VNRecognizedText, range: NSRange)] = []
    var transcript = ""
    var utf16Offset = 0
    for observation in ordered {
      guard let text = observation.topCandidates(1).first else { continue }
      let range = NSRange(location: utf16Offset, length: text.string.utf16.count)
      lines.append((text, range)); transcript += text.string + "\n"
      utf16Offset += range.length + 1
    }
    let matches = SensitiveTextMatcher.matches(in: transcript)
    var result = SensitiveTextDetection()
    var fast: [VNRecognizedTextObservation]?
    for match in matches {
      try Task.checkCancellation()
      var hasFragment = false
      var hasUnlocatedFragment = false
      for line in lines {
        let intersection = NSIntersectionRange(line.range, match.range)
        guard intersection.length > 0 else { continue }
        let local = NSRange(location: intersection.location - line.range.location, length: intersection.length)
        guard let range = Range(local, in: line.text.string), !line.text.string[range].trimmingCharacters(in: .whitespaces).isEmpty else { continue }
        hasFragment = true
        var box = try isolatedBox(text: line.text, range: range)
        if box == nil {
          if fast == nil {
            let refinementStart = ContinuousClock.now
            fast = try await recognize(image: image, level: .fast)
            timings["refinement"] = ActionTiming.milliseconds(since: refinementStart)
            ActionTiming.record("privacy.sensitive.refinement", from: refinementStart)
          }
          let fragment = String(line.text.string[range])
          let roughBox = try line.text.boundingBox(for: range)?.boundingBox
          var refinements: [CGRect] = []
          for observation in fast ?? [] {
            guard let roughBox, observation.boundingBox.intersects(roughBox),
                  let text = observation.topCandidates(1).first else { continue }
            var searchRange = text.string.startIndex..<text.string.endIndex
            while let refinedRange = text.string.range(of: fragment, options: .caseInsensitive, range: searchRange) {
              if let refined = try isolatedBox(text: text, range: refinedRange), refined.intersects(roughBox) {
                refinements.append(refined)
              }
              searchRange = refinedRange.upperBound..<text.string.endIndex
            }
          }
          // Ambiguous repeated text is left for manual review rather than masking a different occurrence.
          if refinements.count == 1 { box = refinements[0] }
        }
        if box == nil {
          box = try fallbackBox(text: line.text, range: range)
        }
        guard let box else { hasUnlocatedFragment = true; continue }
        let rect = PrivacyRedactionDetector.pixelRect(box, size: size).integral.intersection(CGRect(origin: .zero, size: size))
        guard !rect.isEmpty, !rect.isNull else { hasUnlocatedFragment = true; continue }
        if !result.candidates.contains(where: { $0.rect == rect }) {
          result.candidates.append(.init(rect: rect, confidence: line.text.confidence, isIncluded: true))
        }
      }
      if !hasFragment || hasUnlocatedFragment { result.unlocatedCount += 1 }
    }
    return (result, matches.count)
  }

  static func isolatedBox(text: VNRecognizedText, range: Range<String.Index>) throws -> CGRect? {
    guard let box = try text.boundingBox(for: range)?.boundingBox, box.width > 0, box.height > 0 else { return nil }
    var neighbors: [Range<String.Index>] = []
    if range.lowerBound > text.string.startIndex {
      neighbors.append(text.string.index(before: range.lowerBound)..<range.lowerBound)
    }
    if range.upperBound < text.string.endIndex {
      neighbors.append(range.upperBound..<text.string.index(after: range.upperBound))
    }
    for neighbor in neighbors where !text.string[neighbor].trimmingCharacters(in: .whitespaces).isEmpty {
      guard let other = try text.boundingBox(for: neighbor)?.boundingBox else { return nil }
      let overlap = other.intersection(box)
      if !overlap.isNull && overlap.width * overlap.height > other.width * other.height * 0.2 { return nil }
    }
    return box
  }

  /// Fallback when Vision's substring box has minor antialiasing overlap with an adjacent glyph
  /// (common for CJK names/addresses/years) while still clearly narrower than the full line.
  static func fallbackBox(text: VNRecognizedText, range: Range<String.Index>) throws -> CGRect? {
    guard let box = try text.boundingBox(for: range)?.boundingBox, box.width > 0, box.height > 0 else { return nil }
    let isFullLine = range.lowerBound == text.string.startIndex && range.upperBound == text.string.endIndex
    if !isFullLine,
       let fullBox = try text.boundingBox(for: text.string.startIndex..<text.string.endIndex)?.boundingBox,
       fullBox.width > 0, box.width >= fullBox.width * 0.96 {
      return nil
    }
    var adjusted = box
    if range.lowerBound > text.string.startIndex {
      let prevRange = text.string.index(before: range.lowerBound)..<range.lowerBound
      if !text.string[prevRange].trimmingCharacters(in: .whitespaces).isEmpty {
        guard let prev = try text.boundingBox(for: prevRange)?.boundingBox else { return nil }
        let overlap = prev.intersection(adjusted)
        if !overlap.isNull {
          let ratio = (overlap.width * overlap.height) / max(1e-6, prev.width * prev.height)
          guard ratio < 0.48 else { return nil }
          if prev.midX < adjusted.midX && prev.maxX > adjusted.minX && prev.maxX < adjusted.maxX {
            adjusted = CGRect(x: prev.maxX, y: adjusted.minY, width: adjusted.maxX - prev.maxX, height: adjusted.height)
          }
        }
      }
    }
    if range.upperBound < text.string.endIndex {
      let nextRange = range.upperBound..<text.string.index(after: range.upperBound)
      if !text.string[nextRange].trimmingCharacters(in: .whitespaces).isEmpty {
        guard let next = try text.boundingBox(for: nextRange)?.boundingBox else { return nil }
        let overlap = next.intersection(adjusted)
        if !overlap.isNull {
          let ratio = (overlap.width * overlap.height) / max(1e-6, next.width * next.height)
          guard ratio < 0.48 else { return nil }
          if next.midX > adjusted.midX && next.minX < adjusted.maxX && next.minX > adjusted.minX {
            adjusted = CGRect(x: adjusted.minX, y: adjusted.minY, width: next.minX - adjusted.minX, height: adjusted.height)
          }
        }
      }
    }
    return adjusted.width > 0 && adjusted.height > 0 ? adjusted : nil
  }

  private static func recognize(image: CGImage, level: VNRequestTextRecognitionLevel) async throws -> [VNRecognizedTextObservation] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = level
    request.usesLanguageCorrection = false
    let languages = ["zh-Hans", "zh-Hant", "en-US"]
    if level == .accurate, VNRecognizeTextRequest.supportedRevisions.contains(2) {
      // Revision 3 can trigger a ~50 s E5 model compilation on current macOS.
      // Revision 2 supports the same Chinese/English languages
      // used here and retains accurate recognition and substring geometry.
      let defaultRevision = request.revision
      request.revision = 2
      if !languages.allSatisfy(try request.supportedRecognitionLanguages().contains) {
        request.revision = defaultRevision
      }
    }
    let supported = try request.supportedRecognitionLanguages()
    request.recognitionLanguages = languages.filter { supported.contains($0) }
    request.automaticallyDetectsLanguage = true
    let cancellation = OSAllocatedUnfairLock(uncheckedState: request)
    return try await withTaskCancellationHandler {
      try autoreleasepool {
        try Task.checkCancellation()
        do { try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request]) }
        catch { try Task.checkCancellation(); throw error }
        try Task.checkCancellation()
        return request.results ?? []
      }
    } onCancel: { cancellation.withLock { $0.cancel() } }
  }
}
