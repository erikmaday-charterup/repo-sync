import CryptoKit
import Foundation

// Whether GitHub can be asked about pull requests now.
enum GitHubReach { case reachable, offline, signedOut }

enum CleanUpReader {
    // What one read of the repo tells about all its branches.
    private struct RepoFacts {
        let remotes: RemoteRefs?
        let merged: MergedBranches?
        let rebases: RebaseState?
    }

    // What every branch of the repo is judged by.
    private struct BranchSources {
        let repo: RepoRef
        let entry: RepoLive
        let folders: [WorktreeDetails]
        let stashed: Set<String>
        let checks: [String: BranchCheck]
        let failedTips: [String: String]
        let reach: GitHubReach
        let same: SameChangesCache
        let shared: RepoFacts
        let known: [String: BranchReadings]
        let now: Date
    }

    // What the repo has to offer, before anything is read about it.
    private struct Listed {
        // The details that are still about the folders git lists.
        let folders: [WorktreeDetails]
        let onNoBranch: [WorktreeDetails]
        let branches: [LocalBranch]
    }

    private struct RemoteRefs {
        let originBranches: Set<String>
        // Changes when any remote's branch does.
        let digest: SHA256.Digest
    }

    private struct MergedBranches {
        let defaultTip: String
        // Branch name to the commit git found merged.
        let tips: [String: String]
    }

    private static let timeout: TimeInterval = 20
    private static let quickTimeout: TimeInterval = 10
    // A ref name can't contain a space.
    private static let fieldSeparator: Character = " "
    private static let refFormat = "--format=%(objectname)\(fieldSeparator)%(refname)"
    // `git cherry` starts a commit with a plus when its changes are missing.
    private static let onDefaultMark = "- "
    private static let reflogDateStart = "@{"
    private static let reflogDateEnd: Character = "}"
    // What an unreadable count reads as, so the page still asks and warns before deleting.
    private static let unreadCount = 1

    static func items(
        repo: RepoRef, entry: RepoLive, branches: [LocalBranch], worktrees: [WorktreeDetails], stashed: Set<String>,
        checks: [String: BranchCheck], failedTips: [String: String], reach: GitHubReach, same: SameChangesCache, memory: CleanUpMemory, limit: ReadLimit, now: Date
    ) async -> [CleanUpItem] {
        guard entry.worktreesListed else { return [] }
        let listed = listed(entry: entry, branches: branches, worktrees: worktrees)
        let folders = listed.onNoBranch.map { Self.folderItem($0, repo: repo, entry: entry) }
        guard !listed.branches.isEmpty else {
            await memory.remember([:], of: repo.url)
            return CleanUpRules.ordered(folders)
        }

        let shared = await limit.run { await Self.repoFacts(repo, entry: entry) }
        let sources = BranchSources(
            repo: repo, entry: entry, folders: listed.folders, stashed: stashed, checks: checks, failedTips: failedTips, reach: reach, same: same,
            shared: shared, known: await memory.readings(of: repo.url), now: now
        )
        // The results keep the order of the branches, whichever is read first.
        let rows = await concurrentMap(listed.branches, limit: listed.branches.count) { branch in
            await limit.run { await Self.row(branch, from: sources) }
        }
        await memory.remember(Dictionary(rows.compactMap { row in row.item.branch.map { ($0, row.readings) } }, uniquingKeysWith: { first, _ in first }), of: repo.url)
        return CleanUpRules.ordered(folders + rows.map(\.item))
    }

    // One item read afresh, with nothing remembered and nothing to remember. The worktrees have to be listed.
    static func reread(
        _ shown: CleanUpItem, repo: RepoRef, entry: RepoLive, branches: [LocalBranch], worktrees: [WorktreeDetails], stashed: Set<String>,
        checks: [String: BranchCheck], failedTips: [String: String], reach: GitHubReach, now: Date
    ) async -> CleanUpReread {
        let listed = listed(entry: entry, branches: branches, worktrees: worktrees)
        guard let name = shown.branch else {
            return listed.onNoBranch.map { Self.folderItem($0, repo: repo, entry: entry) }.first { $0.id == shown.id }.map(CleanUpReread.item) ?? .notListed
        }
        guard let branch = listed.branches.first(where: { $0.name == name }) else { return .notListed }
        let sources = BranchSources(
            repo: repo, entry: entry, folders: listed.folders, stashed: stashed, checks: checks, failedTips: failedTips, reach: reach, same: SameChangesCache(),
            shared: await repoFacts(repo, entry: entry), known: [:], now: now
        )
        let (item, readings) = await row(branch, from: sources)
        // With everything merged there is nothing to count.
        let isCounted = readings.onlyHereCommits != nil && (item.unmergedCommits == 0 || readings.unmergedCommits != nil)
        return isCounted || item.reason.group == .inUse ? .item(item) : .unreadable(ActionSummary.commitsNotCounted)
    }

