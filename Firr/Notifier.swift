import AppKit
import UserNotifications
import os

class Notifier {
  private static var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }
  private static let logger = Logger(subsystem: "com.thekarchan.Firr", category: "Notifications")

  static func authorize() {
    #if DEBUG
    guard !AppEnvironment.current.isRunningUnitTests else { return }
    #endif
    Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
  }

  static func notify(body: String?, sound: NSSound?) {
    #if DEBUG
    guard !AppEnvironment.current.isRunningUnitTests else { return }
    #endif
    guard let body else { return }
    Task { @MainActor in
      if Preferences[.playSounds] {
        sound?.play()
      }
      guard Preferences[.showNotificationOnCopy] else { return }
      do {
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        if settings.alertSetting == .enabled { content.body = body }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try await center.add(request)
      } catch {
        logger.error("Unable to deliver local notification: \(error.localizedDescription)")
      }
    }
  }
}
