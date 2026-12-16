import Darwin
import Foundation

// `git worktree remove` deletes ignored files without a word and misses a repo in a folder it tracks, so either can take a second worktree or a separate repo along.
enum NestedRepos {
    // Paths are inside the folder; a submodule goes by its name, since it has no folder.
    enum Finding: Equatable { case none, worktree(String), work(String), unusedSubmodule(String), uncheckedSubmodule(String), unsure

        // Something would be lost, rather than nothing found or nothing known.
        var isWork: Bool {
            switch self {
            case .worktree, .work, .unusedSubmodule: return true
            case .none, .uncheckedSubmodule, .unsure: return false
            }
        }
    }

    private enum RepoKind { case checkout, bare, unusedSubmodule }

    private struct FoundRepo {
        let path: String
        let place: URL
        let kind: RepoKind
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
        var hasGitStorage: Bool { bareRepoFolders.isSubset(of: folders) }
        var isBareRepo: Bool { others.contains("HEAD") && hasGitStorage }
        // A folder that is only part of a submodule's name holds no files, so one with files is a git folder, whatever it's missing.
        var isSubmoduleGitFolder: Bool { hasGitStorage || others.contains { $0 != finderFile } }
    }

    static let timeLimit: TimeInterval = 10
    private static let checksAtOnce = 8
    private static let separator = "/"
    private static let dotGit = ".git"
    private static let finderFile = ".DS_Store"
    private static let bareRepoFolders: Set<String> = ["objects", "refs"]
    private static let submoduleFolder = "modules"
    private static let submoduleMode = "160000 "
    private static let submodulePathKey = (prefix: "submodule.", suffix: ".path")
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
    // A submodule's settings name the folder it's checked out in, and git stops when that's gone unless it's given another.
    private static let submoduleHere = bareRepoHere + ["--work-tree=."]
    // A git folder holds a file named HEAD, so without this git can't tell which one is meant.
    private static let revisionsEnd = "--"
    // What git exits with when there is nothing to show for a setting, or HEAD is on no branch.
    private static let nothingToShow: Int32 = 1

    static func check(folder: URL, otherWorktrees: [String], timeLimit: TimeInterval = NestedRepos.timeLimit) async -> Finding {
        let deadline = Date().addingTimeInterval(timeLimit)
        let root = resolved(folder.path)
        let present = otherWorktrees.filter { FileManager.default.fileExists(atPath: $0) }.map(resolved)
        if let listed = worktree(among: present, inside: root) { return .worktree(listed) }

        let submodules = await registeredSubmodules(in: URL(fileURLWithPath: root), timeout: deadline.timeIntervalSinceNow) ?? []
        let superproject = superproject(at: root, submodules: submodules)
        let found = await search(root, gitFolder: superproject.gitFolder, submodules: submodules, until: deadline)
        if let worktree = found.worktree { return .worktree(worktree) }
        let unused = await unusedSubmodules(in: superproject, until: deadline)
        let findings = await concurrentMap(found.repos + unused.repos, limit: checksAtOnce) { repo in
            await Self.finding(for: repo, in: root, until: deadline)
        }
        if let work = findings.first(where: \.isWork) { return work }
        if let unchecked = findings.first(where: { if case .uncheckedSubmodule = $0 { return true } else { return false } }) { return unchecked }
        return found.isComplete && unused.isComplete && !findings.contains(.unsure) ? .none : .unsure
    }

    // The name of a submodule whose git folder stayed behind, whatever is in it. git won't remove a worktree with one unless it's forced.
    // `registered` is what the index lists, when the caller has read it.
    static func firstUnusedSubmodule(in folder: URL, registered: [String]? = nil, timeLimit: TimeInterval = NestedRepos.timeLimit) async -> String? {
        let deadline = Date().addingTimeInterval(timeLimit)
        let root = resolved(folder.path)
        let submodules: [String]
        if let registered {
            submodules = registered
        } else {
            submodules = await registeredSubmodules(in: URL(fileURLWithPath: root), timeout: deadline.timeIntervalSinceNow) ?? []
        }
        return await unusedSubmodules(in: superproject(at: root, submodules: submodules), until: deadline).repos.first?.path
    }