    private static func listed(entry: RepoLive, branches: [LocalBranch], worktrees: [WorktreeDetails]) -> Listed {
        // Details read before a folder changed branch, commit or lock say nothing about it now, so its branch is left out.
        let current = worktrees.filter { entry.worktrees.contains($0.worktree) }
        let unread = Set(entry.worktrees).subtracting(current.map(\.worktree)).map(\.branch)
        // A branch that is really named "detached" can't be told from a folder on no branch.
        let leftOut = Set(unread + [WorktreeActions.detached])
        return Listed(
            folders: current,
            onNoBranch: current.filter { $0.worktree.branch == WorktreeActions.detached && $0.headIsKept && !WorktreeListing.canClear($0) },
            branches: branches.count == 1 ? [] : branches.filter {
                !CleanUpRules.isLongLived($0.name, defaultBranch: entry.defaultBranch) && !leftOut.contains($0.name)
            }
        )
    }

    // The remotes are read before anything counted against them, so a fetch in between is noticed at the next read.
    private static func repoFacts(_ repo: RepoRef, entry: RepoLive) async -> RepoFacts {
        RepoFacts(
            remotes: await remoteRefs(in: repo.url), merged: await mergedBranches(defaultBranch: entry.defaultBranch, in: repo.url),
            rebases: await RebaseState.read(in: repo.url)
        )
    }

    private static func row(_ branch: LocalBranch, from sources: BranchSources) async -> (item: CleanUpItem, readings: BranchReadings) {
        let repo = sources.repo, entry = sources.entry, shared = sources.shared
        let own = sources.folders.filter { $0.worktree.branch == branch.name }
        let present = own.filter { !WorktreeListing.canClear($0) }
        var facts = CleanUpFacts(branch: branch.name, defaultBranch: entry.defaultBranch)
        // With several folders, one that keeps the branch by itself is the one to show.
        facts.folder = present.first { Self.ownReason($0, defaultBranch: entry.defaultBranch).group == .inUse } ?? present.first
        facts.folderCount = present.count
        facts.isCheckedOut = entry.branch == branch.name
        facts.isRebasing = shared.rebases?.branches.contains(branch.name) ?? false
        facts.isRebaseUnknown = shared.rebases == nil
        facts.isStashed = sources.stashed.contains(branch.name)
        facts.pulls = BranchCheckCache.check(repoPath: repo.url.path, for: branch, defaultBranch: entry.defaultBranch, in: sources.checks)?.pulls
        facts.hasAskFailed = sources.reach == .signedOut
            || sources.failedTips[BranchCheckCache.key(repoPath: repo.url.path, branch: branch.name)] == branch.tip
        facts.isMergedIntoDefault = shared.merged.map { $0.tips[branch.name] == branch.tip }
        let mergedHeads = facts.pulls?.filter { $0.ref.state == .merged }.map(\.ref.headSHA) ?? []
        let earlier = sources.known[branch.name]?.standing(tip: branch.tip, remotes: shared.remotes?.digest, mergedHeads: mergedHeads)
        facts.onlyHereCommits = await onlyHereCommits(branch, facts: facts, mergedHeads: mergedHeads, known: earlier?.onlyHereCommits, in: repo.url)
        facts.isGoneFromGitHub = branch.state == .gone
        facts.isNeverPushed = isNeverPushed(branch, defaultBranch: entry.defaultBranch, originBranches: shared.remotes?.originBranches)
        facts.lastMoved = await lastMoved(branch, known: earlier?.lastMoved, in: repo.url)
        if CleanUpRules.reasonWithoutComparing(facts) == nil, let merged = shared.merged {
            facts.hasSameChanges = await sources.same.hasSameChanges(tip: branch.tip, defaultTip: merged.defaultTip, in: repo.url) ?? false
        }
        let reason = CleanUpRules.reason(facts)
        var startsTicked = sources.reach == .reachable && CleanUpRules.startsTicked(facts, reason: reason, now: sources.now)
        // A branch can move away and back, or be made again, at the same commit, and only the reflog tells.
        if startsTicked, earlier?.lastMoved != nil {
            facts.lastMoved = await lastMoved(branch, known: nil, in: repo.url)
            startsTicked = CleanUpRules.startsTicked(facts, reason: reason, now: sources.now)
        }
        let isAllMerged = reason.group == .ready || facts.isMergedIntoDefault == true
        let unmerged = isAllMerged ? earlier?.unmergedCommits
            : await unmergedCommits(branch, defaultTip: shared.merged?.defaultTip, known: earlier?.unmergedCommits, in: repo.url)
        let readings = BranchReadings(
            tip: branch.tip, remotes: shared.remotes?.digest, mergedHeads: mergedHeads, lastMoved: facts.lastMoved,
            onlyHereCommits: facts.onlyHereCommits, unmergedCommits: unmerged
        )
        let item = CleanUpItem(
            repoName: repo.name, repoPath: repo.url.path, branch: branch.name, tip: branch.tip,
            tracking: branch.upstream.isEmpty ? nil : branch.upstream, folder: facts.folder, missingEntry: own.first(where: WorktreeListing.canClear),
            reason: reason, startsTicked: startsTicked, unmergedCommits: isAllMerged ? 0 : unmerged ?? unreadCount,
            onlyHereCommits: facts.onlyHereCommits ?? unreadCount, lastMoved: facts.lastMoved,
            isUnmergedCounted: isAllMerged || unmerged != nil, isOnlyHereCounted: facts.onlyHereCommits != nil,
            isAnswered: facts.pulls != nil
        )
        return (item, readings)
    }

