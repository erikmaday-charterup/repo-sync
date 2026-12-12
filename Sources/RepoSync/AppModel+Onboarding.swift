import Foundation

@MainActor
extension AppModel {
    // A folder from before the update counts, even when nothing in it was set to sync.
    var hasSources: Bool { !sources.orgs.isEmpty || sources.other != nil || firstFolder != nil }
    var isSetupFinished: Bool { hasSources && !isOnboardingOpen }

    func setOnboardingOpen(_ open: Bool) {
        isOnboardingOpen = open
    }

    // Names of repos known or last seen in a configured folder that's missing now; the clone planner leaves them alone.
    func namesInMissingFolders() -> Set<String> {
        names(inFolders: missingFolders)
    }

    func namesInUnreadableFolders() -> Set<String> {
        names(inFolders: unreadableFolders)
    }

    // Each repo's folder name, and its GitHub name when that differs.
    private func names(inFolders folderKeys: Set<String>) -> Set<String> {
        let githubNamesByKey = RepoPaths.keyed(githubNames)
        return Set(RepoPaths.union(knownPaths ?? [], lastSeen).filter { folderKeys.contains(RepoPaths.key(RepoPaths.folder(of: $0))) }.flatMap { path in
            [URL(fileURLWithPath: RepoPaths.normalized(path)).lastPathComponent] + (githubNamesByKey[RepoPaths.key(path)].map { [$0] } ?? [])
        })
    }

    func releaseCloneHold(owners: Set<String>) {
        guard var hold = cloneHold else { return }
        let ids = Set(owners.map { $0.lowercased() })
        let released = heldCloneOwners.filter { ids.contains($0.lowercased()) }
        let login = githubLogin.map { Set([$0.lowercased()]) } ?? []
        hold.heldOwners = (hold.heldOwners ?? Set(sources.cloneTargets().map(\.id))).subtracting(ids).subtracting(notOrganizations).subtracting(login)
        cloneHold = hold
        pruneCloneHold()
        if !released.isEmpty { log("Cloning goes on for \(MoveSummary.names(released)): its repos were chosen again") }
        saveState()
    }

    // An org stops waiting once it no longer clones; with none left the hold ends. Returns whether anything changed.
    @discardableResult
    func pruneCloneHold() -> Bool {
        guard var hold = cloneHold else { return false }
        let cloning = Set(sources.orgs.filter(\.clones).map(\.id))
        let held = (hold.heldOwners ?? cloning).intersection(cloning)
        hold.heldOwners = held
        let next = held.isEmpty ? nil : hold
        guard next != cloneHold else { return false }
        cloneHold = next
        if next == nil { log("Cloning goes on: no organization is waiting for its repos to be chosen") }
        return true
    }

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
