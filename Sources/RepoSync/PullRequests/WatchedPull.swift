import Foundation

struct WatchedPull: Codable, Equatable, Identifiable {
    enum Checks: String, Codable { case success, failure, pending, none }
    enum Mergeable: String, Codable { case mergeable, conflicting, unknown }
    enum Decision: String, Codable { case approved, changesRequested, reviewRequired }
    enum Opinion: String, Codable { case approved, changesRequested }

    struct Review: Codable, Equatable {
        let id: String
        let author: String
        // A COMMENTED review with a body or a comment that starts a thread; thread replies alone don't count.
        let isNewReview: Bool
        let requestsChanges: Bool
    }

    let id: String
    let owner: String
    let repo: String
    let number: Int
    let title: String
    let url: URL
    let author: String
    let isDraft: Bool
    let headSHA: String
    // nil for a bot or an author GitHub can't match to an account.
    let headAuthor: String?
    let checks: Checks
    let mergeable: Mergeable
    let decision: Decision?
    // Reviewer login to their latest opinionated review.
    let opinions: [String: Opinion]
    // Recent reviews, oldest first.
    let reviews: [Review]
    // You, not only a team you're on.
    let requestedDirectly: Bool
    // Other people and teams requested, sorted.
    let requestedOthers: [String]
    // Came back from the review-requested search.
    let askedOfYou: Bool
    // The commit your latest review was on.
    let yourReviewCommit: String?
    let updatedAt: Date
    // Aliases of the searches it came back from.
    let foundIn: Set<String>

    func isMine(_ me: String) -> Bool {
        author.caseInsensitiveCompare(me) == .orderedSame
    }
}
