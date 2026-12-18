import Foundation

enum PullState: String, Codable, CaseIterable {
    case draft, mergeConflict, checksFailed, changesRequested, readyToMerge, waiting
    case reviewRequested, teamReview, newCommits, reviewed
}

enum PullGroup: CaseIterable { case needsYou, readyToMerge, waiting, teamReview, drafts, setAside }

enum PullStates {
    static let needsYou: Set<PullState> = [.reviewRequested, .newCommits, .changesRequested, .checksFailed, .mergeConflict]

    static func state(of pull: WatchedPull, me: String) -> PullState {
        pull.isMine(me) ? stateOfYours(pull) : stateOfTheirs(pull)
    }

    // The board decides .setAside.
    static func group(of state: PullState) -> PullGroup {
        if needsYou.contains(state) { return .needsYou }
        switch state {
        case .readyToMerge: return .readyToMerge
        case .teamReview: return .teamReview
        case .draft: return .drafts
        default: return .waiting
        }
    }

    private static func stateOfYours(_ pull: WatchedPull) -> PullState {
        if pull.isDraft { return .draft }
        if pull.mergeable == .conflicting { return .mergeConflict }
        if pull.checks == .failure { return .checksFailed }
        if isOpinion(.changesRequested, in: pull) { return .changesRequested }
        let checksAllow = pull.checks == .success || pull.checks == .none
        if checksAllow, isOpinion(.approved, in: pull) { return .readyToMerge }
        return .waiting
    }

    private static func stateOfTheirs(_ pull: WatchedPull) -> PullState {
        if pull.requestedDirectly { return .reviewRequested }
        if pull.askedOfYou { return .teamReview }
        if let reviewed = pull.yourReviewCommit, reviewed != pull.headSHA { return .newCommits }
        return .reviewed
    }

    // The overall decision wins; reviewers' own opinions only count when the repo requires no reviews.
    private static func isOpinion(_ opinion: WatchedPull.Opinion, in pull: WatchedPull) -> Bool {
        switch pull.decision {
        case .approved: return opinion == .approved
        case .changesRequested: return opinion == .changesRequested
        case .reviewRequired: return false
        case nil: return pull.opinions.values.contains(opinion)
        }
    }
}
