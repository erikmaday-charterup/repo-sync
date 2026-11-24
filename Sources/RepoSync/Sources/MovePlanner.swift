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

    static func == (lhs: MovePlan, rhs: MovePlan) -> Bool {
        lhs.org == rhs.org && lhs.from == rhs.from && lhs.to == rhs.to && lhs.moving == rhs.moving
            && lhs.staying.map(\.name) == rhs.staying.map(\.name) && lhs.staying.map(\.reason) == rhs.staying.map(\.reason)
    }
}

enum MovePlanner {
    static let anotherDrive = "Another drive"

    static func nameTaken(in folder: String) -> String {
        "Name taken in \(RepoPaths.normalized(folder).abbreviatingHome)"
    }

    // `worktreesInside` is keyed by repo path, as `RepoMover.worktreesInside` counts them.
    static func plan(
        org: String, repos: [RepoRef], to folder: String, existingNames: Set<String>, sameVolume: (String, String) -> Bool,
        worktreesInside: [String: Int] = [:]
    ) -> MovePlan {
        let targetKey = RepoPaths.key(folder)
        let insideByKey = Dictionary(worktreesInside.map { (RepoPaths.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        let candidates = repos.filter { repo in
            repo.owner.caseInsensitiveCompare(org) == .orderedSame && RepoPaths.key(repo.folder) != targetKey
        }

        var taken = RepoName.keys(existingNames)
        var moving: [MoveItem] = []
        var staying: [(name: String, reason: String)] = []
        for repo in candidates {
            if !sameVolume(repo.folder, folder) {
                staying.append((repo.name, anotherDrive))
            } else if !taken.insert(RepoName.key(repo.name)).inserted {
                staying.append((repo.name, nameTaken(in: folder)))
            } else {
                moving.append(MoveItem(repo: repo, worktreesInside: insideByKey[RepoPaths.key(repo.url.path)] ?? 0))
            }
        }

        var seenFolders = Set<String>()
        let from = candidates.map { RepoPaths.normalized($0.folder) }.filter { seenFolders.insert(RepoPaths.key($0)).inserted }
        return MovePlan(org: org, from: from, to: folder, moving: moving, staying: staying)
    }
}
