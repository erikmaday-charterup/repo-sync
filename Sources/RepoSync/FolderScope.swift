import Foundation

// macOS asks the person before an app reads Desktop, Documents or Downloads, so background work stays inside the folders they chose.
enum FolderScope {
    static func contains(_ folder: String, _ path: String) -> Bool {
        let base = resolved(folder)
        let target = resolved(path)
        return target == base || target.hasPrefix(base + "/")
    }

    static func contains(anyOf folders: [String], _ path: String) -> Bool {
        folders.contains { contains($0, path) }
    }

    // realpath on the deepest part that exists, since Foundation's resolver drops /private and a worktree folder may be gone.
    private static func resolved(_ path: String) -> String {
        var existing = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        guard let real = realpath(existing.path, nil) else { return existing.path }
        defer { free(real) }
        return missing.reduce(URL(fileURLWithPath: String(cString: real), isDirectory: true)) {
            $0.appendingPathComponent($1, isDirectory: true)
        }.path
    }
}
