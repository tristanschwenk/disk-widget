import DiskWidgetCore
import Foundation
import UserNotifications

enum Notifier {
    /// UNUserNotificationCenter crashes without an app bundle (`swift run`): everything is a no-op then.
    private static var available: Bool { Bundle.main.bundleIdentifier != nil }

    /// Asks once at launch. Any failure is ignored: the label still works without notifications.
    static func requestAuthorization() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    static func lowSpace(free: Int64) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = "Disk almost full"
        content.body = "\(formatBytes(free)) free"
        let request = UNNotificationRequest(identifier: "low-space", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    static func updateAvailable(version: String) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = "Disk Widget \(version) is available"
        content.body = "Open the panel to download it."
        let request = UNNotificationRequest(identifier: "update-available", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
