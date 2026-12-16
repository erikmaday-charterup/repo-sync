import AppKit
import Foundation

@MainActor
extension AppModel {
    var defaultFolder: String {
        firstFolder ?? onboardingHome.appendingPathComponent(OnboardingModel.defaultFolderName, isDirectory: true).path
    }

    // Only reads: what memberships say is shown on the rows and never changes what clones.
    func loadMemberships() async {
        guard !isPreview, setup?.isReady == true else { return }
        membershipLoads += 1
        isLoadingMemberships = true
        defer {
            membershipLoads -= 1
            isLoadingMemberships = membershipLoads > 0
        }
        guard let client = await githubClient() else { return }
        do {
            let loaded = try await client.organizationsNamingHidden()
            let checked = await checkOrganizations(notIn: loaded, client: client)
            // Together, so a row never reads as an organization you left before it's known not to be one.
            memberships = loaded
            notOrganizations = checked.reduce(notOrganizations) { owners, check in
                check.isOrganization.map { NotOrganizations.noting(check.owner, isOrganization: $0, in: owners) } ?? owners
            }
            // Members' orgs and confirmed ones are organizations, so a later 404 for one means it was renamed or deleted.
            let confirmed = Set((loaded.all + checked.filter { $0.isOrganization == true }.map(\.owner)).map { $0.lowercased() })
            if !confirmed.isSubset(of: listedOwners) {
                listedOwners.formUnion(confirmed)
                saveState()
            }
        } catch GitHubError.unauthorized {
            githubRejectedLogin()
        } catch {
            log("Couldn't list your GitHub organizations: \(Self.describe(error))")
        }
    }

    // A ticked owner you're not a member of may be a user account, which has no organization repos to clone or choose.
    // nil where GitHub didn't answer either way.
    private func checkOrganizations(notIn memberships: Memberships, client: GitHubClient) async -> [(owner: String, isOrganization: Bool?)] {
        let owners = sources.orgs.filter { $0.enabled && !memberships.contains($0.owner) }.map(\.owner)
        return await concurrentMap(owners, limit: Self.inspectionConcurrency) { owner in (owner, try? await client.isOrganization(owner)) }
    }

    func noteNotOrganization(_ owner: String) {
        notOrganizations = NotOrganizations.noting(owner, isOrganization: false, in: notOrganizations)
    }

    // Rows say nothing about memberships until What's new has been decided, or won't be shown for these memberships.
    // Previews draw Settings as it looks afterwards.
    var judgesMemberships: Bool {
        isPreview || whatsNewShown || !WhatsNew.hasSeveral(memberships?.all ?? [])
    }

    func stopCloning(_ owner: String) {
        sources = OrganizationRows.stoppingCloning(owner, in: sources)
    }

    func setTicked(_ row: OrgRow, _ ticked: Bool) {
        sources = ticked ? OrganizationRows.ticking(row, in: sources) : OrganizationRows.unticking(row.owner, in: sources)
    }

    func setOtherRepos(enabled: Bool, folder: String) {
        sources = OrganizationRows.settingOther(enabled: enabled, folder: folder, in: sources)
    }

    // A ticked org with repos outside the new folder asks first; anything else changes right away. Returns the planning, if any.
    @discardableResult
    func changeFolder(of owner: String, to folder: String) -> Task<Void, Never>? {
        guard folderAllowed(folder) else { return nil }
        guard OrganizationRows.needsMovePlan(owner: owner, to: folder, in: sources) else {
            cancelPlanning()
            changeFolderInPlace(of: owner, to: folder)
            return nil
        }
        return planMove(of: owner, to: folder, changesFolder: true) { [self] in changeFolderInPlace(of: owner, to: folder) }
    }

    // Offers to move a ticked org's repos out of the folders it left and into its own; a "Leave them" earlier can be revisited.
    @discardableResult
    func moveLeftRepos(of owner: String) -> Task<Void, Never>? {
        guard let org = sources.orgs.first(where: { $0.id == owner.lowercased() }), org.enabled else { return nil }
        return planMove(of: org.owner, to: org.folderPath, from: OrganizationRows.leftFolders(of: org), changesFolder: false) {}
    }

