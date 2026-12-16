import Foundation

struct ChangedFile: Equatable, Hashable {
    let status: String
    let path: String
}

enum InProgressOperation: Equatable {
    case rebase, am, merge, cherryPick, revert, bisect
}

struct RepoCheckout: Equatable {
    let path: String
    let branch: String?
    let head: String
    let defaultBranch: String
    let operation: InProgressOperation?
    let defaultBranchWorktree: String?
    let headIsKept: Bool
    let untrackedCollisions: [String]
    let submoduleChanged: Bool
    let changedFiles: [ChangedFile]
    let inspectionError: String?
}

enum RepoInspector {
    static func inspect(_ repo: URL) async -> RepoCheckout {
        var failures: [String] = []
        func read(_ result: CommandResult) -> String? {
            guard result.ok else {
                failures.append(failureMessage(result))
                return nil
            }
            return result.stdout
        }

        let defaultBranch = await SyncEngine.defaultBranch(of: repo)
        let gitDir = read(await Git.run(["rev-parse", "--absolute-git-dir"], in: repo, timeout: 10))
        let inProgress = gitDir.flatMap { operation(gitDir: URL(fileURLWithPath: $0.trimmingCharacters(in: .whitespacesAndNewlines))) }

        let branchResult = await Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: repo, timeout: 10)
        let isDetached = branchResult.status == 1 && !branchResult.timedOut
        let branch = isDetached ? nil : read(branchResult)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let head = read(await Git.run(["rev-parse", "HEAD"], in: repo, timeout: 10))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = read(await Git.run(["for-each-ref", "--contains", "HEAD", "--count=1", "--format=%(refname)", "refs/heads", "refs/tags", "refs/remotes"], in: repo, timeout: 10))
        let others = await SyncEngine.worktrees(in: repo).dropFirst()
        let status = read(await Git.run(["status", "--porcelain=v2"], in: repo, timeout: 30))

        let collisions = await untrackedCollisions(in: repo, defaultBranch: defaultBranch)
        if let failure = collisions.failure { failures.append(failure) }
        let changes = await changedFilesResult(in: repo, includeUntracked: false)
        if let failure = changes.failure { failures.append(failure) }

        return RepoCheckout(
            path: repo.path,
            branch: branch,
            head: head ?? "",
            defaultBranch: defaultBranch,
            operation: inProgress,
            defaultBranchWorktree: others.first { $0.branch == defaultBranch }?.path,
            headIsKept: !(kept ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            untrackedCollisions: collisions.paths,
            submoduleChanged: status.map { hasChangedSubmodule(porcelainV2: $0) } ?? false,
            changedFiles: changes.files,
            inspectionError: failures.first
        )
    }

    static func changedFiles(in folder: URL, includeUntracked: Bool) async -> [ChangedFile] {
        await changedFilesResult(in: folder, includeUntracked: includeUntracked).files
    }

    static func changedFilesResult(in folder: URL, includeUntracked: Bool) async -> (files: [ChangedFile], failure: String?) {
        let untracked = includeUntracked ? "--untracked-files=all" : "--untracked-files=no"
        let result = await Git.run(["status", "--porcelain", "-z", untracked, "--ignore-submodules=dirty"], in: folder, timeout: 30)
        guard result.ok else { return ([], failureMessage(result)) }
        return (parseStatus(result.stdout), nil)
    }

    // MARK: Edits status doesn't show

    private struct FlaggedFile {
        let path: String
        let mode: String
        let blob: String
    }

    private static let edited = "M"
    private static let skipsWorktree: Character = "S"
    private static let linkMode = "120000"
    private static let submoduleMode = "160000"
    private static let filesPerCall = 500

