import Foundation

enum RepoScope: String, CaseIterable, Identifiable {
    case all, notPulled, offMain, worktrees, localWork, cleanUp, archived, pullRequests, history, settings
    var id: String { rawValue }
}

struct RepoTableRow: Identifiable {
    let name: String
    let path: String
    // The end of the folder's path that tells it from the others, matched by the filter; nil with one folder.
    let folderLabel: String?
    let branch: String
    let status: String
    let statusRank: Int
    let mark: RowMark?
    // Something arrived or changed, so the status reads in full ink.
    let isNews: Bool
    let lastPulled: Date?
    let lastCommit: Date?
    let isOffDefault: Bool
    let defaultBranch: String
    let isExcluded: Bool
    let change: GitHubChange?

    var id: String { path }
    var lastCommitSort: Date { lastCommit ?? .distantPast }
}

// Rows, selection and exclusion go by path, since two folders can hold repos with one name.
enum RepoTable {
    // The repo at `syncing` keeps its rank, so it stays on the page it was synced from.
    static func rows(
        live: [RepoLive], statuses: [RepoStatus], exclusions: Set<String>, changes: [String: GitHubChange] = [:], syncing: String? = nil
    ) -> [RepoTableRow] {
        let syncingKey = syncing.map(RepoPaths.key)
        let byPath = RepoStatuses.byPath(statuses)
        let excludedKeys = Set(exclusions.map(RepoPaths.key))
        var seen = Set<String>()
        let folders = live.map { RepoPaths.folder(of: $0.path) }.filter { seen.insert(RepoPaths.key($0)).inserted }
        let labels = folders.count > 1 ? FolderHints.shortestDistinctHints(folders) : [:]
        return live.map { repo in
            let status = byPath[RepoPaths.key(repo.path)]
            let excluded = excludedKeys.contains(RepoPaths.key(repo.path))
            let (described, rank) = excluded ? ("Excluded", 0) : describe(status?.outcome)
            let change = changes[RepoPaths.key(repo.path)]
            let text = change.flatMap { !excluded && rank == 0 ? $0.status : nil } ?? described
            let isSyncing = RepoPaths.key(repo.path) == syncingKey
            return RepoTableRow(
                name: repo.name,
                path: repo.path,
                folderLabel: labels[RepoPaths.key(RepoPaths.folder(of: repo.path))],
                branch: repo.branch,
                status: isSyncing ? SingleSyncCopy.syncing : text,
                statusRank: rank,
                mark: isSyncing || rank == 0 ? nil : rank == 1 ? .attention : .failure,
                isNews: !isSyncing && (isNews(excluded ? nil : status?.outcome) || (change != nil && !excluded)),
                lastPulled: status?.lastPulled,
                lastCommit: repo.lastCommit,
                isOffDefault: repo.isOffDefault,
                defaultBranch: repo.defaultBranch,
                isExcluded: excluded,
                change: change
            )
        }
    }

    // Excluded repos are left out: the segment is for finding archived repos that still sync.
    static func archived(_ rows: [RepoTableRow]) -> [RepoTableRow] {
        rows.filter { $0.change?.archived == true && !$0.isExcluded }
    }

    static let filterPlaceholder = "Filter"

    static func filterPrompt(showsFolders: Bool) -> String {
        showsFolders ? "Filter repos, branches or folders" : "Filter repos or branches"
    }

    static func offersSync(_ row: RepoTableRow) -> Bool {
        !row.isExcluded
    }

    static func offersBackToMain(_ row: RepoTableRow) -> Bool {
        row.isOffDefault && !row.isExcluded
    }

    // Nothing shows until the first live load, so an empty list that is only still loading says nothing.
    static func emptyMessage(scope: RepoScope, query: String, shown: Int, loaded: Bool = true, hasSynced: Bool = true) -> (title: String, note: String?)? {
        guard shown == 0, loaded else { return nil }
        let needle = query.trimmingCharacters(in: .whitespaces)
        if !needle.isEmpty { return ("No \(noun(scope)) match \"\(needle)\"", nil) }
        switch scope {
        case .all: return ("No repos yet", "Repos show up here after the first sync.")
        case .notPulled:
            return hasSynced
                ? ("Everything was pulled", "Repos that can't be pulled show up here, with the reason.")
                : ("Nothing to show yet", "Repos that can't be pulled show up here after the first sync.")
        case .offMain: return ("Every repo is on its default branch", nil)
        case .worktrees: return ("No worktrees", "A worktree is an extra folder for the same repo, on its own branch.")
        case .cleanUp: return (CleanUpCopy.emptyTitle, CleanUpCopy.emptyNote)
        case .localWork: return (LocalWorkCopy.emptyTitle, LocalWorkCopy.emptyNote)
        case .archived: return ("No archived repos", nil)
        case .pullRequests: return (PullRequestsCopy.pageEmptyTitle, PullRequestsCopy.pageEmptyNote)
        case .history, .settings: return nil
        }
    }

    private static func noun(_ scope: RepoScope) -> String {
        switch scope {
        case .worktrees: return "worktrees"
        case .cleanUp: return "branches"
        case .localWork: return "items"
        case .pullRequests: return "pull requests"
        default: return "repos"
        }
    }

    static func shown(_ rows: [RepoTableRow], scope: RepoScope, query: String) -> [RepoTableRow] {
        let scoped: [RepoTableRow]
        switch scope {
        case .notPulled: scoped = rows.filter { $0.statusRank > 0 }
        case .offMain: scoped = rows.filter(\.isOffDefault)
        case .archived: scoped = archived(rows)
        default: scoped = rows
        }
        return scoped.filter { matches($0, query: query) }
    }

    static func targets(of selection: Set<String>, in rows: [RepoTableRow]) -> [RepoTableRow] {
        let keys = Set(selection.map(RepoPaths.key))
        return rows.filter { keys.contains(RepoPaths.key($0.path)) }
    }

    static func matches(_ row: RepoTableRow, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return [row.name, row.branch, row.folderLabel ?? ""].contains { $0.localizedCaseInsensitiveContains(needle) }
    }

    static func target(of selection: Set<String>, in rows: [RepoTableRow]) -> RepoTableRow? {
        let picked = targets(of: selection, in: rows)
        return picked.count == 1 ? picked.first : nil
    }

    // The selection can hold rows a filter or tab has since hidden, so it keeps only paths still in the rows shown.
    static func pruned(_ selection: Set<String>, to rows: [RepoTableRow]) -> Set<String> {
        let shownKeys = Set(rows.map { RepoPaths.key($0.path) })
        return selection.filter { shownKeys.contains(RepoPaths.key($0)) }
    }

    static func showsAsDefaultBranch(_ row: RepoTableRow) -> Bool {
        row.branch == row.defaultBranch
    }

    private static func isNews(_ outcome: RepoOutcome?) -> Bool {
        if case .pulled? = outcome { return true }
        return false
    }

    private static func describe(_ outcome: RepoOutcome?) -> (String, Int) {
        switch outcome {
        case nil: return ("Not synced yet", 0)
        case .current: return ("Up to date", 0)
        case .pulled(let commits): return ("Pulled \(commits) \(commits == 1 ? "commit" : "commits")", 0)
        case .skipped(let reason, let behind): return (behind > 0 ? "\(reason), \(behind) behind" : reason, 1)
        case .failed(let reason): return (reason, 2)
        }
    }
}
