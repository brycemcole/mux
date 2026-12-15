import SwiftUI
import UIKit
import UserNotifications

extension Notification.Name {
    static let muxFocusSession = Notification.Name("MuxFocusSessionFromNotification")}

final class MuxAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        NotificationService.registerCategories()
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let sessionID = (userInfo["sessionID"] as? String).flatMap(UUID.init(uuidString:))
        if let sessionID {
            Task { @MainActor in
                NotificationCenter.default.post(name: .muxFocusSession, object: sessionID)
            }
        }
        completionHandler()
    }
}

@main
struct MuxApp: App {
    @UIApplicationDelegateAdaptor(MuxAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
