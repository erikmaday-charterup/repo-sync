import Foundation

enum SyncEngine {
    private static let authMarkers = [
        "authentication failed", "could not read username", "could not read password",
        "permission denied (publickey)", "invalid username or password", "terminal prompts disabled",
        "returned error: 403", "returned error: 401", "host key verification failed", "repository not found"
    ]
    // Each one is git's or curl's wording for a connection that never opened or broke partway, never for a refusal.
    private static let networkMarkers = [
        "could not resolve host", "failed to connect", "couldn't connect", "timed out", "connection timeout",
        "network is unreachable", "network is down", "no route to host", "connection refused", "connection reset",
        "recv failure", "send failure", "can't assign requested address", "http2 framing layer", "was not closed cleanly",
        "empty reply from server", "ssl_error_syscall", "unexpected disconnect", "early eof"
    ]

    static let unreachableReason = "Couldn't reach GitHub"
    static let repoNotFoundReason = "GitHub says this repo doesn't exist or you can't see it. Right-click to exclude it if you no longer need it."

    static func uncommitted(_ branch: String) -> String { "Uncommitted changes on \(branch)" }
    static func couldNotCompare(_ branch: String) -> String { "Couldn't compare \(branch) with GitHub" }
    static func couldNotRead(_ branch: String) -> String { "Couldn't read \(branch)" }
    static func couldNotFastForward(_ detail: String) -> String { "Couldn't fast-forward: \(detail)" }
    static func notOnGitHub(_ branch: String, commits: Int) -> String {
        "\(branch) has \(commits == 1 ? "a commit" : "\(commits) commits") not on GitHub"
    }

    enum FailureKind {
        case auth, network, other
    }

