import Foundation
import os
import Darwin

/// One read channel and one writer queue own the descriptors; a lock bounds pending sends and lifecycle.
nonisolated final class SettingsPipe: @unchecked Sendable {
  let messages: AsyncThrowingStream<SettingsWire.Envelope, Error>
  private let continuation: AsyncThrowingStream<SettingsWire.Envelope, Error>.Continuation
  private let input: FileHandle
  private let output: FileHandle
  private let session: UUID
  private let reader = DispatchQueue(label: "Firr.settings.read", qos: .userInitiated)
  private let writer = DispatchQueue(label: "Firr.settings.write", qos: .userInitiated)
  private struct State { var started = false; var closed = false; var sendingFinished = false; var pendingSends = 0 }
  private let state = OSAllocatedUnfairLock(initialState: State())
  private var framer = SettingsWire.Framer() // Read queue only.
  private var readFinished = false // Read queue only.
  private let channel: DispatchIO
  private let onReadEnd: @Sendable (Bool) -> Void

  init(input: FileHandle, output: FileHandle, session: UUID,
       onReadEnd: @escaping @Sendable (Bool) -> Void = { _ in }) {
    self.input = input; self.output = output; self.session = session; self.onReadEnd = onReadEnd
    let pair = AsyncThrowingStream<SettingsWire.Envelope, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(SettingsWire.maximumBufferedMessages))
    messages = pair.stream; continuation = pair.continuation
    // DispatchIO can cancel a read without waiting for the peer to send another byte.
    let descriptor = dup(input.fileDescriptor)
    channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: reader) { _ in
      if descriptor >= 0 { Darwin.close(descriptor) }
    }
    channel.setLimit(lowWater: 1)
    channel.setLimit(highWater: 32_768)
    // A crashed child must produce a write error, never SIGPIPE in the parent.
    _ = fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1)
  }

  func start() {
    let start = state.withLock { state in
      guard !state.closed, !state.started else { return false }
      state.started = true
      return true
    }
    guard start else { return }
    channel.read(offset: 0, length: Int.max, queue: reader) { [self] done, data, error in
      guard !readFinished, !state.withLock({ $0.closed }) else { return }
      do {
        guard error == 0 else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
        if let data, !data.isEmpty {
          for frame in try framer.append(Data(data)) {
            let message = try SettingsWire.decode(frame, session: session)
            switch continuation.yield(message) {
            case .enqueued: break
            case .dropped: throw SettingsWire.Failure.oversizedFrame
            case .terminated: return
            @unknown default: throw SettingsWire.Failure.invalidFrame
            }
          }
        }
        if done {
          try framer.finish()
          readFinished = true
          continuation.finish()
          onReadEnd(true)
        }
      } catch {
        readFinished = true
        continuation.finish(throwing: error)
        onReadEnd(false)
      }
    }
  }

  @discardableResult func send(_ payload: SettingsWire.Payload) -> Bool {
    guard let data = try? SettingsWire.encode(.init(session: session, payload: payload)) else { return false }
    return state.withLock { state in
      guard !state.closed, !state.sendingFinished,
            state.pendingSends < SettingsWire.maximumBufferedMessages else { return false }
      state.pendingSends += 1
      writer.async { [self] in
        defer { self.state.withLock { $0.pendingSends -= 1 } }
        guard !self.state.withLock({ $0.closed }) else { return }
        do { try output.write(contentsOf: data) }
        catch { continuation.finish(throwing: error) }
      }
      return true
    }
  }

  /// Half-close only after accepted writes drain. The receiving direction stays available for acknowledgements.
  func finishSending() {
    state.withLock { state in
      guard !state.closed, !state.sendingFinished else { return }
      state.sendingFinished = true
      writer.async { [output] in try? output.close() }
    }
  }

  func close() {
    let first = state.withLock { state in
      guard !state.closed else { return false }
      state.closed = true
      return true
    }
    guard first else { return }
    continuation.finish()
    channel.close(flags: .stop)
    try? input.close()
    writer.async { [output] in try? output.close() }
  }
}