    // `from` limits the plan to those folders; nothingToMove runs when the plan finds none of the org's repos outside the folder.
    private func planMove(
        of owner: String, to folder: String, from: [String]? = nil, changesFolder: Bool, nothingToMove: @escaping () -> Void
    ) -> Task<Void, Never> {
        cancelPlanning()
        let planning = Task {
            let plan = await movePlan(for: owner, to: folder, from: from)
            guard !Task.isCancelled else { return }
            planningMove = nil
            guard !plan.moving.isEmpty || !plan.staying.isEmpty else { return nothingToMove() }
            pendingMove = PendingMove(plan: plan, changesFolder: changesFolder)
            pane = .moveRepos(org: owner)
        }
        planningMove = MovePlanning(owner: owner, folder: folder)
        planningTask = planning
        return planning
    }

    // The folder stays as it was.
    func cancelPlanning() {
        planningTask?.cancel()
        planningMove = nil
    }

    func reposLeft(of owner: String) -> LeftRepos? {
        leftRepos[owner.lowercased()]
    }

    // Worked out after each scan, since it reads the disk.
    func updateLeftRepos(
        existingNames: (String) -> Set<String> = { folderEntries(in: URL(fileURLWithPath: $0, isDirectory: true)) },
        sameVolume: (String, String) -> Bool = RepoMover.sameVolume
    ) {
        var left: [String: LeftRepos] = [:]
        for org in sources.orgs {
            left[org.id] = OrganizationRows.reposLeft(
                of: org.owner, in: sources, repos: repos, existingNames: existingNames(org.folderPath), sameVolume: sameVolume
            )
        }
        leftRepos = left
    }

    func movePlan(for owner: String, to folder: String) async -> MovePlan {
        await movePlan(for: owner, to: folder, from: nil)
    }

    // This org's repos in the configured folders, or only in `from`, that would move to the folder.
    func movePlan(for owner: String, to folder: String, from: [String]?) async -> MovePlan {
        let repos = await SyncEngine.scan(folders: from ?? sources.folders, resolvedOwners: resolvedOwners, configured: sources.configuredOwners).filter {
            $0.owner.caseInsensitiveCompare(owner) == .orderedSame
        }
        return await Self.movePlan(org: owner, repos: repos, to: folder)
    }

    func setFolder(of owner: String, to folder: String) {
        guard folderAllowed(folder) else { return }
        let current = sources.orgs.first { $0.id == owner.lowercased() }?.folderPath
        guard current.map({ RepoPaths.key($0) != RepoPaths.key(folder) }) ?? true else { return }
        changeFolderInPlace(of: owner, to: folder)
    }

    // Exclusions, gone repos and pending deletions go along, and the old folders are kept until nothing of the org is in them.
    private func changeFolderInPlace(of owner: String, to folder: String) {
        adopt(FolderChange.carrying(
            from: OrganizationRows.oldFolders(of: owner, in: sources), to: folder, state: pathState, entries: Self.readableEntries,
            sharedFolders: OrganizationRows.foldersUsed(byOthersThan: owner, in: sources)
        ))
        sources = OrganizationRows.changingFolder(of: owner, to: folder, in: sources)
        saveState()
    }

    private nonisolated static func readableEntries(in folder: String) -> Set<String>? {
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        return CloneStep.folderIsReadable(url) ? folderEntries(in: url) : nil
    }

    // The org's listing says which names in the folder were its own; without it every name is carried, which never clones.
    @discardableResult
    func forgetLeftFolder(_ folder: String, of owner: String) -> Task<Void, Never> {
        Task {
            let listed = await listedNames(of: owner)
            let forgotten = LeftFolders.forgetting(folder, of: owner, in: sources, state: pathState, listed: listed)
            adopt(forgotten.state)
            sources = forgotten.sources
            saveState()
            requestSync()
        }
    }

    private func listedNames(of owner: String) async -> Set<String>? {
        guard !isPreview, let client = await githubClient(), let repos = try? await client.repos(org: owner) else { return nil }
        return Set(repos.map(\.name))
    }

