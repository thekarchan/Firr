import Foundation

/// Private, bounded messages on inherited pipes. No selectors, paths or clipboard payloads.
nonisolated enum SettingsWire {
  static let version = 3
  static let maximumFrameBytes = 1_048_576
  static let maximumBufferedMessages = 16

  enum Failure: Error, Equatable {
    case oversizedFrame, invalidFrame, incompleteFrame, unsupportedVersion, wrongSession, outOfOrder
  }

  struct Envelope: Codable, Sendable, Equatable {
    var version = SettingsWire.version
    let session: UUID
    let payload: Payload
  }

  enum Payload: Codable, Sendable, Equatable {
    case hello(parentPID: Int32, snapshot: Snapshot)
    case request(sequence: UInt64, operation: Operation)
    case update(revision: UInt64, acknowledged: UInt64, snapshot: Snapshot, rejection: Rejection?)
    case show(request: UInt64)
    case shown(request: UInt64)
    case visibility(token: UUID, hidden: Bool)
    case visibilityChanged(token: UUID)
    case goodbye
    case shutdown
  }

  enum Operation: Codable, Sendable, Equatable {
    case preference(name: String, value: Data?)
    case shortcut(name: String, value: Shortcut)
    case recording(Bool)
    case action(Action)
    case close
    case windowFrame(WindowFrame)
    case resourceUsage(DiagnosticResourceUsage)
  }

  enum Action: String, Codable, Sendable, Equatable {
    case captureRegion, captureScreen, captureWindow, captureScroll, captureRepeat, pickColor, recognizeRegion, translateRegion, cancelRecognition
    case openScreenRecordingSettings, openAccessibilitySettings, openNotificationsSettings, showSetup
    case enableLogin, disableLogin, refreshStatus, refreshStorage, quitAfterHold
    case chooseCaptureFolder, retryScreenshot, openPendingScreenshot
    case exportDiagnostics
  }

  enum Rejection: String, Codable, Sendable, Equatable {
    case invalidPreference, shortcutUnavailable, invalidRequest
  }

  enum Shortcut: Codable, Sendable, Equatable {
    case cleared
    case assigned(code: Int, modifiers: Int)
  }

  struct Snapshot: Codable, Sendable, Equatable {
    var preferences: [String: Data] = [:]
    var shortcuts: [String: Shortcut] = [:]
    var registrationFailures: [String: Int32] = [:]
    var services = Services()
    var recoveredFromError: Bool? = nil
    var windowFrame: WindowFrame? = nil
    var presentationScreen: WindowFrame? = nil
  }

  struct WindowFrame: Codable, Sendable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    init(_ rect: CGRect) { x = rect.minX; y = rect.minY; width = rect.width; height = rect.height }
    var rect: CGRect? {
      guard [x, y, width, height].allSatisfy(\.isFinite), abs(x) <= 1_000_000, abs(y) <= 1_000_000, width > 0, height > 0,
        width <= 20_000, height <= 20_000 else { return nil }
      return CGRect(x: x, y: y, width: width, height: height)
    }
  }

  struct Services: Codable, Sendable, Equatable {
    var parentBundleID = ""
    var isSelecting = false
    var isCapturing = false
    var isRecognizing = false
    var message = ""
    var recordingAllowed = false
    var pasteAllowed = false
    var loginEnabled = false
    var loginError: String?
    var storageSize = ""
    var captureFolderPath = ""
    var captureFolderError = ""
    var hasPendingScreenshot = false
    var diagnosticsExporting: Bool? = nil
    var diagnosticsStatus: String? = nil
  }

  static func encode(_ envelope: Envelope) throws -> Data {
    let payload = try JSONEncoder().encode(envelope)
    guard !payload.isEmpty, payload.count <= maximumFrameBytes else { throw Failure.oversizedFrame }
    var count = UInt32(payload.count).bigEndian
    var frame = withUnsafeBytes(of: &count) { Data($0) }
    frame.append(payload)
    return frame
  }

  static func decode(_ data: Data, session: UUID) throws -> Envelope {
    guard !data.isEmpty, data.count <= maximumFrameBytes else { throw Failure.oversizedFrame }
    let envelope = try JSONDecoder().decode(Envelope.self, from: data)
    guard envelope.version == version else { throw Failure.unsupportedVersion }
    guard envelope.session == session else { throw Failure.wrongSession }
    return envelope
  }

  /// Handles arbitrary pipe fragmentation without trusting a peer's allocation length.
  struct Framer: Sendable {
    private var buffer = Data()
    private var expected: Int?
    mutating func append(_ bytes: Data) throws -> [Data] {
      guard bytes.count <= maximumFrameBytes + 4 else { throw Failure.oversizedFrame }
      buffer.append(bytes)
      var messages: [Data] = []
      while true {
        if expected == nil {
          guard buffer.count >= 4 else { break }
          let length = buffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
          guard length > 0, length <= maximumFrameBytes else { throw Failure.oversizedFrame }
          expected = Int(length)
          buffer.removeFirst(4)
        }
        guard let count = expected, buffer.count >= count else { break }
        messages.append(Data(buffer.prefix(count)))
        buffer.removeFirst(count)
        expected = nil
        guard messages.count <= maximumBufferedMessages else { throw Failure.oversizedFrame }
      }
      guard buffer.count <= maximumFrameBytes else { throw Failure.oversizedFrame }
      return messages
    }
    func finish() throws {
      guard buffer.isEmpty, expected == nil else { throw Failure.incompleteFrame }
    }
  }

  /// A connection accepts one ordered request stream; stale and skipped requests never mutate state.
  struct RequestOrder: Sendable {
    private(set) var last: UInt64 = 0
    mutating func accept(_ sequence: UInt64) throws {
      let (next, overflow) = last.addingReportingOverflow(1)
      guard !overflow, sequence == next else { throw Failure.outOfOrder }
      last = sequence
    }
  }

  /// A reply to an older show request cannot consume a newer pending reopen.
  struct PresentationOrder: Sendable {
    private(set) var requested: UInt64 = 0
    private(set) var shown: UInt64 = 0
    var isPending: Bool { shown < requested }
    mutating func request() throws -> UInt64 {
      let (next, overflow) = requested.addingReportingOverflow(1)
      guard !overflow else { throw Failure.outOfOrder }
      requested = next
      return next
    }
    mutating func acknowledge(_ token: UInt64) throws {
      guard token > 0, token >= shown, token <= requested else { throw Failure.outOfOrder }
      shown = token
    }
  }

  /// Only known recorders may change the parent's Carbon bindings, while the UI owns a recording lease.
  static let shortcutNames: Set<String> = [
    "firr.captureRegion", "firr.captureScreen", "firr.captureWindow", "firr.captureRepeat",
    "firr.captureScroll", "firr.pickColor", "firr.recognizeRegion", "firr.translateRegion", "popup", "pin", "delete", "togglePreview"
  ]

  static func acceptsShortcut(name: String, value: Shortcut, recording: Bool) -> Bool {
    guard recording, shortcutNames.contains(name) else { return false }
    switch value {
    case .cleared: return true
    case .assigned(let code, let modifiers):
      // Carbon's Command, Shift, Option and Control flags; no truncating conversions or unknown bits.
      return (0...127).contains(code) && modifiers >= 0 && modifiers & ~0x1B00 == 0
        && modifiers & 0x1900 != 0
    }
  }
}
