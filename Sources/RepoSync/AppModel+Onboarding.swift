import Foundation

@MainActor
extension AppModel {
    // A folder from before the update counts, even when nothing in it was set to sync.
    var hasSources: Bool { !sources.orgs.isEmpty || sources.other != nil || firstFolder != nil }

    // Names of repos known or last seen in a configured folder that's missing now; the clone planner leaves them alone.
    func namesInMissingFolders() -> Set<String> {
        Set(RepoPaths.union(knownPaths ?? [], lastSeen).filter { missingFolders.contains(RepoPaths.key(RepoPaths.folder(of: $0))) }.map {
            URL(fileURLWithPath: RepoPaths.normalized($0)).lastPathComponent
        })
    }

    func namesInUnreadableFolders() -> Set<String> {
        Set(RepoPaths.union(knownPaths ?? [], lastSeen).filter { unreadableFolders.contains(RepoPaths.key(RepoPaths.folder(of: $0))) }.map {
            URL(fileURLWithPath: RepoPaths.normalized($0)).lastPathComponent
        })
    }

    func releaseCloneHold() {
        guard cloneHold != nil else { return }
        cloneHold = nil
        log("Cloning goes on: repos were chosen again")
        saveState()
    }

    // Choose repos for the orgs that clone, which is what the hold waits on.
    var cloneHoldOwners: [String] { sources.cloneTargets().map(\.owner) }

    func scanRepos() async -> [RepoRef] {
        await scanRepos(adding: [])
    }

    // The configured folders and any being set up, like the folders picked in onboarding before they're saved.
    func scanRepos(adding folders: [String]) async -> [RepoRef] {
        await SyncEngine.scan(folders: sources.folders + folders, resolvedOwners: resolvedOwners)
    }

    var onboardingDismissed: Bool {
        get { defaults.bool(forKey: Key.onboardingDismissed) }
        set { defaults.set(newValue, forKey: Key.onboardingDismissed) }
    }
}