    private static func superproject(at root: String, submodules: [String]) -> Superproject {
        Superproject(
            gitFolder: pointedGitFolder(root) ?? root + separator + dotGit, checkout: root, place: URL(fileURLWithPath: root), here: repoHere,
            submodules: submodules, name: ""
        )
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

    private static func search(_ root: String, gitFolder: String, submodules: [String], until deadline: Date) async -> SearchResult {
        await offMain { Self.searchNow(root, gitFolder: gitFolder, submodules: submodules, until: deadline) }
    }

    private static func offMain<Value>(_ work: @escaping () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    private static func searchNow(_ root: String, gitFolder: String, submodules: [String], until deadline: Date) -> SearchResult {
        var result = SearchResult()
        guard let top = entries(of: root) else {
            result.isComplete = false
            return result
        }
        let ownSubmodules = resolved(gitFolder + separator + submoduleFolder) + separator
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
                if !isOwnSubmodule { result.repos.append(FoundRepo(path: path, place: URL(fileURLWithPath: full), kind: .checkout)) }
            } else if entries.isBareRepo {
                result.repos.append(FoundRepo(path: path, place: URL(fileURLWithPath: full), kind: .bare))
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

    // MARK: Submodules

    // A repo that registers submodules: the folder itself, or one of its submodules.
    private struct Superproject {
        let gitFolder: String
        let checkout: String
        // Where git runs to read it, and how it's told which repo that is.
        let place: URL
        let here: [String]
        let submodules: [String]
        let name: String
    }

    // The paths the index lists as submodules, or nil when it can't be read. One left behind by a switch to a branch without it isn't among them.
    static func registeredSubmodules(in folder: URL, timeout: TimeInterval) async -> [String]? {
        await registeredSubmodules(at: folder, repoHere, timeout: timeout)
    }

    private static func registeredSubmodules(at place: URL, _ arguments: [String], timeout: TimeInterval) async -> [String]? {
        guard timeout > 0 else { return nil }
        let result = await Git.run(arguments + ["ls-files", "--stage", "-z"], in: place, timeout: timeout)
        guard result.ok else { return nil }
        return result.stdout.split(separator: "\0").filter { $0.hasPrefix(submoduleMode) }.compactMap { entry in
            entry.firstIndex(of: "\t").map { String(entry[entry.index(after: $0)...]) }
        }
    }

    // A submodule's git folder stays behind when its own folder goes, and nothing inside the worktree shows it.
    private static func unusedSubmodules(in parent: Superproject, until deadline: Date) async -> SearchResult {
        let modules = resolved(parent.gitFolder + separator + submoduleFolder)
        guard FileManager.default.fileExists(atPath: modules) else { return SearchResult() }
        let found = await offMain { Self.gitFolders(in: modules, until: deadline) }
        var result = SearchResult(isComplete: found.isComplete)
        let registered = await registeredGitFolders(of: parent, modules: modules, until: deadline)
        for folder in found.paths {
            let full = modules + separator + folder
            let place = URL(fileURLWithPath: full)
            let name = parent.name + folder
            let checkout = registered[full]
            if checkout == nil { result.repos.append(FoundRepo(path: name, place: place, kind: .unusedSubmodule)) }
            // Whatever is inside an unused one is unused too.
            let inside = checkout == nil
                ? [] : await registeredSubmodules(at: place, submoduleHere, timeout: deadline.timeIntervalSinceNow) ?? []
            let nested = await unusedSubmodules(
                in: Superproject(
                    gitFolder: full, checkout: checkout ?? full, place: place, here: submoduleHere, submodules: inside, name: name + separator
                ),
                until: deadline
            )
            result.repos += nested.repos
            result.isComplete = result.isComplete && nested.isComplete
        }
        return result
    }

    // Each registered submodule's git folder and where it's checked out. One that isn't checked out has no `.git` file, so its name leads to it.
    private static func registeredGitFolders(of parent: Superproject, modules: String, until deadline: Date) async -> [String: String] {
        guard !parent.submodules.isEmpty else { return [:] }
        let names = await submodulePaths(of: parent, until: deadline)
        let byName = names.filter { parent.submodules.contains($0.path) }.map { (modules + separator + $0.name, parent.checkout + separator + $0.path) }
        let byPointer = parent.submodules.map { parent.checkout + separator + $0 }.compactMap { path in Self.pointedGitFolder(path).map { ($0, path) } }
        return Dictionary(byName + byPointer, uniquingKeysWith: { _, last in last })
    }

    // Read from the index, since a submodule's own folder may be gone.
    private static func submodulePaths(of parent: Superproject, until deadline: Date) async -> [(name: String, path: String)] {
        let left = deadline.timeIntervalSinceNow
        guard left > 0 else { return [] }
        let list = await Git.run(
            parent.here + ["config", "--blob", ":.gitmodules", "-z", "--get-regexp", #"^submodule\..*\.path$"#], in: parent.place, timeout: left
        )
        guard list.ok else { return [] }
        return list.stdout.split(separator: "\0").compactMap { entry in
            let parts = entry.split(separator: "\n", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            return (String(parts[0].dropFirst(submodulePathKey.prefix.count).dropLast(submodulePathKey.suffix.count)), parts[1])
        }
    }

    // The outermost git folders under a `modules` folder. A submodule's name can have slashes, so one can be several folders down.
    private static func gitFolders(in modules: String, until deadline: Date) -> (paths: [String], isComplete: Bool) {
        guard let top = entries(of: modules) else { return ([], false) }
        var paths: [String] = []
        var isComplete = true
        var waiting = top.folders
        while let path = waiting.popLast() {
            guard Date() < deadline else { return (paths, false) }
            guard let entries = entries(of: modules + separator + path) else {
                isComplete = false
                continue
            }
            if entries.isSubmoduleGitFolder { paths.append(path) } else { waiting += entries.folders.map { path + separator + $0 } }
        }
        return (paths.sorted(), isComplete)
    }

    // MARK: Reading a separate repo

    private static func finding(for repo: FoundRepo, in root: String, until deadline: Date) async -> Finding {
        let here: [String]
        let work: Finding, unsure: Finding
        switch repo.kind {
        case .checkout: (here, work, unsure) = (repoHere, .work(repo.path), .unsure)
        case .bare: (here, work, unsure) = (bareRepoHere, .work(repo.path), .unsure)
        case .unusedSubmodule: (here, work, unsure) = (submoduleHere, .unusedSubmodule(repo.path), .uncheckedSubmodule(repo.path))
        }
        func read(_ arguments: [String], mayBeNothing: Bool = false) async -> String? {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            let result = await Git.run(here + arguments, in: repo.place, timeout: left)
            let isEmptyAnswer = mayBeNothing && result.status == nothingToShow && result.stderr.isEmpty && !result.timedOut
            return result.ok || isEmptyAnswer ? result.trimmed : nil
        }
        func countsCommits(_ arguments: [String]) async -> Bool? {
            await read(["rev-list", "--count"] + arguments + [revisionsEnd]).flatMap { Int($0) }.map { $0 > 0 }
        }

        guard let listing = await read(["worktree", "list", "--porcelain"]) else { return unsure }
        let linked = linkedWorktrees(listing)
        if let inside = worktree(among: linked.map(resolved), inside: root) { return .worktree(inside) }
        guard let remotes = await read(["remote"]) else { return unsure }
        if !linked.isEmpty || remotes.isEmpty { return work }

        if repo.kind == .checkout {
            guard let changes = await read(["status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=none"]) else { return unsure }
            if !changes.isEmpty { return work }
            let hidden = await RepoInspector.hiddenEdits(in: repo.place, options: here, until: deadline)
            if hidden.failure != nil { return unsure }
            if !hidden.files.isEmpty { return work }
        }
        guard let stash = await read(["for-each-ref", "--count=1", "refs/stash"]) else { return unsure }
        if !stash.isEmpty { return work }

        if repo.kind == .bare {
            guard let fetches = await read(["config", "--local", "--get-regexp", #"^remote\..*\.fetch$"#], mayBeNothing: true) else { return unsure }
            // A mirror keeps the remote's branches as its own, so none of them can be told apart as unpushed.
            if fetches.split(separator: "\n").contains(where: { $0.hasSuffix(" " + mirrorFetch) }) { return .none }
        }
        guard let branchesAhead = await countsCommits(["--branches", "--not", "--remotes"]) else { return unsure }
        if branchesAhead { return work }
        guard let branch = await read(["symbolic-ref", "--quiet", "HEAD"], mayBeNothing: true) else { return unsure }
        if !branch.isEmpty { return .none }
        // Package tools check out a tag on no branch, so here a tag counts as well as a remote.
        guard let headAhead = await countsCommits(["HEAD", "--not", "--remotes", "--tags"]) else { return unsure }
        return headAhead ? work : .none
    }

    // The first entry is the repo itself, and for a submodule its path isn't the folder it's checked out in.
    private static func linkedWorktrees(_ listing: String) -> [String] {
        let linked = listing.components(separatedBy: blankLine).dropFirst().joined(separator: blankLine)
        return SyncEngine.parseWorktrees(linked).filter { !$0.prunable }.map(\.path)
    }
}
