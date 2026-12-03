import Foundation

// Repo names can repeat across folders, so a repeated name shows its folder: the last component ("docs · revops"),
// or as much of the path as tells two folders apart ("Code/docs" and "Work/docs").
struct FolderHints {
    private let repeatedNames: Set<String>
    // Keyed by folder key.
    private let hintsByFolder: [String: String]

    init<Paths: Sequence>(paths: Paths) where Paths.Element == String {
        var seen = Set<String>()
        let unique = paths.filter { seen.insert(RepoPaths.key($0)).inserted }
        let pathsByName = Dictionary(grouping: unique, by: { RepoName.key(Self.name(of: $0)) })
        let repeated = pathsByName.filter { $0.value.count > 1 }
        repeatedNames = Set(repeated.keys)

        var seenFolders = Set<String>()
        let folders = repeated.values.flatMap { $0 }.map(RepoPaths.folder).filter { seenFolders.insert(RepoPaths.key($0)).inserted }
        hintsByFolder = Self.shortestDistinctHints(folders)
    }

    func hint(for path: String) -> String? {
        guard repeatedNames.contains(RepoName.key(Self.name(of: path))) else { return nil }
        return hintsByFolder[RepoPaths.key(RepoPaths.folder(of: path))]
    }

    // Each folder gets the fewest trailing components no other folder ends in, or its whole path when it's the tail of another.
    static func shortestDistinctHints(_ folders: [String]) -> [String: String] {
        let components = folders.map { folder in
            folder.abbreviatingHome.split(separator: "/").map(String.init)
        }
        var hints: [String: String] = [:]
        for (index, folder) in folders.enumerated() {
            let own = components[index]
            guard !own.isEmpty else {
                hints[RepoPaths.key(folder)] = folder
                continue
            }
            let others = components.enumerated().filter { $0.offset != index }.map(\.element)
            let length = (1...own.count).first { count in
                let tail = Self.tail(own, count)
                return !others.contains { $0.count >= count && Self.tail($0, count) == tail }
            }
            hints[RepoPaths.key(folder)] = length.map { own.suffix($0).joined(separator: "/") } ?? folder.abbreviatingHome
        }
        return hints
    }

    private static func tail(_ components: [String], _ count: Int) -> String {
        components.suffix(count).joined(separator: "/").lowercased()
    }

    private static func name(of path: String) -> String {
        URL(fileURLWithPath: RepoPaths.normalized(path)).lastPathComponent
    }
}
