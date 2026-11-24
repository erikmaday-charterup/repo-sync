import Foundation

// Repo names can repeat across folders, so a repeated name shows its folder's last component ("docs · revops").
struct FolderHints {
    private let repeatedNames: Set<String>

    init<Paths: Sequence>(paths: Paths) where Paths.Element == String {
        let pathsByName = Dictionary(grouping: Set(paths.map(RepoPaths.key)), by: { RepoName.key(Self.name(of: $0)) })
        repeatedNames = Set(pathsByName.filter { $0.value.count > 1 }.keys)
    }

    func hint(for path: String) -> String? {
        guard repeatedNames.contains(RepoName.key(Self.name(of: path))) else { return nil }
        return URL(fileURLWithPath: RepoPaths.folder(of: path)).lastPathComponent
    }

    private static func name(of path: String) -> String {
        URL(fileURLWithPath: RepoPaths.normalized(path)).lastPathComponent
    }
}
