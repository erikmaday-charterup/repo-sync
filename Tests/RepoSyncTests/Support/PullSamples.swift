import Foundation
@testable import RepoSync

enum PullSamples {
    static func pull(
        id: String = "PR_1", owner: String = "acme", repo: String = "acme-web", number: Int = 38, title: String = "Keep emails out of log lines",
        author: String = "you", isDraft: Bool = false, head: String = "aaa", headAuthor: String? = "you",
        checks: WatchedPull.Checks = .success, mergeable: WatchedPull.Mergeable = .mergeable, decision: WatchedPull.Decision? = .reviewRequired,
        opinions: [String: WatchedPull.Opinion] = [:], reviews: [WatchedPull.Review] = [], requestedDirectly: Bool = false,
        requestedOthers: [String] = [], askedOfYou: Bool = false, yourReviewCommit: String? = nil,
        updatedAt: Date = Date(timeIntervalSince1970: 1_800_000_000), foundIn: Set<String> = PullQuery.aliases
    ) -> WatchedPull {
        WatchedPull(
            id: id, owner: owner, repo: repo, number: number, title: title,
            url: URL(string: "https://github.com/\(owner)/\(repo)/pull/\(number)")!,
            author: author, isDraft: isDraft, headSHA: head, headAuthor: headAuthor, checks: checks, mergeable: mergeable,
            decision: decision, opinions: opinions, reviews: reviews, requestedDirectly: requestedDirectly,
            requestedOthers: requestedOthers, askedOfYou: askedOfYou, yourReviewCommit: yourReviewCommit, updatedAt: updatedAt,
            foundIn: foundIn
        )
    }
}

extension PullSamples {
    static func row(
        id: String, repo: String = "acme-web", number: Int = 38, title: String = "Keep emails out of log lines",
        state: PullState = .reviewRequested, updated: Date? = nil
    ) -> PullRow {
        PullRow(
            id: id, repo: repo, number: number, title: title, url: URL(string: "https://github.com/acme/\(repo)/pull/\(number)")!,
            state: state, author: "dana", lastActivity: Date(timeIntervalSince1970: 1_800_000_000), updated: updated
        )
    }

    static func board(needsYou: [PullRow] = [], readyToMerge: [PullRow] = [], moreOpen: Int = 0) -> PullBoard {
        var board = PullBoard.empty
        board.groups[.needsYou] = needsYou
        board.groups[.readyToMerge] = readyToMerge
        board.count = needsYou.count + readyToMerge.count
        board.moreOpen = moreOpen
        return board
    }
}
