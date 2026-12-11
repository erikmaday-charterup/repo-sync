import Foundation

// One pass of pulls, a few repos at a time. `results` are in the order they finished.
struct PullPass {
    var results: [(repo: RepoRef, result: SyncResult)] = []
    // GitHub stopped answering partway, so the repos left were never tried.
    var lostConnection = false
    // The pass was cancelled, like when the Mac goes to sleep.
    var cancelled = false
    // The latest repo whose fetch got through, which a check of the connection can use.
    var lastReached: RepoRef?

    var isCutShort: Bool { lostConnection || cancelled }
}

enum Puller {
    static let concurrency = 8
    // Results in a row that couldn't reach GitHub, with none that did in between, before the connection is checked.
    static let unreachableLimit = 5

    // `connectionLost` settles what a run of unreachable repos means, since a few repos with a dead remote look the same.
    @MainActor
    static func run(
        _ targets: [RepoRef],
        sync: @escaping (RepoRef) async -> SyncResult,
        networkUp: () -> Bool,
        connectionLost: (PullPass) async -> Bool,
        onResult: (RepoRef, SyncResult) -> Void = { _, _ in }
    ) async -> PullPass {
        var pass = PullPass()
        await withTaskGroup(of: (RepoRef, SyncResult).self) { group in
            var pending = targets.makeIterator()
            var unreachableInARow = 0
            for _ in 0..<min(concurrency, targets.count) {
                if let repo = pending.next() { group.addTask { (repo, await sync(repo)) } }
            }
            while let (repo, result) = await group.next() {
                pass.results.append((repo, result))
                onResult(repo, result)
                unreachableInARow = result.outcome.isUnreachable ? unreachableInARow + 1 : 0
                if result.outcome.reachedGitHub { pass.lastReached = repo }
                if !pass.lostConnection, unreachableInARow > 0 {
                    if !networkUp() {
                        pass.lostConnection = true
                    } else if unreachableInARow == unreachableLimit {
                        // Once per streak: when GitHub still answers, these repos are unreachable on their own and the rest go on.
                        pass.lostConnection = await connectionLost(pass)
                    }
                    if pass.lostConnection { group.cancelAll() }
                }
                if !pass.lostConnection, !Task.isCancelled, let next = pending.next() {
                    group.addTask { (next, await sync(next)) }
                }
            }
        }
        pass.cancelled = Task.isCancelled
        return pass
    }
}

// What a finished pass means for the run: which results count, and whether the run was cut short.
struct PullVerdict {
    // Results that reached GitHub or failed for a reason of the repo's own.
    let counted: [(repo: RepoRef, result: SyncResult)]
    let lostConnection: Bool
    let slept: Bool

    var isCutShort: Bool { lostConnection || slept }

    // In a run that was cut short, a repo that couldn't reach GitHub wasn't judged; a sleep that cost nothing leaves a full run.
    static func make(_ pass: PullPass, of total: Int, slept: Bool) -> PullVerdict {
        let incomplete = pass.results.count < total || pass.results.contains { $0.result.outcome.isUnreachable }
        let asleep = (slept || pass.cancelled) && incomplete
        let cut = asleep || pass.lostConnection
        return PullVerdict(
            counted: cut ? pass.results.filter { !$0.result.outcome.isUnreachable } : pass.results,
            lostConnection: pass.lostConnection && !asleep,
            slept: asleep
        )
    }
}

// How long the Mac was awake between two readings, so a sync that spans a sleep can tell.
struct AwakeClock {
    // Wall time that passed beyond awake time before it counts as a sleep, since the two clocks drift a little.
    static let sleepTolerance: TimeInterval = 5

    let started: Date
    let startedAwake: TimeInterval

    func slept(now: Date, awake: TimeInterval) -> Bool {
        now.timeIntervalSince(started) - (awake - startedAwake) > Self.sleepTolerance
    }
}
