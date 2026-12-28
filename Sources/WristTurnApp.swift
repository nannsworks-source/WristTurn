import SwiftUI
import UserNotifications

@main
struct WristTurnApp: App {
    init() {
        UNUserNotificationCenter.current().delegate = BandNotifier.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
