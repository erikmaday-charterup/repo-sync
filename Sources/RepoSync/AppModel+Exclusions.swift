import Foundation

@MainActor
extension AppModel {
    func excludeDeleted(path: String) {
        exclude(path: path)
    }

    func recloneDeleted(path: String) {
        forgetDeletion(path)
        saveState()
        requestSync()
    }

    // The path's own record stays, which keeps its name known for an older version; copies under folders its org left go, as on Clone it again.
    func exclude(path: String) {
        pendingDeletionPaths = RepoPaths.removing(path, from: pendingDeletionPaths)
        forgetDeletion(path, keepingOwnRecord: true)
        let key = RepoPaths.key(path)
        if !exclusions.contains(where: { RepoPaths.key($0) == key }) { exclusions.insert(RepoPaths.normalized(path)) }
        saveState()
    }

    func unexclude(path: String) {
        forgetDeletion(path)
        let key = RepoPaths.key(path)
        exclusions = exclusions.filter { RepoPaths.key($0) != key }
        saveState()
    }

    private func forgetDeletion(_ path: String, keepingOwnRecord: Bool = false) {
        for remembered in LeftFolders.remembered(with: path, in: sources).dropFirst(keepingOwnRecord ? 1 : 0) {
            pendingDeletionPaths = RepoPaths.removing(remembered, from: pendingDeletionPaths)
            knownPaths = knownPaths.map { Set(RepoPaths.removing(remembered, from: $0)) }
        }
    }
}
