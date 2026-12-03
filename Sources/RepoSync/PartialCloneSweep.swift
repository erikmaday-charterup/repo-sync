import Foundation

// A clone works in a hidden `.<name>.reposync-cloning` folder until it's done; a crash or force quit leaves that folder behind.
enum PartialCloneSweep {
    // Every character GitHub allows in a repo name, which is all a clone ever puts between the dot and the suffix.
    private static let nameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

    static func isPartialClone(_ entry: String) -> Bool {
        guard entry.hasPrefix("."), entry.hasSuffix(Cloner.inProgressSuffix) else { return false }
        let name = entry.dropFirst().dropLast(Cloner.inProgressSuffix.count)
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        return name.unicodeScalars.allSatisfy(nameCharacters.contains)
    }

    // Removes the partial clones directly inside `folders`, apart from those of the repo paths in `inFlight`, and returns their paths.
    // Only a real folder is removed: a link or a file with the name is left, and nothing is followed into.
    static func sweep(folders: [String], skipping inFlight: Set<String> = []) -> [String] {
        let fm = FileManager.default
        let skipped = Set(inFlight.map(RepoPaths.key))
        var seen = Set<String>()
        var removed: [String] = []
        for folder in folders where seen.insert(RepoPaths.key(folder)).inserted {
            guard let entries = try? fm.contentsOfDirectory(atPath: folder) else { continue }
            for entry in entries.sorted() where isPartialClone(entry) {
                let name = String(entry.dropFirst().dropLast(Cloner.inProgressSuffix.count))
                guard !skipped.contains(RepoPaths.key(RepoPaths.path(of: name, in: folder))) else { continue }
                let path = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(entry).path
                // attributesOfItem doesn't follow a link, so a link to a folder reads as a link.
                guard (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeDirectory else { continue }
                if (try? fm.removeItem(atPath: path)) != nil { removed.append(path) }
            }
        }
        return removed
    }
}
