import Foundation

// git lists a worktree in the middle of a rebase or bisect as detached, so only its own git folder says which branch it's on.
struct RebaseState {
    let branches: Set<String>
    let folders: Set<String>

    private enum FileRead { case missing, text(String), unreadable }

    private static let linkedWorktreesFolder = "worktrees"
    private static let linkedWorktreePointer = "gitdir"
    private static let rebaseHeadNames = ["rebase-merge/head-name", "rebase-apply/head-name"]
    // `git rebase --update-refs` lists, among commit ids, the full ref of each branch it will move when it finishes.
    private static let rebaseUpdateRefs = "rebase-merge/update-refs"
    private static let bisectStart = "BISECT_START"

    func isBusy(_ folder: String) -> Bool {
        folders.contains(Self.resolved(URL(fileURLWithPath: folder)))
    }

    // Nil when a worktree's state couldn't be read, since that worktree could be rebasing or bisecting any branch.
    static func read(in repo: URL) async -> RebaseState? {
        let dirs = await Git.run(["rev-parse", "--absolute-git-dir", "--git-common-dir"], in: repo, timeout: 10)
        let lines = dirs.stdout.split(separator: "\n").map(String.init)
        guard dirs.ok, lines.count == 2 else { return nil }
        let own = URL(fileURLWithPath: lines[0])
        let common = (lines[1].hasPrefix("/") ? URL(fileURLWithPath: lines[1]) : repo.appendingPathComponent(lines[1])).standardizedFileURL
        let linkedFolder = common.appendingPathComponent(linkedWorktreesFolder)
        var gitFolders = [own, common]
        if FileManager.default.fileExists(atPath: linkedFolder.path) {
            guard let linked = try? FileManager.default.contentsOfDirectory(at: linkedFolder, includingPropertiesForKeys: nil) else { return nil }
            gitFolders += linked
        }

        var branches = Set<String>()
        var folders = Set<String>()
        for gitFolder in gitFolders {
            guard let names = branchesInUse(by: gitFolder) else { return nil }
            guard !names.isEmpty else { continue }
            guard let folder = workingFolder(of: gitFolder) else { return nil }
            branches.formUnion(names)
            folders.insert(resolved(folder))
        }
        return RebaseState(branches: branches, folders: folders)
    }

    private static func branchesInUse(by gitFolder: URL) -> Set<String>? {
        var names = Set<String>()
        for file in rebaseHeadNames + [bisectStart] {
            switch read(gitFolder.appendingPathComponent(file)) {
            case .missing: continue
            case .unreadable: return nil
            case .text(let text): names.insert(branchName(text))
            }
        }
        switch read(gitFolder.appendingPathComponent(rebaseUpdateRefs)) {
        case .missing: return names
        case .unreadable: return nil
        case .text(let text):
            let refs = text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(LocalBranches.localRefsPrefix) }
            return names.union(refs.map { Self.branchName(String($0)) })
        }
    }

    // A rebase records the full ref, a bisect the short name.
    private static func branchName(_ text: String) -> String {
        text.hasPrefix(LocalBranches.localRefsPrefix) ? String(text.dropFirst(LocalBranches.localRefsPrefix.count)) : text
    }

    // A linked worktree's git folder records where its `.git` file is; the main folder holds its own.
    private static func workingFolder(of gitFolder: URL) -> URL? {
        switch read(gitFolder.appendingPathComponent(linkedWorktreePointer)) {
        case .missing: return gitFolder.deletingLastPathComponent()
        case .unreadable: return nil
        case .text(let path): return URL(fileURLWithPath: path, relativeTo: gitFolder).standardizedFileURL.deletingLastPathComponent()
        }
    }

    private static func resolved(_ folder: URL) -> String {
        folder.resolvingSymlinksInPath().path
    }

    private static func read(_ file: URL) -> FileRead {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return .unreadable }
        return .text(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
