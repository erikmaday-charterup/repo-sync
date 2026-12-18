import AppKit
import Foundation
import XCTest
@testable import RepoSync

// A throwaway sandbox for driving a real AppModel: orgs on the stand-in GitHub, folders of clones and a settings suite of its own.
@MainActor
final class SandboxWorld {
    let root: URL
    let settings: TestDefaults
    private let previousEnvironment: [String: String]
    private var models: [AppModel] = []

    var defaults: UserDefaults { settings.defaults }
    var support: URL { root.appendingPathComponent("support", isDirectory: true) }

    // In the package's .build folder, unless a test asks for the temp folder, whose real path is under /private.
    private static let buildBase = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/end-to-end", isDirectory: true)
    private let base: URL

    init(inTemporaryFolder: Bool = false) throws {
        base = inTemporaryFolder
            ? FileManager.default.temporaryDirectory.appendingPathComponent("RepoSyncEndToEnd", isDirectory: true) : Self.buildBase
        let made = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        // FolderScope compares real paths, so the root is one even when the checkout's path goes through a symlink.
        guard let real = realpath(made.path, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        settings = TestDefaults("AppModelEndToEnd")
        previousEnvironment = Git.environment
        Git.environment = SandboxGitHub.gitEnvironment(previousEnvironment, root: root)
    }

    func folder(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func path(_ relative: String) -> String {
        root.appendingPathComponent(relative, isDirectory: true).path
    }

    func makeOrigin(_ org: String, _ name: String, archived: Bool = false) throws {
        let seed = try folder("seeds/\(org)/\(name)")
        try git(["init", "-q", "-b", "main"], in: seed)
        try git(["commit", "-q", "--allow-empty", "-m", "Start \(name)"], in: seed)
        try git(["clone", "-q", "--bare", seed.path, bare(org, name).path], in: root)
        if archived { archive(org, name) }
    }

    func archive(_ org: String, _ name: String) {
        FileManager.default.createFile(atPath: bare(org, name).appendingPathComponent(SandboxGitHub.archivedMarker).path, contents: nil)
    }

    // GitHub still answers a renamed repo's old name, so a link under it leads to the moved bare repo.
    func renameOrigin(_ org: String, _ name: String, to newName: String) throws {
        try relink(bare(org, name), to: bare(org, newName))
    }

    // GitHub redirects a transferred repo's old URL, so a link under the old org leads to the moved bare repo.
    func moveOrigin(_ org: String, _ name: String, to newOrg: String) throws {
        try FileManager.default.createDirectory(at: SandboxGitHub.origins(in: root).appendingPathComponent(newOrg), withIntermediateDirectories: true)
        try relink(bare(org, name), to: bare(newOrg, name))
    }

    // The stand-in GitHub lists it among the repo's pull requests, for the branch it came from.
    func recordPullRequest(
        _ org: String, _ name: String, number: Int, head branch: String, headSHA: String, state: PullRequestRef.State, base: String = "main"
    ) throws {
        let file = bare(org, name).resolvingSymlinksInPath().appendingPathComponent(SandboxGitHub.pullsFileName)
        var pulls = (FileManager.default.contents(atPath: file.path).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]) ?? []
        pulls.append([
            "number": number, "state": state == .open ? "open" : "closed", "merged_at": state == .merged ? "2026-12-01T00:00:00Z" : NSNull(),
            "head": ["ref": branch, "sha": headSHA], "base": ["ref": base],
        ])
        try JSONSerialization.data(withJSONObject: pulls, options: [.sortedKeys]).write(to: file)
    }

    // A move back lands where the first move left a link.
    private func relink(_ old: URL, to new: URL) throws {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: new.path)) != nil { try FileManager.default.removeItem(at: new) }
        try FileManager.default.moveItem(at: old, to: new)
        try FileManager.default.createSymbolicLink(at: old, withDestinationURL: new)
    }

    func bare(_ org: String, _ name: String) -> URL {
        SandboxGitHub.origins(in: root).appendingPathComponent(org).appendingPathComponent("\(name).git")
    }

    func leaveOrg(_ org: String) {
        let marker = SandboxGitHub.origins(in: root).appendingPathComponent(org).appendingPathComponent(SandboxGitHub.notMemberMarker)
        FileManager.default.createFile(atPath: marker.path, contents: nil)
    }

    // Clones whose folder name contains `marker` wait in git's post-checkout hook, written in full, until they're stopped.
    func holdClones(containing marker: String) throws {
        let template = try SlowClones.makeTemplate(in: root, marker: marker)
        Git.environment = SlowClones.environment(Git.environment, template: template)
    }

    func releaseClones() {
        Git.environment = SandboxGitHub.gitEnvironment(previousEnvironment, root: root)
    }

    // Listing the org's repos fails while everything else answers.
    func setListingDown(_ org: String, _ on: Bool) {
        let marker = SandboxGitHub.origins(in: root).appendingPathComponent(org).appendingPathComponent(SandboxGitHub.listingDownMarker)
        if on {
            FileManager.default.createFile(atPath: marker.path, contents: nil)
        } else {
            try? FileManager.default.removeItem(at: marker)
        }
    }

    // The network is down.
    func setOffline(_ on: Bool) {
        setMarker(SandboxGitHub.offlineMarker, on)
    }

    // The network is up, but GitHub doesn't answer.
    func setGitHubDown(_ on: Bool) {
        setMarker(SandboxGitHub.githubDownMarker, on)
    }

    // Every lookup of a single repo fails while listings still answer.
    func setLookupDown(_ on: Bool) {
        setMarker(SandboxGitHub.lookupDownMarker, on)
    }

    // Pull request lookups time out while the rest of GitHub answers.
    func setPullsUnreachable(_ on: Bool) {
        setMarker(SandboxGitHub.pullsUnreachableMarker, on)
    }

    // Pull request lookups in the org need single sign-on approval.
    func requirePullsApproval(_ org: String) {
        let marker = SandboxGitHub.origins(in: root).appendingPathComponent(org).appendingPathComponent(SandboxGitHub.pullsNeedApprovalMarker)
        FileManager.default.createFile(atPath: marker.path, contents: nil)
    }

    // gh has no saved login.
    func setSignedOut(_ on: Bool) {
        setMarker(SandboxGitHub.signedOutMarker, on)
    }

    var pullRequestLookups: Int { pullRequestURLs.count }

    // The address of each pull request lookup the stand-in GitHub received.
    var pullRequestURLs: [String] {
        let folder = root.appendingPathComponent(SandboxGitHub.pullsRequestsFolderName)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    // What GitHub's GraphQL search for your pull requests answers with.
    func setPulls(_ json: String) throws {
        try writeGitHubAnswer(SandboxGitHub.pullsAnswerName, json)
    }

    // What GitHub's GraphQL lookup of merged or closed pull requests answers with.
    func setPullOutcomes(_ json: String) throws {
        try writeGitHubAnswer(SandboxGitHub.pullOutcomesAnswerName, json)
    }

    private func writeGitHubAnswer(_ name: String, _ json: String) throws {
        let folder = try folder(SandboxGitHub.githubFolderName)
        try Data(json.utf8).write(to: folder.appendingPathComponent(name))
    }

    // The query of each GraphQL request the stand-in GitHub received.
    var graphQLQueries: [String] {
        let folder = root.appendingPathComponent(SandboxGitHub.graphQLRequestsFolderName)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    // GraphQL requests of this kind (`SandboxGitHub.heldSearch` or `heldOutcomes`) wait until it's nil.
    func holdGraphQL(_ kind: String?) {
        setMarker(SandboxGitHub.graphQLHeldMarker, kind != nil, contents: kind ?? "")
    }

    var pullOutcomeLookups: Int { graphQLQueries.filter { $0 == PullQuery.outcomesQuery }.count }

    // GitHub's API answers with an HTTP status ("500", "401") asks for single sign-on ("sso") or for fewer requests ("rate-limited"); nil answers normally.
    func setGitHubError(_ answer: String?) {
        setMarker(SandboxGitHub.githubErrorMarker, answer != nil, contents: answer ?? "")
    }

    private func setMarker(_ name: String, _ on: Bool, contents: String = "") {
        let marker = root.appendingPathComponent(name)
        if on {
            FileManager.default.createFile(atPath: marker.path, contents: Data(contents.utf8))
        } else {
            try? FileManager.default.removeItem(at: marker)
        }
    }

    func advanceOrigin(_ org: String, _ name: String) throws {
        let seed = root.appendingPathComponent("seeds/\(org)/\(name)")
        let bare = SandboxGitHub.origins(in: root).appendingPathComponent(org).appendingPathComponent("\(name).git")
        try git(["commit", "-q", "--allow-empty", "-m", "Change \(name)"], in: seed)
        try git(["push", "-q", bare.path, "main"], in: seed)
    }

    // The clone's origin is a github.com URL, which the sandbox's git environment sends to the stand-in GitHub.
    @discardableResult
    func clone(_ org: String, _ name: String, into relativeFolder: String) throws -> URL {
        let destination = try folder(relativeFolder).appendingPathComponent(name, isDirectory: true)
        try git(["clone", "-q", "https://github.com/\(org)/\(name).git", destination.path], in: root)
        return destination
    }

    // A repo whose origin isn't in any org on the stand-in GitHub, like a personal one.
    func makePersonalRepo(_ owner: String, _ name: String, in relativeFolder: String) throws {
        let repo = try folder("\(relativeFolder)/\(name)")
        try git(["init", "-q", "-b", "main"], in: repo)
        try git(["commit", "-q", "--allow-empty", "-m", "Start \(name)"], in: repo)
        try git(["remote", "add", "origin", "https://github.com/\(owner)/\(name).git"], in: repo)
    }

    enum OriginMerge { case none, mergeCommit, squash }

    // Merges inside a scratch clone of the origin, so the clone only learns of it through the fetch.
    @discardableResult
    func makeBranchDeletedOnGitHub(_ branch: String, in clone: URL, org: String, name: String, merged: OriginMerge) throws -> String {
        let file = branch.replacingOccurrences(of: "/", with: "-") + ".txt"
        try git(["switch", "-q", "-c", branch, "main"], in: clone)
        try Data(branch.utf8).write(to: clone.appendingPathComponent(file))
        try git(["add", file], in: clone)
        try git(["commit", "-q", "-m", "Work on \(branch)"], in: clone)
        try git(["push", "-q", "-u", "origin", branch], in: clone)
        let tip = try git(["rev-parse", "HEAD"], in: clone).trimmingCharacters(in: .whitespacesAndNewlines)
        try git(["switch", "-q", "main"], in: clone)
        let scratch = try folder("scratch/\(UUID().uuidString)")
        try git(["clone", "-q", bare(org, name).path, scratch.path], in: root)
        switch merged {
        case .none: break
        case .mergeCommit:
            try git(["merge", "-q", "--no-ff", "-m", "Merge \(branch)", "origin/\(branch)"], in: scratch)
        case .squash:
            try git(["merge", "-q", "--squash", "origin/\(branch)"], in: scratch)
            try git(["commit", "-q", "-m", "Squash \(branch)"], in: scratch)
        }
        if merged != .none { try git(["push", "-q", "origin", "main"], in: scratch) }
        try git(["push", "-q", "origin", "--delete", branch], in: scratch)
        try git(["fetch", "-q", "--prune", "origin"], in: clone)
        return tip
    }

    func entries(in relativeFolder: String) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: path(relativeFolder))) ?? [])
    }

    func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: path(relative))
    }

    // The app writes state.json as soon as it has sources, so an install with saved sources has one, with nothing listed yet.
    func save(_ sources: RepoSources) {
        SourcesStorage.save(sources, defaults: defaults)
        let state = support.appendingPathComponent("state.json")
        guard !FileManager.default.fileExists(atPath: state.path) else { return }
        let legacy = LegacyMirror.of(sources: sources, lastFolder: nil, exclusions: [], knownPaths: nil, pendingDeletionPaths: [], syncedPaths: [])
        let saved = PersistedState.saving(
            lastSync: nil, statuses: [], access: .unknown, accessChecked: nil, knownPaths: nil, pendingDeletionPaths: [], legacy: legacy, resolvedOwners: [:]
        )
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: state)
    }

    // The support folder is made first, as make-sandbox.sh does, so the launch keeps the settings seeded here.
    // No real tick, sleep or wake reaches the model; a test that needs one calls timerTicked or macDidWake.
    func launch(
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        cloneRepo: @escaping (GitHubRepo, URL) async -> CloneOutcome = { await Cloner.clone($0, into: $1) },
        moveRepo: @escaping (MoveItem, URL) async -> MoveOutcome = { await RepoMover.move($0, to: $1) },
        syncRepo: @escaping (RepoRef) async -> SyncResult = { await SyncEngine.sync($0) },
        probeAccess: ((RepoRef) async -> AccessState)? = nil,
        awakeTime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        isDisplayAwake: @escaping () -> Bool = { true },
        notifier: Notifier = .silent,
        firstNetworkReport: (() async -> Void)? = nil,
        onCreate: (AppModel) -> Void = { _ in }
    ) async throws -> AppModel {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        // Checks after wake or a network return run at once, so none is left waiting on the real clock after a test.
        let model = AppModel(
            mode: .sandbox(root: root), sandboxSettingsSuite: settings.name, wait: { _ in }, openURL: openURL, cloneRepo: cloneRepo, moveRepo: moveRepo,
            syncRepo: syncRepo, probeAccess: probeAccess, awakeTime: awakeTime, isDisplayAwake: isDisplayAwake, notifier: notifier, locateApp: { _ in nil },
            watchesSystem: false, firstNetworkReport: firstNetworkReport
        )
        onCreate(model)
        return await started(model)
    }

    // Built the way the app builds its model, with every default.
    func launchAsTheAppDoes() async throws -> AppModel {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return await started(AppModel(mode: .sandbox(root: root), sandboxSettingsSuite: settings.name))
    }

    private func started(_ model: AppModel) async -> AppModel {
        models.append(model)
        await model.startup?.value
        await settle(model)
        return model
    }

    // Waits for the sync in flight and any follow-up it starts.
    func settle(_ model: AppModel) async {
        while let sync = model.syncTask {
            await sync.value
            if model.syncTask == sync { break }
        }
        await model.pullRound?.value
    }

    @discardableResult
    func git(_ arguments: [String], in directory: URL) throws -> String {
        try TestRepos.runGit(arguments, in: directory, environment: Git.environment)
    }

    // The root goes before the real git environment comes back, so nothing still running can reach a repo with it.
    func cleanup() async {
        holdGraphQL(nil)
        for model in models {
            model.stopWatchingSystem()
            model.discoveryTask?.cancel()
            await model.discoveryTask?.value
            await settle(model)
        }
        models.removeAll()
        try? FileManager.default.removeItem(at: root)
        rmdir(base.path)
        Git.environment = previousEnvironment
        settings.remove()
    }
}