    private static func folderItem(_ details: WorktreeDetails, repo: RepoRef, entry: RepoLive) -> CleanUpItem {
        CleanUpItem(
            repoName: repo.name, repoPath: repo.url.path, branch: nil, tip: details.worktree.head, tracking: nil, folder: details, missingEntry: nil,
            reason: ownReason(details, defaultBranch: entry.defaultBranch), startsTicked: false,
            unmergedCommits: 0, onlyHereCommits: 0, lastMoved: details.lastCommit
        )
    }

    // What the folder says by itself, whatever branch it's on.
    private static func ownReason(_ folder: WorktreeDetails, defaultBranch: String) -> CleanUpReason {
        CleanUpRules.reason(CleanUpFacts(branch: nil, defaultBranch: defaultBranch, folder: folder))
    }

    // The newest commits that aren't on the default branch. Nil when git couldn't say.
    static func subjects(of item: CleanUpItem, limit: Int = 5) async -> [String]? {
        guard item.branch != nil else { return [] }
        let repo = URL(fileURLWithPath: item.repoPath)
        let base = BranchAskName.originPrefix + (await SyncEngine.defaultBranch(of: repo))
        let log = await Git.run(
            ["log", "--no-show-signature", "--max-count=\(limit)", "--format=%s", item.tip, "^" + base, "--"], in: repo, timeout: timeout
        )
        guard log.ok else { return nil }
        return log.stdout.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    // MARK: Reading the repo

    // Nil when git couldn't say, or origin's default branch isn't here. That branch is listed too, being merged into itself, so both come from one read.
    private static func mergedBranches(defaultBranch: String, in repo: URL) async -> MergedBranches? {
        let defaultRef = BranchAskName.originPrefix + defaultBranch
        let result = await Git.run(
            ["for-each-ref", "--merged=\(defaultRef)", refFormat, LocalBranches.localRefsPrefix, defaultRef], in: repo, timeout: timeout
        )
        guard result.ok else { return nil }
        let refs = Self.refs(in: result.stdout)
        guard let defaultTip = refs.first(where: { $0.ref == defaultRef })?.tip else { return nil }
        let local = refs.filter { $0.ref.hasPrefix(LocalBranches.localRefsPrefix) }
            .map { (String($0.ref.dropFirst(LocalBranches.localRefsPrefix.count)), $0.tip) }
        return MergedBranches(defaultTip: defaultTip, tips: Dictionary(local, uniquingKeysWith: { first, _ in first }))
    }

    private static func remoteRefs(in repo: URL) async -> RemoteRefs? {
        let result = await Git.run(["for-each-ref", refFormat, LocalBranches.remoteRefsPrefix], in: repo, timeout: quickTimeout)
        guard result.ok else { return nil }
        let origin = refs(in: result.stdout).filter { $0.ref.hasPrefix(BranchAskName.originPrefix) }
            .map { String($0.ref.dropFirst(BranchAskName.originPrefix.count)) }
        return RemoteRefs(originBranches: Set(origin), digest: SHA256.hash(data: Data(result.stdout.utf8)))
    }

    private static func refs(in output: String) -> [(ref: String, tip: String)] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: fieldSeparator, maxSplits: 1).map(String.init)
            return fields.count == 2 ? (fields[1], fields[0]) : nil
        }
    }

    // MARK: Reading a branch

    private static func isNeverPushed(_ branch: LocalBranch, defaultBranch: String, originBranches: Set<String>?) -> Bool {
        guard let originBranches, branch.state != .gone else { return false }
        return !originBranches.contains(BranchAskName.name(for: branch, defaultBranch: defaultBranch))
    }

    private static func onlyHereCommits(
        _ branch: LocalBranch, facts: CleanUpFacts, mergedHeads: [String], known: Int?, in repo: URL
    ) async -> Int? {
        let isInMergedPull = facts.pulls?.contains { $0.ref.state == .merged && $0.containsTip } ?? false
        if facts.isMergedIntoDefault == true || !branch.mayHaveLocalCommits || isInMergedPull { return 0 }
        if let known { return known }
        return await LocalWorkReader.commitsOffRemotes(tip: branch.tip, in: repo, excluding: mergedHeads)
    }

    private static func unmergedCommits(_ branch: LocalBranch, defaultTip: String?, known: Int?, in repo: URL) async -> Int? {
        guard let defaultTip else { return nil }
        if let known { return known }
        return await count([range(from: defaultTip, to: branch.tip)], in: repo)
    }

    // When the branch last moved, or its last commit's date with no reflog. Nil when git couldn't say.
    private static func lastMoved(_ branch: LocalBranch, known: Date?, in repo: URL) async -> Date? {
        if let known { return known }
        let result = await Git.run(
            ["reflog", "show", "-1", "--date=unix", "--format=%gd", LocalBranches.localRefsPrefix + branch.name, "--"], in: repo, timeout: quickTimeout
        )
        guard result.ok else { return nil }
        let entry = result.trimmed
        if entry.isEmpty { return branch.tipDate }
        guard let start = entry.range(of: reflogDateStart, options: .backwards) else { return nil }
        return TimeInterval(entry[start.upperBound...].prefix { $0 != reflogDateEnd }).map { Date(timeIntervalSince1970: $0) }
    }

    // Nil when git couldn't say. It skips merge commits, so a branch with its own is never the same.
    static func compareChanges(tip: String, defaultTip: String, in repo: URL) async -> Bool? {
        guard let merges = await count(["--merges", range(from: defaultTip, to: tip)], in: repo) else { return nil }
        guard merges == 0 else { return false }
        let cherry = await Git.run(["cherry", defaultTip, tip], in: repo, timeout: timeout)
        guard cherry.ok else { return nil }
        let commits = cherry.stdout.split(separator: "\n")
        return !commits.isEmpty && commits.allSatisfy { $0.hasPrefix(onDefaultMark) }
    }

    private static func range(from base: String, to tip: String) -> String {
        "\(base)..\(tip)"
    }

    private static func count(_ arguments: [String], in repo: URL) async -> Int? {
        let result = await Git.run(["rev-list", "--count"] + arguments + ["--"], in: repo, timeout: timeout)
        return result.ok ? Int(result.trimmed) : nil
    }
}

