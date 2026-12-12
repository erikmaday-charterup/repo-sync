import Foundation

enum Preflight: Equatable {
    case folderMissing
    case nothingToCheck
    case checked(AccessReport)
}

struct CloneStepSettings {
    // Every configured folder; one that's missing only stops what lives in it.
    let folders: [String]
    // Owners of the org rows that sync, each checked for access on its own.
    let orgs: [String]
    let targets: [OrgFolder]
    // Orgs that only sync, listed for their repos' marks and never cloned from.
    var markOnly: [OrgFolder] = []
    // Paths, like `exclusions` and `pending`.
    let known: Set<String>?
    let exclusions: Set<String>
    let pending: [String]
    let resolvedOwners: [String: ResolvedOwner]
    // Paths of repos that synced from folders that are missing now.
    var lastSeen: Set<String> = []
    // Lowercased owners whose new repos wait for Choose repos; they're listed and their deletions checked, but nothing of theirs clones
    // apart from the paths in `allowedWhileHeld`, which the person asked to clone again.
    var heldOwners: Set<String> = []
    var allowedWhileHeld: Set<String> = []
    // Path to GitHub name for known repos whose folder has another name.
    var githubNames: [String: String] = [:]
    // Owners of every org row, enabled or not.
    var configuredOwners: Set<String> = []
}

struct CloneRun {
    let result: CloneStepResult
    // nil when a clone folder changed or vanished mid-run, so known repos and deletions must stay as they are.
    let bookkeeping: CloneBookkeeping?
    // No org clones this run, so only the orgs that sync were listed, for their marks.
    var marksOnly = false
}

// The part of a sync that runs before pulling: folder and access checks, then cloning new org repos.
@MainActor
struct CloneStep {
    let settings: () -> CloneStepSettings
    let folderExists: (URL) -> Bool
    let folderEntries: (URL) -> Set<String>
    // Every repo in the configured folders, with the owner its origin names.
    let localRepos: () async -> [RepoRef]
    // The repos a sync would pull.
    let syncedRepos: () -> [RepoRef]
    let checkAccess: (RepoRef) async -> AccessState
    let readToken: () async -> String?
    let loginRejected: () -> Void
    let makeCoordinator: (_ token: String) -> CloneCoordinator
    let log: (String) -> Void

