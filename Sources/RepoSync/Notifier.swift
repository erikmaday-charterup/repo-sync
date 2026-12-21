import AppKit
import Foundation
import UserNotifications

// Posts to Notification Center. Tests and the sandbox pass one that records instead.
struct Notifier {
    // Asks macOS once; later calls answer with what the person chose.
    var requestPermission: () async -> Bool
    var post: (FailureNotice) -> Void
    var postUpdate: (UpdateNotice) -> Void
    var postPull: (PullNotice) -> Void = { _ in }
    var postPullSummary: (Int) -> Void = { _ in }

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
        },
        postPull: { notice in
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.userInfo = [NotificationClicks.urlKey: notice.url.absoluteString]
            let identifier = "\(NotificationClicks.pullPrefix)\(notice.pullID)-\(UUID().uuidString)"
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        },
        postPullSummary: { count in
            let content = UNMutableNotificationContent()
            content.title = PullNoticeCopy.summaryTitle(count: count)
            content.body = PullNoticeCopy.summaryBody
            let identifier = "\(NotificationClicks.pullSummaryPrefix)\(UUID().uuidString)"
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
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

enum NotificationClick: Equatable { case none, openMenu, openPullRequests, open(URL) }

// Clicking an update notification opens the menu, where the update is; a pull request one opens it.
final class NotificationClicks: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationClicks()
    static let updatePrefix = "update-"
    static let pullPrefix = "pull-"
    static let pullSummaryPrefix = "pulls-summary-"
    static let urlKey = "url"
    static let openableSchemes: Set<String> = ["https", "http"]

    // Set by the app at launch; shows the Pull requests tab.
    @MainActor static var showPullRequests: (@MainActor () -> Void)?

    static func opensMenu(identifier: String) -> Bool {
        identifier.hasPrefix(updatePrefix)
    }

    static func action(identifier: String, userInfo: [AnyHashable: Any]) -> NotificationClick {
        if identifier.hasPrefix(pullSummaryPrefix) { return .openPullRequests }
        if identifier.hasPrefix(pullPrefix) {
            guard let text = userInfo[urlKey] as? String, !text.isEmpty, let url = URL(string: text),
                  let scheme = url.scheme?.lowercased(), openableSchemes.contains(scheme), url.host != nil else { return .none }
            return .open(url)
        }
        return opensMenu(identifier: identifier) ? .openMenu : .none
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        let action = Self.action(identifier: request.identifier, userInfo: request.content.userInfo)
        await MainActor.run {
            switch action {
            case .open(let url): NSWorkspace.shared.open(url)
            case .openPullRequests:
                Self.showPullRequests?()
                PanelControl.show()
            case .openMenu: PanelControl.show()
            case .none: break
            }
        }
    }
}
