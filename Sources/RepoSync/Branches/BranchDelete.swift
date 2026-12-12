import Foundation

enum BranchDelete {
    enum Outcome: Equatable { case deleted, changed, inUse, failed(String) }

    private enum FileRead { case missing, text(String), unreadable }

    private static let headsPrefix = "refs/heads/"
    private static let configSectionPrefix = "branch."
    private static let linkedWorktreesFolder = "worktrees"
    // git keeps these in each worktree's own git folder while a rebase or bisect runs, and lists that worktree as detached.
    private static let rebaseHeadNames = ["rebase-merge/head-name", "rebase-apply/head-name"]
    // `git rebase --update-refs` lists, among commit ids, the full ref of each branch it will move when it finishes.
    private static let rebaseUpdateRefs = "rebase-merge/update-refs"
    private static let bisectStart = "BISECT_START"
    private static let commitIdLengths: Set<Int> = [40, 64]
    private static let commitIdCharacters = Set("0123456789abcdef")

    // Deletes only if the branch still points at `branch.tip` and no worktree has it checked out.
    static func delete(_ branch: LeftoverBranch, repo: URL) async -> Outcome {
        guard isCommitId(branch.tip) else { return .changed }
        guard let listed = await SyncEngine.listedWorktrees(in: repo) else { return .failed(ActionSummary.worktreesNotListed) }
        if ([listed.own] + listed.others).contains(where: { $0.branch == branch.name }) { return .inUse }
        guard let busy = await branchesRebasingOrBisecting(in: repo) else { return .failed(ActionSummary.worktreeStateUnreadable) }
        if busy.contains(branch.name) { return .inUse }

        let ref = headsPrefix + branch.name
        let deleted = await Git.run(["update-ref", "--no-deref", "-d", ref, branch.tip], in: repo, timeout: 10)
        guard deleted.ok else {
            let current = await Git.run(["rev-parse", "--verify", "--quiet", ref], in: repo, timeout: 10)
            let stillThere = current.ok && current.trimmed == branch.tip
            let unreadable = !current.ok && !current.stderr.isEmpty
            return stillThere || unreadable ? .failed(ActionSummary.gitRefusedDelete) : .changed
        }
        // As `git branch -d` does; a section left behind does no harm.
        _ = await Git.run(["config", "--remove-section", configSectionPrefix + branch.name], in: repo, timeout: 10)
        return .deleted
    }

    private static func isCommitId(_ text: String) -> Bool {
        commitIdLengths.contains(text.count) && text.allSatisfy(commitIdCharacters.contains)
    }

    // Nil when a worktree's state couldn't be read, since that worktree could be rebasing or bisecting the branch.
    private static func branchesRebasingOrBisecting(in repo: URL) async -> Set<String>? {
        let dirs = await Git.run(["rev-parse", "--absolute-git-dir", "--git-common-dir"], in: repo, timeout: 10)
        let lines = dirs.stdout.split(separator: "\n").map(String.init)
        guard dirs.ok, lines.count == 2 else { return nil }
        let own = URL(fileURLWithPath: lines[0])
        let common = (lines[1].hasPrefix("/") ? URL(fileURLWithPath: lines[1]) : repo.appendingPathComponent(lines[1])).standardizedFileURL
        let linkedFolder = common.appendingPathComponent(linkedWorktreesFolder)
        var folders = [own, common]
        if FileManager.default.fileExists(atPath: linkedFolder.path) {
            guard let linked = try? FileManager.default.contentsOfDirectory(at: linkedFolder, includingPropertiesForKeys: nil) else { return nil }
            folders += linked
        }

        var names = Set<String>()
        for folder in folders {
            for file in rebaseHeadNames + [bisectStart] {
                switch read(folder.appendingPathComponent(file)) {
                case .missing: continue
                case .unreadable: return nil
                case .text(let text):
                    // A rebase records the full ref, a bisect the short name.
                    names.insert(text.hasPrefix(headsPrefix) ? String(text.dropFirst(headsPrefix.count)) : text)
                }
            }
            switch read(folder.appendingPathComponent(rebaseUpdateRefs)) {
            case .missing: continue
            case .unreadable: return nil
            case .text(let text):
                let refs = text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(headsPrefix) }
                names.formUnion(refs.map { String($0.dropFirst(headsPrefix.count)) })
            }
        }
        return names
    }

    private static func read(_ file: URL) -> FileRead {
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return .unreadable }
        return .text(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
