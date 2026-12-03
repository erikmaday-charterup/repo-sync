import Foundation

// What can still say which repos were here once the clone records are lost, so a repo that's gone since counts as deleted, not new.
enum CloneRecovery {
    // Every path or name a state file still holds, read element by element, so one bad entry drops only itself. A name may be any folder's.
    static func paths(inState data: Data, folders: [String]) -> Set<String> {
        guard let salvage = try? JSONDecoder().decode(StateSalvage.self, from: data) else { return [] }
        return RepoPaths.union([], salvage.paths + paths(named: salvage.names, in: folders))
    }

    // Repos a run cloned, pulled or skipped were here then; a failed one may never have been, so it isn't counted.
    static func paths(in history: [SyncRun], folders: [String]) -> Set<String> {
        history.reduce(into: Set<String>()) { paths, run in
            paths = RepoPaths.union(paths, run.clonedPaths + run.pulled.compactMap(\.path) + run.skipped.compactMap(\.path))
            // 1.0.1 saved names only.
            if run.savedBy101 {
                paths = RepoPaths.union(paths, self.paths(named: run.cloned + run.pulled.map(\.name) + run.skipped.map(\.name), in: folders))
            }
        }
    }

    private static func paths(named names: [String], in folders: [String]) -> [String] {
        folders.flatMap { folder in names.map { RepoPaths.path(of: $0, in: folder) } }
    }
}

private struct StateSalvage: Decodable {
    let paths: [String]
    let names: [String]

    private enum CodingKeys: String, CodingKey {
        case knownPaths, pendingDeletionPaths, lastSeen, statuses, knownRepos, pendingDeletions
    }

    private struct PathOnly: Decodable {
        let path: String
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func strings(_ key: CodingKeys) -> [String] {
            ((try? container.decodeIfPresent([Lossy<String>].self, forKey: key)) ?? []).compactMap(\.value)
        }
        let statuses = ((try? container.decodeIfPresent([Lossy<PathOnly>].self, forKey: .statuses)) ?? []).compactMap(\.value?.path)
        paths = strings(.knownPaths) + strings(.pendingDeletionPaths) + strings(.lastSeen) + statuses
        names = strings(.knownRepos) + strings(.pendingDeletions)
    }
}
