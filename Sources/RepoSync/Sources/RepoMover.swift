import Foundation

enum MoveOutcome: Equatable {
    case moved(newPath: String)
    case failed(reason: String)
}

enum RepoMover {
    static let relativeLinkSettings = ["worktree.useRelativePaths", "extensions.relativeWorktrees"]

    // Refuses up front rather than let moveItem copy across volumes or merge into an existing folder.
    static func move(_ item: MoveItem, to folder: URL) async -> MoveOutcome {
        let fileManager = FileManager.default
        let source = item.repo.url
        let destination = folder.appendingPathComponent(item.repo.name, isDirectory: true)
        if fileManager.fileExists(atPath: destination.path) { return .failed(reason: MovePlanner.nameTaken(in: folder.path)) }
        guard sameVolume(source.path, folder.path) else { return .failed(reason: MovePlanner.anotherDrive) }

        let listing = await Git.run(["worktree", "list", "--porcelain"], in: source, timeout: 10)
        guard listing.ok else { return .failed(reason: SyncEngine.firstLine(listing.stderr)) }
        let repairPaths = linkedWorktrees(SyncEngine.parseWorktrees(listing.stdout), of: source).map { worktree in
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
            let message = repair.timedOut ? "Timed out" : SyncEngine.firstLine(repair.stderr)
            return .failed(reason: "Moved to \(destination.path.abbreviatingHome), but couldn't repair its worktrees: \(message)")
        }
        return .moved(newPath: destination.path)
    }

    static func worktreesInside(_ repo: RepoRef) async -> Int {
        let all = await SyncEngine.worktrees(in: repo.url)
        return linkedWorktrees(all, of: repo.url).filter { insidePath(of: $0, in: repo.url) != nil }.count
    }

    static func sameVolume(_ first: String, _ second: String) -> Bool {
        guard let firstVolume = volume(of: first), let secondVolume = volume(of: second) else { return false }
        return firstVolume.isEqual(secondVolume)
    }

    // Worktrees whose folders are gone can't be repaired, and naming them would fail the whole repair.
    private static func linkedWorktrees(_ all: [Worktree], of repo: URL) -> [Worktree] {
        let own = repo.resolvingSymlinksInPath().path
        return all.filter { worktree in
            URL(fileURLWithPath: worktree.path).resolvingSymlinksInPath().path != own
                && FileManager.default.fileExists(atPath: worktree.path)
        }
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