    // Files flagged `--skip-worktree` or `--assume-unchanged` that differ from the index all the same. One that isn't on disk was left out by a sparse checkout.
    // `options` go before git's command, for a repo that has to be read with care.
    static func hiddenEdits(
        in folder: URL, options: [String] = [], until deadline: Date = .distantFuture
    ) async -> (files: [ChangedFile], failure: String?) {
        func git(_ arguments: [String], timeout: TimeInterval) async -> CommandResult {
            await Git.run(options + arguments, in: folder, timeout: max(0, min(timeout, deadline.timeIntervalSinceNow)))
        }
        func differing(_ files: [FlaggedFile], filters: [String]) async -> (files: [FlaggedFile], failure: String?) {
            var found: [FlaggedFile] = []
            for start in stride(from: 0, to: files.count, by: filesPerCall) {
                let batch = files[start..<min(start + filesPerCall, files.count)]
                let hashes = await git(["hash-object"] + filters + ["--"] + batch.map(\.path), timeout: 30)
                let onDisk = hashes.stdout.split(separator: "\n")
                guard hashes.ok, onDisk.count == batch.count else { return ([], failureMessage(hashes)) }
                found += zip(batch, onDisk).filter { $0.blob != $1 }.map(\.0)
            }
            return (found, nil)
        }

        let listing = await git(["ls-files", "-v", "-s", "-z"], timeout: 30)
        guard listing.ok else { return ([], failureMessage(listing)) }
        var files: [FlaggedFile] = [], edits: [String] = []
        for flagged in listing.stdout.split(separator: "\0").compactMap({ Self.flaggedFile($0) }) {
            let full = folder.appendingPathComponent(flagged.path).path
            var info = stat()
            guard lstat(full, &info) == 0 else {
                if errno == ENOENT || errno == ENOTDIR { continue }
                return ([], String(cString: strerror(errno)))
            }
            switch info.st_mode & S_IFMT {
            case S_IFREG where flagged.mode != linkMode:
                files.append(flagged)
            case S_IFLNK where flagged.mode == linkMode:
                let saved = await git(["cat-file", "blob", flagged.blob], timeout: 10)
                guard saved.ok else { return ([], failureMessage(saved)) }
                guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: full) else { return ([], "Couldn't read \(flagged.path)") }
                if target != saved.stdout { edits.append(flagged.path) }
            default:
                edits.append(flagged.path)
            }
        }
        // Byte for byte first, since a path's filters can be programs the repo's settings name, then as those filters would store it.
        for filters in [["--no-filters"], []] {
            let result = await differing(files, filters: filters)
            if let failure = result.failure { return ([], failure) }
            files = result.files
        }
        return ((edits + files.map(\.path)).map { ChangedFile(status: edited, path: $0) }, nil)
    }

    // "S 100644 <blob> 0<tab>path". A lowercase letter is `--assume-unchanged`. Submodules are told about on their own.
    private static func flaggedFile(_ entry: Substring) -> FlaggedFile? {
        guard let tag = entry.first, tag == skipsWorktree || tag.isLowercase, let tab = entry.firstIndex(of: "\t") else { return nil }
        let fields = entry[..<tab].split(separator: " ").map(String.init)
        guard fields.count == 4, fields[1] != submoduleMode else { return nil }
        return FlaggedFile(path: String(entry[entry.index(after: tab)...]), mode: fields[1], blob: fields[2])
    }

    // A file that is staged and also edited behind a flag is already listed once.
    static func merged(_ shown: [ChangedFile], _ hidden: [ChangedFile]) -> [ChangedFile] {
        let paths = Set(shown.map(\.path))
        let new = hidden.filter { !paths.contains($0.path) }
        return new.isEmpty ? shown : (shown + new).sorted { $0.path < $1.path }
    }

    static func failureMessage(_ result: CommandResult) -> String {
        let message = SyncEngine.firstLine(result.stderr)
        return result.timedOut || message.isEmpty ? "Timed out" : message
    }

    static func operation(gitDir: URL) -> InProgressOperation? {
        let fm = FileManager.default
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: gitDir.appendingPathComponent(name).path) }
        if exists("rebase-merge") || exists("rebase-apply/rebasing") { return .rebase }
        if exists("rebase-apply/applying") { return .am }
        if exists("MERGE_HEAD") { return .merge }
        if exists("CHERRY_PICK_HEAD") || exists("sequencer") { return .cherryPick }
        if exists("REVERT_HEAD") { return .revert }
        if exists("BISECT_LOG") { return .bisect }
        return nil
    }

    static func parseStatus(_ porcelainZ: String) -> [ChangedFile] {
        let entries = porcelainZ.components(separatedBy: "\0")
        var files: [ChangedFile] = []
        var index = 0
        while index < entries.count {
            let entry = entries[index]
            index += 1
            guard entry.count > 3 else { continue }
            let x = entry[entry.startIndex]
            let y = entry[entry.index(after: entry.startIndex)]
            let path = String(entry.dropFirst(3))
            if x == "R" || x == "C" { index += 1 }
            let status = x == "?" ? "?" : String([x, y].first { $0 != " " } ?? " ")
            files.append(ChangedFile(status: status, path: path))
        }
        return files.sorted { $0.path < $1.path }
    }

    // A changed submodule is an ordinary entry whose submodule field starts with S and is not "S...".
    static func hasChangedSubmodule(porcelainV2: String) -> Bool {
        porcelainV2.split(whereSeparator: \.isNewline).contains { line in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count > 3, fields[0] == "1" || fields[0] == "2" else { return false }
            return fields[2].hasPrefix("S") && fields[2] != "S..."
        }
    }

    // Only a path the default branch tracks and the index doesn't can be overwritten by the switch, so nothing else is listed.
    private static func untrackedCollisions(in repo: URL, defaultBranch: String) async -> (paths: [String], failure: String?) {
        var missingFromIndex = Set<String>()
        var lastFailure: String?
        var anyRead = false
        for ref in ["origin/\(defaultBranch)", defaultBranch] {
            let diff = await Git.run(["diff", "--cached", "--name-only", "--no-renames", "--diff-filter=D", "-z", ref, "--"], in: repo, timeout: 30)
            if diff.ok {
                anyRead = true
                missingFromIndex.formUnion(diff.stdout.components(separatedBy: "\0").filter { !$0.isEmpty })
            } else {
                lastFailure = failureMessage(diff)
            }
        }
        let onDisk = missingFromIndex.filter { isFileOrLink(repo.appendingPathComponent($0)) }
        return (onDisk.sorted(), anyRead ? nil : lastFailure)
    }

    private static func isFileOrLink(_ url: URL) -> Bool {
        guard let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType else { return false }
        return type != .typeDirectory
    }
}
