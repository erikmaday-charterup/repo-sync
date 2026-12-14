import AppKit
import Foundation
import UserNotifications

// Posts to Notification Center. Tests and the sandbox pass one that records instead.
struct Notifier {
    // Asks macOS once; later calls answer with what the person chose.
    var requestPermission: () async -> Bool
    var post: (FailureNotice) -> Void
    var postUpdate: (UpdateNotice) -> Void

    static let silent = Notifier(requestPermission: { true }, post: { _ in }, postUpdate: { _ in })

    static let notificationCenter = Notifier(
        requestPermission: {
            (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
        },
        post: { notice in
            let content = UNMutableNotificationContent()
            content.title = FailureNotice.title
            content.body = notice.body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        },
        postUpdate: { notice in
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil))
        }
    )
}

struct UpdateNotice: Equatable {
    let title: String
    let body: String
    let identifier: String

    init(version: Version) {
        title = "Repo Sync \(version) is available"
        body = "Open the menu to update."
        identifier = "\(NotificationClicks.updatePrefix)\(version)"
    }
}

enum UpdateNews {
    // News when it's newer than the version last notified, or nothing was notified yet.
    static func isNews(_ version: Version, lastNotified: String?) -> Bool {
        guard let last = lastNotified.flatMap({ Version($0) }) else { return true }
        return version > last
    }
}

// Clicking an update notification opens the menu, where the update is.
final class NotificationClicks: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationClicks()
    static let updatePrefix = "update-"

    static func opensMenu(identifier: String) -> Bool {
        identifier.hasPrefix(updatePrefix)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard Self.opensMenu(identifier: response.notification.request.identifier) else { return }
        await MainActor.run { PanelControl.show() }
    }
}
