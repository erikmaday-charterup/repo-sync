import Foundation

struct MoveItem: Equatable, Identifiable {
    let repo: RepoRef
    let worktreesInside: Int

    var id: String { repo.url.path }
}

struct MovePlan: Equatable {
    let org: String
    let from: [String]
    let to: String
    let moving: [MoveItem]
    let staying: [(name: String, reason: String)]
    // The folders the staying repos are in, which can be fewer than `from`.
    var stayingFrom: [String] = []

    static func == (lhs: MovePlan, rhs: MovePlan) -> Bool {
        lhs.org == rhs.org && lhs.from == rhs.from && lhs.to == rhs.to && lhs.moving == rhs.moving
            && lhs.staying.map(\.name) == rhs.staying.map(\.name) && lhs.staying.map(\.reason) == rhs.staying.map(\.reason)
            && lhs.stayingFrom == rhs.stayingFrom
    }
}

enum MovePlanner {
    static let anotherDrive = "Another drive"
    static let missingWorktree = "A worktree's folder is missing"
    static let linkedWorktree = "It's a worktree, not a repo"
    static let gitFolderElsewhere = "Its .git folder is elsewhere"

    static func nameTaken(in folder: String) -> String {
        "Name taken in \(RepoPaths.normalized(folder).abbreviatingHome)"
    }

    // `worktreesInside` and `blocked` are keyed by repo path, from `RepoMover.worktreesInside` and `RepoMover.blocker`.
    static func plan(
        org: String, repos: [RepoRef], to folder: String, existingNames: Set<String>, sameVolume: (String, String) -> Bool,
        worktreesInside: [String: Int] = [:], blocked: [String: String] = [:]
    ) -> MovePlan {
        let targetKey = RepoPaths.key(folder)
        let insideByKey = Dictionary(worktreesInside.map { (RepoPaths.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        let blockedByKey = Dictionary(blocked.map { (RepoPaths.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        let candidates = repos.filter { repo in
            repo.owner.caseInsensitiveCompare(org) == .orderedSame && RepoPaths.key(repo.folder) != targetKey
        }

        var taken = RepoName.keys(existingNames)
        var moving: [MoveItem] = []
        var staying: [(name: String, reason: String)] = []
        var stayingRepos: [RepoRef] = []
        for repo in candidates {
            let reason: String?
            if !sameVolume(repo.folder, folder) {
                reason = anotherDrive
            } else if let blocker = blockedByKey[RepoPaths.key(repo.url.path)] {
                reason = blocker
            } else if !taken.insert(RepoName.key(repo.name)).inserted {
                reason = nameTaken(in: folder)
            } else {
                reason = nil
            }
            if let reason {
                staying.append((repo.name, reason))
                stayingRepos.append(repo)
            } else {
                moving.append(MoveItem(repo: repo, worktreesInside: insideByKey[RepoPaths.key(repo.url.path)] ?? 0))
            }
        }
        return MovePlan(org: org, from: folders(of: candidates), to: folder, moving: moving, staying: staying, stayingFrom: folders(of: stayingRepos))
    }

    private static func folders(of repos: [RepoRef]) -> [String] {
        var seen = Set<String>()
        return repos.map { RepoPaths.normalized($0.folder) }.filter { seen.insert(RepoPaths.key($0)).inserted }
    }
}
