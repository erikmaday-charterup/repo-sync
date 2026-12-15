import Darwin
import Foundation

// `git worktree remove` deletes ignored files without a word and misses a repo in a folder it tracks, so either can take a second worktree or a separate repo along.
enum NestedRepos {
    enum Finding: Equatable { case none, worktree(String), work(String), unsure }

    private struct FoundRepo {
        let path: String
        let isBare: Bool
    }

    private struct SearchResult {
        var worktree: String?
        var repos: [FoundRepo] = []
        var isComplete = true
    }

    private struct Entries {
        var folders: [String] = []
        var others: [String] = []
        var gitIsFile = false

        var isRepo: Bool { folders.contains(dotGit) || others.contains(dotGit) }
        var isBareRepo: Bool { others.contains("HEAD") && bareRepoFolders.isSubset(of: folders) }
    }

    static let timeLimit: TimeInterval = 10
    private static let checksAtOnce = 8
    private static let separator = "/"
    private static let dotGit = ".git"
    private static let bareRepoFolders: Set<String> = ["objects", "refs"]
    private static let submoduleFolder = "modules"
    private static let submoduleMode = "160000 "
    // The fetch setting `git clone --mirror` makes; a remote that is only pushed to as a mirror has none.
    private static let mirrorFetch = "+refs/*:refs/*"
    private static let dotFolders: Set<String> = [".", ".."]
    private static let pointerPrefix = "gitdir: "
    // Only a linked worktree's git folder has this file; a submodule's is a whole git folder of its own.
    private static let linkedWorktreeMark = "commondir"
    private static let blankLine = "\n\n"
    // Naming the git folder keeps git from reading the folder around a broken repo instead; fsmonitor is off because a found repo's settings can name a program there.
    private static let safely = ["-c", "core.fsmonitor=false"]
    private static let repoHere = safely + ["--git-dir=" + dotGit, "--work-tree=."]
    private static let bareRepoHere = safely + ["--git-dir=."]
    // What git exits with when there is nothing to show for a setting, or HEAD is on no branch.
    private static let nothingToShow: Int32 = 1

    static func check(folder: URL, otherWorktrees: [String], timeLimit: TimeInterval = NestedRepos.timeLimit) async -> Finding {
        let deadline = Date().addingTimeInterval(timeLimit)
        let root = resolved(folder.path)
        let present = otherWorktrees.filter { FileManager.default.fileExists(atPath: $0) }.map(resolved)
        if let listed = worktree(among: present, inside: root) { return .worktree(listed) }

        let submodules = await registeredSubmodules(in: root, until: deadline)
        let found = await search(root, submodules: submodules, until: deadline)
        if let worktree = found.worktree { return .worktree(worktree) }
        let findings = await concurrentMap(found.repos, limit: checksAtOnce) { repo in
            await Self.finding(for: repo, in: root, until: deadline)
        }
        if let work = findings.first(where: { $0 != .none && $0 != .unsure }) { return work }
        return found.isComplete && !findings.contains(.unsure) ? .none : .unsure
    }