    // A folder macOS won't let the app list counts as not there, so nothing in it is cloned again or read as deleted.
    nonisolated static func folderIsReadable(_ url: URL) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
    }

    nonisolated static func directoryExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func preflight() async -> Preflight {
        let current = settings()
        guard current.folders.contains(where: { folderExists(Self.url($0)) }) else { return .folderMissing }
        let picks = OrgAccess.repoPerGroup(syncedRepos(), orgs: current.orgs)
        guard !picks.isEmpty else { return .nothingToCheck }
        var states: [Int: AccessState] = [:]
        await withTaskGroup(of: (Int, AccessState).self) { group in
            for (index, pick) in picks.enumerated() { group.addTask { (index, await checkAccess(pick.repo)) } }
            for await (index, state) in group { states[index] = state }
        }
        let checks = picks.enumerated().map { index, pick in
            AccessCheck(group: pick.group, repo: pick.repo, state: states[index] ?? .unknown)
        }
        return .checked(AccessReport(orgs: Set(current.orgs.map { $0.lowercased() }), checks: checks))
    }

    func cloneNewRepos(
        access: AccessReport? = nil, onStart: () -> Void = {}, progress: @escaping (Int, Int) -> Void = { _, _ in }
    ) async -> CloneRun? {
        let initial = settings()
        // A failed access check or a missing folder skips the org, so it neither clones nor counts its repos as deleted.
        let targets = initial.targets.filter { target in
            if access?.blocks(org: target.owner) == true {
                log("Didn't clone for \(target.owner): its access check failed")
                return false
            }
            let exists = folderExists(Self.url(target.folderPath))
            if !exists { log("Didn't clone for \(target.owner): its folder \(target.folderPath) is missing") }
            return exists
        }
        guard !targets.isEmpty || !initial.markOnly.isEmpty, let token = await readToken() else { return nil }
        var seen = Set<String>()
        let leftFolders = targets.flatMap(\.leftIn).filter { folderExists(Self.url($0)) }
        let folders = (targets.map(\.folderPath) + leftFolders).filter { seen.insert(RepoPaths.key($0)).inserted }
        let disk = CloneDisk(
            entries: Dictionary(uniqueKeysWithValues: folders.map { ($0, folderEntries(Self.url($0))) }),
            repos: await localRepos(),
            resolvedOwners: initial.resolvedOwners,
            unread: initial.folders.filter { !folderExists(Self.url($0)) },
            lastSeen: initial.lastSeen
        )

        // A known repo that's gone counts under its GitHub name too, so a deleted folder that had another name is asked about, not cloned.
        let aliases = GitHubNames.aliases(initial.githubNames, known: initial.known, present: disk.entryPaths(in: folders))
        let excludedAliases = aliases.filter { RepoPaths.contains(initial.exclusions, $0.value) }.keys
        onStart()
        let result = await makeCoordinator(token).run(
            targets: targets, markOnly: initial.markOnly, disk: disk, known: initial.known.map { RepoPaths.union($0, aliases.keys) },
            excluded: RepoPaths.union(initial.exclusions, excludedAliases), holding: initial.heldOwners, allowed: initial.allowedWhileHeld,
            configured: initial.configuredOwners, progress: progress
        )

        if result.tokenRevoked {
            log("GitHub rejected gh's login, so new repos weren't cloned")
            loginRejected()
            return CloneRun(result: result, bookkeeping: nil)
        }
        if !result.held.isEmpty {
            let count = result.held.count == 1 ? "1 new repo" : "\(result.held.count) new repos"
            log("Didn't clone \(count) until repos are chosen again: \(result.held.joined(separator: ", "))")
        }
        if !result.waitingOnLookup.isEmpty {
            log("Didn't clone \(result.waitingOnLookup.joined(separator: ", ")) yet: GitHub didn't answer whether a repo from the same organization was renamed")
        }
        if !result.cloned.isEmpty { log("Cloned \(result.cloned.count) new repos: \(result.cloned.joined(separator: ", "))") }
        for failure in result.failed {
            // An org's listing failure carries no path and says what failed itself; nothing was cloned or tried.
            let listing = failure.path == nil && result.listingProblems[failure.name.lowercased()] != nil
            log(listing ? "\(failure.name): \(failure.reason)" : "Clone failed for \(failure.name): \(failure.reason)")
        }
        for failure in result.markListingFailures { log("Couldn't check for archived repos in \(failure)") }
        guard !targets.isEmpty else { return CloneRun(result: result, bookkeeping: nil, marksOnly: true) }

        let current = settings()
        guard current.targets == initial.targets, folders.allSatisfy({ folderExists(Self.url($0)) }) else {
            log("A repos folder changed or went missing while cloning, so deleted repos weren't checked")
            return CloneRun(result: result, bookkeeping: nil)
        }
        let listedOwners = Set(result.listings.keys.map { $0.lowercased() })
        let unlistedFolders = Set(initial.targets.filter { !listedOwners.contains($0.owner.lowercased()) }.flatMap { [$0.folderPath] + $0.leftIn })
        let bookkeeping = CloneBookkeeping.apply(
            result: result, present: disk.entryPaths(in: folders), known: current.known, exclusions: current.exclusions, pending: current.pending,
            unlistedFolders: unlistedFolders, aliases: aliases
        )
        return CloneRun(result: result, bookkeeping: bookkeeping)
    }

    private static func url(_ folder: String) -> URL {
        URL(fileURLWithPath: folder)
    }
}
