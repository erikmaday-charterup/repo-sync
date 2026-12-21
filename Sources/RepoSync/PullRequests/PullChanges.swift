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
    static let missingGrace: TimeInterval = 1800
    static let notifyingStates: Set<PullState> = [.readyToMerge, .changesRequested, .checksFailed, .mergeConflict]

    private struct Step {
        let memory: PullMemory?
        let notice: PullNotice?
    }

    // Called with nil `outcomes` first; when `needsOutcomes` comes back non-empty, call again with the lookup's answers.
    static func round(
        previous: PullSnapshot?, read: [WatchedPull], searched: Set<String>, outcomes: [PullOutcome]?, me: String, owners: Set<String>, now: Date
    ) -> PullRoundResult {
        let watched = Set(owners.map { $0.lowercased() })
        guard let previous, continues(previous, me: me) else {
            return PullRoundResult(snapshot: baseline(read: read, me: me, owners: watched, now: now), notices: [], needsOutcomes: [])
        }
        let readIDs = Set(read.map(\.id))
        let seen = read.map { pull in
            Self.step(from: previous.pulls[pull.id], to: pull, me: me, ownerIsNew: !previous.owners.contains(pull.owner.lowercased()), now: now)
        }
        // A search that came back null (partial errors) says nothing about the pull requests it found before.
        let unsearched = previous.pulls.values.filter { !readIDs.contains($0.pull.id) && $0.pull.foundIn.isDisjoint(with: searched) }
        let unread = previous.pulls.filter { !readIDs.contains($0.key) && !$0.value.pull.foundIn.isDisjoint(with: searched) }
        // Yours is looked up once, on the round it drops out; after that it waits out the grace like anyone's.
        let droppedMine = unread.filter { $0.value.pull.isMine(me) && $0.value.missingSince == nil }
        let stillMissing = unread.values.filter { !$0.pull.isMine(me) || $0.missingSince != nil }.map { Self.missing($0, now: now) }
        let outcomeByID = Dictionary((outcomes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let dropped = outcomes == nil
            ? droppedMine.values.map { Step(memory: $0, notice: nil) }
            : droppedMine.map { Self.resolve($0.value, outcome: outcomeByID[$0.key], me: me, owners: watched, now: now) }

        let steps = seen + dropped + stillMissing + unsearched.map { Step(memory: $0, notice: nil) }
        let pulls = Dictionary(steps.compactMap { step in step.memory.map { ($0.pull.id, $0) } }, uniquingKeysWith: { _, last in last })
        let noticed = Set(steps.compactMap(\.notice?.pullID))
        let setAside = previous.setAside.filter { id, aside in
            !noticed.contains(id) && Self.staysAside(aside, memory: pulls[id])
        }
        let snapshot = PullSnapshot(version: PullSnapshot.version, login: me, owners: watched, pulls: pulls, setAside: setAside)
        return PullRoundResult(
            snapshot: snapshot,
            notices: steps.compactMap(\.notice).sorted { $0.pullID < $1.pullID },
            needsOutcomes: outcomes == nil ? droppedMine.keys.sorted() : []
        )
    }

    private static func continues(_ previous: PullSnapshot, me: String) -> Bool {
        previous.version == PullSnapshot.version && previous.login.caseInsensitiveCompare(me) == .orderedSame
    }

    private static func baseline(read: [WatchedPull], me: String, owners: Set<String>, now: Date) -> PullSnapshot {
        let pulls = read.map { Self.firstMemory(of: $0, state: PullStates.state(of: $0, me: me), now: now, updated: nil) }
        return PullSnapshot(
            version: PullSnapshot.version, login: me, owners: owners,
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

    private static func step(from memory: PullMemory?, to pull: WatchedPull, me: String, ownerIsNew: Bool, now: Date) -> Step {
        guard let memory else { return firstSight(of: pull, me: me, silently: ownerIsNew, now: now) }
        let mine = pull.isMine(me)
        let headMoved = memory.head != pull.headSHA
        let checks = settledChecks(pull.checks, known: memory.checks, headMoved: headMoved)
        let mergeable = pull.mergeable == .unknown && !headMoved ? memory.mergeable : pull.mergeable
        let settledState = PullStates.state(of: pull.settled(checks: checks, mergeable: mergeable), me: me)
        let state = heldState(settledState, mergeable: mergeable, headMoved: headMoved)
        let alreadyNotified = headMoved ? [] : memory.notified
        let othersPush = headMoved && !isYou(pull.headAuthor, me: me)
        let commits = commitsKind(pull, me: me)
        let commitsSettled = !headMoved && !memory.commitsNotified && now.timeIntervalSince(memory.headSeen) >= settleTime
        let newReviews = mine ? pull.reviews.filter { !memory.seenReviews.contains($0.id) && !Self.isYou($0.author, me: me) } : []
        let changesReviewer = newReviews.last(where: \.requestsChanges)?.author

        let kind = newRequest(mine: mine, requested: pull.requestedDirectly, wasRequested: memory.pull.requestedDirectly)
            ?? stateKind(
                state, previous: memory.state, alreadyNotified: alreadyNotified, headMoved: headMoved,
                newReviewer: changesReviewer, opinions: pull.opinions
            )
            ?? changesReviewer.map { .changesRequested(by: $0) }
            ?? newReviews.last(where: \.isNewReview).map { .newReview(from: $0.author) }
            ?? (commitsSettled ? commits : nil)
        // Any notice on the PR stands in for the commits one still owed, so a push never pings twice.
        let commitsOwed = headMoved ? othersPush && commits != nil : !memory.commitsNotified && !commitsSettled
        let marked = kind != nil || othersPush
            || changedQuietly(from: memory.pull, to: pull, knownChecks: memory.checks, settledChecks: checks, headMoved: headMoved)

        let next = PullMemory(
            pull: pull, state: state, checks: checks, mergeable: mergeable, notified: alreadyNotified.union([state]),
            head: pull.headSHA, headSeen: headMoved ? now : memory.headSeen, commitsNotified: !commitsOwed || kind != nil,
            seenReviews: memory.seenReviews.union(pull.reviews.map(\.id)), updated: marked ? now : memory.updated
        )
        return Step(memory: next, notice: kind.map { PullNotice(kind: $0, pull: pull) })
    }

    private static func settledChecks(_ checks: WatchedPull.Checks, known: WatchedPull.Checks, headMoved: Bool) -> WatchedPull.Checks {
        // Right after a push GitHub may not have registered the new head's checks yet.
        if headMoved { return checks == .none ? .pending : checks }
        return checks == .pending ? known : checks
    }

    // GitHub may not have worked out whether a new head merges cleanly, so Ready to merge waits a round.
    private static func heldState(_ state: PullState, mergeable: WatchedPull.Mergeable, headMoved: Bool) -> PullState {
        headMoved && mergeable == .unknown && state == .readyToMerge ? .waiting : state
    }

    private static func commitsKind(_ pull: WatchedPull, me: String) -> PullNoticeKind? {
        if pull.isMine(me) {
            guard let author = pull.headAuthor, !isYou(author, me: me) else { return nil }
            return .commitsFrom(author)
        }
        guard let reviewed = pull.yourReviewCommit, reviewed != pull.headSHA else { return nil }
        return .commitsSinceYourReview
    }

    // The push rules decide on a moved head, which settles checks to pending, so checks starting after your own push stay quiet.
    private static func changedQuietly(
        from old: WatchedPull, to pull: WatchedPull, knownChecks: WatchedPull.Checks, settledChecks: WatchedPull.Checks, headMoved: Bool
    ) -> Bool {
        let checksStarted = !headMoved && pull.checks == .pending && old.checks != .pending && knownChecks != .pending
        let othersRequested = !Set(pull.requestedOthers).isSubset(of: old.requestedOthers)
        let approvedWhileRunning = pull.decision == .approved && old.decision != .approved && settledChecks == .pending
        return checksStarted || othersRequested || approvedWhileRunning || pull.title != old.title
    }

    // An owner just turned on brings what was already open there, which is no news.
    private static func firstSight(of pull: WatchedPull, me: String, silently: Bool, now: Date) -> Step {
        let kind = silently ? nil : newRequest(mine: pull.isMine(me), requested: pull.requestedDirectly, wasRequested: false)
        let memory = firstMemory(of: pull, state: PullStates.state(of: pull, me: me), now: now, updated: kind == nil ? nil : now)
        return Step(memory: memory, notice: kind.map { PullNotice(kind: $0, pull: pull) })
    }

    private static func newRequest(mine: Bool, requested: Bool, wasRequested: Bool) -> PullNoticeKind? {
        !mine && requested && !wasRequested ? .reviewRequested : nil
    }

    private static func stateKind(
        _ state: PullState, previous: PullState, alreadyNotified: Set<PullState>, headMoved: Bool,
        newReviewer: String?, opinions: [String: WatchedPull.Opinion]
    ) -> PullNoticeKind? {
        guard notifyingStates.contains(state), !alreadyNotified.contains(state) else { return nil }
        // A failure on a new head is news even when the old head had failed too.
        guard state != previous || (headMoved && state == .checksFailed) else { return nil }
        switch state {
        case .readyToMerge: return .readyToMerge
        case .changesRequested: return .changesRequested(by: newReviewer ?? firstReviewer(asking: .changesRequested, in: opinions))
        case .checksFailed: return .checksFailed
        case .mergeConflict: return .mergeConflict
        default: return nil
        }
    }

    private static func firstReviewer(asking opinion: WatchedPull.Opinion, in opinions: [String: WatchedPull.Opinion]) -> String? {
        opinions.filter { $0.value == opinion }.keys.sorted().first
    }

    // A new direct request always notifies, so the notice rule in `round` brings that back too.
    private static func staysAside(_ aside: SetAside, memory: PullMemory?) -> Bool {
        guard let memory else { return false }
        return memory.state == aside.state && memory.head == aside.head
    }

    // A search can miss a PR for a round, so it's kept, hidden, a while before it's forgotten.
    private static func missing(_ memory: PullMemory, now: Date) -> Step {
        let since = memory.missingSince ?? now
        guard now.timeIntervalSince(since) < missingGrace else { return Step(memory: nil, notice: nil) }
        var kept = memory
        kept.missingSince = since
        return Step(memory: kept, notice: nil)
    }

    private static func isYou(_ login: String?, me: String) -> Bool {
        login?.caseInsensitiveCompare(me) == .orderedSame
    }

    // Still open but out of the search (access lost, repo gone, or its owner no longer watched), or no answer at all.
    private static func resolve(_ memory: PullMemory, outcome: PullOutcome?, me: String, owners: Set<String>, now: Date) -> Step {
        guard let outcome else { return missing(memory, now: now) }
        switch outcome.state {
        case .open:
            return owners.contains(memory.pull.owner.lowercased()) ? missing(memory, now: now) : Step(memory: nil, notice: nil)
        case .merged(let actor):
            return Step(memory: nil, notice: isSomeoneElse(actor, byBot: outcome.byBot, me: me) ? PullNotice(kind: .merged(by: actor), pull: memory.pull) : nil)
        case .closed(let actor):
            return Step(memory: nil, notice: isSomeoneElse(actor, byBot: outcome.byBot, me: me) ? PullNotice(kind: .closed(by: actor), pull: memory.pull) : nil)
        }
    }

    // An empty actor is one GitHub couldn't name, so there's nobody to put in the title.
    private static func isSomeoneElse(_ actor: String, byBot: Bool, me: String) -> Bool {
        !byBot && !actor.isEmpty && !isYou(actor, me: me)
    }
}

private extension WatchedPull {
    func settled(checks: Checks, mergeable: Mergeable) -> WatchedPull {
        WatchedPull(
            id: id, owner: owner, repo: repo, number: number, title: title, url: url, author: author, isDraft: isDraft,
            headSHA: headSHA, headAuthor: headAuthor, checks: checks, mergeable: mergeable, decision: decision,
            opinions: opinions, reviews: reviews, requestedDirectly: requestedDirectly, requestedOthers: requestedOthers,
            askedOfYou: askedOfYou, yourReviewCommit: yourReviewCommit, updatedAt: updatedAt, foundIn: foundIn
        )
    }
}
