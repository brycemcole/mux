import Foundation
import UIKit
import UserNotifications

enum NotificationService {
    nonisolated static let agentCategoryID = "mux.agent.finished"
    nonisolated static let openSessionActionID = "mux.action.openSession"

    static var visibleSessionID: UUID?

    static func registerCategories() {
        let openSession = UNNotificationAction(
            identifier: openSessionActionID,
            title: "Open Session",
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "terminal")
        )
        let category = UNNotificationCategory(
            identifier: agentCategoryID,
            actions: [openSession],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    static func requestAuthorizationIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default:
            return false
        }
    }

    static func removeLegacyInbox() {
        UNUserNotificationCenter.current().setBadgeCount(0)
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let legacyFile = appSupport.appendingPathComponent("Mux/notification_inbox.json")
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: legacyFile)
        }
    }

    static func isSessionOnScreen(_ sessionID: UUID) -> Bool {
        UIApplication.shared.applicationState == .active && visibleSessionID == sessionID
    }

    static func notifyAgentFinished(sessionID: UUID, deviceName: String, agentName: String?, message: String) {
        guard !isSessionOnScreen(sessionID) else { return }

        let content = UNMutableNotificationContent()
        content.title = agentName.map { "\($0) finished" } ?? "\(deviceName) ready"
        content.subtitle = deviceName
        content.body = message.isEmpty ? "Ready for input on \(deviceName)" : String(message.prefix(1500))
        content.sound = .default
        content.threadIdentifier = sessionID.uuidString
        content.categoryIdentifier = agentCategoryID
        content.userInfo = ["sessionID": sessionID.uuidString]

        let request = UNNotificationRequest(
            identifier: "mux.agent.ready.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
