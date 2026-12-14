import DiskWidgetCore
import Foundation
import UserNotifications

enum Notifier {
    /// Asks once at launch. Any failure is ignored: the label still works without notifications.
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    static func lowSpace(free: Int64) {
        let content = UNMutableNotificationContent()
        content.title = "Disk almost full"
        content.body = "\(formatBytes(free)) free"
        let request = UNNotificationRequest(identifier: "low-space", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
