import Foundation
import UserNotifications

enum FailingSince {
    // A day of failing before the row says since when, so a failure the next sync clears never shows a date.
    static let shownAfter: TimeInterval = 24 * 60 * 60
    private static let dayFormat = "MMMM d"
    private static let dayAndYearFormat = "MMMM d, yyyy"

    // A failure that goes on keeps the moment it began, whatever it says now.
    static func date(for outcome: RepoOutcome, before: RepoStatus?, now: Date) -> Date? {
        guard outcome.isFailed else { return nil }
        guard let before, before.outcome.isFailed else { return now }
        return before.failingSince ?? now
    }

    static func text(_ status: RepoStatus, now: Date, calendar: Calendar = .current) -> String? {
        guard status.outcome.isFailed, let since = status.failingSince, now.timeIntervalSince(since) >= shownAfter else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let sameYear = calendar.component(.year, from: since) == calendar.component(.year, from: now)
        formatter.dateFormat = sameYear ? dayFormat : dayAndYearFormat
        return "Failing since \(formatter.string(from: since))"
    }
}

struct FailureNotice: Equatable {
    static let title = "Repo Sync"
    private static let namedRepos = 3

    let body: String

    // Nil when no repo began failing.
    init?(began: [RepoStatus]) {
        let reasons = began.compactMap { status -> String? in
            if case .failed(let reason) = status.outcome { return reason } else { return nil }
        }
        guard let first = began.first, let reason = reasons.first else { return nil }
        if began.count == 1 {
            body = "\(first.name) stopped syncing: \(reason)"
        } else if Set(reasons).count == 1 {
            body = "\(began.count) repos stopped syncing: \(reason)"
        } else {
            let names = began.prefix(Self.namedRepos).map(\.name).joined(separator: ", ")
            let more = began.count - Self.namedRepos
            body = "\(began.count) repos stopped syncing: \(names)" + (more > 0 ? " and \(more) more" : "")
        }
    }
}

enum FailureNews {
    // Repos that fail now and didn't after the sync before. One that only couldn't reach GitHub isn't news; the next sync tries it again.
    static func make(before: [RepoStatus], after: [RepoStatus]) -> FailureNotice? {
        let last = RepoStatuses.byPath(before)
        let began = after.filter { status in
            guard status.outcome.isFailed, !status.outcome.isUnreachable else { return false }
            let previous = last[RepoPaths.key(status.path)]?.outcome
            return previous.map { !$0.isFailed || $0.isUnreachable } ?? true
        }
        return FailureNotice(began: RepoStatuses.sorted(began))
    }
}

// Posts to Notification Center. Tests and the sandbox pass one that records instead.
struct FailureNotifier {
    // Asks macOS once; later calls answer with what the person chose.
    var requestPermission: () async -> Bool
    var post: (FailureNotice) -> Void

    static let silent = FailureNotifier(requestPermission: { true }, post: { _ in })

    static let notificationCenter = FailureNotifier(
        requestPermission: {
            (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
        },
        post: { notice in
            let content = UNMutableNotificationContent()
            content.title = FailureNotice.title
            content.body = notice.body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    )
}

enum CutShortCopy {
    static func log(slept: Bool, checked: Int, of total: Int) -> String {
        slept
            ? "Sync cut short by sleep after \(checked) of \(total) repos; the rest wait for the next sync"
            : "Sync cut short: lost the connection to GitHub after \(checked) of \(total) repos; trying again soon"
    }
}
