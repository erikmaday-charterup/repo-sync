import Foundation

struct PullRoundResult: Equatable {
    let snapshot: PullSnapshot
    // At most one per PR, in PR id order.
    let notices: [PullNotice]
    // Your PRs that dropped out and need a merged-or-closed lookup.
    let needsOutcomes: [String]
}

enum PullChanges {
    static let settleTime: TimeInterval = 600
    static let notifyingStates: Set<PullState> = [.readyToMerge, .changesRequested, .checksFailed, .mergeConflict]

    private struct Step {
        let memory: PullMemory?
        let notice: PullNotice?
    }

    // Called with empty `outcomes` first; when `needsOutcomes` comes back non-empty, call again with the lookup's answers.
    static func round(previous: PullSnapshot?, read: [WatchedPull], outcomes: [PullOutcome], me: String, now: Date) -> PullRoundResult {
        guard let previous, continues(previous, me: me) else {
            return PullRoundResult(snapshot: baseline(read: read, me: me, now: now), notices: [], needsOutcomes: [])
        }
        let readIDs = Set(read.map(\.id))
        let seen = read.map { Self.step(from: previous.pulls[$0.id], to: $0, me: me, now: now) }
        let droppedMine = previous.pulls.filter { !readIDs.contains($0.key) && $0.value.pull.isMine(me) }
        let outcomeByID = Dictionary(outcomes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let dropped = outcomes.isEmpty
            ? droppedMine.values.map { Step(memory: $0, notice: nil) }
            : droppedMine.map { Self.resolve($0.value, outcome: outcomeByID[$0.key], me: me) }

        let steps = seen + dropped
        let pulls = Dictionary(steps.compactMap { step in step.memory.map { ($0.pull.id, $0) } }, uniquingKeysWith: { _, last in last })
        let snapshot = PullSnapshot(version: PullSnapshot.version, login: me, pulls: pulls, setAside: previous.setAside)
        return PullRoundResult(
            snapshot: snapshot,
            notices: steps.compactMap(\.notice).sorted { $0.pullID < $1.pullID },
            needsOutcomes: outcomes.isEmpty ? droppedMine.keys.sorted() : []
        )
    }

    private static func continues(_ previous: PullSnapshot, me: String) -> Bool {
        previous.version == PullSnapshot.version && previous.login.caseInsensitiveCompare(me) == .orderedSame
    }

    private static func baseline(read: [WatchedPull], me: String, now: Date) -> PullSnapshot {
        let pulls = read.map { Self.firstMemory(of: $0, state: PullStates.state(of: $0, me: me), now: now, updated: nil) }
        return PullSnapshot(
            version: PullSnapshot.version, login: me,
            pulls: Dictionary(pulls.map { ($0.pull.id, $0) }, uniquingKeysWith: { _, last in last }),
            setAside: [:]
        )
    }

    private static func firstMemory(of pull: WatchedPull, state: PullState, now: Date, updated: Date?) -> PullMemory {
        PullMemory(
            pull: pull, state: state, checks: pull.checks, mergeable: pull.mergeable, notified: [state],
            head: pull.headSHA, headSeen: now, commitsNotified: true, seenReviews: Set(pull.reviews.map(\.id)), updated: updated
        )
    }

    private static func step(from memory: PullMemory?, to pull: WatchedPull, me: String, now: Date) -> Step {
        guard let memory else { return firstSight(of: pull, me: me, now: now) }
        let headMoved = memory.head != pull.headSHA
        let checks = settledChecks(pull.checks, known: memory.checks, headMoved: headMoved)
        let mergeable = pull.mergeable == .unknown && !headMoved ? memory.mergeable : pull.mergeable
        let settledPull = pull.settled(checks: checks, mergeable: mergeable)
        let state = PullStates.state(of: settledPull, me: me)
        let alreadyNotified = headMoved ? [] : memory.notified
        let changesReviewer = newChangesReviewer(in: pull, seen: memory.seenReviews, me: me)
        let kind = newRequest(pull, wasRequested: memory.pull.requestedDirectly, me: me)
            ?? stateKind(state, of: settledPull, previous: memory.state, alreadyNotified: alreadyNotified, headMoved: headMoved, newReviewer: changesReviewer)
            ?? changesReviewer.map { .changesRequested(by: $0) }
        let notice = kind.map { PullNotice(kind: $0, pull: pull) }
        let next = PullMemory(
            pull: pull, state: state, checks: checks, mergeable: mergeable, notified: alreadyNotified.union([state]),
            head: pull.headSHA, headSeen: headMoved ? now : memory.headSeen, commitsNotified: memory.commitsNotified,
            seenReviews: Set(pull.reviews.map(\.id)), updated: notice == nil ? memory.updated : now
        )
        return Step(memory: next, notice: notice)
    }

    private static func settledChecks(_ checks: WatchedPull.Checks, known: WatchedPull.Checks, headMoved: Bool) -> WatchedPull.Checks {
        // Right after a push GitHub may not have registered the new head's checks yet.
        if headMoved { return checks == .none ? .pending : checks }
        return checks == .pending ? known : checks
    }

    // A reviewer asking for changes again leaves the state as it was, so the review itself is the news.
    private static func newChangesReviewer(in pull: WatchedPull, seen: Set<String>, me: String) -> String? {
        guard pull.isMine(me) else { return nil }
        return pull.reviews.last { review in
            review.requestsChanges && !seen.contains(review.id) && review.author.caseInsensitiveCompare(me) != .orderedSame
        }?.author
    }

    private static func firstSight(of pull: WatchedPull, me: String, now: Date) -> Step {
        let kind = newRequest(pull, wasRequested: false, me: me)
        let memory = firstMemory(of: pull, state: PullStates.state(of: pull, me: me), now: now, updated: kind == nil ? nil : now)
        return Step(memory: memory, notice: kind.map { PullNotice(kind: $0, pull: pull) })
    }

    private static func newRequest(_ pull: WatchedPull, wasRequested: Bool, me: String) -> PullNoticeKind? {
        !pull.isMine(me) && pull.requestedDirectly && !wasRequested ? .reviewRequested : nil
    }

    private static func stateKind(
        _ state: PullState, of pull: WatchedPull, previous: PullState, alreadyNotified: Set<PullState>, headMoved: Bool, newReviewer: String?
    ) -> PullNoticeKind? {
        guard notifyingStates.contains(state), !alreadyNotified.contains(state) else { return nil }
        // A failure on a new head is news even when the old head had failed too.
        guard state != previous || (headMoved && state == .checksFailed) else { return nil }
        switch state {
        case .readyToMerge: return .readyToMerge
        case .changesRequested: return .changesRequested(by: newReviewer ?? firstReviewer(asking: .changesRequested, in: pull))
        case .checksFailed: return .checksFailed
        case .mergeConflict: return .mergeConflict
        default: return nil
        }
    }

    private static func firstReviewer(asking opinion: WatchedPull.Opinion, in pull: WatchedPull) -> String? {
        pull.opinions.filter { $0.value == opinion }.keys.sorted().first
    }

    private static func resolve(_ memory: PullMemory, outcome: PullOutcome?, me: String) -> Step {
        guard let outcome else { return Step(memory: memory, notice: nil) }
        switch outcome.state {
        case .open:
            return Step(memory: memory, notice: nil)
        case .merged(let actor):
            return Step(memory: nil, notice: isSomeoneElse(actor, byBot: outcome.byBot, me: me) ? PullNotice(kind: .merged(by: actor), pull: memory.pull) : nil)
        case .closed(let actor):
            return Step(memory: nil, notice: isSomeoneElse(actor, byBot: outcome.byBot, me: me) ? PullNotice(kind: .closed(by: actor), pull: memory.pull) : nil)
        }
    }

    // An empty actor is one GitHub couldn't name, so there's nobody to put in the title.
    private static func isSomeoneElse(_ actor: String, byBot: Bool, me: String) -> Bool {
        !byBot && !actor.isEmpty && actor.caseInsensitiveCompare(me) != .orderedSame
    }
}

private extension WatchedPull {
    func settled(checks: Checks, mergeable: Mergeable) -> WatchedPull {
        WatchedPull(
            id: id, owner: owner, repo: repo, number: number, title: title, url: url, author: author, isDraft: isDraft,
            headSHA: headSHA, headAuthor: headAuthor, checks: checks, mergeable: mergeable, decision: decision,
            opinions: opinions, reviews: reviews, requestedDirectly: requestedDirectly, requestedOthers: requestedOthers,
            askedOfYou: askedOfYou, yourReviewCommit: yourReviewCommit, updatedAt: updatedAt
        )
    }
}
