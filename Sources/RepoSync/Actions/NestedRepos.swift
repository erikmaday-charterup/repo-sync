import Darwin
import Foundation

// `git worktree remove` deletes ignored files without a word, and one of those folders can hold a second worktree or a separate repo.
enum NestedRepos {
    enum Finding: Equatable { case none, worktree(String), work(String), unsure }

    private enum RepoState { case clean, work, unsure }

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

        var isRepo: Bool { folders.contains(NestedRepos.dotGit) || others.contains(NestedRepos.dotGit) }
        var isBareRepo: Bool { others.contains("HEAD") && folders.contains("objects") && folders.contains("refs") }
    }

    static let timeLimit: TimeInterval = 10
    private static let checksAtOnce = 8
    private static let separator = "/"
    private static let dotGit = ".git"
    private static let dotFolders: Set<String> = [".", ".."]
    private static let pointerPrefix = "gitdir: "
    // Only a linked worktree's git folder has this file; a submodule's is a whole git folder of its own.
    private static let linkedWorktreeMark = "commondir"
    // Naming the git folder keeps git from reading the folder around a broken repo instead; fsmonitor is off because a found repo's settings can name a program there.
    private static let safely = ["-c", "core.fsmonitor=false"]
    private static let repoHere = safely + ["--git-dir=" + dotGit, "--work-tree=."]
    private static let bareRepoHere = safely + ["--git-dir=."]

    // `ignored` holds paths inside `folder` as git lists them, so a folder's ends in a slash.
    static func check(
        folder: URL, ignored: [String], otherWorktrees: [String], timeLimit: TimeInterval = NestedRepos.timeLimit
    ) async -> Finding {
        let deadline = Date().addingTimeInterval(timeLimit)
        let present = otherWorktrees.filter { FileManager.default.fileExists(atPath: $0) }.map(resolved)
        if let listed = worktree(among: present, inside: resolved(folder.path)) { return .worktree(listed) }

        let found = await search(folder.path, ignored.filter { $0.hasSuffix(separator) }.map { String($0.dropLast()) }, until: deadline)
        if let worktree = found.worktree { return .worktree(worktree) }
        let states = await concurrentMap(found.repos, limit: checksAtOnce) { repo in
            await Self.state(of: repo, in: folder, until: deadline)
        }
        if let index = states.firstIndex(of: .work) { return .work(found.repos[index].path) }
        return found.isComplete && !states.contains(.unsure) ? .none : .unsure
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

    private static func search(_ root: String, _ starts: [String], until deadline: Date) async -> SearchResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.searchNow(root, starts, until: deadline))
            }
        }
    }

    private static func searchNow(_ root: String, _ starts: [String], until deadline: Date) -> SearchResult {
        var result = SearchResult()
        var waiting = starts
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
            if entries.isRepo {
                if entries.gitIsFile, isLinkedWorktree(full) {
                    result.worktree = path
                    return result
                }
                result.repos.append(FoundRepo(path: path, isBare: false))
            } else if entries.isBareRepo {
                result.repos.append(FoundRepo(path: path, isBare: true))
                continue
            }
            waiting += entries.folders.filter { $0 != dotGit }.map { path + separator + $0 }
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

    private static func isLinkedWorktree(_ path: String) -> Bool {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard let text = try? String(contentsOf: folder.appendingPathComponent(dotGit), encoding: .utf8), text.hasPrefix(pointerPrefix) else { return false }
        let target = text.dropFirst(pointerPrefix.count).trimmingCharacters(in: .newlines)
        let gitFolder = URL(fileURLWithPath: target, isDirectory: true, relativeTo: folder)
        return FileManager.default.fileExists(atPath: gitFolder.appendingPathComponent(linkedWorktreeMark).path)
    }

    // MARK: Reading a separate repo

    private static func state(of repo: FoundRepo, in folder: URL, until deadline: Date) async -> RepoState {
        let place = folder.appendingPathComponent(repo.path, isDirectory: true)
        func read(_ arguments: [String]) async -> String? {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            let result = await Git.run((repo.isBare ? bareRepoHere : repoHere) + arguments, in: place, timeout: left)
            return result.ok ? result.trimmed : nil
        }

        guard let remotes = await read(["remote"]) else { return .unsure }
        if remotes.isEmpty { return .work }
        // A bare repo with a remote is a build tool's copy of it, and keeps the remote's branches as its own, so none can be told apart as unpushed.
        if repo.isBare { return .clean }

        guard let changes = await read(["status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=none"]) else { return .unsure }
        if !changes.isEmpty { return .work }
        guard let stash = await read(["for-each-ref", "--count=1", "refs/stash"]) else { return .unsure }
        if !stash.isEmpty { return .work }
        guard let count = await read(["rev-list", "--count", "HEAD", "--branches", "--not", "--remotes", "--tags"]), let unpushed = Int(count) else {
            return .unsure
        }
        return unpushed == 0 ? .clean : .work
    }
}
