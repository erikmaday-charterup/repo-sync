import Foundation

enum PullRequestsCopy {
    static let reposTab = "Repos"
    static let tabTitle = "Pull requests"
    static let needsYou = "Needs you"
    static let readyToMerge = "Ready to merge"
    static let waiting = "Waiting"
    static let teamReview = "Your teams' review"
    static let drafts = "Drafts"
    static let setAside = "Set aside"
    static let showAll = "Show in window"
    static let setAsideAction = "Set aside"
    static let bringBack = "Bring back"
    static let openOnGitHub = "Open on GitHub"
    static let menuEmptyTitle = "Nothing needs you"
    static let menuEmptyNote = "Review requests and pull requests ready to merge show up here."
    static let pageEmptyTitle = "Nothing open"
    static let pageEmptyNote = "Pull requests you open or are asked to review show up here."
    static let filterHelp = "Filter pull requests"
    static let titleColumn = "Pull request"
    static let stateColumn = "State"
    static let activityColumn = "Activity"
    // Between a menu row's state and its Updated mark.
    static let detailSeparator = "  "

    static let reposShortcut = MenuShortcut(key: "1")
    static let pullRequestsShortcut = MenuShortcut(key: "2")

    private static let minute: TimeInterval = 60
    private static let hour: TimeInterval = 3600
    private static let day: TimeInterval = 86_400

    static func tabLabel(count: Int) -> String {
        count > 0 ? "\(tabTitle) \(count)" : tabTitle
    }

    static func checked(_ date: Date?, now: Date) -> String {
        guard let date else { return "Not checked yet" }
        let seconds = now.timeIntervalSince(date)
        if seconds < minute { return "Checked just now" }
        if seconds < hour { return "Checked \(LocalWorkCopy.plural(Int(seconds / minute), "minute")) ago" }
        if seconds < day { return "Checked \(LocalWorkCopy.plural(Int(seconds / hour), "hour")) ago" }
        return "Checked \(LocalWorkCopy.plural(Int(seconds / day), "day")) ago"
    }

    static func moreOpen(_ count: Int) -> String {
        "\(count) more open"
    }

    static func state(_ state: PullState) -> String {
        switch state {
        case .reviewRequested: return "Review requested"
        case .newCommits: return "New commits"
        case .changesRequested: return "Changes requested"
        case .checksFailed: return "Checks failed"
        case .mergeConflict: return "Merge conflict"
        case .readyToMerge: return "Ready to merge"
        case .waiting: return "Waiting"
        case .teamReview: return "Team review"
        case .draft: return "Draft"
        case .reviewed: return "Reviewed"
        }
    }

    static func group(_ group: PullGroup) -> String {
        switch group {
        case .needsYou: return needsYou
        case .readyToMerge: return readyToMerge
        case .waiting: return waiting
        case .teamReview: return teamReview
        case .drafts: return drafts
        case .setAside: return setAside
        }
    }

    static func place(_ row: PullRow) -> String {
        "\(row.repo) #\(row.number)"
    }

    static func number(_ row: PullRow) -> String {
        " #\(row.number)"
    }

    static func byAuthor(_ author: String) -> String {
        "by \(author)"
    }

    static func updated(_ date: Date, now: Date) -> String {
        RelativeTime.span(date, now: now).map { "Updated \($0)" } ?? "Updated just now"
    }
}
