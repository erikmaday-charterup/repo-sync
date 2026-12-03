import Foundation

enum MoveOutcome: Equatable {
    case moved(newPath: String)
    case movedWithoutRepair(newPath: String, reason: String)
    case failed(reason: String)

    var newPath: String? {
        switch self {
        case .moved(let newPath), .movedWithoutRepair(let newPath, _): return newPath
        case .failed: return nil
        }
    }

    var description: String {
        switch self {
        case .moved(let newPath): return "Moved to \(newPath.abbreviatingHome)"
        case .movedWithoutRepair(let newPath, let reason):
            return "Moved to \(newPath.abbreviatingHome), but couldn't repair its worktrees: \(reason)"
        case .failed(let reason): return reason
        }
    }
}

enum RepoMover {
    static let relativeLinkSettings = ["worktree.useRelativePaths", "extensions.relativeWorktrees"]

    // Refuses up front rather than let moveItem copy across volumes or merge into an existing folder.
    static func move(_ item: MoveItem, to folder: URL) async -> MoveOutcome {
        let fileManager = FileManager.default
        let source = item.repo.url
        let destination = folder.appendingPathComponent(item.repo.name, isDirectory: true)
        guard hasOwnGitFolder(source) else { return .failed(reason: gitFileReason(source)) }
        if fileManager.fileExists(atPath: destination.path) { return .failed(reason: MovePlanner.nameTaken(in: folder.path)) }
        guard sameVolume(source.path, folder.path) else { return .failed(reason: MovePlanner.anotherDrive) }

        let listing = await Git.run(["worktree", "list", "--porcelain"], in: source, timeout: 10)
        guard listing.ok else { return .failed(reason: listing.timedOut ? "Timed out" : SyncEngine.firstLine(listing.stderr)) }
        let linked = linkedWorktrees(SyncEngine.parseWorktrees(listing.stdout), of: source)
        if let blocker = blocker(among: linked) { return .failed(reason: blocker) }
        // Naming a missing folder fails the whole repair, and unlocked ones are already prunable.
        let repairPaths = linked.filter { fileManager.fileExists(atPath: $0.path) }.map { worktree in
            insidePath(of: worktree, in: source).map { destination.appendingPathComponent($0).path } ?? worktree.path
        }
        let relative = await usesRelativeLinks(source)

        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
        guard !repairPaths.isEmpty else { return .moved(newPath: destination.path) }

        let flags = relative ? ["--relative-paths"] : []
        let repair = await Git.run(["worktree", "repair"] + flags + repairPaths, in: destination, timeout: 30)
        guard repair.ok else {
            return .movedWithoutRepair(newPath: destination.path, reason: repair.timedOut ? "Timed out" : SyncEngine.firstLine(repair.stderr))
        }
        return .moved(newPath: destination.path)
    }

    static func blocker(for repo: RepoRef) async -> String? {
        let all = await SyncEngine.worktrees(in: repo.url)
        return blocker(among: linkedWorktrees(all, of: repo.url))
    }

    static func worktreesInside(_ repo: RepoRef) async -> Int {
        let all = await SyncEngine.worktrees(in: repo.url)
        return linkedWorktrees(all, of: repo.url).filter { insidePath(of: $0, in: repo.url) != nil }.count
    }

    static func sameVolume(_ first: String, _ second: String) -> Bool {
        guard let firstVolume = volume(of: first), let secondVolume = volume(of: second) else { return false }
        return firstVolume.isEqual(secondVolume)
    }

    // A locked worktree with no folder can't be repaired now, and prune keeps it, so it would point at the old path for good.
    private static func blocker(among linked: [Worktree]) -> String? {
        linked.contains { $0.locked != nil && !FileManager.default.fileExists(atPath: $0.path) } ? MovePlanner.missingWorktree : nil
    }

    private static func hasOwnGitFolder(_ repo: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: repo.appendingPathComponent(".git").path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func gitFileReason(_ repo: URL) -> String {
        let gitFile = (try? String(contentsOf: repo.appendingPathComponent(".git"), encoding: .utf8)) ?? ""
        return SyncEngine.isLinkedWorktree(gitFile: gitFile) ? MovePlanner.linkedWorktree : MovePlanner.gitFolderElsewhere
    }

    private static func linkedWorktrees(_ all: [Worktree], of repo: URL) -> [Worktree] {
        let own = repo.resolvingSymlinksInPath().path
        return all.filter { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path != own }
    }

    private static func insidePath(of worktree: Worktree, in repo: URL) -> String? {
        let repoParts = repo.resolvingSymlinksInPath().pathComponents
        let parts = URL(fileURLWithPath: worktree.path).resolvingSymlinksInPath().pathComponents
        guard parts.count > repoParts.count,
              zip(repoParts, parts).allSatisfy({ $0.caseInsensitiveCompare($1) == .orderedSame }) else { return nil }
        return parts.dropFirst(repoParts.count).joined(separator: "/")
    }

    private static func usesRelativeLinks(_ repo: URL) async -> Bool {
        for setting in relativeLinkSettings {
            let result = await Git.run(["config", "--type=bool", "--get", setting], in: repo, timeout: 10)
            if result.ok && result.trimmed == "true" { return true }
        }
        return false
    }

    private static func volume(of path: String) -> NSObjectProtocol? {
        var url = URL(fileURLWithPath: RepoPaths.normalized(path), isDirectory: true)
        while !FileManager.default.fileExists(atPath: url.path) && url.pathComponents.count > 1 {
            url = url.deletingLastPathComponent()
        }
        return (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier
    }
}