// `git cherry` can take seconds on a long history, so an answer is kept until the branch or the default branch moves.
actor SameChangesCache {
    typealias Comparison = @Sendable (_ tip: String, _ defaultTip: String, _ repo: URL) async -> Bool?

    private struct Answers {
        let defaultTip: String
        let byTip: [String: Bool]
    }

    private let compare: Comparison
    private var answers: [String: Answers] = [:]

    init(compare: @escaping Comparison = { await CleanUpReader.compareChanges(tip: $0, defaultTip: $1, in: $2) }) {
        self.compare = compare
    }

    // Nil when the comparison failed or timed out, which is never kept.
    func hasSameChanges(tip: String, defaultTip: String, in repo: URL) async -> Bool? {
        if let known = known(defaultTip, in: repo)[tip] { return known }
        guard let answer = await compare(tip, defaultTip, repo) else { return nil }
        let byTip = known(defaultTip, in: repo).merging([tip: answer]) { _, new in new }
        answers[RepoPaths.key(repo.path)] = Answers(defaultTip: defaultTip, byTip: byTip)
        return answer
    }

    private func known(_ defaultTip: String, in repo: URL) -> [String: Bool] {
        guard let saved = answers[RepoPaths.key(repo.path)], saved.defaultTip == defaultTip else { return [:] }
        return saved.byTip
    }
}
