import Foundation

enum RepoPaths {
    static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
    }

    // Mac folders are case-insensitive by default, so paths compare without case.
    static func key(_ path: String) -> String {
        normalized(path).lowercased()
    }

    static func path(of name: String, in folder: String) -> String {
        URL(fileURLWithPath: normalized(folder), isDirectory: true).appendingPathComponent(name, isDirectory: true).path
    }

    static func name(of path: String, in folder: String) -> String? {
        let url = URL(fileURLWithPath: normalized(path), isDirectory: true)
        guard key(url.deletingLastPathComponent().path) == key(folder) else { return nil }
        return url.lastPathComponent
    }

    static func names<Paths: Sequence>(in folder: String, of paths: Paths) -> [String] where Paths.Element == String {
        paths.compactMap { name(of: $0, in: folder) }
    }

    static func rebased(_ paths: Set<String>, from oldFolder: String, to newFolder: String) -> Set<String> {
        Set(paths.map { path in name(of: path, in: oldFolder).map { self.path(of: $0, in: newFolder) } ?? path })
    }
}
