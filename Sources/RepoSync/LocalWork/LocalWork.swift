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