    // Compares the paths as text and reads nothing, so it's fine for a folder outside the chosen ones.
    static func worktree(among paths: [String], inside folder: String) -> String? {
        let prefix = folder + separator
        return paths.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    // MARK: Searching

    // The paths the index lists as submodules. One left behind by a switch to a branch without it isn't among them, and with no answer none are.
    private static func registeredSubmodules(in root: String, until deadline: Date) async -> [String] {
        let left = deadline.timeIntervalSinceNow
        // Without this file the removal warning doesn't mention submodules, so they're checked like any other repo.
        let isWarnedAbout = FileManager.default.fileExists(atPath: root + separator + WorktreeActions.submoduleList)
        guard left > 0, isWarnedAbout else { return [] }
        let result = await Git.run(repoHere + ["ls-files", "--stage", "-z"], in: URL(fileURLWithPath: root, isDirectory: true), timeout: left)
        guard result.ok else { return [] }
        return result.stdout.split(separator: "\0").filter { $0.hasPrefix(submoduleMode) }.compactMap { entry in
            entry.firstIndex(of: "\t").map { String(entry[entry.index(after: $0)...]) }
        }
    }

    private static func search(_ root: String, submodules: [String], until deadline: Date) async -> SearchResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.searchNow(root, submodules: submodules, until: deadline))
            }
        }
    }

    private static func searchNow(_ root: String, submodules: [String], until deadline: Date) -> SearchResult {
        var result = SearchResult()
        guard let top = entries(of: root) else {
            result.isComplete = false
            return result
        }
        let ownSubmodules = resolved((pointedGitFolder(root) ?? root + separator + dotGit) + separator + submoduleFolder) + separator
        var waiting = top.folders.filter { $0 != dotGit }
        while let path = waiting.popLast() {
            guard Date() < deadline else {
                result.isComplete = false
                return result
            }
            let full = root + separator + path
            guard let entries = entries(of: full) else {
                result.isComplete = false
                continue
            }
            var skipped: Set<String> = [dotGit]
            if entries.isRepo {
                let pointed = entries.gitIsFile ? pointedGitFolder(full) : nil
                if let pointed, FileManager.default.fileExists(atPath: pointed + separator + linkedWorktreeMark) {
                    result.worktree = path
                    return result
                }
                let isOwnSubmodule = pointed?.hasPrefix(ownSubmodules) == true
                    && submodules.contains { path == $0 || path.hasPrefix($0 + separator) }
                if !isOwnSubmodule { result.repos.append(FoundRepo(path: path, isBare: false)) }
            } else if entries.isBareRepo {
                result.repos.append(FoundRepo(path: path, isBare: true))
                skipped.formUnion(bareRepoFolders)
            }
            waiting += entries.folders.filter { !skipped.contains($0) }.map { path + separator + $0 }
        }
        return result
    }

    // Names and kinds only, straight from the folder, since a node_modules can hold a hundred thousand of them. Nil when it can't be read to the end.
    private static func entries(of path: String) -> Entries? {
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        guard let stream = fdopendir(descriptor) else {
            close(descriptor)
            return nil
        }
        defer { closedir(stream) }
        var entries = Entries()
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 ? entries : nil }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if dotFolders.contains(name) { continue }
            guard let kind = kind(of: name, in: path, listed: entry.pointee.d_type) else { return nil }
            if kind == S_IFDIR { entries.folders.append(name) } else { entries.others.append(name) }
            if name == dotGit { entries.gitIsFile = kind == S_IFREG }
        }
    }

    // Some shared drives list names without saying what they are. The shift is C's DTTOIF, which Swift doesn't import.
    private static func kind(of name: String, in path: String, listed: UInt8) -> mode_t? {
        guard Int32(listed) == DT_UNKNOWN else { return mode_t(listed) << 12 }
        var info = stat()
        return lstat(path + separator + name, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    // Where a `.git` file says the git folder is.
    private static func pointedGitFolder(_ path: String) -> String? {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard let text = try? String(contentsOf: folder.appendingPathComponent(dotGit), encoding: .utf8), text.hasPrefix(pointerPrefix) else { return nil }
        let target = text.dropFirst(pointerPrefix.count).trimmingCharacters(in: .newlines)
        return resolved(URL(fileURLWithPath: target, isDirectory: true, relativeTo: folder).path)
    }

    // MARK: Reading a separate repo

    private static func finding(for repo: FoundRepo, in root: String, until deadline: Date) async -> Finding {
        let place = URL(fileURLWithPath: root + separator + repo.path, isDirectory: true)
        func read(_ arguments: [String], mayBeNothing: Bool = false) async -> String? {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            let result = await Git.run((repo.isBare ? bareRepoHere : repoHere) + arguments, in: place, timeout: left)
            let isEmptyAnswer = mayBeNothing && result.status == nothingToShow && result.stderr.isEmpty && !result.timedOut
            return result.ok || isEmptyAnswer ? result.trimmed : nil
        }
        func countsCommits(_ arguments: [String]) async -> Bool? {
            await read(["rev-list", "--count"] + arguments).flatMap { Int($0) }.map { $0 > 0 }
        }

        guard let listing = await read(["worktree", "list", "--porcelain"]) else { return .unsure }
        let linked = linkedWorktrees(listing)
        if let inside = worktree(among: linked.map(resolved), inside: root) { return .worktree(inside) }
        guard let remotes = await read(["remote"]) else { return .unsure }
        if !linked.isEmpty || remotes.isEmpty { return .work(repo.path) }

        if !repo.isBare {
            guard let changes = await read(["status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=none"]) else { return .unsure }
            if !changes.isEmpty { return .work(repo.path) }
        }
        guard let stash = await read(["for-each-ref", "--count=1", "refs/stash"]) else { return .unsure }
        if !stash.isEmpty { return .work(repo.path) }

        if repo.isBare {
            guard let fetches = await read(["config", "--local", "--get-regexp", #"^remote\..*\.fetch$"#], mayBeNothing: true) else { return .unsure }
            // A mirror keeps the remote's branches as its own, so none of them can be told apart as unpushed.
            if fetches.split(separator: "\n").contains(where: { $0.hasSuffix(" " + mirrorFetch) }) { return .none }
        }
        guard let branchesAhead = await countsCommits(["--branches", "--not", "--remotes"]) else { return .unsure }
        if branchesAhead { return .work(repo.path) }
        guard let branch = await read(["symbolic-ref", "--quiet", "HEAD"], mayBeNothing: true) else { return .unsure }
        if !branch.isEmpty { return .none }
        // Package tools check out a tag on no branch, so here a tag counts as well as a remote.
        guard let headAhead = await countsCommits(["HEAD", "--not", "--remotes", "--tags"]) else { return .unsure }
        return headAhead ? .work(repo.path) : .none
    }

    // The first entry is the repo itself, and for a submodule its path isn't the folder it's checked out in.
    private static func linkedWorktrees(_ listing: String) -> [String] {
        let linked = listing.components(separatedBy: blankLine).dropFirst().joined(separator: blankLine)
        return SyncEngine.parseWorktrees(linked).filter { !$0.prunable }.map(\.path)
    }
}
