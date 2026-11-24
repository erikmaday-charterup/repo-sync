import Foundation

enum Preflight: Equatable {
    case folderMissing
    case nothingToCheck
    case checked(AccessState)
}

struct CloneStepSettings {
    let folder: URL?
    let targets: [OrgFolder]
    // Paths, like `exclusions` and `pending`.
    let known: Set<String>?
    let exclusions: Set<String>
    let pending: [String]
    let resolvedOwners: [String: String]
}

struct CloneRun {
    let result: CloneStepResult
    // nil when a clone folder changed or vanished mid-run, so known repos and deletions must stay as they are.
    let bookkeeping: CloneBookkeeping?
}

// The part of a sync that runs before pulling: folder and access checks, then cloning new org repos.
@MainActor
struct CloneStep {
    let settings: () -> CloneStepSettings
    let folderExists: (URL) -> Bool
    let folderEntries: (URL) -> Set<String>
    // Every repo in the configured folders, with the owner its origin names.
    let localRepos: () async -> [RepoRef]
    let checkAccess: () async -> AccessState?
    let readToken: () async -> String?
    let loginRejected: () -> Void
    let makeCoordinator: (_ token: String) -> CloneCoordinator
    let log: (String) -> Void

    nonisolated static func directoryExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func preflight() async -> Preflight {
        guard let folder = settings().folder, folderExists(folder) else { return .folderMissing }
        guard let state = await checkAccess() else { return .nothingToCheck }
        return .checked(state)
    }

    func cloneNewRepos(onStart: () -> Void = {}, progress: @escaping (Int, Int) -> Void = { _, _ in }) async -> CloneRun? {
        let initial = settings()
        // A missing folder was moved or unmounted, so its org neither clones nor counts its repos as deleted.
        let targets = initial.targets.filter { target in
            let exists = folderExists(Self.url(target.folderPath))
            if !exists { log("Didn't clone for \(target.owner): its folder \(target.folderPath) is missing") }
            return exists
        }
        guard !targets.isEmpty, let token = await readToken() else { return nil }
        var seen = Set<String>()
        let folders = targets.map(\.folderPath).filter { seen.insert(RepoPaths.key($0)).inserted }
        let disk = CloneDisk(
            entries: Dictionary(uniqueKeysWithValues: folders.map { ($0, folderEntries(Self.url($0))) }),
            repos: await localRepos(),
            resolvedOwners: initial.resolvedOwners
        )

        onStart()
        let result = await makeCoordinator(token).run(
            targets: targets, disk: disk, known: initial.known, excluded: initial.exclusions, progress: progress
        )

        if result.tokenRevoked {
            log("GitHub rejected gh's login, so new repos weren't cloned")
            loginRejected()
            return CloneRun(result: result, bookkeeping: nil)
        }
        if !result.cloned.isEmpty { log("Cloned \(result.cloned.count) new repos: \(result.cloned.joined(separator: ", "))") }
        for failure in result.failed { log("Clone failed for \(failure.name): \(failure.reason)") }

        let current = settings()
        guard current.targets == initial.targets, folders.allSatisfy({ folderExists(Self.url($0)) }) else {
            log("A repos folder changed or went missing while cloning, so deleted repos weren't checked")
            return CloneRun(result: result, bookkeeping: nil)
        }
        let bookkeeping = CloneBookkeeping.apply(
            result: result, present: disk.entryPaths(in: folders), known: current.known, exclusions: current.exclusions, pending: current.pending
        )
        return CloneRun(result: result, bookkeeping: bookkeeping)
    }

    private static func url(_ folder: String) -> URL {
        URL(fileURLWithPath: folder)
    }
}