    // A fetch stopped partway, like at sleep, never reached GitHub either.
    static func classify(_ result: CommandResult) -> FailureKind {
        if result.timedOut || result.stopped { return .network }
        let text = result.stderr.lowercased()
        if networkMarkers.contains(where: text.contains) { return .network }
        if authMarkers.contains(where: text.contains) { return .auth }
        return .other
    }

    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? "Unknown error"
        return line.replacingOccurrences(of: "fatal: ", with: "").replacingOccurrences(of: "error: ", with: "")
    }

    // MARK: Discovery

    // A repo moved to an owner that isn't configured stays under its own owner, so the rule that kept it before the move still keeps it.
    static func discover(sources: RepoSources, resolvedOwners: [String: ResolvedOwner], excluded: Set<String>) async -> [RepoRef] {
        let excludedKeys = Set(excluded.map(RepoPaths.key))
        return await scan(folders: sources.folders, resolvedOwners: resolvedOwners, configured: sources.configuredOwners).compactMap { repo -> RepoRef? in
            guard sources.syncs(owner: repo.owner, inFolder: repo.folder) else { return nil }
            var found = repo
            found.excluded = excludedKeys.contains(RepoPaths.key(repo.url.path))
            return found
        }
    }

    // Every repo in the folders with its real owner: the resolved one when a transfer was followed, else the one its origin names.
    static func scan(folders: [String], resolvedOwners: [String: ResolvedOwner], configured: Set<String>? = nil) async -> [RepoRef] {
        applying(resolvedOwners, to: await scan(folders: folders), configured: configured)
    }

    // With `configured` given, a resolved owner outside it is not applied: the repo keeps its origin's owner and gets `movedTo`.
    static func applying(_ resolvedOwners: [String: ResolvedOwner], to repos: [RepoRef], configured: Set<String>? = nil) -> [RepoRef] {
        guard !resolvedOwners.isEmpty else { return repos }
        let ownerByKey = RepoPaths.keyed(resolvedOwners)
        let configuredKeys = configured.map { Set($0.map { $0.lowercased() }) }
        return repos.map { repo in
            guard let entry = ownerByKey[RepoPaths.key(repo.url.path)], entry.applies(to: repo.owner) else { return repo }
            let moved = entry.current.caseInsensitiveCompare(repo.owner) != .orderedSame
            let followed = !moved || configuredKeys.map { $0.contains(entry.current.lowercased()) } ?? true
            let renamed = entry.name.flatMap { $0.caseInsensitiveCompare(repo.githubName) == .orderedSame ? nil : $0 }
            return RepoRef(
                name: repo.name, url: repo.url, owner: followed ? entry.current : repo.owner, folder: repo.folder,
                excluded: repo.excluded, usesHTTPS: repo.usesHTTPS,
                originName: repo.originName, renamedTo: renamed ?? repo.renamedTo, movedTo: followed ? repo.movedTo : entry.current
            )
        }
    }

    // Every repo in the folders with the owner its origin names, before any sync rules apply.
    static func scan(folders: [String]) async -> [RepoRef] {
        var seen = Set<String>()
        let unique = folders.filter { seen.insert(RepoPaths.key($0)).inserted }

        var found: [RepoRef] = []
        for folder in unique {
            let normalized = RepoPaths.normalized(folder)
            let candidates = repoCandidates(in: URL(fileURLWithPath: normalized, isDirectory: true))
            let repos = await concurrentMap(candidates, limit: 16) { url -> RepoRef? in
                let result = await Git.run(["config", "--get", "remote.origin.url"], in: url, timeout: 10)
                guard result.ok, let owner = githubOwner(of: result.trimmed) else { return nil }
                return RepoRef(
                    name: url.lastPathComponent, url: url, owner: owner, folder: normalized,
                    usesHTTPS: result.trimmed.lowercased().hasPrefix("https://"),
                    originName: GitHubWeb.identity(forRemote: result.trimmed)?.name
                )
            }
            found += repos.compactMap { $0 }
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static let gitDirectoryPrefix = "gitdir:"
    private static let worktreesFolder = "worktrees"

    // A linked worktree's .git is a file pointing into its repo's worktrees folder; any other .git file, like a separate git dir's, is a repo.
    private static func repoCandidates(in folder: URL) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        return entries.filter { url in
            guard !Cloner.isInProgressClone(url.lastPathComponent), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                return false
            }
            let git = url.appendingPathComponent(".git", isDirectory: false)
            guard let isDirectory = try? git.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else { return false }
            return isDirectory || !isLinkedWorktree(gitFile: (try? String(contentsOf: git, encoding: .utf8)) ?? "")
        }
    }

    static func isLinkedWorktree(gitFile: String) -> Bool {
        guard let line = gitFile.split(whereSeparator: \.isNewline).first, line.hasPrefix(gitDirectoryPrefix) else { return false }
        let target = line.dropFirst(gitDirectoryPrefix.count).trimmingCharacters(in: .whitespaces)
        let parts = target.split(separator: "/")
        return parts.count >= 2 && parts[parts.count - 2] == worktreesFolder
    }

    static func githubOwner(of remote: String) -> String? {
        let prefixes = ["https://github.com/", "http://github.com/", "git@github.com:", "ssh://git@github.com/"]
        guard let prefix = prefixes.first(where: { remote.lowercased().hasPrefix($0) }) else { return nil }
        let rest = remote.dropFirst(prefix.count)
        let owner = rest.split(separator: "/").first.map(String.init)
        return owner?.isEmpty == false ? owner : nil
    }

    // MARK: Access

    static func checkAccess(using repo: RepoRef) async -> AccessState {
        let result = await Git.run(["ls-remote", "--quiet", "origin", "HEAD"], in: repo.url, timeout: 30)
        return accessState(from: result)
    }

    static func accessState(from result: CommandResult) -> AccessState {
        if result.ok { return .working }
        switch classify(result) {
        case .network: return .unreachable(detail: firstLine(result.stderr))
        case .auth, .other: return .refused(detail: refusalDetail(result.stderr))
        }
    }

    private static let warningPrefix = "warning:"

    // The line that says what kind of refusal it is, wherever git put it; otherwise its first line that isn't a warning.
    static func refusalDetail(_ stderr: String) -> String {
        let lines = stderr.split(whereSeparator: \.isNewline)
            .map { firstLine(String($0)) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0 != firstLine("") }
        if let telling = lines.first(where: { RefusalKind.of($0) != .other }) { return telling }
        return lines.first { !$0.lowercased().hasPrefix(warningPrefix) } ?? firstLine(stderr)
    }

    // MARK: Sync

    static func defaultBranch(of repo: URL) async -> String {
        let head = await Git.run(["symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD"], in: repo, timeout: 10)
        if head.ok, head.trimmed.hasPrefix("origin/") {
            let name = String(head.trimmed.dropFirst("origin/".count))
            if await hasRemoteBranch(name, in: repo) { return name }
        }
        for candidate in ["main", "master"] {
            if await hasRemoteBranch(candidate, in: repo) { return candidate }
        }
        return "main"
    }

    private static func hasRemoteBranch(_ name: String, in repo: URL) async -> Bool {
        await Git.run(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(name)"], in: repo, timeout: 10).ok
    }

    // origin/HEAD is saved at clone time and never updated, so a branch deleted on GitHub leaves it pointing at nothing.
    private static func repairStaleOriginHead(_ repo: URL) async {
        let head = await Git.run(["symbolic-ref", "-q", "refs/remotes/origin/HEAD"], in: repo, timeout: 10)
        guard head.ok, !head.trimmed.isEmpty else { return }
        let target = await Git.run(["rev-parse", "--verify", "--quiet", head.trimmed], in: repo, timeout: 10)
        guard !target.ok else { return }
        _ = await Git.run(["remote", "set-head", "origin", "--auto"], in: repo, timeout: 60)
    }

    static func sync(_ repo: RepoRef) async -> SyncResult {
        let branch = await defaultBranch(of: repo.url)
        let before = await Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: repo.url, timeout: 10)
        let outcome = await syncOutcome(repo)
        guard case .pulled = outcome, before.ok else { return SyncResult(outcome: outcome, commits: []) }

        let log = await Git.run(
            ["log", "--format=%h%x09%s", "-n", "3", "\(before.trimmed)..refs/heads/\(branch)"],
            in: repo.url, timeout: 10
        )
        let commits = log.stdout.split(whereSeparator: \.isNewline).compactMap { line -> Commit? in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            return parts.count == 2 ? Commit(sha: parts[0], subject: parts[1]) : nil
        }
        return SyncResult(outcome: outcome, commits: commits)
    }

    private static func syncOutcome(_ repo: RepoRef) async -> RepoOutcome {
        let fetch = await Git.run(["fetch", "--prune", "--quiet", "origin"], in: repo.url, timeout: 180, stopsWhenCancelled: true)
        if !fetch.ok {
            switch classify(fetch) {
            case .network: return .failed(reason: unreachableReason)
            case .auth:
                if fetch.stderr.lowercased().contains("repository not found") {
                    return .failed(reason: repoNotFoundReason)
                }
                return .failed(reason: "GitHub refused access")
            case .other: return .failed(reason: firstLine(fetch.stderr))
            }
        }

        await repairStaleOriginHead(repo.url)
        let branch = await defaultBranch(of: repo.url)
        let local = "refs/heads/\(branch)"
        let remote = "refs/remotes/origin/\(branch)"

        let hasLocal = await Git.run(["rev-parse", "--verify", "--quiet", local], in: repo.url, timeout: 10)
        guard hasLocal.ok else { return .current }

        let counts = await Git.run(["rev-list", "--left-right", "--count", "\(local)...\(remote)"], in: repo.url, timeout: 30)
        let parts = counts.trimmed.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.ok, parts.count == 2 else { return .failed(reason: couldNotCompare(branch)) }
        let ahead = parts[0]
        let behind = parts[1]

        if behind == 0 { return .current }
        if ahead > 0 {
            return .skipped(reason: notOnGitHub(branch, commits: ahead), behind: behind)
        }

        if let checkout = await worktreePath(checkingOut: branch, in: repo.url) {
            let status = await Git.run(["status", "--porcelain", "--untracked-files=no"], in: checkout, timeout: 30)
            if !status.ok { return .skipped(reason: firstLine(status.stderr), behind: behind) }
            if !status.trimmed.isEmpty {
                return .skipped(reason: uncommitted(branch), behind: behind)
            }
            let merge = await Git.run(["merge", "--ff-only", "--quiet", remote], in: checkout, timeout: 60)
            if !merge.ok {
                return .skipped(reason: couldNotFastForward(firstLine(merge.stderr)), behind: behind)
            }
            return .pulled(commits: behind)
        }

        let old = await Git.run(["rev-parse", local], in: repo.url, timeout: 10)
        let new = await Git.run(["rev-parse", remote], in: repo.url, timeout: 10)
        guard old.ok, new.ok else { return .failed(reason: couldNotRead(branch)) }
        let update = await Git.run(
            ["update-ref", "-m", "repo-sync: fast-forward to origin/\(branch)", local, new.trimmed, old.trimmed],
            in: repo.url, timeout: 10
        )
        return update.ok ? .pulled(commits: behind) : .failed(reason: firstLine(update.stderr))
    }

    private static func worktreePath(checkingOut branch: String, in repo: URL) async -> URL? {
        let list = await worktrees(in: repo)
        return list.first { $0.branch == branch }.map { URL(fileURLWithPath: $0.path) }
    }

    // MARK: Live info

    static func worktrees(in repo: URL) async -> [Worktree] {
        let result = await Git.run(["worktree", "list", "--porcelain"], in: repo, timeout: 10)
        guard result.ok else { return [] }
        return parseWorktrees(result.stdout)
    }

    static func parseWorktrees(_ porcelain: String) -> [Worktree] {
        var trees: [Worktree] = []
        for block in porcelain.components(separatedBy: "\n\n") {
            var path: String?
            var branch = "detached"
            var head = ""
            var locked: String?
            var prunable = false
            for line in block.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
                if line.hasPrefix("HEAD ") { head = String(line.dropFirst("HEAD ".count)) }
                if line.hasPrefix("branch refs/heads/") { branch = String(line.dropFirst("branch refs/heads/".count)) }
                if line == "locked" { locked = "" }
                if line.hasPrefix("locked ") { locked = line.dropFirst("locked ".count).trimmingCharacters(in: .whitespaces) }
                if line == "prunable" || line.hasPrefix("prunable ") { prunable = true }
                if line == "bare" { path = nil }
            }
            if let path { trees.append(Worktree(path: path, branch: branch, head: head, locked: locked, prunable: prunable)) }
        }
        return trees
    }

    // Nil when git couldn't list the worktrees: a failed listing reads as none, so the repo's own folder must be in it.
    static func listedWorktrees(in repo: URL) async -> (own: Worktree, others: [Worktree])? {
        let all = await worktrees(in: repo)
        guard let own = ownWorktree(in: all, repo: repo) else { return nil }
        return (own, all.filter { $0.path != own.path })
    }

    private static func ownWorktree(in all: [Worktree], repo: URL) -> Worktree? {
        let ownPath = repo.resolvingSymlinksInPath().path
        return all.first { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == ownPath }
    }

    static func live(_ repo: RepoRef) async -> RepoLive {
        let all = await worktrees(in: repo.url)
        let main = ownWorktree(in: all, repo: repo.url)
        let extras = all.filter { $0.path != main?.path }
        let defaultBranch = await Self.defaultBranch(of: repo.url)
        return RepoLive(
            name: repo.name,
            path: repo.url.path,
            branch: main?.branch ?? "detached",
            defaultBranch: defaultBranch,
            worktrees: extras,
            worktreesListed: main != nil,
            lastCommit: await lastCommit(main?.head, in: repo.url)
        )
    }

    static func lastCommit(_ head: String?, in repo: URL) async -> Date? {
        guard let head, !head.isEmpty else { return nil }
        let log = await Git.run(["log", "-1", "--format=%ct", head], in: repo, timeout: 10)
        guard log.ok, let seconds = TimeInterval(log.trimmed) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

func concurrentMap<T, R>(_ items: [T], limit: Int, _ transform: @escaping (T) async -> R) async -> [R] {
    await withTaskGroup(of: (Int, R).self) { group in
        var results = [R?](repeating: nil, count: items.count)
        var next = 0
        for _ in 0..<min(limit, items.count) {
            let index = next
            group.addTask { (index, await transform(items[index])) }
            next += 1
        }
        while let (index, value) = await group.next() {
            results[index] = value
            if next < items.count {
                let index = next
                group.addTask { (index, await transform(items[index])) }
                next += 1
            }
        }
        return results.compactMap { $0 }
    }
}
