import AppKit
import ScreenCaptureKit

/// Uses the system picker; Firr never keeps a background list of other windows.
@MainActor final class WindowSelection: NSObject, SCContentSharingPickerObserver {
  /// The picker supplies a selection snapshot, with changes disabled. Only the
  /// main actor reads it after this handoff; neither callback nor Firr mutates it.
  private nonisolated struct SelectedFilter: @unchecked Sendable {
    let value: SCContentFilter
  }
  private var completion: ((Result<SCContentFilter, Error>?) -> Void)?

  func show(completion: @escaping (Result<SCContentFilter, Error>?) -> Void) {
    self.completion = completion
    let picker = SCContentSharingPicker.shared
    var configuration = SCContentSharingPickerConfiguration()
    configuration.allowedPickerModes = [.singleWindow]
    configuration.allowsChangingSelectedContent = false
    picker.defaultConfiguration = configuration
    picker.add(self)
    picker.isActive = true
    picker.present(using: .window)
  }

  func cancel() { finish(nil) }

  private func finish(_ result: Result<SCContentFilter, Error>?) {
    guard let completion else { return }
    self.completion = nil
    SCContentSharingPicker.shared.remove(self)
    SCContentSharingPicker.shared.isActive = false
    completion(result)
  }

  nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
    Task { @MainActor in self.finish(nil) }
  }
  nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker,
                                      didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
    let selected = SelectedFilter(value: filter)
    Task { @MainActor in self.finish(.success(selected.value)) }
  }
  nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
    Task { @MainActor in self.finish(.failure(error)) }
  }
}
