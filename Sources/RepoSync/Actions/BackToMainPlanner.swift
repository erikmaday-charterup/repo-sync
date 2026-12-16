import Foundation

enum BackToMainStatus: Equatable {
    case onDefault
    case ready
    case needsChoice(files: [ChangedFile])
    case blocked(reason: String)
}

struct BackToMainItem: Equatable, Identifiable {
    static let detachedLabel = "detached"

    let name: String
    let path: String
    let branch: String?
    let defaultBranch: String
    let status: BackToMainStatus
    var unpushedCommits: Int = 0

    var id: String { path }
    var branchLabel: String { branch ?? Self.detachedLabel }
}

struct BackToMainPlan: Equatable {
    let ready: [BackToMainItem]
    let needsChoice: [BackToMainItem]
    let blocked: [BackToMainItem]

    var eligibleCount: Int { ready.count + needsChoice.count }

    func moveCount(stashing: Set<String>) -> Int {
        ready.count + needsChoice.filter { stashing.contains($0.path) }.count
    }

    func replacing(_ item: BackToMainItem) -> BackToMainPlan {
        let items = ((ready + needsChoice + blocked).filter { $0.path != item.path } + [item])
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return BackToMainPlan(
            ready: items.filter { $0.status == .ready },
            needsChoice: items.filter { if case .needsChoice = $0.status { return true } else { return false } },
            blocked: items.filter { if case .blocked = $0.status { return true } else { return false } }
        )
    }
}

struct BackToMainRunList {
    let moves: [(item: BackToMainItem, stash: Bool)]
    let skipped: [String]
    let blocked: [BackToMainItem]
}

enum BackToMainPlanner {
    static let worktreesNextStep = "See Worktrees in the \(ReposWindow.title) window."

    static func status(
        of checkout: RepoCheckout,
        folderExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> BackToMainStatus {
        let defaultBranch = checkout.defaultBranch
        if checkout.branch == defaultBranch { return .onDefault }
        if let error = checkout.inspectionError { return .blocked(reason: "Couldn't read this repo: \(error)") }
        if let operation = checkout.operation { return .blocked(reason: reason(for: operation)) }
        if let worktree = checkout.defaultBranchWorktree {
            let reason = "\(defaultBranch) is open in a worktree"
            return .blocked(reason: folderExists(worktree) ? reason : "\(reason). \(worktreesNextStep)")
        }
        if checkout.branch == nil && !checkout.headIsKept { return .blocked(reason: "Detached on commits no branch keeps") }
        if !checkout.untrackedCollisions.isEmpty { return .blocked(reason: "Untracked files would be overwritten by \(defaultBranch)") }
        if checkout.submoduleChanged { return .blocked(reason: "A submodule has changes") }
        if !checkout.changedFiles.isEmpty { return .needsChoice(files: checkout.changedFiles) }
        return .ready
    }

    // Only a main checkout off its default branch can be in the plan, so repos on it are never inspected.
    static func inspectionPaths(_ live: [RepoLive]) -> Set<String> {
        Set(live.filter { $0.branch != $0.defaultBranch }.map(\.path))
    }

    // `unpushed` is keyed by checkout path.
    static func plan(
        _ checkouts: [(name: String, checkout: RepoCheckout)], excludedPaths: Set<String>, unpushed: [String: Int] = [:]
    ) -> BackToMainPlan {
        var ready: [BackToMainItem] = []
        var needsChoice: [BackToMainItem] = []
        var blocked: [BackToMainItem] = []

        let excludedKeys = Set(excludedPaths.map(RepoPaths.key))
        let sorted = checkouts.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for entry in sorted where !excludedKeys.contains(RepoPaths.key(entry.checkout.path)) {
            let status = status(of: entry.checkout)
            let item = BackToMainItem(
                name: entry.name,
                path: entry.checkout.path,
                branch: entry.checkout.branch,
                defaultBranch: entry.checkout.defaultBranch,
                status: status,
                unpushedCommits: unpushed[entry.checkout.path] ?? 0
            )
            switch status {
            case .onDefault: break
            case .ready: ready.append(item)
            case .needsChoice: needsChoice.append(item)
            case .blocked: blocked.append(item)
            }
        }
        return BackToMainPlan(ready: ready, needsChoice: needsChoice, blocked: blocked)
    }

    // Acts only on repos the pane showed, and a repo left on Skip stays skipped even if it has become clean.
    static func runList(shown: BackToMainPlan, fresh: BackToMainPlan, stashing: Set<String>) -> BackToMainRunList {
        let leftOnSkip = Set(shown.needsChoice.map(\.path)).subtracting(stashing)
        let intended = Set(shown.ready.map(\.path)).union(shown.needsChoice.map(\.path).filter(stashing.contains))
        var moves: [(item: BackToMainItem, stash: Bool)] = []
        var skipped: [String] = []
        var blocked: [BackToMainItem] = []
        let items = (fresh.ready + fresh.needsChoice + fresh.blocked)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for item in items {
            if leftOnSkip.contains(item.path) {
                skipped.append(item.name)
                continue
            }
            guard intended.contains(item.path) else { continue }
            switch item.status {
            case .ready: moves.append((item, false))
            case .needsChoice: if stashing.contains(item.path) { moves.append((item, true)) } else { skipped.append(item.name) }
            case .blocked: blocked.append(item)
            case .onDefault: break
            }
        }
        return BackToMainRunList(moves: moves, skipped: skipped, blocked: blocked)
    }

    private static func reason(for operation: InProgressOperation) -> String {
        switch operation {
        case .rebase: return "Rebase in progress"
        case .am: return "git am in progress"
        case .merge: return "Merge in progress"
        case .cherryPick: return "Cherry-pick in progress"
        case .revert: return "Revert in progress"
        case .bisect: return "Bisect in progress"
        }
    }
}