    func removeOrg(_ owner: String) {
        sources = OrganizationRows.removing(owner, in: sources)
    }

    private nonisolated static func movePlan(org: String, repos: [RepoRef], to folder: String) async -> MovePlan {
        var blocked: [String: String] = [:]
        var inside: [String: Int] = [:]
        for repo in repos {
            if let reason = await RepoMover.blocker(for: repo) { blocked[repo.url.path] = reason }
            inside[repo.url.path] = await RepoMover.worktreesInside(repo)
        }
        return MovePlanner.plan(
            org: org, repos: repos, to: folder, existingNames: folderEntries(in: URL(fileURLWithPath: folder, isDirectory: true)),
            sameVolume: RepoMover.sameVolume, worktreesInside: inside, blocked: blocked
        )
    }

    func leaveRepos() {
        guard let move = pendingMove else { return }
        pendingMove = nil
        leave(move.plan)
        pane = .main
    }

    @discardableResult
    func moveRepos() -> Task<Void, Never>? {
        guard let move = pendingMove else { return nil }
        pendingMove = nil
        return self.move(move.plan)
    }

    // The org's folder changes and the repos stay where they are, still syncing for it.
    func leave(_ plan: MovePlan) {
        setFolder(of: plan.org, to: plan.to)
        sources = OrganizationRows.keepingLeft(plan.from, of: plan.org, in: sources)
        saveState()
    }

    // nil when the move couldn't start, like while a sync runs.
    @discardableResult
    func move(_ plan: MovePlan) -> Task<Void, Never>? {
        let total = plan.moving.count
        let destination = URL(fileURLWithPath: plan.to, isDirectory: true)
        return runAction(total: total, moving: Set(plan.moving.map(\.repo.url.path))) { [self] in
            var done = 0
            // In a task of its own, so Quit can let the repo being moved finish and start no more.
            let moving = Task {
                await MoveRunner.run(
                    plan,
                    commitIntent: { leave(plan) },
                    move: { await moveRepo($0, destination) },
                    record: { result in
                        if case .failed(let reason) = result.outcome { log("Couldn't move \(result.item.repo.url.path): \(reason)") }
                        adopt(MoveBookkeeping.applying([result], to: pathState))
                        saveState()
                        followMove(result)
                        done += 1
                        advanceActionProgress(done: done, total: total)
                    }
                )
            }
            moveTask = moving
            let results = await moving.value
            moveTask = nil
            saveState()
            // The gate holds both until the move ends: the repos are scanned again where they are now, then synced.
            _ = actionGate.requestDiscovery(isActing: true)
            syncNow(trigger: .manual)
            let summary = MoveSummary.text(plan: plan, results: results)
            return (summary.text, summary.failed)
        }
    }

    private var pathState: MovePathState {
        MovePathState(
            statuses: statuses, knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths, exclusions: exclusions,
            resolvedOwners: resolvedOwners, githubNames: githubNames, archivedPaths: archivedPaths
        )
    }

    private func adopt(_ state: MovePathState) {
        statuses = state.statuses
        knownPaths = state.knownPaths
        pendingDeletionPaths = state.pendingDeletionPaths
        if state.exclusions != exclusions { exclusions = state.exclusions }
        resolvedOwners = state.resolvedOwners
        githubNames = state.githubNames
        archivedPaths = state.archivedPaths
    }

    func usesHTTPS(owner: String) -> Bool {
        repos.contains { $0.owner.caseInsensitiveCompare(owner) == .orderedSame && $0.usesHTTPS }
    }

    // Picking a folder in the open panel is the person granting it, so it may be read from then on.
    func pickFolder(message: String, startingAt start: URL?) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = message
        if let start { panel.directoryURL = start }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return pickedFolder(url)
    }

    // What the open panel picked, refused when a sandbox run picks a folder outside its sandbox folder.
    func pickedFolder(_ url: URL) -> String? {
        folderAllowed(url.path) ? url.path : nil
    }

    private func folderAllowed(_ folder: String) -> Bool {
        guard mode.allowsFolder(folder) else {
            log("Sandbox: refused \(folder), which is outside the sandbox folder")
            return false
        }
        return true
    }
}
