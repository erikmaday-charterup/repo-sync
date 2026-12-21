import AppKit
import SwiftUI

// `RepoSync --sync-once <folder>` syncs once without the menu bar and prints each repo's result.
// `RepoSync --render-preview <dir> [state.json]` draws the panel, settings and onboarding steps to PNGs in light and dark.
enum Headless {
    @MainActor
    static func renderPreviewIfRequested() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--render-preview"), args.indices.contains(flag + 1) else { return }
        let outDir = URL(fileURLWithPath: args[flag + 1])
        let model = AppModel(mode: .preview)
        NSApplication.shared.applicationIconImage = NSImage(contentsOfFile: "Resources/AppIcon.icns")
        DisplayHome.path = sampleHome.path
        model.showPreviewSetup(readySetup, login: "jdoe")
        if args.indices.contains(flag + 2) {
            model.loadPreviewState(from: URL(fileURLWithPath: args[flag + 2]))
            model.loadPreviewHistory(sampleHistory())
        }
        RunLoop.main.run(until: Date().addingTimeInterval(4))
        showMenuSample(model)
        model.showPreviewOrganizations(OrganizationSample().plain, memberships: nil, problems: [:], repoCount: 86)

        let panes: [(String, Pane)] = [("main", .main)]

        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (name, pane) in panes {
                model.pane = pane
                snapshot(MenuPanel().environmentObject(model), appearance: appearance,
                         to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
            }
            let history = model.history
            model.loadPreviewHistory(sampleHistory())
            for (name, scope) in [("history", RepoScope.history), ("settings", .settings)] {
                snapshot(ReposView(scope: scope).windowPreview().environmentObject(model), appearance: appearance,
                         to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
            }
            model.loadPreviewHistory(history)
            model.pane = .main
            model.showPreviewProgress(done: 39, total: 78)
            snapshot(MenuPanel().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("syncing-\(suffix).png"))
            model.showPreviewProgress(done: 21, total: 74, cloning: true)
            snapshot(MenuPanel().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("cloning-\(suffix).png"))
            model.showPreviewProgress(done: 39, total: 78)
            snapshot(ReposView().windowPreview().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("repos-\(suffix).png"))
            renderProblems(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderOrganizations(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderActions(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderRepeatedNames(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderGitHubChanges(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderCleanUp(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderLocalWork(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderPullRequests(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderOnboarding(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
        }
        // Last, so the renders above draw from the same state as before these were added.
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            renderHiddenStates(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderRecovery(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderCloneStop(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderCloneHold(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderEveryBanner(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderAllGood(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderHolds(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderSingleSync(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderKeyboardRow(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            snapshot(MenuBarIconSheet(), appearance: appearance, to: outDir.appendingPathComponent("menu-bar-icon-\(suffix).png"))
        }
        exit(0)
    }

    @MainActor
    private static func renderProblems(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render(_ name: String, _ pane: Pane = .main) {
            model.pane = pane
            snapshot(MenuPanel().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        func renderSettings(_ name: String) {
            snapshot(SettingsPage().pagePreview().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let access = model.access
        model.showPreviewIdle()
        model.showPreviewAccess(.refused(detail: "Authentication failed"))
        render("main-refused")
        renderSettings("settings-refused")
        model.showPreviewAccess(.refused(detail: "Authentication failed"), checked: Date().addingTimeInterval(-240))
        renderSettings("settings-refused-checked")
        model.showPreviewUnreachable(lastSync: Date().addingTimeInterval(-3600), attempt: Date().addingTimeInterval(-240), networkUp: true, tries: 3)
        model.showPreviewAccess(model.access, checked: Date().addingTimeInterval(-240))
        renderSettings("settings-unreachable-checked")
        model.showPreviewOnline(lastSync: Date().addingTimeInterval(-240))
        model.showPreviewAccess(.refused(detail: "Authentication failed"))
        model.showPreviewSetup(SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true, ghSignedIn: true), login: nil)
        render("main-git-login-refused")
        renderSettings("settings-git-login-missing")
        model.showPreviewAccess(access)
        model.showPreviewSetup(SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true), login: nil)
        render("main-gh-signed-out")
        renderSettings("settings-gh-signed-out")
        model.showPreviewAccess(.unreachable(detail: "Could not resolve host: github.com"))
        model.showPreviewNetworkPath(up: false)
        render("main-offline-gh-signed-out")
        model.showPreviewNetworkPath(up: true)
        model.showPreviewAccess(access)
        model.showPreviewSetup(SetupReport(gitVersion: "2.54", gitInstalled: true), login: nil)
        render("main-gh-missing")
        renderSettings("settings-gh-missing")
        model.showPreviewSetup(readySetup, login: "jo")
        renderSettings("settings-short-login")
        // GitHub logins run to 39 characters.
        model.showPreviewSetup(readySetup, login: "jdoe-acme-engineering-platform-tooling1")
        model.showPreviewAccess(access, checked: Date().addingTimeInterval(-240))
        renderSettings("settings-long-login")
        model.showPreviewSetup(readySetup, login: "jdoe")
        model.showPreviewAccess(access, folderMissing: true)
        render("main-folder-missing")
        let plain = OrganizationSample().plain
        model.showPreviewOrganizations(plain, memberships: nil, problems: [:], repoCount: 86, unreadableFolders: plain.folders)
        render("main-only-folder-unreadable")
        model.showPreviewOrganizations(plain, memberships: nil, problems: [:], repoCount: 86)
        model.showPreviewAccess(access)
        let release = Release(tag: "v1.1.0", htmlURL: URL(string: "https://github.com/\(Updater.owner)/\(Updater.repo)/releases/tag/v1.1.0")!, zipAssetID: 1)
        model.showPreviewUpdate(AppModel.AvailableUpdate(version: Version("1.1.0")!, release: release), failed: false)
        render("main-update-available")
        model.showPreviewUpdate(AppModel.AvailableUpdate(version: Version("1.1.0")!, release: release), failed: true)
        render("main-update-failed")
        model.showPreviewUpdate(nil, failed: false)
        model.showPreviewUpdated(Version("1.3.0"))
        render("main-updated")
        model.showPreviewUpdated(nil)
        model.showPreviewAppSettings(editors: Array(Editor.known.prefix(2)), updateCheck: .upToDate("1.1.2"), notifies: true)
        renderSettings("settings-app")
        model.showPreviewAppSettings(editors: [], updateCheck: .failed(UpdateCheckStatus.couldNotCheck(URLError(.timedOut))), refused: true)
        renderSettings("settings-app-refused")
        model.showPreviewAppSettings(editors: [], updateCheck: nil, notifiesUpdates: false, updatesRefused: true)
        renderSettings("settings-update-notifications-refused")
        model.showPreviewAppSettings(editors: [], updateCheck: nil)
        let statuses = model.statuses
        let code = RepoPaths.normalized("~/Code")
        model.showPreviewStatuses([
            RepoStatus(
                name: "analytics-pipelines", path: code + "/analytics-pipelines",
                outcome: .failed(reason: "Couldn't compare feature/quarterly-report with GitHub"),
                lastPulled: Date().addingTimeInterval(-11 * 24 * 3600), failingSince: Date().addingTimeInterval(-10 * 24 * 3600)
            ),
            RepoStatus(name: "api", path: code + "/api", outcome: .failed(reason: "Couldn't read main"), failingSince: Date().addingTimeInterval(-3600))
        ])
        render("main-failing-since")
        model.showPreviewStatuses(statuses)
        model.pane = .main
    }

    @MainActor
    private static func renderOrganizations(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let sample = OrganizationSample()
        model.showPreviewIdle()
        model.showPreviewOrganizations(sample.sources, memberships: sample.memberships, problems: sample.problems, repoCount: 117)
        render("settings-organizations", SettingsPage().pagePreview())
        model.showPreviewOrganizations(
            sample.withALeftFolder, memberships: sample.memberships,
            problems: ["acme-infrastructure": .ssoRequired(nil), "acme-sales": .accessRefused("Authentication failed")],
            repoCount: 117, missingFolders: [sample.folder("Work")],
            exclusions: [sample.folder("Code/docs"), sample.folder("Code/infra/docs"), sample.folder("Code/legacy-api")],
            unreadableFolders: [sample.folder("Desktop/Code")], goneOrganizations: ["acme-sales"]
        )
        render("settings-organizations-problems", SettingsPage().pagePreview())
        model.pane = .main
        render("main-folder-unreadable", MenuPanel())
        model.showPreviewOrganizations(
            sample.withALeftFolder, memberships: sample.memberships, problems: ["acme-infrastructure": .ssoRequired(nil)], repoCount: 117,
            missingFolders: [sample.folder("Work")]
        )
        render("main-org-notice", MenuPanel())
        model.showPreviewOrganizations(
            sample.withReposLeft, memberships: sample.memberships, problems: [:], repoCount: 117, repos: sample.reposLeftInWork,
            planning: MovePlanning(owner: "acme-infrastructure", folder: sample.folder("Work/infra"))
        )
        render("settings-organizations-planning-left", SettingsPage().pagePreview())
        model.showPreviewOrganizations(sample.sources, memberships: nil, problems: [:], repoCount: 117, repos: [], loadingMemberships: true)
        render("settings-organizations-loading", SettingsPage().pagePreview())
        model.showPreviewOrganizations(sample.withReposLeft, memberships: nil, problems: [:], repoCount: 117, repos: sample.reposLeftInWork)
        render("settings-organizations-incomplete", SettingsPage().pagePreview())
        let statuses = model.statuses
        model.showPreviewStatuses(sample.blockedStatuses, repos: sample.blockedRepos)
        model.pane = .main
        render("main-organizations-problems", MenuPanel())
        model.showPreviewStatuses(statuses)
        model.showPreviewOrganizations(sample.sources, memberships: sample.memberships, problems: [:], repoCount: 117)

        model.showPreviewMove(sample.move)
        render("move-repos", MoveReposPane(org: sample.move.plan.org).sheetPreview())
        render("move-repos-all", MoveReposPane(org: sample.move.plan.org, showsAll: true).sheetPreview())
        model.showPreviewMove(sample.smallMove)
        render("move-repos-few", MoveReposPane(org: sample.smallMove.plan.org).sheetPreview())
        model.showPreviewMove(sample.nothingMoves)
        render("move-repos-none", MoveReposPane(org: sample.nothingMoves.plan.org).sheetPreview())
        model.showPreviewMove(sample.leftBehind)
        render("move-repos-left-behind", MoveReposPane(org: sample.leftBehind.plan.org).sheetPreview())
        model.showPreviewMove(sample.smallMove)
        model.showPreviewProgress(done: 39, total: 78)
        render("move-repos-syncing", MoveReposPane(org: sample.smallMove.plan.org).sheetPreview())
        model.showPreviewIdle()

        let results = sample.move.plan.moving.map { MoveResult(item: $0, outcome: .moved(newPath: sample.folder("Code/infra/\($0.repo.name)"))) }
        showMenuSample(model, result: MoveSummary.text(plan: sample.move.plan, results: results).text)
        model.pane = .main
        render("main-moved", MenuPanel())
        showMenuSample(model)
        model.showPreviewResult(nil)
        render("main-finish-setup", FinishSetupPane().frame(width: Metric.menuWidth).menuSurface())
        model.showPreviewResult(Diagnostics.copied)
        render("main-finish-setup-result", FinishSetupPane().frame(width: Metric.menuWidth).menuSurface())
        showMenuSample(model)
        model.showPreviewOrganizations(sample.plain, memberships: nil, problems: [:], repoCount: 86)
        model.pane = .main
    }

    // Generic names only: the app is public, so previews never show real orgs or repos.
    private struct OrganizationSample {
        func folder(_ relative: String) -> String {
            sampleHome.appendingPathComponent(relative).path
        }

        var sources: RepoSources {
            RepoSources(
                orgs: [
                    OrgFolder(owner: "acme-engineering", folderPath: folder("Code"), enabled: true),
                    OrgFolder(owner: "acme-infrastructure", folderPath: folder("Code/infra"), enabled: true),
                    OrgFolder(owner: "acme-sales", folderPath: folder("Code"), enabled: true, clones: false),
                    OrgFolder(owner: "acme-data", folderPath: folder("Code"), enabled: false),
                    OrgFolder(owner: "jdoe", folderPath: folder("Code"), enabled: true, clones: false)
                ],
                other: OtherRepos(enabled: true, folderPath: folder("Desktop/Code"))
            )
        }

        var plain: RepoSources {
            RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: folder("Code")))
        }

        var withALeftFolder: RepoSources {
            let orgs = sources.orgs.map { org -> OrgFolder in
                var changed = org
                if org.owner == "acme-engineering" { changed.leftIn = [folder("Work")] }
                return changed
            }
            return RepoSources(orgs: orgs, other: sources.other)
        }

        let memberships = Memberships(
            logins: ["acme-engineering", "acme-infrastructure", "acme-sales", "acme-data", "acme-design", "acme-developer-experience-platform"],
            ssoHidden: ["acme-research"]
        )

        // acme-engineering left repos in ~/Work; acme-legacy, an organization you've left, still clones and offers to stop.
        var withReposLeft: RepoSources {
            let left = withALeftFolder
            let orgs = left.orgs + [OrgFolder(owner: "acme-legacy", folderPath: folder("Code"), enabled: true)]
            return RepoSources(orgs: orgs, other: left.other)
        }

        var reposLeftInWork: [RepoRef] {
            (1...13).map { String(format: "service-%02d", $0) }.map { name in
                RepoRef(name: name, url: URL(fileURLWithPath: folder("Work/\(name)"), isDirectory: true), owner: "acme-engineering", folder: folder("Work"))
            }
        }

        let problems: [String: OrgProblem] = ["acme-infrastructure": .ssoRequired(nil)]

        private var blockedNames: [String] {
            ["crm-sync", "lead-scoring", "email-sync"] + (1...11).map { String(format: "sales-%02d", $0) }
        }

        var blockedStatuses: [RepoStatus] {
            blockedNames.map { name in
                RepoStatus(
                    name: name, path: folder("Code/\(name)"), outcome: .failed(reason: OrgAccess.refusedReason),
                    lastPulled: Date().addingTimeInterval(-26 * 3600)
                )
            } + [RepoStatus(name: "search-service", path: folder("Code/search-service"),
                            outcome: .skipped(reason: "Uncommitted changes on main", behind: 3), lastPulled: nil)]
        }

        var blockedRepos: [RepoRef] {
            blockedNames.map { name in
                RepoRef(name: name, url: URL(fileURLWithPath: folder("Code/\(name)"), isDirectory: true), owner: "acme-sales", folder: folder("Code"))
            }
        }

        private func item(_ name: String, worktrees: Int = 0) -> MoveItem {
            let path = folder("Code/\(name)")
            return MoveItem(
                repo: RepoRef(name: name, url: URL(fileURLWithPath: path, isDirectory: true), owner: "acme-infrastructure", folder: folder("Code")),
                worktreesInside: worktrees
            )
        }

        var move: PendingMove {
            let names = ["terraform-modules", "vpc-config", "dns-records", "k8s-manifests", "monitoring", "alerting", "ci-runners",
                         "secrets-sync", "backup-jobs", "cost-reports", "edge-proxy", "log-shipping", "status-page"]
            let moving = names.enumerated().map { index, name in item(name, worktrees: index == 0 ? 1 : 0) }
            let plan = MovePlan(
                org: "acme-infrastructure", from: [folder("Code")], to: folder("Code/infra"), moving: moving,
                staying: [(name: "shared-ci", reason: MovePlanner.nameTaken(in: folder("Code/infra")))]
            )
            return PendingMove(plan: plan)
        }

        var nothingMoves: PendingMove {
            let plan = MovePlan(
                org: "acme-infrastructure", from: [folder("Code")], to: folder("Code/infra"), moving: [],
                staying: [(name: "shared-ci", reason: MovePlanner.nameTaken(in: folder("Code/infra"))), (name: "archive", reason: MovePlanner.anotherDrive)]
            )
            return PendingMove(plan: plan)
        }

        // "Move them" on a row whose repos were left in an older folder; the org's folder stays as it is.
        var leftBehind: PendingMove {
            let plan = MovePlan(
                org: "acme-infrastructure", from: [folder("Work")], to: folder("Code/infra"),
                moving: [item("terraform-modules", worktrees: 2), item("vpc-config")], staying: []
            )
            return PendingMove(plan: plan, changesFolder: false)
        }

        var smallMove: PendingMove {
            let moving = [item("terraform-modules", worktrees: 2), item("vpc-config")]
            let plan = MovePlan(
                org: "acme-infrastructure", from: [folder("Code"), folder("Work")], to: folder("Code/infra"), moving: moving,
                staying: [(name: "shared-ci", reason: MovePlanner.nameTaken(in: folder("Code/infra"))), (name: "archive", reason: MovePlanner.anotherDrive)]
            )
            return PendingMove(plan: plan)
        }
    }

    @MainActor
    private static func renderActions(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.sheetPreview().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        func render(_ name: String, _ pane: Pane) {
            model.pane = pane
            snapshot(MenuPanel().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let sample = ActionSample()
        model.showPreviewIdle()
        model.showPreviewActions(
            live: sample.live, repoCount: 86, lastSync: sample.lastSync, stashes: sample.paneStashes.map(\.stash),
            restoreModes: Dictionary(uniqueKeysWithValues: sample.paneStashes.map { ($0.stash.hash, $0.mode) }),
            worktrees: sample.worktrees.map(\.details), plan: sample.plan, result: nil
        )

        render("back-to-main-all", .backToMainAll)
        render("back-to-main-all-choices", AllBackToMainPane(stashing: [sample.path("mobile-app")], expanded: [sample.path("web-app")]))
        model.showPreviewActing(done: 2, total: 3)
        render("back-to-main-all-running", AllBackToMainPane(stashing: [sample.path("mobile-app")]))
        model.showPreviewIdle()
        render("back-to-main-one", .backToMainOne(path: sample.path("web-app")))
        model.showPreviewActions(
            live: sample.live, repoCount: 86, lastSync: sample.lastSync, stashes: sample.paneStashes.map(\.stash),
            restoreModes: Dictionary(uniqueKeysWithValues: sample.paneStashes.map { ($0.stash.hash, $0.mode) }),
            worktrees: sample.worktrees.map(\.details), plan: sample.planUnpushed, result: nil
        )
        render("back-to-main-one-unpushed", .backToMainOne(path: sample.path("mobile-app")))
        render("back-to-main-all-unpushed", .backToMainAll)
        model.showPreviewActions(
            live: sample.live, repoCount: 86, lastSync: sample.lastSync, stashes: sample.paneStashes.map(\.stash),
            restoreModes: Dictionary(uniqueKeysWithValues: sample.paneStashes.map { ($0.stash.hash, $0.mode) }),
            worktrees: sample.worktrees.map(\.details), plan: sample.plan, result: nil
        )
        for entry in sample.paneStashes {
            render("restore-\(entry.name)", .restore(hash: entry.stash.hash))
        }
        render("delete-stash", .deleteStash(hash: sample.paneStashes[0].stash.hash))
        for entry in sample.worktrees {
            render("remove-worktree-\(entry.name)", .removeWorktree(entry.details.key))
        }

        renderWorktreesTab(model: model, appearance: appearance, suffix: suffix, outDir: outDir, sample: sample)

        model.showPreviewMoving([sample.path("api")])
        render("main-moving", .main)
        model.showPreviewMoving([])
        model.showPreviewActions(
            live: sample.liveMixedDefaults, repoCount: 86, lastSync: sample.lastSync, stashes: [], restoreModes: [:],
            worktrees: sample.worktrees.map(\.details), plan: sample.planMixedDefaults, result: nil
        )
        render("main-mixed-defaults", .main)
        model.showPreviewActions(
            live: sample.liveLongNames, repoCount: 86, lastSync: sample.lastSync, stashes: [], restoreModes: [:],
            worktrees: [], plan: sample.planLongNames, result: nil
        )
        render("main-long-names", .main)

        showMenuSample(model, result: ActionSummary.couldNotMoveBack(repo: "infra", reason: "Rebase in progress"), failed: true)
        render("main-failed", .main)

        showMenuSample(model)
        model.dismissActionResult()
        model.showPreviewSettling(SettlingStash(stash: sample.menuStashes[1].stash, index: 1))
        render("main-stash-restored", .main)
        model.showPreviewSettling(nil)
        showMenuSample(model)
        model.pane = .main
    }

    @MainActor
    private static func renderRepeatedNames(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let sample = RepeatedNamesSample()
        let run = sample.run
        let previousHistory = model.history
        let previousStatuses = model.statuses
        let previousDeleted = model.pendingDeletionPaths
        model.showPreviewIdle()
        model.showPreviewActions(
            live: sample.live, repoCount: sample.live.count, lastSync: Date().addingTimeInterval(-240), stashes: sample.stashes,
            restoreModes: Dictionary(uniqueKeysWithValues: sample.stashes.map { ($0.hash, RestoreMode.usual(branch: $0.branch ?? "main")) }),
            worktrees: sample.worktrees, plan: sample.plan, result: nil
        )
        model.showPreviewStatuses(sample.statuses, pendingDeletionPaths: [sample.path("Code/infra/api")])
        model.loadPreviewHistory([run])

        model.pane = .main
        render("main-repeated-names", MenuPanel())
        render("history-repeated-names", HistoryPage(expanded: [run.id]).pagePreview())
        model.pane = .backToMainAll
        render("back-to-main-all-repeated-names", MenuPanel())
        render("repos-folders", ReposView().windowPreview())
        render("worktrees-repeated-names", ReposView(scope: .worktrees).windowPreview())
        model.showPreviewStatuses(sample.live.map { RepoStatus(name: $0.name, path: $0.path, outcome: .current) }, pendingDeletionPaths: [])
        render("repos-not-pulled-empty", ReposView(scope: .notPulled).windowPreview())
        render("repos-filter-no-match", ReposView(query: "acme-zzz").windowPreview())

        model.showPreviewStatuses(previousStatuses, pendingDeletionPaths: previousDeleted)
        model.loadPreviewHistory(previousHistory)
        showMenuSample(model)
        model.pane = .main
    }

    @MainActor
    private static func renderGitHubChanges(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let sample = GitHubChangesSample()
        let previousStatuses = model.statuses
        let previousDeleted = model.pendingDeletionPaths
        let previousRepos = model.repos
        let previousArchived = model.archivedPaths
        model.showPreviewIdle()
        model.showPreviewActions(
            live: sample.live, repoCount: sample.live.count, lastSync: Date().addingTimeInterval(-240), stashes: [], restoreModes: [:],
            worktrees: [], plan: nil, result: nil
        )
        model.showPreviewStatuses(sample.statuses, pendingDeletionPaths: [], repos: sample.repos)
        model.showPreviewGitHubChanges(repos: sample.repos, archived: sample.archived)
        render("repos-github-changes", ReposView().windowPreview())
        render("repos-github-changes-archived", ReposView(scope: .archived).windowPreview())

        model.showPreviewStatuses(previousStatuses, pendingDeletionPaths: previousDeleted, repos: previousRepos)
        model.showPreviewGitHubChanges(repos: previousRepos, archived: previousArchived)
        showMenuSample(model)
        model.pane = .main
    }

    @MainActor
    private static func renderCleanUp(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        func page(_ session: CleanUpSession = CleanUpSession(), query: String = "") -> some View {
            ReposView(scope: .cleanUp, query: query, cleanUp: session).windowPreview()
        }
        let sample = CleanUpSample()
        let previous = model.cleanUpItems
        model.showPreviewIdle()
        model.showPreviewResult(nil)
        model.showPreviewCleanUp(sample.items)
        render("clean-up", page())
        render("clean-up-none-ticked", page(sample.session { $0.ticks = $0.ticks.toggling(Set(sample.items.map(\.id)), in: sample.items).togglingGroup(sample.items) }))
        render("clean-up-filtered", page(query: "web"))
        render("clean-up-question", page(sample.asking(about: [])))
        render("clean-up-question-commits", page(sample.asking(about: [sample.cache, sample.offline])))
        render("clean-up-question-filtered", page(sample.asking(about: [sample.cache, sample.offline]), query: "web"))
        render("clean-up-question-one", page(sample.session {
            $0 = $0.asking(about: CleanUpQuestion(items: [sample.items[0]], isAboutOneRow: true), by: .key, isBusy: false, now: Date()).session
        }))
        render("main-branch-cleanup", MenuPanel())
        model.showPreviewCleanUp(sample.awayOrHeld)
        render("clean-up-question-missing", page(sample.asking(about: [], in: sample.awayOrHeld)))

        let underWay = Array(sample.items.dropFirst(2))
        model.showPreviewCleanUp(underWay)
        model.showPreviewActing(done: 2, total: 4, counting: CountedRun(kind: .deleting, started: .distantPast))
        render("clean-up-deleting", page())
        render("clean-up-narrow-deleting", ReposView(scope: .cleanUp).frame(width: Metric.narrowWindow.width, height: Metric.narrowWindow.height))
        model.showPreviewActing(done: 9, total: 40, counting: CountedRun(kind: .puttingBack, started: .distantPast))
        render("clean-up-putting-back", page(sample.ticked(CleanUpTicks())))
        model.showPreviewIdle()

        // Fewer rows, so what these two are about is in view.
        let short = Array(sample.items.suffix(from: 4))
        model.showPreviewCleanUp(short)
        render("clean-up-opened", page(sample.session(of: short) { $0.ticks = $0.ticks.toggling([sample.cache.id], in: short); $0.opened = [sample.cache.id] }))
        render("clean-up-in-use", page(sample.session(of: short) { $0.showsInUse = true }))

        model.showPreviewResult(sample.result.summary, failed: sample.result.failed, offering: sample.deleted)
        model.showPreviewCleanUp(sample.items.filter { !$0.startsTicked })
        render("clean-up-result", page())
        render("main-branch-result", MenuPanel())
        model.showPreviewResult(nil)

        model.showPreviewCleanUp(sample.items.filter { $0.reason.group != .ready })
        render("clean-up-nothing-ready", page())
        model.showPreviewCleanUp([])
        render("clean-up-empty", page())
        model.showPreviewCleanUp([], loaded: false)
        render("clean-up-loading", page())
        model.showPreviewCleanUp(sample.notAsked)
        model.showPreviewUnreachable(lastSync: Date().addingTimeInterval(-7200), attempt: Date(), networkUp: false)
        render("clean-up-not-checked", page())
        model.showPreviewOnline(lastSync: Date().addingTimeInterval(-240))

        let narrow = Metric.narrowWindow
        model.showPreviewCleanUp(sample.items)
        render("clean-up-narrow-short-names", ReposView(scope: .cleanUp).frame(width: narrow.width, height: narrow.height))
        model.showPreviewCleanUp(sample.longNames)
        let long = sample.asking(about: [sample.longNames[2]], in: sample.longNames)
        render("clean-up-narrow", ReposView(scope: .cleanUp, query: "acme", cleanUp: sample.ticked(long.ticks)).frame(width: narrow.width, height: narrow.height))
        render("clean-up-narrow-question", ReposView(scope: .cleanUp, cleanUp: long).frame(width: narrow.width, height: narrow.height))
        model.showPreviewCleanUp(previous)
    }

    // Generic names only. Something in every group, as a few weeks of work leave behind.
    private struct CleanUpSample {
        private let now = Date()
        private let code = sampleHome.appendingPathComponent("Code")
        private let day: TimeInterval = 86_400
        private static let subjects = [
            "Keep hot keys in a small write-through cache", "Measure cold starts", "Drop entries when a key is written", "Log how often it misses",
            "Move the size limit to settings", "Try a smaller limit"
        ]

        private func item(
            _ repo: String, _ branch: String?, _ reason: CleanUpReason, days: Double, folder: WorktreeDetails? = nil, missingEntry: WorktreeDetails? = nil,
            startsTicked: Bool = true, unmerged: Int = 0, onlyHere: Int = 0
        ) -> CleanUpItem {
            CleanUpItem(
                repoName: repo, repoPath: code.appendingPathComponent(repo).path, branch: branch, tip: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678",
                tracking: nil, folder: folder, missingEntry: missingEntry, reason: reason, startsTicked: startsTicked && reason.group == .ready,
                unmergedCommits: unmerged, onlyHereCommits: onlyHere, lastMoved: now.addingTimeInterval(-days * day)
            )
        }

        private func folder(_ repo: String, _ name: String, branch: String, ignored: [String] = [], inspected: Bool = true) -> WorktreeDetails {
            WorktreeDetails(
                repoName: repo, repoPath: code.appendingPathComponent(repo).path,
                worktree: Worktree(path: sampleHome.appendingPathComponent(name).path, branch: branch, head: "a1b2c3d"), changes: [], ignored: ignored,
                hasSubmodules: false, headIsKept: true, lastCommit: now, driveConnected: true, readError: nil, inspected: inspected
            )
        }

        var cache: CleanUpItem { item("core-api", "spike/new-cache", .onlyHere(12), days: 120, unmerged: 12, onlyHere: 12) }
        var offline: CleanUpItem { item("mobile-app", "feature/offline-mode", .closedUnmerged(64), days: 61, unmerged: 3) }

        var items: [CleanUpItem] {
            [
                item("api", "fix/rate-limits", .mergedInPullRequest(412), days: 21,
                     folder: folder("api", "Code/api-rate-limits", branch: "fix/rate-limits", ignored: [".env", "node_modules/"])),
                item("billing-service", "fix/totals", .mergedInPullRequest(1088), days: 9),
                item("docs-site", "chore/typos", .mergedInto("main"), days: 35),
                item("docs-site", "feature/search", .mergedInPullRequest(231), days: 47, folder: folder("docs-site", "Code/docs-search", branch: "feature/search")),
                item("infra", "staging", .mergedInto("main"), days: 2, startsTicked: false),
                item("web-app", "fix/nav-focus", .mergedInPullRequest(91), days: 0.12, startsTicked: false),
                cache, offline,
                item("web-app", "demo/q3-review", .folderNotChecked, days: 80,
                     folder: folder("web-app", "Desktop/web-app-demo", branch: "demo/q3-review", inspected: false)),
                item("web-app", "spike/charts", .folderNotChecked, days: 95, folder: folder("web-app", "Desktop/web-app-charts", branch: "spike/charts", inspected: false)),
                item("api", "feature/login-form", .openPullRequest(420), days: 1),
                item("billing-service", "feature/refunds", .changedFiles(2), days: 3, folder: folder("billing-service", "Code/billing-refunds", branch: "feature/refunds")),
                item("mobile-app", "release/2.4", .checkedOut, days: 12),
                item("web-app", "wip/themes", .stashed, days: 30)
            ]
        }

        // One whose folder isn't in its place, and one a delete found another repo inside.
        var awayOrHeld: [CleanUpItem] {
            [
                item("api", "fix/rate-limits", .mergedInPullRequest(412), days: 21,
                     missingEntry: folder("api", "Code/api-rate-limits", branch: "fix/rate-limits")),
                item("docs-site", "chore/typos", .mergedInto("main"), days: 35),
                item("docs-site", "feature/vendor-copy", .mergedInPullRequest(231), days: 25,
                     folder: folder("docs-site", "Code/docs-vendor", branch: "feature/vendor-copy")).refused(1),
                cache
            ]
        }

        var notAsked: [CleanUpItem] {
            [
                item("docs-site", "chore/typos", .mergedInto("main"), days: 35, startsTicked: false),
                item("infra", "staging", .mergedInto("main"), days: 2, startsTicked: false),
                item("api", "fix/rate-limits", .couldNotAsk, days: 21, unmerged: 2), cache,
                item("mobile-app", "release/2.4", .checkedOut, days: 12)
            ]
        }

        var longNames: [CleanUpItem] {
            let long = "feature/ABC-1234-add-saved-payment-methods-to-checkout"
            return [
                item("acme-web-analytics-pipelines", long, .mergedInPullRequest(1412), days: 21, folder: folder("acme", "Code/acme-payments", branch: long, ignored: [".env"])),
                item("web-app", "fix/nav-focus", .mergedInto("main"), days: 40),
                item("acme-web-storefront", "spike/" + long, .onlyHere(12), days: 120, unmerged: 14, onlyHere: 12),
                item("docs-site", "chore/typos", .mergedElsewhere(number: 71, base: "release/2.4", defaultBranch: "main"), days: 35, unmerged: 1),
                item("mobile-app", "release/2.4", .checkedOut, days: 12)
            ]
        }

        func session(of items: [CleanUpItem]? = nil, _ change: (inout CleanUpSession) -> Void) -> CleanUpSession {
            var session = ticked(CleanUpTicks().reading(items ?? self.items, loaded: true))
            session.commits = [cache.id: CleanUpSession.Commits(tip: cache.tip, unmerged: cache.unmergedCommits, subjects: Self.subjects)]
            change(&session)
            return session
        }

        func ticked(_ ticks: CleanUpTicks) -> CleanUpSession {
            var session = CleanUpSession()
            session.ticks = ticks
            return session
        }

        func asking(about extra: [CleanUpItem], in items: [CleanUpItem]? = nil) -> CleanUpSession {
            let items = items ?? self.items
            let chosen = session(of: items) { $0.ticks = extra.reduce($0.ticks) { $0.toggling([$1.id], in: items) } }
            return chosen.asking(about: CleanUpQuestion(items: chosen.ticks.ticked(in: items)), by: .key, isBusy: false, now: now).session
        }

        var deleted: [DeletedBranch] {
            items.filter(\.startsTicked).compactMap { item in
                item.branch.map { DeletedBranch(
                        repoPath: item.repoPath, repoName: item.repoName, branch: $0, tip: item.tip, ref: "", remote: nil, merge: nil, deleted: now
                    ) }
            }
        }

        var result: (summary: String, failed: Bool) {
            ActionSummary.cleanUp(items.filter(\.startsTicked).map { ($0, .deleted(nil)) } + [(offline, .changed)])
        }
    }

    @MainActor
    private static func renderLocalWork(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let previous = model.localWork
        let now = Date()
        let code = sampleHome.appendingPathComponent("Code")
        func item(_ repo: String, _ branch: String?, _ kind: LocalWorkKind, days: Double?, worktree: String? = nil) -> LocalWorkItem {
            let path = code.appendingPathComponent(repo).path
            return LocalWorkItem(
                repoName: repo, repoPath: path, folder: path, branch: branch, worktreeName: worktree, kind: kind,
                lastTouched: days.map { now.addingTimeInterval(-$0 * 86_400) }
            )
        }
        let items = [
            item("web-app", "spike/new-cache", .neverPushed(5), days: 21),
            item("core-api", nil, .stashes(2), days: 60),
            item("api", "feature/login-form", .commits(3), days: 12),
            item("docs-site", "main", .commits(1), days: 2),
            item("api", "feature/login-form", .uncommitted(2), days: nil, worktree: "api-login")
        ]
        model.showPreviewIdle()
        model.showPreviewLocalWork(LocalWork(items: items, failures: []))
        render("local-work", ReposView(scope: .localWork).windowPreview())
        let branchesBefore = model.cleanUpItems
        model.showPreviewCleanUp(CleanUpSample().items)
        render("main-local-work", MenuPanel())
        model.showPreviewCleanUp(branchesBefore)
        model.showPreviewLocalWork(LocalWork())
        render("local-work-empty", ReposView(scope: .localWork).windowPreview())
        let failures = [
            LocalWorkFailure(name: "reports", path: code.appendingPathComponent("reports").path, part: .stashes, reason: "Timed out"),
            LocalWorkFailure(name: "archive", path: code.appendingPathComponent("archive").path, part: .folder, reason: LocalWorkCopy.folderMissing)
        ]
        model.showPreviewLocalWork(LocalWork(items: Array(items.prefix(2)), failures: failures))
        render("local-work-could-not-check", ReposView(scope: .localWork).windowPreview())

        let sample = WideCountsSample()
        let previousStatuses = model.statuses
        let previousDeleted = model.pendingDeletionPaths
        let previousRepos = model.repos
        let previousArchived = model.archivedPaths
        model.showPreviewActions(
            live: sample.live, repoCount: sample.live.count, lastSync: now.addingTimeInterval(-240), stashes: [], restoreModes: [:],
            worktrees: sample.worktrees, plan: nil, result: nil
        )
        model.showPreviewStatuses(sample.statuses, pendingDeletionPaths: [], repos: sample.repos)
        model.showPreviewGitHubChanges(repos: sample.repos, archived: sample.archived)
        model.showPreviewCleanUp(sample.finished)
        model.showPreviewLocalWork(sample.localWork)
        render("local-work-narrow", ReposView(scope: .localWork).frame(width: Metric.narrowWindow.width, height: Metric.narrowWindow.height))
        model.showPreviewCleanUp(branchesBefore)
        model.showPreviewStatuses(previousStatuses, pendingDeletionPaths: previousDeleted, repos: previousRepos)
        model.showPreviewGitHubChanges(repos: previousRepos, archived: previousArchived)
        model.showPreviewLocalWork(previous)
        showMenuSample(model)
    }

    // Generic names only. Enough of everything that every tab count has three digits, and every repo is archived.
    private struct WideCountsSample {
        private static let size = 120
        private let now = Date()
        private let folder = sampleHome.appendingPathComponent("Code").path
        private let names = ["api", "web-app", "docs-site", "core-api", "reports"]
        private let branches = ["feature/login-form", "fix/rate-limits", "chore/typos", "spike/new-cache", "old/experiment"]
        // Two default branches give the longest off-default tab title.
        private let defaultBranches = ["main", "master"]

        var live: [RepoLive] {
            (0..<Self.size).map { index in
                let name = "\(names[index % names.count])-\(index)"
                return RepoLive(
                    name: name, path: "\(folder)/\(name)", branch: branches[index % branches.count],
                    defaultBranch: defaultBranches[index % defaultBranches.count], worktrees: []
                )
            }
        }

        var statuses: [RepoStatus] {
            live.map { RepoStatus(name: $0.name, path: $0.path, outcome: .failed(reason: "Timed out"), lastPulled: now.addingTimeInterval(-86_400)) }
        }

        var repos: [RepoRef] {
            live.map { RepoRef(name: $0.name, url: URL(fileURLWithPath: $0.path), owner: "acme-web", folder: folder) }
        }

        var archived: Set<String> { Set(live.map(\.path)) }

        var worktrees: [WorktreeDetails] {
            live.map { repo in
                WorktreeDetails(
                    repoName: repo.name, repoPath: repo.path, worktree: Worktree(path: repo.path + "-tree", branch: repo.branch, head: "9d04c2a"),
                    changes: [], ignored: [], hasSubmodules: false, headIsKept: true, lastCommit: now, driveConnected: true,
                    readError: nil
                )
            }
        }

        var finished: [CleanUpItem] {
            live.map { repo in
                CleanUpItem(
                    repoName: repo.name, repoPath: repo.path, branch: repo.branch, tip: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678", tracking: nil,
                    folder: nil, missingEntry: nil, reason: .mergedInPullRequest(412), startsTicked: true, unmergedCommits: 0, onlyHereCommits: 0,
                    lastMoved: now
                )
            }
        }

        var localWork: LocalWork {
            let items = live.map { repo in
                LocalWorkItem(
                    repoName: repo.name, repoPath: repo.path, folder: repo.path, branch: repo.branch, worktreeName: nil, kind: .commits(3),
                    lastTouched: now.addingTimeInterval(-12 * 86_400)
                )
            }
            return LocalWork(items: items, failures: [])
        }
    }

    // Generic names only. One repo is archived, one renamed and one moved, among ordinary ones.
    private struct GitHubChangesSample {
        private let now = Date()
        private let folder = sampleHome.appendingPathComponent("Code").path

        private func path(_ name: String) -> String { "\(folder)/\(name)" }

        var live: [RepoLive] {
            ["api", "docs-site", "legacy-tools", "web-app", "reports"].map {
                RepoLive(name: $0, path: path($0), branch: "main", defaultBranch: "main", worktrees: [])
            }
        }

        var statuses: [RepoStatus] {
            live.enumerated().map { index, repo in
                RepoStatus(name: repo.name, path: repo.path, outcome: index == 3 ? .pulled(commits: 2) : .current,
                           lastPulled: now.addingTimeInterval(-240))
            }
        }

        var repos: [RepoRef] {
            live.map { repo in
                RepoRef(
                    name: repo.name, url: URL(fileURLWithPath: repo.path), owner: "acme-web", folder: folder,
                    renamedTo: repo.name == "api" ? "core-api" : nil, movedTo: repo.name == "reports" ? "other-org" : nil
                )
            }
        }

        var archived: Set<String> { [path("legacy-tools")] }
    }

    // Generic names only. Two folders each hold a docs repo, and api appears in both too once one is deleted.
    private struct RepeatedNamesSample {
        private let now = Date()

        func path(_ relative: String) -> String {
            sampleHome.appendingPathComponent(relative).path
        }

        private var preview: Worktree {
            Worktree(path: path("Code/infra/docs-preview"), branch: "feature/preview", head: "3b8e1f0")
        }

        var live: [RepoLive] {
            [
                RepoLive(name: "api", path: path("Code/api"), branch: "main", defaultBranch: "main", worktrees: []),
                RepoLive(name: "docs", path: path("Code/docs"), branch: "chore/typos", defaultBranch: "main", worktrees: []),
                RepoLive(name: "web-app", path: path("Code/web-app"), branch: "main", defaultBranch: "main", worktrees: []),
                RepoLive(name: "docs", path: path("Code/infra/docs"), branch: "fix/links", defaultBranch: "main", worktrees: [preview]),
                RepoLive(name: "terraform-modules", path: path("Code/infra/terraform-modules"), branch: "main", defaultBranch: "main", worktrees: [])
            ]
        }

        var statuses: [RepoStatus] {
            [
                RepoStatus(name: "api", path: path("Code/api"), outcome: .current, lastPulled: now.addingTimeInterval(-240)),
                RepoStatus(name: "docs", path: path("Code/docs"), outcome: .skipped(reason: "Uncommitted changes on chore/typos", behind: 2),
                           lastPulled: now.addingTimeInterval(-7200)),
                RepoStatus(name: "web-app", path: path("Code/web-app"), outcome: .pulled(commits: 3), lastPulled: now.addingTimeInterval(-240)),
                RepoStatus(name: "docs", path: path("Code/infra/docs"), outcome: .failed(reason: "Timed out"), lastPulled: now.addingTimeInterval(-86400)),
                RepoStatus(name: "terraform-modules", path: path("Code/infra/terraform-modules"), outcome: .current,
                           lastPulled: now.addingTimeInterval(-240))
            ]
        }

        var stashes: [RepoSyncStash] {
            [
                RepoSyncStash(repoName: "docs", repoPath: path("Code/docs"), hash: "c1", base: "0c1", branch: "chore/typos",
                              created: now.addingTimeInterval(-3600), files: [ChangedFile(status: "M", path: "guides/setup.md")]),
                RepoSyncStash(repoName: "docs", repoPath: path("Code/infra/docs"), hash: "c2", base: "0c2", branch: "fix/links",
                              created: now.addingTimeInterval(-26 * 3600), files: [ChangedFile(status: "M", path: "runbooks/dns.md")])
            ]
        }

        var worktrees: [WorktreeDetails] {
            [
                WorktreeDetails(
                    repoName: "docs", repoPath: path("Code/infra/docs"), worktree: preview, changes: [], ignored: [],
                    hasSubmodules: false, headIsKept: true, lastCommit: now.addingTimeInterval(-7200), driveConnected: true, readError: nil
                ),
                WorktreeDetails(
                    repoName: "docs", repoPath: path("Code/docs"),
                    worktree: Worktree(path: path("Code/docs-search"), branch: "feature/search", head: "9d04c2a"),
                    changes: [ChangedFile(status: "M", path: "search/index.ts")], ignored: [],
                    hasSubmodules: false, headIsKept: true, lastCommit: now.addingTimeInterval(-3 * 3600), driveConnected: true, readError: nil
                )
            ]
        }

        var plan: BackToMainPlan {
            BackToMainPlan(
                ready: [BackToMainItem(name: "docs", path: path("Code/docs"), branch: "chore/typos", defaultBranch: "main", status: .ready)],
                needsChoice: [BackToMainItem(name: "docs", path: path("Code/infra/docs"), branch: "fix/links", defaultBranch: "main",
                                             status: .needsChoice(files: [ChangedFile(status: "M", path: "runbooks/dns.md")]))],
                blocked: []
            )
        }

        var run: SyncRun {
            SyncRun(
                started: now.addingTimeInterval(-600), duration: 6, trigger: .manual, repoCount: 5,
                pulled: [
                    PulledRepo(name: "docs", count: 1, commits: [Commit(sha: "4e1a9c2", subject: "Fix broken links")], path: path("Code/docs")),
                    PulledRepo(name: "web-app", count: 3, commits: [], path: path("Code/web-app"))
                ],
                skipped: [SkippedRepo(name: "docs", reason: "Uncommitted changes on fix/links", behind: 1, path: path("Code/infra/docs"))],
                cloned: ["api"], clonedPaths: [path("Code/infra/api")]
            )
        }
    }

    @MainActor
    private static func renderWorktreesTab(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL, sample: ActionSample) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        render("worktrees", ReposView(scope: .worktrees).windowPreview())
        for name in ["clean", "changes", "changes-submodules"] {
            guard let entry = sample.worktrees.first(where: { $0.name == name }) else { continue }
            render("worktrees-remove-\(name)", RemoveWorktreeSheet(key: entry.details.key).background(Color(nsColor: .windowBackgroundColor)))
        }

        let previousHistory = model.history
        let now = Date()
        let actions = [
            ActionRun(started: now.addingTimeInterval(-600), summary: ActionSummary.removedWorktree(branch: "feature/refunds", repo: "billing-service")),
            ActionRun(started: now.addingTimeInterval(-2 * 3600), summary: "admin-portal has uncommitted changes, so nothing was restored.", failed: true),
            ActionRun(started: now.addingTimeInterval(-3 * 3600), summary: ActionSummary.backToMain(
                moved: ["api", "docs-site", "mobile-app"], defaultBranches: ["main", "main", "main"], stashed: ["mobile-app"], skipped: ["web-app"],
                notPulled: [], failed: [])),
            ActionRun(started: now.addingTimeInterval(-26 * 3600), summary: ActionSummary.clearedStale(count: 2))
        ]
        model.loadPreviewHistory(sampleHistory(), actions: actions)
        snapshot(HistoryPage().pagePreview(height: 464).environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("history-actions-\(suffix).png"))
        model.loadPreviewHistory(sampleHistory())
        let withIssues = Set(model.history.filter { !$0.skipped.isEmpty || !$0.failed.isEmpty }.map(\.id))
        snapshot(HistoryPage(expanded: withIssues).pagePreview().environmentObject(model),
                 appearance: appearance, to: outDir.appendingPathComponent("history-expanded-\(suffix).png"))
        model.loadPreviewHistory([])
        snapshot(HistoryPage().pagePreview(height: 400).environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("history-empty-\(suffix).png"))
        model.loadPreviewHistory(previousHistory)
        model.pane = .main
    }

    @MainActor
    private static func renderPullRequests(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let board = PullSample.board
        let checked = Date().addingTimeInterval(-120)
        model.showPreviewIdle()
        model.pane = .main
        model.showPreviewPulls(board, checked: checked)
        model.showPreviewMenuTab(.pullRequests)
        render("menu-pull-requests", MenuPanel())
        model.showPreviewMenuTab(.repos)
        render("menu-repos-with-tabs", MenuPanel())
        model.showPreviewPulls(.empty, checked: checked)
        model.showPreviewMenuTab(.pullRequests)
        render("menu-pull-requests-empty", MenuPanel())
        render("page-pull-requests-empty", PullRequestsPage(query: .constant("")).pagePreview(height: 640))
        model.showPreviewPulls(board, checked: checked)
        render("page-pull-requests", PullRequestsPage(query: .constant("")).pagePreview(height: 640))
        render("settings-pull-requests", SettingsPage().pagePreview())
        model.showPreviewPulls(PullSample.longBoard, checked: checked)
        model.showPreviewMenuTab(.pullRequests)
        render("menu-pull-requests-long", MenuPanel())
        render("page-pull-requests-long", PullRequestsPage(query: .constant("")).pagePreview(height: 640))
        render("page-pull-requests-narrow", PullRequestsPage(query: .constant("")).pagePreview(width: Metric.narrowWindow.width - Sidebar.compactWidth, height: 640))
        model.showPreviewMenuTab(.repos)
        model.showPreviewPulls(.empty, checked: nil)
    }

    // The sample person is "you"; the rest are made up and generic.
    private enum PullSample {
        static let me = "you"

        static var board: PullBoard {
            PullBoard.make(snapshot, me: me, now: now)
        }

        static var longBoard: PullBoard {
            var pulls = [String: PullMemory]()
            for memory in longMemories { pulls[memory.pull.id] = memory }
            return PullBoard.make(PullSnapshot(version: PullSnapshot.version, login: me, owners: ["acme"], pulls: pulls, setAside: [:]), me: me, now: now)
        }

        private static var longMemories: [PullMemory] {
            [
                pull(1412, "acme-web-analytics-pipelines", "feat(ABC-1234): Add saved payment methods to checkout and the account page", "dana", .reviewRequested, minutes: 90),
                pull(1388, "acme-web-storefront", "fix(ABC-1198): Keep the selected vehicle when the quote is edited after pricing", "sam", .reviewRequested, minutes: 2_900),
                pull(877, "core-api", "chore: Remove the legacy export endpoint and its route map entry", "lee", .reviewRequested, minutes: 9_000),
                pull(1401, "acme-web-analytics-pipelines", "feat(ABC-1220): Show the discount on the bid list with its expiry", me, .changesRequested, minutes: 400),
                pull(1395, "billing-service", "fix(ABC-1187): Retry declined cards once before marking the invoice failed", "dana", .newCommits, minutes: 30, updated: 12),
                pull(642, "acme-web-storefront", "refactor: Move the checkout form state into its own store", me, .mergeConflict, minutes: 1_200),
                pull(1377, "core-api", "feat(ABC-1175): Validate the promo code against the quote before booking", me, .checksFailed, minutes: 60),
                pull(1366, "acme-web-analytics-pipelines", "fix(ABC-1160): Count only completed trips in the weekly report", me, .readyToMerge, minutes: 200),
                pull(1359, "billing-service", "chore(ABC-1152): Upgrade the payments client to the current version", me, .readyToMerge, minutes: 1_600),
                pull(530, "docs-site", "docs: Explain how notifications are chosen", me, .readyToMerge, minutes: 3_000),
                pull(1340, "acme-web-storefront", "feat(ABC-1140): Let customers change the pickup time after booking", me, .waiting, minutes: 4_000),
                pull(1333, "core-api", "fix: Handle a missing time zone on older trips", "sam", .reviewed, minutes: 5_000),
                pull(1320, "acme-web-analytics-pipelines", "spike(ABC-1101): Try a smaller dashboard bundle", me, .draft, minutes: 8_000)
            ]
        }

        private static let now = Date()

        private static var snapshot: PullSnapshot {
            var pulls = [String: PullMemory]()
            for memory in memories { pulls[memory.pull.id] = memory }
            return PullSnapshot(version: PullSnapshot.version, login: me, owners: ["acme"], pulls: pulls, setAside: ["PR_16": SetAside(state: .checksFailed, head: "head")])
        }

        private static var memories: [PullMemory] {
            var list = [
                pull(68, "core-api", "Fix recurrence stop times", "dana", .reviewRequested, minutes: 1_500),
                pull(67, "core-api", "Copy vehicle groups", "dana", .newCommits, minutes: 8, updated: 8),
                pull(31, "api", "Remove the dummy route", me, .checksFailed, minutes: 120),
                pull(38, "acme-web", "Keep emails out of log lines", me, .readyToMerge, minutes: 300)
            ]
            let waiting = ["Add retry to the export job", "Rename the settings helper", "Trim unused imports", "Cache the repo list", "Show the branch in the header",
                           "Fix the empty state spacing", "Move shared types into one file", "Update the README setup steps", "Use one date formatter",
                           "Handle a missing config file", "Bump the test timeout"]
            for (index, title) in waiting.enumerated() {
                list.append(pull(100 + index, ["web-app", "docs-site", "acme-web"][index % 3], title, index % 2 == 0 ? me : "sam", .waiting, minutes: Double(600 + index * 240)))
            }
            list.append(pull(201, "web-app", "Add a loading state to the table", "lee", .teamReview, minutes: 700))
            list.append(pull(202, "api", "Return a clear error for bad input", "sam", .teamReview, minutes: 2_000))
            list.append(pull(301, "docs-site", "Draft the install guide", me, .draft, minutes: 3_000))
            list.append(pull(302, "web-app", "Try a smaller bundle", me, .draft, minutes: 5_000))
            list.append(pull(16, "core-api", "Pin the build image version", me, .checksFailed, minutes: 4_000))
            return list
        }

        private static func pull(_ number: Int, _ repo: String, _ title: String, _ author: String, _ state: PullState, minutes: Double, updated: Double? = nil) -> PullMemory {
            let id = "PR_\(number)"
            let watched = WatchedPull(
                id: id, owner: "acme", repo: repo, number: number, title: title, url: URL(string: "https://github.com/acme/\(repo)/pull/\(number)")!,
                author: author, isDraft: state == .draft, headSHA: "head", headAuthor: author, checks: state == .checksFailed ? .failure : .success,
                mergeable: .mergeable, decision: nil, opinions: [:], reviews: [], requestedDirectly: state == .reviewRequested, requestedOthers: [],
                askedOfYou: state == .teamReview, yourReviewCommit: nil, updatedAt: now.addingTimeInterval(-minutes * 60), foundIn: PullQuery.aliases
            )
            return PullMemory(
                pull: watched, state: state, checks: watched.checks, mergeable: .mergeable, notified: [], head: "head", headSeen: now,
                commitsNotified: true, seenReviews: [], updated: updated.map { now.addingTimeInterval(-$0 * 60) }, missingSince: nil
            )
        }
    }

    @MainActor
    private static func showMenuSample(_ model: AppModel, result: String? = nil, failed: Bool = false) {
        let sample = ActionSample()
        let stashes = sample.menuStashes
        model.showPreviewAccess(.working)
        model.showPreviewActions(
            live: sample.liveAfterRun, repoCount: sample.liveAfterRun.count, lastSync: sample.lastSync, stashes: stashes.map(\.stash),
            restoreModes: Dictionary(uniqueKeysWithValues: stashes.map { ($0.stash.hash, $0.mode) }),
            worktrees: sample.worktrees.map(\.details), plan: sample.planAfterRun,
            result: result ?? ActionSummary.backToMain(
                moved: ["api", "docs-site", "mobile-app"], defaultBranches: ["main", "main", "main"], stashed: ["mobile-app"], skipped: ["web-app"],
                notPulled: [], failed: []
            ),
            resultFailed: failed
        )
        model.showPreviewStatuses(sample.statusesAfterRun)
    }

    // Generic names only: the app is public, so previews never show real repos.
    private struct ActionSample {
        struct StashEntry {
            let name: String
            let stash: RepoSyncStash
            let mode: RestoreMode
        }

        struct WorktreeEntry {
            let name: String
            let details: WorktreeDetails
        }

        private let code = sampleHome.appendingPathComponent("Code")
        private let now = Date()
        private let longBranch = "feature/ABC-1234-add-saved-payment-methods-to-checkout"

        var lastSync: Date { now.addingTimeInterval(-240) }

        func path(_ name: String) -> String {
            code.appendingPathComponent(name).path
        }

        var refunds: Worktree {
            Worktree(path: path("billing-service/.claude/worktrees/refunds"), branch: "feature/refunds", head: "4e1a9c2")
        }

        var totals: Worktree {
            Worktree(path: path("billing-totals"), branch: "fix/totals", head: "b77d013")
        }

        var live: [RepoLive] {
            [
                RepoLive(name: "api", path: path("api"), branch: "feature/login-form", defaultBranch: "main", worktrees: []),
                RepoLive(name: "billing-service", path: path("billing-service"), branch: "main", defaultBranch: "main", worktrees: [refunds, totals]),
                RepoLive(name: "docs-site", path: path("docs-site"), branch: "chore/typos", defaultBranch: "main", worktrees: []),
                RepoLive(name: "infra", path: path("infra"), branch: "fix/vpc-routes", defaultBranch: "main", worktrees: []),
                RepoLive(name: "mobile-app", path: path("mobile-app"), branch: "wip/offline-mode", defaultBranch: "main", worktrees: []),
                RepoLive(name: "web-app", path: path("web-app"), branch: longBranch, defaultBranch: "main", worktrees: [])
            ]
        }

        // The menu as it looks after the run its result line describes: web-app was skipped, so it stays off main.
        var liveAfterRun: [RepoLive] {
            let movedBack: Set<String> = ["api", "docs-site", "mobile-app"]
            let onMain = sampleRepoNames.filter { name in !live.contains { $0.name == name } }.map {
                RepoLive(name: $0, path: path($0), branch: "main", defaultBranch: "main", worktrees: [])
            }
            let updated = live.map { repo in
                movedBack.contains(repo.name)
                    ? RepoLive(name: repo.name, path: repo.path, branch: "main", defaultBranch: "main", worktrees: repo.worktrees)
                    : repo
            }
            let hoursAgo: [Double] = [2, 26, 5, 74, 0.5, 190, 30, 900, 12]
            return (updated + onMain).sorted { $0.name < $1.name }.enumerated().map { index, repo in
                var dated = repo
                dated.lastCommit = now.addingTimeInterval(-3600 * hoursAgo[index % hoursAgo.count])
                return dated
            }
        }

        var statusesAfterRun: [RepoStatus] {
            let outcomes: [String: RepoOutcome] = [
                "help-center": .skipped(reason: "Uncommitted changes on main", behind: 3), "build-cache": .pulled(commits: 2), "docs-site": .pulled(commits: 1)
            ]
            return liveAfterRun.map { RepoStatus(name: $0.name, path: $0.path, outcome: outcomes[$0.name] ?? .current, lastPulled: lastSync) }
        }

        var liveMixedDefaults: [RepoLive] {
            live.map { repo in
                repo.name == "docs-site"
                    ? RepoLive(name: repo.name, path: repo.path, branch: repo.branch, defaultBranch: "master", worktrees: repo.worktrees)
                    : repo
            }
        }

        var planMixedDefaults: BackToMainPlan {
            let ready = plan.ready.map { item in
                item.name == "docs-site"
                    ? BackToMainItem(name: item.name, path: item.path, branch: item.branch, defaultBranch: "master", status: item.status)
                    : item
            }
            return BackToMainPlan(ready: ready, needsChoice: plan.needsChoice, blocked: plan.blocked)
        }

        static let longName = "analytics-pipelines-and-reports"
        static let longDefault = "feature/quarterly-report-export-cleanup"

        var liveLongNames: [RepoLive] {
            [RepoLive(name: Self.longName, path: path(Self.longName), branch: "main", defaultBranch: Self.longDefault, worktrees: [])]
        }

        var planLongNames: BackToMainPlan {
            let status = plan.ready[0].status
            let item = BackToMainItem(name: Self.longName, path: path(Self.longName), branch: "main", defaultBranch: Self.longDefault, status: status)
            return BackToMainPlan(ready: [item], needsChoice: [], blocked: [])
        }

        // Many stashes, repos off main and repos not pulled, far more than fit on a screen.
        var busyMenu: (live: [RepoLive], stashes: [RepoSyncStash], statuses: [RepoStatus], plan: BackToMainPlan) {
            let names = (1...25).map { String(format: "service-%02d", $0) }
            let live = names.map { RepoLive(name: $0, path: path($0), branch: "feature/\($0)-cleanup", defaultBranch: "main", worktrees: []) }
            let stashes = (1...10).map { index in
                stash(names[index], "feature/\(names[index])-cleanup", hash: "b\(index)", hoursAgo: Double(index * 20), files: ["src/main.swift"])
            }
            let statuses = ["billing-service", "help-center", "reporting"].map { name in
                RepoStatus(name: name, path: path(name), outcome: .skipped(reason: "Uncommitted changes on main", behind: 2), lastPulled: nil)
            }
            let ready = names.map { BackToMainItem(name: $0, path: path($0), branch: "feature/\($0)-cleanup", defaultBranch: "main", status: .ready) }
            return (live, stashes, statuses, BackToMainPlan(ready: ready, needsChoice: [], blocked: []))
        }

        var planUnpushed: BackToMainPlan {
            let commits = ["api": 2, "mobile-app": 3]
            func counted(_ items: [BackToMainItem]) -> [BackToMainItem] {
                items.map { item in
                    var copy = item
                    copy.unpushedCommits = commits[item.name] ?? 0
                    return copy
                }
            }
            return BackToMainPlan(ready: counted(plan.ready), needsChoice: counted(plan.needsChoice), blocked: plan.blocked)
        }

        var planAfterRun: BackToMainPlan {
            let before = plan
            return BackToMainPlan(ready: [], needsChoice: before.needsChoice.filter { $0.name == "web-app" }, blocked: before.blocked)
        }

        var plan: BackToMainPlan {
            func item(_ name: String, _ branch: String, _ status: BackToMainStatus) -> BackToMainItem {
                BackToMainItem(name: name, path: path(name), branch: branch, defaultBranch: "main", status: status)
            }
            let webFiles = [
                "src/dates/parse.ts", "src/dates/parse.test.ts", "src/dates/format.ts", "src/components/DatePicker.tsx",
                "src/components/DateRange.tsx", "src/hooks/useTimezone.ts", "src/i18n/en.json", "src/i18n/de.json",
                "src/i18n/fr.json", "docs/dates.md", "package.json"
            ].enumerated().map { ChangedFile(status: $0.offset == 1 ? "A" : "M", path: $0.element) }
            return BackToMainPlan(
                ready: [item("api", "feature/login-form", .ready), item("docs-site", "chore/typos", .ready)],
                needsChoice: [
                    item("mobile-app", "wip/offline-mode", .needsChoice(files: [ChangedFile(status: "M", path: "app/sync/OfflineQueue.kt")])),
                    item("web-app", longBranch, .needsChoice(files: webFiles))
                ],
                blocked: [item("infra", "fix/vpc-routes", .blocked(reason: "Rebase in progress"))]
            )
        }

        private func stash(_ repo: String, _ branch: String?, hash: String, hoursAgo: Double, files: [String]) -> RepoSyncStash {
            RepoSyncStash(
                repoName: repo, repoPath: path(repo), hash: hash, base: "0\(hash)", branch: branch,
                created: now.addingTimeInterval(-hoursAgo * 3600),
                files: files.enumerated().map { ChangedFile(status: $0.offset == files.count - 1 && files.count > 1 ? "A" : "M", path: $0.element) }
            )
        }

        var paneStashes: [StashEntry] {
            let promo = ["src/cart/PromoField.tsx", "src/cart/useCart.ts", "src/cart/promo.test.ts"]
            return [
                StashEntry(name: "usual", stash: stash("storefront", "feature/promo-codes", hash: "a1", hoursAgo: 50, files: promo),
                           mode: .usual(branch: "feature/promo-codes")),
                StashEntry(name: "moved", stash: stash("checkout-service", longBranch, hash: "a2", hoursAgo: 3, files: ["src/payments/SavedMethods.tsx", "src/payments/api.ts"]),
                           mode: .newBranch(suggested: "\(longBranch)-restored", reason: .moved(commits: 2))),
                StashEntry(name: "moved-zero", stash: stash("mobile-app", "feature/push-settings", hash: "a3", hoursAgo: 26, files: ["app/settings/Push.kt"]),
                           mode: .newBranch(suggested: "feature/push-settings-restored", reason: .moved(commits: 0))),
                StashEntry(name: "deleted", stash: stash("api", "fix/rate-limits", hash: "a4", hoursAgo: 72, files: ["internal/limits/limits.go", "internal/limits/limits_test.go"]),
                           mode: .newBranch(suggested: "fix/rate-limits-restored", reason: .deleted)),
                StashEntry(name: "detached", stash: stash("infra", nil, hash: "a5", hoursAgo: 5, files: ["modules/vpc/main.tf"]),
                           mode: .newBranch(suggested: "restored", reason: .detached)),
                StashEntry(name: "worktree", stash: stash("billing-service", "feature/refunds", hash: "a6", hoursAgo: 1, files: ["src/refunds/RefundForm.tsx", "src/refunds/api.ts"]),
                           mode: .inWorktree(branch: "feature/refunds", path: refunds.path)),
                StashEntry(name: "worktree-gone", stash: stash("docs-site", "feature/search", hash: "a7", hoursAgo: 30, files: ["content/search.md"]),
                           mode: .inWorktree(branch: "feature/search", path: path("docs-site-search"))),
                StashEntry(name: "waiting", stash: stash("admin-portal", "feature/audit-log", hash: "a8", hoursAgo: 0.1, files: ["src/audit/AuditLog.tsx"]),
                           mode: .waiting(folder: "admin-portal")),
                StashEntry(name: "worktree-drive", stash: stash("api", "old/experiment", hash: "a10", hoursAgo: 80, files: ["internal/cache/cache.go"]),
                           mode: .inWorktree(branch: "old/experiment", path: "/Volumes/Backup/api-archive")),
                StashEntry(name: "worktree-cant-tell", stash: stash("web-app", "demo/q3-review", hash: "a11", hoursAgo: 52, files: ["src/demo/Review.tsx"]),
                           mode: .inWorktree(branch: "demo/q3-review", path: path("team-share/web-app-demo")))
            ]
        }

        var menuStashes: [StashEntry] {
            let justStashed = StashEntry(
                name: "just-stashed", stash: stash("mobile-app", "wip/offline-mode", hash: "a9", hoursAgo: 0, files: ["app/sync/OfflineQueue.kt"]),
                mode: .usual(branch: "wip/offline-mode")
            )
            let all = paneStashes
            return [justStashed, all[0], all[7]]
        }

        private func details(_ repo: String, _ tree: Worktree, changes: [ChangedFile] = [], ignored: [String] = [],
                             readError: String? = nil, driveConnected: Bool = true, headIsKept: Bool = true,
                             folderCheck: FolderCheck = .gone, worktreeInside: String? = nil, isRebasing: Bool = false,
                             hasSubmodules: Bool = false) -> WorktreeDetails {
            WorktreeDetails(
                repoName: repo, repoPath: path(repo), worktree: tree, changes: changes, ignored: ignored,
                hasSubmodules: hasSubmodules, headIsKept: headIsKept, lastCommit: now.addingTimeInterval(-7200), driveConnected: driveConnected,
                readError: readError, folderCheck: tree.prunable ? folderCheck : nil, worktreeInside: worktreeInside, isRebasing: isRebasing
            )
        }

        var worktrees: [WorktreeEntry] {
            let changes = [ChangedFile(status: "M", path: "src/refunds/RefundForm.tsx"), ChangedFile(status: "?", path: "notes.md")]
            return [
                WorktreeEntry(name: "clean", details: details("billing-service", totals)),
                WorktreeEntry(name: "clean-ignored", details: details("api", Worktree(path: path("api-hotfix"), branch: "hotfix/token-refresh", head: "09fc5e1"),
                                                                     ignored: [".env"])),
                WorktreeEntry(name: "changes", details: details("billing-service", refunds, changes: changes, ignored: [".env", "build/", "node_modules/"])),
                WorktreeEntry(name: "changes-submodules", details: details(
                    "mobile-app", Worktree(path: path("mobile-app-sync"), branch: "wip/offline-mode", head: "7cc10ab"), changes: changes,
                    ignored: [".env", "build/"], hasSubmodules: true
                )),
                WorktreeEntry(name: "unreadable", details: details("web-app", Worktree(path: path("web-app-spike"), branch: "spike/charts", head: "e90b1d7"),
                                                                  readError: "Timed out")),
                WorktreeEntry(name: "locked", details: details("mobile-app", Worktree(path: path("mobile-app-release"), branch: "release/2.4", head: "5a2c8f1",
                                                                                      locked: "kept for the release build"))),
                WorktreeEntry(name: "holds-repo", details: details("core-api", Worktree(path: path("core-api-limits"), branch: "fix/rate-limits", head: "4be17d2"),
                                                                  worktreeInside: ".claude/worktrees/fix")),
                WorktreeEntry(name: "rebasing", details: details("docs-site", Worktree(path: path("docs-site-nav"), branch: "detached", head: "d81f0a3"),
                                                                isRebasing: true)),
                WorktreeEntry(name: "gone", details: details("docs-site", Worktree(path: path("docs-site-search"), branch: "feature/search", head: "c3d9e04",
                                                                                  prunable: true))),
                WorktreeEntry(name: "drive", details: details("api", Worktree(path: "/Volumes/Backup/api-archive", branch: "old/experiment", head: "71ce0aa",
                                                                             prunable: true), driveConnected: false)),
                WorktreeEntry(name: "cant-tell", details: details("web-app", Worktree(path: path("team-share/web-app-demo"), branch: "demo/q3-review",
                                                                                 head: "2f7a1c4", prunable: true), folderCheck: .unsure)),
                WorktreeEntry(name: "gone-detached", details: details("infra", Worktree(path: path("infra-bisect"), branch: "detached", head: "8b21f4e",
                                                                                      prunable: true), headIsKept: false))
            ]
        }
    }

    @MainActor
    private static func renderOnboarding(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        let sample = OnboardingSample()
        func onboardingModel(_ start: OnboardingStep) -> OnboardingModel {
            OnboardingModel(settings: model, start: start, checkSetup: { readySetup }, requestGitInstall: {}, makeClient: { nil }, sleep: { _ in },
                            homeDirectory: model.onboardingHome)
        }
        func render(_ name: String, _ onboarding: OnboardingModel, _ step: OnboardingStep, flow: OnboardingFlow = .newInstall,
                    setup: SetupReport? = readySetup, installingGit: Bool = false, history: [OnboardingStep]? = nil) {
            onboarding.loadPreview(step: step, flow: flow, setup: setup, installingGit: installingGit,
                                   history: history ?? Array(flow.steps.prefix { $0 != step }))
            snapshot(OnboardingView().environmentObject(onboarding).environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("onboarding-\(name)-\(suffix).png"))
        }

        let onboarding = onboardingModel(.welcome)
        render("1-welcome", onboarding, .welcome)
        render("2-checklist", onboarding, .checklist)
        render("2-checklist-checking", onboarding, .checklist, setup: nil)
        render("2-checklist-git-missing", onboarding, .checklist, setup: SetupReport())
        render("2-checklist-git-installing", onboarding, .checklist, setup: SetupReport(), installingGit: true)
        render("2-checklist-gh-missing", onboarding, .checklist, setup: SetupReport(gitVersion: "2.54", gitInstalled: true))
        render("2-checklist-gh-signed-out", onboarding, .checklist, setup: SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true))
        render("2-checklist-git-login", onboarding, .checklist,
               setup: SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true, ghSignedIn: true))

        onboarding.showPreview(memberships: sample.memberships, draft: NewInstall.draft(memberships: sample.memberships, folder: sample.folder("Code")))
        render("3-folder", onboarding, .folder)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft)
        render("3-folder-picked", onboarding, .folder)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.arrival)
        render("4-repos", onboarding, .repos)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.choosing)
        render("4-repos-choosing", onboarding, .repos)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.choosing.map { org in
            var collapsed = org
            collapsed.expanded = false
            return collapsed
        })
        render("4-repos-choosing-collapsed", onboarding, .repos)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.oneOrg)
        render("4-repos-one-org", onboarding, .repos)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.loading)
        render("4-repos-loading", onboarding, .repos)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.singleSignOn)
        render("4-repos-sso", onboarding, .repos)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.allHere)
        render("4-repos-all-here-from-settings", onboarding, .repos, flow: .existing, history: [])
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, leftOut: ["pat"])
        render("4-repos-not-organization", onboarding, .repos, flow: .existing, history: [])

        var activity = CloneActivity()
        activity.begin(total: 74)
        for name in sampleRepoNames.prefix(25) { activity.started(sample.folder("Code/\(name)")) }
        for name in sampleRepoNames.prefix(21) { activity.finished(sample.folder("Code/\(name)"), outcome: .cloned) }
        model.showPreviewCloneActivity(activity)
        model.showPreviewProgress(done: 21, total: 74, cloning: true)
        render("5-cloning", onboarding, .cloning)
        var stopping = activity
        stopping.stop()
        model.showPreviewCloneActivity(stopping)
        render("5-cloning-stopping", onboarding, .cloning)
        for name in sampleRepoNames.prefix(25).dropFirst(21) { stopping.finished(sample.folder("Code/\(name)"), outcome: .stopped) }
        model.showPreviewCloneActivity(stopping, stopped: true)
        model.showPreviewIdle()
        render("5-cloning-stopped-by-you", onboarding, .cloning)
        let mac = VolumeSpace(volume: "/", availableBytes: 6_000_000_000)
        let lowSpace = Dictionary(uniqueKeysWithValues: ["Code", "Code/infra"].map { (RepoPaths.key(sample.folder($0)), mac) })
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.arrival, volumeSpaces: lowSpace)
        render("4-repos-low-space", onboarding, .repos)
        let work = VolumeSpace(volume: "/Volumes/Work", availableBytes: 3_200_000_000, name: "Work")
        let external = Dictionary(uniqueKeysWithValues: ["Code", "Code/infra"].map { (RepoPaths.key(sample.folder($0)), work) })
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.arrival, volumeSpaces: external)
        render("4-repos-low-space-external", onboarding, .repos)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft)
        model.showPreviewCloneProblem(AppModel.StopReason.accessFailed)
        render("5-cloning-stopped", onboarding, .cloning)
        model.showPreviewCloneProblem(nil)
        render("6-done", onboarding, .done)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, notCloning: ["acme-research"])
        render("6-done-not-cloning", onboarding, .done)

        let sources = model.sources
        let memberships = model.memberships
        model.showPreviewOrganizations(sample.migrated, memberships: sample.memberships, problems: [:], repoCount: 86)
        let whatsNew = onboardingModel(.whatsNew)
        whatsNew.showPreview(memberships: sample.memberships, draft: sample.whatsNewDraft, localRepos: sample.localRepos,
                             repoCounts: ["acme-infrastructure": 14, "acme-sales": 31])
        render("whats-new", whatsNew, .whatsNew, flow: .whatsNew)
        model.showPreviewOrganizations(sample.migratedWithoutCloning, memberships: sample.hiddenMemberships, problems: [:], repoCount: 86)
        whatsNew.showPreview(
            memberships: sample.hiddenMemberships,
            draft: WhatsNew.draft(sources: sample.migratedWithoutCloning, memberships: sample.hiddenMemberships, defaultFolder: sample.folder("Code")),
            localRepos: sample.localRepos, repoCounts: ["acme-sales": 31]
        )
        render("whats-new-not-cloning", whatsNew, .whatsNew, flow: .whatsNew)
        model.showPreviewOrganizations(sample.migrated, memberships: sample.memberships, problems: [:], repoCount: 86)
        whatsNew.showPreview(memberships: sample.memberships, draft: sample.whatsNewDraft, localRepos: sample.localRepos,
                             repoCounts: ["acme-infrastructure": 14, "acme-sales": 31], planningFolder: sample.folder("Code/infra"))
        render("whats-new-planning", whatsNew, .whatsNew, flow: .whatsNew)
        whatsNew.showPreview(memberships: sample.memberships, moves: [sample.smallMove], choosing: ["acme-infrastructure"])
        render("whats-new-move", whatsNew, .move, flow: .whatsNew)
        whatsNew.showPreview(memberships: sample.memberships, moves: [sample.longMove], choosing: ["acme-infrastructure"])
        render("whats-new-move-long", whatsNew, .move, flow: .whatsNew)
        model.showPreviewProgress(done: 39, total: 78)
        render("whats-new-move-syncing", whatsNew, .move, flow: .whatsNew)
        model.showPreviewIdle()
        model.showPreviewOrganizations(sources, memberships: memberships, problems: [:], repoCount: 86)
    }

    // States that only a click, a move in progress or an unusual setting shows.
    @MainActor
    private static func renderHiddenStates(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V, stepsOpen: Bool = false) {
            snapshot(view.environmentObject(model).environment(\.singleSignOnStepsOpen, stepsOpen), appearance: appearance,
                     to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        func render(_ name: String, _ onboarding: OnboardingModel, _ step: OnboardingStep, flow: OnboardingFlow, stepsOpen: Bool = false) {
            onboarding.loadPreview(step: step, flow: flow, setup: readySetup, history: Array(flow.steps.prefix { $0 != step }))
            snapshot(OnboardingView().environmentObject(onboarding).environmentObject(model).environment(\.singleSignOnStepsOpen, stepsOpen),
                     appearance: appearance, to: outDir.appendingPathComponent("onboarding-\(name)-\(suffix).png"))
        }
        func onboardingModel(_ start: OnboardingStep) -> OnboardingModel {
            OnboardingModel(settings: model, start: start, checkSetup: { readySetup }, requestGitInstall: {}, makeClient: { nil }, sleep: { _ in },
                            homeDirectory: model.onboardingHome)
        }

        let organizations = OrganizationSample()
        let sources = organizations.sources
        model.showPreviewIdle()
        model.showPreviewOrganizations(sources, memberships: organizations.memberships, problems: organizations.problems, repoCount: 117)
        render("settings-organizations-sso-steps", SettingsPage().pagePreview(), stepsOpen: true)
        // Narrower than the panel, so the Other repos name is longer than its room, as a longer name would be.
        render("settings-organizations-narrow", SettingsPage().pagePreview(width: Metric.narrowWindow.width - Sidebar.compactWidth))
        let otherOff = RepoSources(orgs: sources.orgs, other: OtherRepos(enabled: false, folderPath: organizations.folder("Desktop/Code")))
        model.showPreviewOrganizations(otherOff, memberships: organizations.memberships, problems: [:], repoCount: 117)
        render("settings-organizations-other-off", SettingsPage().pagePreview())
        model.showPreviewOrganizations(
            sources, memberships: organizations.memberships, problems: [:], repoCount: 117, missingFolders: [organizations.folder("Desktop/Code")]
        )
        render("settings-organizations-other-missing", SettingsPage().pagePreview())

        let sample = OnboardingSample()
        let onboarding = onboardingModel(.welcome)
        onboarding.showPreview(
            memberships: sample.hiddenMemberships, draft: NewInstall.draft(memberships: sample.hiddenMemberships, folder: sample.folder("Code"))
        )
        render("3-folder-sso-steps", onboarding, .folder, flow: .newInstall, stepsOpen: true)
        onboarding.showPreview(memberships: sample.memberships, draft: sample.pickedDraft, orgRepos: sample.singleSignOn)
        render("4-repos-sso-steps", onboarding, .repos, flow: .newInstall, stepsOpen: true)

        model.showPreviewOrganizations(sample.migratedWithoutCloning, memberships: sample.hiddenMemberships, problems: [:], repoCount: 86)
        let whatsNew = onboardingModel(.whatsNew)
        whatsNew.showPreview(
            memberships: sample.hiddenMemberships,
            draft: WhatsNew.draft(sources: sample.migratedWithoutCloning, memberships: sample.hiddenMemberships, defaultFolder: sample.folder("Code")),
            localRepos: sample.localRepos, repoCounts: ["acme-sales": 31]
        )
        render("whats-new-sso-steps", whatsNew, .whatsNew, flow: .whatsNew, stepsOpen: true)
        model.showPreviewOrganizations(sample.migrated, memberships: sample.memberships, problems: [:], repoCount: 86)
        whatsNew.showPreview(memberships: sample.memberships, moves: [sample.longMove], choosing: ["acme-infrastructure"], moving: true)
        model.showPreviewActing(done: 3, total: sample.longMove.moving.count)
        render("whats-new-move-moving", whatsNew, .move, flow: .whatsNew)
        model.showPreviewIdle()
    }

    // The menu while Stop ends the clones in flight, and the run it leaves.
    @MainActor
    private static func renderCloneStop(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render(_ name: String, _ pane: Pane = .main) {
            model.pane = pane
            snapshot(MenuPanel().environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let history = model.history
        let actions = model.actionHistory
        let sample = OnboardingSample()
        var activity = CloneActivity()
        activity.begin(total: 74)
        for name in sampleRepoNames.prefix(25) { activity.started(sample.folder("Code/\(name)")) }
        for name in sampleRepoNames.prefix(21) { activity.finished(sample.folder("Code/\(name)"), outcome: .cloned) }
        activity.stop()
        model.showPreviewCloneActivity(activity)
        model.showPreviewProgress(done: 21, total: 74, cloning: true)
        render("cloning-stopping")

        model.showPreviewIdle()
        let cloned = Array(sampleRepoNames.prefix(21))
        var run = SyncRun(
            started: Date().addingTimeInterval(-90), duration: 64, trigger: .manual, repoCount: 21, cloned: cloned,
            clonedPaths: cloned.map { sample.folder("Code/\($0)") }
        )
        run.clonesStopped = ClonesStopped(done: 21, total: 74)
        model.loadPreviewHistory([run] + history, actions: actions)
        model.showPreviewResult(run.summary)
        render("main-clone-stopped")
        snapshot(HistoryPage(expanded: [run.id]).pagePreview().environmentObject(model), appearance: appearance,
                 to: outDir.appendingPathComponent("history-clone-stopped-\(suffix).png"))

        model.loadPreviewHistory(history, actions: actions)
        model.showPreviewResult(nil)
        model.showPreviewCloneActivity(CloneActivity())
        model.pane = .main
    }

    // The menu after state.json couldn't be read, Choose repos opened from its note, and a hold left on one org.
    @MainActor
    private static func renderCloneHold(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render(_ name: String) {
            snapshot(MenuPanel().environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        func renderOnboarding(_ name: String, _ onboarding: OnboardingModel) {
            snapshot(OnboardingView().environmentObject(onboarding).environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("onboarding-\(name)-\(suffix).png"))
        }
        let sources = model.sources
        let memberships = model.memberships
        let sample = OnboardingSample()
        model.showPreviewOrganizations(sample.migrated, memberships: sample.memberships, problems: [:], repoCount: 86)
        model.showPreviewCloneHold(true)
        model.pane = .main
        render("main-clone-held")

        let onboarding = OnboardingModel(
            settings: model, start: .repos, choosing: ["acme-engineering"], checkSetup: { readySetup }, requestGitInstall: {}, makeClient: { nil },
            sleep: { _ in }, homeDirectory: model.onboardingHome
        )
        onboarding.showPreview(memberships: sample.memberships, orgRepos: sample.held, choosing: ["acme-engineering"])
        onboarding.loadPreview(step: .repos, flow: .existing, setup: readySetup)
        renderOnboarding("4-repos-clone-held", onboarding)

        // acme-engineering was chosen; acme-research's repos couldn't load, so it stays held.
        model.showPreviewOrganizations(sample.partlyHeld, memberships: sample.hiddenMemberships, problems: ["acme-research": .ssoRequired(nil)],
                                       repoCount: 86)
        model.showPreviewCloneHold(true, owners: ["acme-research"])
        render("main-clone-held-partly")
        snapshot(SettingsPage().pagePreview().environmentObject(model), appearance: appearance,
                 to: outDir.appendingPathComponent("settings-clone-held-partly-\(suffix).png"))
        model.pane = .main
        onboarding.showPreview(memberships: sample.memberships, stillHeld: ["acme-research"])
        onboarding.loadPreview(step: .done, flow: .existing, setup: readySetup)
        renderOnboarding("6-done-clone-held-partly", onboarding)

        model.showPreviewCloneHold(false)
        model.showPreviewOrganizations(sources, memberships: memberships, problems: [:], repoCount: 86)
    }

    // Every box the menu shows above its lists at once, with and without a short screen limiting the panel.
    @MainActor
    private static func renderEveryBanner(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        let sources = model.sources
        let memberships = model.memberships
        showEveryBanner(model)
        snapshot(MenuPanel().environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("main-every-banner-\(suffix).png"))
        snapshot(MenuPanel().environmentObject(model).environment(\.panelHeightLimit, shortScreenLimit), appearance: appearance,
                 to: outDir.appendingPathComponent("main-every-banner-short-screen-\(suffix).png"))
        showOneProblem(model)
        snapshot(MenuPanel().environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("main-one-problem-\(suffix).png"))
        snapshot(MenuPanel().environmentObject(model).environment(\.panelHeightLimit, shortScreenLimit), appearance: appearance,
                 to: outDir.appendingPathComponent("main-one-problem-short-screen-\(suffix).png"))
        model.showPreviewCloneHold(false)
        model.showPreviewSetup(readySetup, login: "jdoe")
        model.showPreviewOrganizations(sources, memberships: memberships, problems: [:], repoCount: 86)
        showMenuSample(model)
    }

    // Nothing needs the person, so the panel shows its one quiet line.
    @MainActor
    private static func renderAllGood(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        let sample = ActionSample()
        let live = ["api", "docs-site", "web-app"].map { RepoLive(name: $0, path: sample.path($0), branch: "main", defaultBranch: "main", worktrees: []) }
        model.showPreviewIdle()
        model.showPreviewAccess(.working)
        model.showPreviewActions(live: live, repoCount: 86, lastSync: sample.lastSync, stashes: [], restoreModes: [:], worktrees: [], plan: nil, result: nil)
        model.showPreviewStatuses(
            live.map { RepoStatus(name: $0.name, path: $0.path, outcome: .current, lastPulled: Date()) },
            repos: live.map {
                RepoRef(
                    name: $0.name, url: URL(fileURLWithPath: $0.path, isDirectory: true), owner: "acme-engineering",
                    folder: URL(fileURLWithPath: $0.path).deletingLastPathComponent().path
                )
            }
        )
        let previousHistory = model.history
        model.loadPreviewHistory([])
        model.pane = .main
        snapshot(MenuPanel().environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("main-all-good-\(suffix).png"))
        snapshot(MenuPanel().environmentObject(model).environment(\.panelHeightLimit, shortScreenLimit), appearance: appearance,
                 to: outDir.appendingPathComponent("main-all-good-short-screen-\(suffix).png"))
        model.loadPreviewHistory(previousHistory)
        showMenuSample(model)
    }

    @MainActor
    private static func renderHolds(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let waits = (low: model.waitsInLowPower, hotspots: model.waitsOnHotspots)
        model.pane = .main
        showMenuSample(model)
        model.showPreviewOnline(lastSync: Date().addingTimeInterval(-23 * 3600))
        model.showPreviewHold(pause: .tomorrowMorning(from: Date(), calendar: .current))
        render("main-paused", MenuPanel())
        render("repos-paused", ReposView().windowPreview())
        model.showPreviewHold(isLowPower: true)
        render("main-low-power", MenuPanel())
        model.showPreviewHold(networkCost: .hotspot)
        model.showPreviewOnline(lastSync: Date().addingTimeInterval(-2 * 3600))
        render("main-hotspot", MenuPanel())
        model.showPreviewWaits(lowPower: false, hotspots: true)
        render("settings-schedule-waits", SettingsPage().pagePreview())
        model.showPreviewWaits(lowPower: waits.low, hotspots: waits.hotspots)
        model.showPreviewHold()
        showMenuSample(model)
    }

    // One repo syncing on its own, from its row in the menu and in the window.
    @MainActor
    private static func renderSingleSync(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        model.pane = .main
        showMenuSample(model)
        model.dismissActionResult()
        model.showPreviewSingleSync(model.needsAttention.first?.path)
        render("main-syncing-one", MenuPanel())
        model.showPreviewSingleSync(ActionSample().path("api"))
        render("repos-syncing-one", ReposView().windowPreview())
        model.showPreviewSingleSync(nil)
        showMenuSample(model)
    }

    // The arrow keys on a repo that can go back to main.
    @MainActor
    private static func renderKeyboardRow(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        model.pane = .main
        showMenuSample(model)
        let highlight = MenuHighlight(row: .repo(.offMain, path: ActionSample().path("web-app")))
        snapshot(MenuPanel(highlight: highlight).environmentObject(model), appearance: appearance,
                 to: outDir.appendingPathComponent("main-keyboard-row-\(suffix).png"))
    }

    // Shorter than what a 13-inch screen leaves the panel with the Dock showing.
    static let shortScreenLimit: CGFloat = 600

    // gh signed out, an org asking for single sign-on, a missing folder, one that can't be read, a gone org, the clone hold and a result.
    @MainActor
    static func showEveryBanner(_ model: AppModel) {
        let sample = OrganizationSample()
        showMenuSample(model, result: "Moved 3 repos back to main. Stashed changes in mobile-app first. Skipped web-app, which has a merge in progress.")
        model.showPreviewOrganizations(
            sample.withALeftFolder, memberships: sample.memberships, problems: ["acme-infrastructure": .ssoRequired(nil)], repoCount: 117,
            missingFolders: [sample.folder("Desktop/Code")], unreadableFolders: [sample.folder("Code/infra")], goneOrganizations: ["acme-sales"]
        )
        model.showPreviewCloneHold(true, owners: ["acme-engineering"])
        model.showPreviewSetup(SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true), login: nil)
        model.pane = .main
    }

    // One organization waiting for single sign-on and nothing else.
    @MainActor
    static func showOneProblem(_ model: AppModel) {
        showEveryBanner(model)
        model.showPreviewOrganizations(
            model.sources, memberships: model.memberships, problems: ["acme-infrastructure": .ssoRequired(nil)], repoCount: 117
        )
        model.showPreviewCloneHold(false)
        model.showPreviewSetup(readySetup, login: "jdoe")
        model.showPreviewResult(nil)
    }

    // Being offline, and each failure with the one next step it offers.
    @MainActor
    private static func renderRecovery(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render(_ name: String) {
            model.pane = .main
            snapshot(MenuPanel().environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        func renderSettings(_ name: String) {
            snapshot(SettingsPage().pagePreview().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let lastSync = ActionSample().lastSync
        let hoursAgo = Date().addingTimeInterval(-2 * 60 * 60)
        model.showPreviewIdle()
        model.showPreviewUnreachable(lastSync: hoursAgo, attempt: Date().addingTimeInterval(-10), networkUp: false)
        render("main-offline-after-wake")
        renderSettings("settings-offline")
        model.showPreviewMissingFolders(model.sources.folders)
        render("main-offline-folder-missing")
        model.showPreviewMissingFolders([])
        model.showPreviewUnreachable(lastSync: hoursAgo, attempt: Date().addingTimeInterval(-10), networkUp: true)
        render("main-unreachable-retrying")
        model.showPreviewUnreachable(lastSync: hoursAgo, attempt: Date().addingTimeInterval(-10), networkUp: true, tries: SyncSchedule.failingAfter)
        render("main-unreachable-failing")
        renderSettings("settings-unreachable-failing")
        model.showPreviewOnline(lastSync: lastSync)
        model.showPreviewAccess(.refused(detail: "git@github.com: Permission denied (publickey)."), overHTTPS: false)
        render("main-refused-ssh")
        renderSettings("settings-refused-ssh")
        model.showPreviewAccess(.refused(detail: "Host key verification failed."), overHTTPS: false)
        render("main-refused-request")
        model.showPreviewAccess(.refused(detail: "Authentication failed"))
        renderSettings("settings-refused-https")

        let onboarding = OnboardingModel(
            settings: model, start: .cloning, checkSetup: { readySetup }, requestGitInstall: {}, makeClient: { nil }, sleep: { _ in },
            homeDirectory: model.onboardingHome
        )
        func renderCloning(_ name: String) {
            onboarding.loadPreview(step: .cloning, flow: .newInstall, setup: readySetup, history: Array(OnboardingFlow.newInstall.steps.prefix { $0 != .cloning }))
            snapshot(OnboardingView().environmentObject(onboarding).environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("onboarding-\(name)-\(suffix).png"))
        }
        model.showPreviewCloneProblem(AppModel.StopReason.accessFailed)
        renderCloning("5-cloning-stopped-refused")
        model.showPreviewUnreachable(lastSync: hoursAgo, attempt: Date(), networkUp: false)
        model.showPreviewCloneProblem(AppModel.StopReason.unreachable)
        renderCloning("5-cloning-stopped-offline")
        model.showPreviewUnreachable(lastSync: hoursAgo, attempt: Date(), networkUp: true)
        model.showPreviewCloneProblem(AppModel.StopReason.unreachable)
        renderCloning("5-cloning-stopped-unreachable")
        model.showPreviewOnline(lastSync: lastSync)
        model.showPreviewAccess(.unknown)
        let listing = ListingStopCopy.make(owners: ["acme-engineering"], problems: [.accessRefused("GitHub answered 502")])
        model.showPreviewCloneProblem(listing.problem, nextStep: listing.nextStep)
        renderCloning("5-cloning-stopped-listing")
        let singleSignOn = ListingStopCopy.make(owners: ["acme-research"], problems: [.ssoRequired(nil)])
        model.showPreviewCloneProblem(singleSignOn.problem, nextStep: singleSignOn.nextStep)
        renderCloning("5-cloning-stopped-sso")
        model.showPreviewCloneProblem(nil)
        model.showPreviewOnline(lastSync: lastSync)

        // A machine left running for months, on a screen with room for 640 points: the lists scroll, the header and footer stay.
        let busy = ActionSample().busyMenu
        let statuses = model.statuses
        model.showPreviewActions(
            live: busy.live, repoCount: 120, lastSync: lastSync, stashes: busy.stashes, restoreModes: [:], worktrees: [], plan: busy.plan, result: nil
        )
        model.showPreviewStatuses(busy.statuses)
        model.pane = .main
        snapshot(MenuPanel().environmentObject(model).environment(\.panelHeightLimit, 640), appearance: appearance,
                 to: outDir.appendingPathComponent("main-long-\(suffix).png"))
        model.showPreviewStatuses(statuses)
        showMenuSample(model)
    }

    // Generic names only, like the other samples.
    private struct OnboardingSample {
        func folder(_ relative: String) -> String {
            sampleHome.appendingPathComponent(relative).path
        }

        let memberships = Memberships(logins: ["acme-engineering", "acme-infrastructure", "acme-sales"], ssoHidden: [])
        let hiddenMemberships = Memberships(logins: ["acme-engineering", "acme-sales"], ssoHidden: ["acme-research"])

        var pickedDraft: RepoSources {
            let draft = NewInstall.draft(memberships: memberships, folder: folder("Code"))
            let ticked = ["acme-engineering", "acme-infrastructure", "acme-sales"].reduce(draft) { OrgDraft.ticking($1, true, in: $0) }
            return OrgDraft.choosingFolder(folder("Code/infra"), for: "acme-infrastructure", in: ticked)
        }

        var migrated: RepoSources {
            RepoSources(orgs: [OrgFolder(owner: "acme-engineering", folderPath: folder("Code"), enabled: true)], other: nil)
        }

        var migratedWithoutCloning: RepoSources {
            RepoSources(orgs: [OrgFolder(owner: "acme-engineering", folderPath: folder("Code"), enabled: true, clones: false)], other: nil)
        }

        var whatsNewDraft: RepoSources {
            let draft = WhatsNew.draft(sources: migrated, memberships: memberships, defaultFolder: folder("Code"))
            return OrgDraft.choosingFolder(folder("Code/infra"), for: "acme-infrastructure", in: OrgDraft.ticking("acme-infrastructure", true, in: draft))
        }

        var localRepos: [RepoRef] {
            let engineering = (1...86).map { String(format: "service-%02d", $0) }.map { repo($0, owner: "acme-engineering") }
            return engineering + [repo("terraform-modules", owner: "acme-infrastructure"), repo("shared-ci", owner: "acme-infrastructure")]
        }

        private func repo(_ name: String, owner: String) -> RepoRef {
            RepoRef(name: name, url: URL(fileURLWithPath: folder("Code/\(name)"), isDirectory: true), owner: owner, folder: folder("Code"))
        }

        private func move(_ names: [String], staying: [(name: String, reason: String)]) -> MovePlan {
            let moving = names.enumerated().map { index, name in
                MoveItem(repo: repo(name, owner: "acme-infrastructure"), worktreesInside: index == 0 ? 1 : 0)
            }
            return MovePlan(org: "acme-infrastructure", from: [folder("Code")], to: folder("Code/infra"), moving: moving, staying: staying)
        }

        var smallMove: MovePlan {
            move(["terraform-modules"], staying: [(name: "shared-ci", reason: MovePlanner.nameTaken(in: folder("Code/infra")))])
        }

        var longMove: MovePlan {
            move(["terraform-modules", "vpc-config", "dns-records", "k8s-manifests", "monitoring", "alerting", "ci-runners"],
                 staying: [(name: "shared-ci", reason: MovePlanner.nameTaken(in: folder("Code/infra")))])
        }

        private func org(_ name: String, _ names: [String], folder relative: String = "Code", here: Set<String> = [], archived: Set<String> = [],
                         unticked: Set<String> = [], taken: [String: String] = [:], inTheWay: Set<String> = [],
                         state: ReposLoadState = .loaded, expanded: Bool = false, removed: Set<String> = [], held: Bool = false) -> OrgRepos {
            let repos = names.enumerated().map { index, repo in
                GitHubRepo(
                    name: repo, cloneURL: URL(string: "https://github.com/\(name)/\(repo).git")!,
                    sizeKB: [131, 47_100, 207_000, 131, 4_200, 131][index % 6], archived: archived.contains(repo), owner: name
                )
            }
            let path = folder(relative)
            let disk = ChoiceDisk(
                here: Dictionary(uniqueKeysWithValues: here.map { (RepoName.key($0), RepoPaths.path(of: $0, in: path)) }), takenBy: taken,
                inTheWay: RepoName.keys(inTheWay)
            )
            let choices = OnboardingModel.choices(
                for: repos, folder: path, disk: disk, excluded: Set(unticked.map { RepoPaths.path(of: $0, in: path) }),
                known: removed.isEmpty ? nil : Set(removed.map { RepoPaths.path(of: $0, in: path) }), held: held
            )
            return OrgRepos(org: name, folder: folder(relative), state: state, choices: state == .loaded ? choices : [], expanded: expanded)
        }

        private var engineeringNames: [String] {
            ["admin-portal", "api", "billing-service", "checkout-service", "docs-site", "legacy-app", "mobile-app", "notifications",
             "search-service"] + (1...77).map { String(format: "service-%02d", $0) }
        }

        private let infrastructureNames = ["shared-ci", "terraform-modules", "vpc-config", "dns-records", "k8s-manifests", "legacy-ansible",
                                           "monitoring", "alerting", "ci-runners", "secrets-sync", "backup-jobs", "edge-proxy", "status-page"]

        private var salesNames: [String] {
            ["crm-sync", "lead-scoring", "email-sync"] + (1...28).map { String(format: "sales-%02d", $0) }
        }

        var arrival: [OrgRepos] {
            [
                org("acme-engineering", engineeringNames, here: ["api", "docs-site"]),
                org("acme-infrastructure", infrastructureNames, folder: "Code/infra", here: ["shared-ci"], archived: ["legacy-ansible"]),
                org("acme-sales", salesNames)
            ]
        }

        var choosing: [OrgRepos] {
            [
                org("acme-engineering", engineeringNames, here: ["api", "docs-site"], unticked: ["legacy-app", "mobile-app"]),
                org("acme-infrastructure", infrastructureNames, folder: "Code/infra", here: ["shared-ci"], archived: ["legacy-ansible"],
                    unticked: ["vpc-config", "dns-records", "alerting", "ci-runners"], expanded: true),
                org("acme-sales", [], state: .failed(OnboardingModel.reposUnreachable))
            ]
        }

        var oneOrg: [OrgRepos] {
            [org("acme-infrastructure", Array(infrastructureNames.prefix(7)), folder: "Code/infra", here: ["shared-ci"],
                 archived: ["legacy-ansible"], unticked: ["vpc-config", "dns-records"], taken: ["k8s-manifests": "acme-engineering"],
                 inTheWay: ["monitoring"], expanded: true)]
        }

        var loading: [OrgRepos] {
            [
                org("acme-engineering", engineeringNames, here: ["api", "docs-site"]),
                org("acme-infrastructure", [], state: .loading),
                org("acme-sales", [], state: .loading)
            ]
        }

        var allHere: [OrgRepos] {
            [
                org("acme-engineering", engineeringNames, here: Set(engineeringNames)),
                org("acme-sales", salesNames, here: Set(salesNames))
            ]
        }

        // Known from history and gone, or with nothing to say whether they were here, so all start unticked.
        var held: [OrgRepos] {
            let here = Set(engineeringNames.dropFirst(9))
            return [org("acme-engineering", engineeringNames, here: here, expanded: true, removed: ["legacy-app", "docs-site", "mobile-app"], held: true)]
        }

        var partlyHeld: RepoSources {
            RepoSources(orgs: [
                OrgFolder(owner: "acme-engineering", folderPath: folder("Code"), enabled: true),
                OrgFolder(owner: "acme-research", folderPath: folder("Code/research"), enabled: true)
            ], other: nil)
        }

        var singleSignOn: [OrgRepos] {
            [
                org("acme-engineering", engineeringNames, here: ["api", "docs-site"]),
                org("acme-research", [], state: .ssoRequired(nil)),
                org("acme-sales", salesNames)
            ]
        }
    }

    // Samples live under the preview's own folder, never in the person's home.
    private static var sampleHome: URL {
        let temporary = FileManager.default.temporaryDirectory
        return RunMode.preview.folders(applicationSupport: temporary, home: temporary, temporary: temporary).home
    }

    private static let readySetup = SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true, ghSignedIn: true, gitUsesLogin: true)

    private static let sampleRepoNames = [
        "admin-portal", "api-gateway", "billing-service", "booking-widget", "web-app", "build-cache",
        "search-index", "notifications-api", "user-service", "data-warehouse", "mobile-app",
        "mobile-config", "email-templates", "feature-flags", "auth-service", "infra-terraform", "invoice-exports",
        "storefront", "notifications", "docs-site", "payments", "help-center", "search-service", "reporting",
        "job-scheduler", "sdk-core", "sdk-tools", "realtime-gateway", "support-tools", "task-runner"
    ]

    private static func sampleHistory() -> [SyncRun] {
        let now = Date()
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        let skipped = [SkippedRepo(name: "help-center", reason: "Uncommitted changes on main", behind: 3)]
        return [
            SyncRun(started: ago(0.2), duration: 8, trigger: .manual, repoCount: 78,
                    pulled: [
                        PulledRepo(name: "sdk-core", count: 14, commits: [
                            Commit(sha: "4e1a9c2", subject: "Add search endpoint"),
                            Commit(sha: "b77d013", subject: "Fix date parsing"),
                            Commit(sha: "09fc5e1", subject: "Bump HTTP client")
                        ]),
                        PulledRepo(name: "user-service", count: 1, commits: [
                            Commit(sha: "e90b1d7", subject: "Fix login redirect")
                        ])
                    ],
                    skipped: skipped,
                    cloned: ["sdk-tools", "invoice-exports", "mobile-config"]),
            SyncRun(started: ago(1), duration: 7, trigger: .schedule, repoCount: 78, skipped: skipped),
            SyncRun(started: ago(2), duration: 7, trigger: .schedule, repoCount: 78, skipped: skipped),
            SyncRun(started: ago(3), duration: 30, trigger: .schedule, repoCount: 78, stopped: "Couldn't reach GitHub"),
            SyncRun(started: ago(4), duration: 9, trigger: .schedule, repoCount: 78,
                    pulled: [PulledRepo(name: "realtime-gateway", count: 5, commits: [])]),
            SyncRun(started: ago(26), duration: 8, trigger: .schedule, repoCount: 78,
                    pulled: [PulledRepo(name: "help-center", count: 2, commits: [])]),
            SyncRun(started: ago(27), duration: 8, trigger: .schedule, repoCount: 78),
            SyncRun(started: ago(24 * 6), duration: 9, trigger: .schedule, repoCount: 78,
                    skipped: skipped, failed: [FailedRepo(name: "billing-service", reason: "Timed out after 60 seconds")]),
            SyncRun(started: ago(24 * 400), duration: 8, trigger: .schedule, repoCount: 70,
                    pulled: [PulledRepo(name: "api", count: 2, commits: [])])
        ]
    }

    // `REPOSYNC_PREVIEW_ONLY=main,repos` draws just those screens, in both appearances.
    private static func isWanted(_ url: URL) -> Bool {
        let onlyVariable = "REPOSYNC_PREVIEW_ONLY"
        guard let only = ProcessInfo.processInfo.environment[onlyVariable] else { return true }
        let name = url.deletingPathExtension().lastPathComponent
        return only.split(separator: ",").contains { name == "\($0)-light" || name == "\($0)-dark" }
    }

    @MainActor
    private static func snapshot<V: View>(_ view: V, appearance: NSAppearance.Name, to url: URL) {
        guard isWanted(url) else { return }
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        // Always 2x, whatever screen this runs on, so renders compare across rounds.
        let renderScale: CGFloat = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * renderScale), pixelsHigh: Int(host.bounds.height * renderScale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        rep.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.contentView = nil
        window.close()
    }

    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--sync-once") else { return }
        let folder = args.indices.contains(flag + 1)
            ? URL(fileURLWithPath: args[flag + 1])
            : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await syncOnce(folder: folder)
            done.signal()
        }
        done.wait()
        exit(0)
    }

    private static func syncOnce(folder: URL) async {
        let repos = await SyncEngine.discover(
            sources: RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: folder.path)),
            resolvedOwners: [:], excluded: []
        )
        print("Found \(repos.count) GitHub repos in \(folder.path)")
        guard let first = repos.first else { return }

        let access = await SyncEngine.checkAccess(using: first)
        print("GitHub access: \(access)")
        guard access.isWorking else { return }

        let outcomes = await concurrentMap(repos, limit: 8) { repo in (repo, await SyncEngine.sync(repo)) }
        for (repo, result) in outcomes {
            let outcome = result.outcome
            let live = await SyncEngine.live(repo)
            let trees = live.worktrees.map { "\($0.branch)@\($0.folderName)" }.joined(separator: ", ")
            let pulledCommits = result.commits.map { "\($0.sha) \($0.subject)" }.joined(separator: "; ")
            print("\(repo.name): \(outcome)\(pulledCommits.isEmpty ? "" : " [\(pulledCommits)]") | on \(live.branch) (default \(live.defaultBranch))\(trees.isEmpty ? "" : " | worktrees: \(trees)")")
        }
    }
}

private extension View {
    func windowPreview() -> some View {
        frame(width: Metric.window.width, height: Metric.window.height)
    }

    func pagePreview(width: CGFloat = Metric.window.width - Metric.sidebar, height: CGFloat = 960) -> some View {
        frame(width: width - Metric.sheetInset, height: height).background(Palette.solid)
    }

    func sheetPreview() -> some View {
        frame(width: Metric.sheetWidth).background(Palette.solid)
    }
}

// Each menu bar icon state at menu bar size and enlarged, on a strip shaded like the menu bar.
private struct MenuBarIconSheet: View {
    private static let variants: [(String, MenuBarIconState, CGFloat)] = [
        ("Idle", .idle, 1),
        ("Syncing", MenuBarIconState(badge: nil, isSyncing: true), 1),
        ("Syncing, faintest", MenuBarIconState(badge: nil, isSyncing: true), MenuBarIconPulse.faintest),
        ("Attention", MenuBarIconState(badge: .attention, isSyncing: false), 1),
        ("Failure", MenuBarIconState(badge: .failure, isSyncing: false), 1),
        ("Attention, syncing", MenuBarIconState(badge: .attention, isSyncing: true), 1),
        ("Failure, syncing", MenuBarIconState(badge: .failure, isSyncing: true), 1),
        ("Update", MenuBarIconState(badge: .update, isSyncing: false), 1),
        ("Update, syncing", MenuBarIconState(badge: .update, isSyncing: true), 1),
        ("Paused", MenuBarIconState(badge: nil, isSyncing: false, isPaused: true), 1),
        ("Paused, failure", MenuBarIconState(badge: .failure, isSyncing: false, isPaused: true), 1),
        ("Paused, syncing", MenuBarIconState(badge: nil, isSyncing: true, isPaused: true), 1)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row(scale: 1)
            row(scale: 4)
            HStack(spacing: 0) {
                ForEach(Self.variants.indices, id: \.self) { index in
                    Text(Self.variants[index].0).font(.caption).foregroundStyle(.secondary).frame(width: 96)
                }
            }
        }
        .padding(16)
    }

    private func row(scale: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Self.variants.indices, id: \.self) { index in
                let variant = Self.variants[index]
                Image(nsImage: MenuBarIcon.image(for: variant.1, discOpacity: variant.2))
                    .resizable()
                    .frame(width: MenuBarIcon.size.width * scale, height: MenuBarIcon.size.height * scale)
                    .frame(width: 96, height: 24 * scale)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).brightness(-0.03))
    }
}
