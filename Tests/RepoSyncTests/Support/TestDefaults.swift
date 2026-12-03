import Foundation

// A throwaway settings suite for one test. A suite named by a path is stored at that path, so it lives in the temp folder and
// nothing is left in ~/Library/Preferences, where even an emptied suite keeps a file.
struct TestDefaults {
    let name: String
    let defaults: UserDefaults
    private let folder: URL

    init(_ label: String) {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        name = folder.appendingPathComponent(label).path
        defaults = UserDefaults(suiteName: name)!
    }

    func remove() {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
}
