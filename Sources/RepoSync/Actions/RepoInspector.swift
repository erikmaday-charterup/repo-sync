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
}

enum RepoInspector {
    static func inspect(_ repo: URL) async -> RepoCheckout {
        let defaultBranch = await SyncEngine.defaultBranch(of: repo)
        let branchResult = await Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: repo, timeout: 10)
        let branch = branchResult.ok && !branchResult.trimmed.isEmpty ? branchResult.trimmed : nil
        let head = await Git.run(["rev-parse", "HEAD"], in: repo, timeout: 10)
        let kept = await Git.run(["for-each-ref", "--contains", "HEAD", "--count=1", "--format=%(refname)", "refs/heads", "refs/tags", "refs/remotes"], in: repo, timeout: 10)
        let gitDir = await Git.run(["rev-parse", "--absolute-git-dir"], in: repo, timeout: 10)
        let operation = gitDir.ok ? operation(gitDir: URL(fileURLWithPath: gitDir.trimmed)) : nil
        let others = await SyncEngine.worktrees(in: repo).dropFirst()
        let status = await Git.run(["status", "--porcelain=v2"], in: repo, timeout: 30)

        return RepoCheckout(
            path: repo.path,
            branch: branch,
            head: head.ok ? head.trimmed : "",
            defaultBranch: defaultBranch,
            operation: operation,
            defaultBranchWorktree: others.first { $0.branch == defaultBranch }?.path,
            headIsKept: kept.ok && !kept.trimmed.isEmpty,
            untrackedCollisions: await untrackedCollisions(in: repo, defaultBranch: defaultBranch),
            submoduleChanged: status.ok && hasChangedSubmodule(porcelainV2: status.stdout),
            changedFiles: await changedFiles(in: repo, includeUntracked: false)
        )
    }

    static func changedFiles(in folder: URL, includeUntracked: Bool) async -> [ChangedFile] {
        let untracked = includeUntracked ? "--untracked-files=all" : "--untracked-files=no"
        let result = await Git.run(["status", "--porcelain", "-z", untracked, "--ignore-submodules=dirty"], in: folder, timeout: 30)
        guard result.ok else { return [] }
        return parseStatus(result.stdout)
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

    private static func untrackedCollisions(in repo: URL, defaultBranch: String) async -> [String] {
        let others = await Git.run(["ls-files", "--others", "--exclude-standard", "-z"], in: repo, timeout: 30)
        let untracked = others.ok ? Set(others.stdout.components(separatedBy: "\0").filter { !$0.isEmpty }) : []
        guard !untracked.isEmpty else { return [] }
        var inDefault = Set<String>()
        for ref in ["origin/\(defaultBranch)", defaultBranch] {
            let tree = await Git.run(["ls-tree", "-r", "--name-only", "-z", ref], in: repo, timeout: 30)
            if tree.ok { inDefault.formUnion(tree.stdout.components(separatedBy: "\0").filter { !$0.isEmpty }) }
        }
        return untracked.intersection(inDefault).sorted()
    }
}
