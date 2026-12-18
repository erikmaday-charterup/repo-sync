import Foundation

enum PullNoticeKind: Equatable {
    case reviewRequested, readyToMerge, changesRequested(by: String?), newReview(from: String)
    case checksFailed, mergeConflict, merged(by: String), closed(by: String)
    case commitsSinceYourReview, commitsFrom(String)
}

struct PullNotice: Equatable {
    let kind: PullNoticeKind
    let pullID: String
    let title: String
    let body: String
    let url: URL

    init(kind: PullNoticeKind, pull: WatchedPull) {
        self.kind = kind
        pullID = pull.id
        title = PullNoticeCopy.title(kind)
        body = PullNoticeCopy.body(pull)
        url = pull.url
    }
}

enum PullNoticeCopy {
    static func title(_ kind: PullNoticeKind) -> String {
        switch kind {
        case .reviewRequested: return "Review requested"
        case .readyToMerge: return "Ready to merge"
        case .changesRequested(let reviewer?): return "Changes requested by \(reviewer)"
        case .changesRequested(nil): return "Changes requested"
        case .newReview(let reviewer): return "New review from \(reviewer)"
        case .checksFailed: return "Checks failed"
        case .mergeConflict: return "Merge conflict"
        case .merged(let actor): return "Merged by \(actor)"
        case .closed(let actor): return "Closed by \(actor)"
        case .commitsSinceYourReview: return "New commits since your review"
        case .commitsFrom(let author): return "New commits from \(author)"
        }
    }

    static func body(_ pull: WatchedPull) -> String {
        "\(pull.repo) #\(pull.number): \(pull.title)"
    }
}

enum PullDelivery: Equatable {
    case each([PullNotice])
    case summary(count: Int)
}

extension PullChanges {
    static let summaryAfter = 3

    static func delivery(_ notices: [PullNotice]) -> PullDelivery {
        notices.count > summaryAfter ? .summary(count: notices.count) : .each(notices)
    }
}

extension PullNoticeCopy {
    static let summaryBody = "Open the menu to see them."

    static func summaryTitle(count: Int) -> String {
        "\(count) pull requests changed"
    }
}
