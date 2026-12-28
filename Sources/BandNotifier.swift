import Foundation
import UserNotifications

/// iPhone notifications are what reach the band: Mi Fitness forwards them over Bluetooth.
final class BandNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = BandNotifier()

    private var lastID: String?

    func requestPermission(_ done: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { done(granted) }
        }
    }

    func send(title: String, body: String, delay: TimeInterval = 0) {
        let center = UNUserNotificationCenter.current()
        // Keep only the newest turn in Notification Center.
        if let previous = lastID {
            center.removeDeliveredNotifications(withIdentifiers: [previous])
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let id = UUID().uuidString
        lastID = id
        let trigger = delay > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false) : nil
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    // Without this, iOS hides notifications while the app is on screen.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
