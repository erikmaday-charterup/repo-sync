import Foundation

enum RepoPaths {
    private static let privateFolder = "/private"
    private static let foldersUnderPrivate = ["/tmp", "/var", "/etc"]

    // /tmp, /var and /etc live in /private; the short spelling is used whether or not the path exists, so the disk is never read.
    static func normalized(_ path: String) -> String {
        let single = path.replacingOccurrences(of: "/+", with: "/", options: .regularExpression)
        let standard = URL(fileURLWithPath: single, isDirectory: true).standardized.path
        let underPrivate = foldersUnderPrivate.contains { folder in
            let full = privateFolder + folder
            return standard == full || standard.hasPrefix(full + "/")
        }
        return underPrivate ? String(standard.dropFirst(privateFolder.count)) : standard
    }

    // Mac folders are case-insensitive by default, so paths compare without case.
    static func key(_ path: String) -> String {
        normalized(path).lowercased()
    }

    // Paths that share a key keep one of their values; which one follows the dictionary's order, so it isn't defined.
    static func keyed<Value>(_ values: [String: Value]) -> [String: Value] {
        Dictionary(values.map { (key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    static func path(of name: String, in folder: String) -> String {
        URL(fileURLWithPath: normalized(folder), isDirectory: true).appendingPathComponent(name, isDirectory: true).path
    }

    static func folder(of path: String) -> String {
        URL(fileURLWithPath: normalized(path), isDirectory: true).deletingLastPathComponent().path
    }

    static func name(of path: String, in folder: String) -> String? {
        let url = URL(fileURLWithPath: normalized(path), isDirectory: true)
        guard key(url.deletingLastPathComponent().path) == key(folder) else { return nil }
        return url.lastPathComponent
    }

    static func names<Paths: Sequence>(in folder: String, of paths: Paths) -> [String] where Paths.Element == String {
        paths.compactMap { name(of: $0, in: folder) }
    }

    static func contains<Paths: Sequence>(_ paths: Paths, _ path: String) -> Bool where Paths.Element == String {
        let target = key(path)
        return paths.contains { key($0) == target }
    }

    static func removing<Paths: Sequence>(_ path: String, from paths: Paths) -> [String] where Paths.Element == String {
        let target = key(path)
        return paths.filter { key($0) != target }
    }

    // Keeps the spelling already there when two paths differ only by case.
    static func union<Paths: Sequence>(_ paths: Set<String>, _ more: Paths) -> Set<String> where Paths.Element == String {
        var result = paths
        var keys = Set(paths.map(key))
        for path in more where keys.insert(key(path)).inserted {
            result.insert(path)
        }
        return result
    }
}
