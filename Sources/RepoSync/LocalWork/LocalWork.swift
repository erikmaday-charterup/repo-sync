import Foundation

enum LocalWorkKind: Equatable {
    case commits(Int), neverPushed(Int), goneOnGitHub(Int), detached(Int), uncommitted(Int), stashes(Int)

    var isCommits: Bool {
        switch self {
        case .commits, .neverPushed, .goneOnGitHub, .detached: return true
        case .uncommitted, .stashes: return false
        }
    }

    fileprivate var caseName: String {
        switch self {
        case .commits: return "commits"
        case .neverPushed: return "neverPushed"
        case .goneOnGitHub: return "goneOnGitHub"
        case .detached: return "detached"
        case .uncommitted: return "uncommitted"
        case .stashes: return "stashes"
        }
    }
}

struct LocalWorkItem: Equatable, Identifiable {
    let repoName: String
    let repoPath: String
    let folder: String
    let branch: String?
    let worktreeName: String?
    let kind: LocalWorkKind
    let lastTouched: Date?

    var id: String { [repoPath, folder, branch ?? "", kind.caseName].joined(separator: LocalWorkID.separator) }
}

enum LocalWorkPart: Equatable { case branches, uncommittedFiles, stashes, worktrees, folder }

struct LocalWorkFailure: Equatable, Identifiable {
    let name: String
    let path: String
    let part: LocalWorkPart
    let reason: String

    var id: String { [path, "\(part)"].joined(separator: LocalWorkID.separator) }
}

struct LocalWork: Equatable {
    var items: [LocalWorkItem] = []
    var failures: [LocalWorkFailure] = []

    var isAllClear: Bool { items.isEmpty && failures.isEmpty }
}

struct MergedProof: Equatable {
    let merged: Bool
    let mergedHeads: [String]
}

private enum LocalWorkID {
    // A path can't contain a NUL, so it can't appear inside a field.
    static let separator = "\u{0}"
}

enum LocalWorkRules {
    static let staleAfter: TimeInterval = 7 * 24 * 60 * 60

    // Oldest first, items with no date last; ties by repo name, then branch.
    static func ordered(_ items: [LocalWorkItem]) -> [LocalWorkItem] {
        items.sorted { lhs, rhs in
            switch (lhs.lastTouched, rhs.lastTouched) {
            case let (left?, right?) where left != right: return left < right
            case (nil, .some): return false
            case (.some, nil): return true
            default: break
            }
            let byRepo = lhs.repoName.localizedStandardCompare(rhs.repoName)
            if byRepo != .orderedSame { return byRepo == .orderedAscending }
            return (lhs.branch ?? "").localizedStandardCompare(rhs.branch ?? "") == .orderedAscending
        }
    }

    static func staleBranchCount(_ items: [LocalWorkItem], now: Date) -> Int {
        items.filter { item in
            guard item.kind.isCommits, let touched = item.lastTouched else { return false }
            return now.timeIntervalSince(touched) > staleAfter
        }.count
    }

    static func matches(_ item: LocalWorkItem, query: String) -> Bool {
        matches([item.repoName, item.branch ?? ""], query: query)
    }

    static func matches(_ failure: LocalWorkFailure, query: String) -> Bool {
        matches([failure.name], query: query)
    }

    private static func matches(_ fields: [String], query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return fields.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}
