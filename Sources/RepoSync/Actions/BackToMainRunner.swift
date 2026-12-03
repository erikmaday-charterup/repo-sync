import Foundation

enum BackToMainOutcome: Equatable {
    case moved(pulled: Bool)
    case movedAndStashed(stashHash: String, pulled: Bool)
    case failed(reason: String)
}

enum BackToMainRunner {
    static let stashMarker = "repo-sync: from "
    private static let shortShaLength = 7
    static let stashedNextStep = "Your changes are under Stashed in the menu."

    static func stashMessage(branch: String?, head: String) -> String {
        if let branch { return "\(stashMarker)\(branch)" }
        return "\(stashMarker)\(BackToMainItem.detachedLabel) \(head.prefix(shortShaLength))"
    }

    static func run(_ item: BackToMainItem, owner: String, stash: Bool) async -> BackToMainOutcome {
        let url = URL(fileURLWithPath: item.path)
        var stashHash: String?

        if stash {
            let head = await Git.run(["rev-parse", "HEAD"], in: url, timeout: 10)
            guard head.ok else { return .failed(reason: SyncEngine.firstLine(head.stderr)) }
            let before = await stashTip(in: url)
            let push = await Git.run(["stash", "push", "-m", stashMessage(branch: item.branch, head: head.trimmed)], in: url, timeout: 60)
            guard push.ok else { return .failed(reason: SyncEngine.firstLine(push.stderr)) }
            let after = await stashTip(in: url)
            guard let after, after != before else {
                return .failed(reason: "Nothing was stashed, so the repo stayed on \(item.branchLabel)")
            }
            stashHash = after
        }

        let localExists = await Git.run(["rev-parse", "-q", "--verify", "refs/heads/\(item.defaultBranch)"], in: url, timeout: 10).ok
        let switchArguments = localExists
            ? ["switch", item.defaultBranch]
            : ["switch", "-c", item.defaultBranch, "--track", "origin/\(item.defaultBranch)"]
        let switched = await Git.run(switchArguments, in: url, timeout: 60)
        guard switched.ok else {
            return .failed(reason: switchFailureReason(SyncEngine.firstLine(switched.stderr), stashed: stashHash != nil))
        }

        let synced = await SyncEngine.sync(RepoRef(name: item.name, url: url, owner: owner, folder: RepoPaths.normalized(url.deletingLastPathComponent().path)))
        let pulled: Bool
        switch synced.outcome {
        case .current, .pulled: pulled = true
        case .skipped, .failed: pulled = false
        }
        if let stashHash { return .movedAndStashed(stashHash: stashHash, pulled: pulled) }
        return .moved(pulled: pulled)
    }

    static func switchFailureReason(_ reason: String, stashed: Bool) -> String {
        guard stashed else { return reason }
        let trimmed = reason.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":.")))
        return "\(trimmed). \(stashedNextStep)"
    }

    static func runAll(
        _ items: [(item: BackToMainItem, stash: Bool)],
        owner: @escaping (BackToMainItem) -> String,
        limit: Int,
        progress: @escaping @Sendable (Int, Int) -> Void
    ) async -> [String: BackToMainOutcome] {
        let counter = FinishedCounter()
        let total = items.count
        let results = await concurrentMap(items, limit: limit) { entry -> (String, BackToMainOutcome) in
            let outcome = await run(entry.item, owner: owner(entry.item), stash: entry.stash)
            counter.finishOne(total: total, report: progress)
            return (entry.item.path, outcome)
        }
        return Dictionary(results, uniquingKeysWith: { first, _ in first })
    }

    private static func stashTip(in url: URL) async -> String? {
        let result = await Git.run(["rev-parse", "-q", "--verify", "refs/stash"], in: url, timeout: 10)
        return result.ok ? result.trimmed : nil
    }
}

private final class FinishedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func finishOne(total: Int, report: @Sendable (Int, Int) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        report(count, total)
    }
}
