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
        model.showPreviewSetup(readySetup, login: "erikmaday")
        if args.indices.contains(flag + 2) {
            model.loadPreviewState(from: URL(fileURLWithPath: args[flag + 2]))
            model.loadPreviewHistory(sampleHistory())
        }
        RunLoop.main.run(until: Date().addingTimeInterval(4))
        showMenuSample(model)
        model.showPreviewOrganizations(OrganizationSample().plain, memberships: nil, problems: [:], repoCount: 86)

        var panes: [(String, Pane)] = [("main", .main), ("history", .history), ("settings", .settings)]
        if let notable = model.history.first(where: { !$0.pulled.isEmpty }) { panes.append(("run", .run(notable.id))) }

        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (name, pane) in panes {
                model.pane = pane
                snapshot(MenuPanel().environmentObject(model), appearance: appearance,
                         to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
            }
            model.pane = .main
            model.showPreviewProgress(done: 39, total: 78)
            snapshot(MenuPanel().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("syncing-\(suffix).png"))
            model.showPreviewProgress(done: 21, total: 74, cloning: true)
            snapshot(MenuPanel().environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("cloning-\(suffix).png"))
            model.showPreviewProgress(done: 39, total: 78)
            snapshot(ReposView().environmentObject(model).frame(width: 820, height: 560), appearance: appearance,
                     to: outDir.appendingPathComponent("repos-\(suffix).png"))
            renderProblems(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderOrganizations(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderActions(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
            renderOnboarding(model: model, appearance: appearance, suffix: suffix, outDir: outDir)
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
        let access = model.access
        model.showPreviewIdle()
        model.showPreviewAccess(.refused(detail: "Authentication failed"))
        render("main-refused")
        render("settings-refused", .settings)
        model.showPreviewSetup(SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true, ghSignedIn: true), login: nil)
        render("main-git-login-refused")
        model.showPreviewAccess(access)
        model.showPreviewSetup(SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true), login: nil)
        render("main-gh-signed-out")
        render("settings-gh-signed-out", .settings)
        model.showPreviewAccess(.unreachable(detail: "Could not resolve host: github.com"))
        render("main-offline-gh-signed-out")
        model.showPreviewAccess(access)
        model.showPreviewSetup(SetupReport(gitVersion: "2.54", gitInstalled: true), login: nil)
        render("main-gh-missing")
        model.showPreviewSetup(readySetup, login: "erikmaday")
        model.showPreviewAccess(access, folderMissing: true)
        render("main-folder-missing")
        model.showPreviewAccess(access)
        let release = Release(tag: "v1.1.0", htmlURL: URL(string: "https://github.com/\(Updater.owner)/\(Updater.repo)/releases/tag/v1.1.0")!, zipAssetID: 1)
        model.showPreviewUpdate(AppModel.AvailableUpdate(version: Version("1.1.0")!, release: release), failed: true)
        render("main-update-failed")
        model.showPreviewUpdate(nil, failed: false)
        model.pane = .main
    }

    @MainActor
    private static func renderOrganizations(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.modifier(MenuPanelFrame()).environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let sample = OrganizationSample()
        model.showPreviewIdle()
        model.showPreviewOrganizations(sample.sources, memberships: sample.memberships, problems: sample.problems, repoCount: 117)
        model.pane = .settings
        render("settings-organizations", SettingsPane(maxHeight: 1400))
        model.showPreviewOrganizations(
            sample.sources, memberships: sample.memberships,
            problems: ["acme-infrastructure": .ssoRequired(nil), "acme-sales": .accessRefused("Authentication failed")],
            repoCount: 117, missingFolders: [sample.folder("Desktop/Code")],
            exclusions: [sample.folder("Code/docs"), sample.folder("Code/infra/docs"), sample.folder("Code/legacy-api")]
        )
        render("settings-organizations-problems", SettingsPane(maxHeight: 1400))

        model.showPreviewMove(sample.move)
        render("move-repos", MoveReposPane(org: sample.move.plan.org))
        render("move-repos-all", MoveReposPane(org: sample.move.plan.org, showsAll: true))
        model.showPreviewMove(sample.smallMove)
        render("move-repos-few", MoveReposPane(org: sample.smallMove.plan.org))
        model.showPreviewMove(sample.nothingMoves)
        render("move-repos-none", MoveReposPane(org: sample.nothingMoves.plan.org))

        let results = sample.move.plan.moving.map { MoveResult(item: $0, outcome: .moved(newPath: sample.folder("Code/infra/\($0.repo.name)"))) }
        showMenuSample(model, result: MoveSummary.text(plan: sample.move.plan, results: results).text)
        model.pane = .main
        render("main-moved", MenuPanel())
        showMenuSample(model)
        model.showPreviewOrganizations(sample.plain, memberships: nil, problems: [:], repoCount: 86)
        model.pane = .main
    }

    // Generic names only: the app is public, so previews never show real orgs or repos.
    private struct OrganizationSample {
        private let home = FileManager.default.homeDirectoryForCurrentUser

        func folder(_ relative: String) -> String {
            home.appendingPathComponent(relative).path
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

        let memberships = Memberships(
            logins: ["acme-engineering", "acme-infrastructure", "acme-sales", "acme-data", "acme-design"], ssoHidden: ["acme-research"]
        )

        let problems: [String: OrgProblem] = ["acme-infrastructure": .ssoRequired(nil)]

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
            snapshot(view.modifier(MenuPanelFrame()).environmentObject(model), appearance: appearance,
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
        for entry in sample.paneStashes {
            render("restore-\(entry.name)", .restore(hash: entry.stash.hash))
        }
        render("delete-stash", .deleteStash(hash: sample.paneStashes[0].stash.hash))
        for entry in sample.worktrees {
            render("remove-worktree-\(entry.name)", .removeWorktree(path: entry.details.worktree.path))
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

        showMenuSample(model, result: ActionSummary.couldNotMoveBack(repo: "infra", reason: "Rebase in progress"), failed: true)
        render("main-failed", .main)
        showMenuSample(model)
        model.pane = .main
    }

    @MainActor
    private static func renderWorktreesTab(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL, sample: ActionSample) {
        func render<V: View>(_ name: String, _ view: V) {
            snapshot(view.environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("\(name)-\(suffix).png"))
        }
        render("worktrees-tab", ReposView(scope: .worktrees).frame(width: 820, height: 560))
        for name in ["clean", "changes"] {
            guard let entry = sample.worktrees.first(where: { $0.name == name }) else { continue }
            render("worktrees-remove-\(name)", RemoveWorktreeSheet(path: entry.details.worktree.path).background(Color(nsColor: .windowBackgroundColor)))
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
        model.pane = .history
        snapshot(MenuPanel().environmentObject(model), appearance: appearance, to: outDir.appendingPathComponent("history-actions-\(suffix).png"))
        model.loadPreviewHistory(previousHistory)
        model.pane = .main
    }

    @MainActor
    private static func showMenuSample(_ model: AppModel, result: String? = nil, failed: Bool = false) {
        let sample = ActionSample()
        let stashes = sample.menuStashes
        model.showPreviewAccess(.working)
        model.showPreviewActions(
            live: sample.liveAfterRun, repoCount: 86, lastSync: sample.lastSync, stashes: stashes.map(\.stash),
            restoreModes: Dictionary(uniqueKeysWithValues: stashes.map { ($0.stash.hash, $0.mode) }),
            worktrees: sample.worktrees.map(\.details), plan: sample.planAfterRun,
            result: result ?? ActionSummary.backToMain(
                moved: ["api", "docs-site", "mobile-app"], defaultBranches: ["main", "main", "main"], stashed: ["mobile-app"], skipped: ["web-app"],
                notPulled: [], failed: []
            ),
            resultFailed: failed
        )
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

        private let code = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Code")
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
            let onMain = ["admin-portal", "storefront"].map {
                RepoLive(name: $0, path: path($0), branch: "main", defaultBranch: "main", worktrees: [])
            }
            let updated = live.map { repo in
                movedBack.contains(repo.name)
                    ? RepoLive(name: repo.name, path: repo.path, branch: "main", defaultBranch: "main", worktrees: repo.worktrees)
                    : repo
            }
            return (updated + onMain).sorted { $0.name < $1.name }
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
                           mode: .waiting(reason: "Waiting: admin-portal has uncommitted changes"))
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

        private func details(_ repo: String, _ tree: Worktree, changes: [ChangedFile] = [], ignored: Int = 0, firstIgnored: String? = nil,
                             readError: String? = nil, driveConnected: Bool = true) -> WorktreeDetails {
            WorktreeDetails(
                repoName: repo, repoPath: path(repo), worktree: tree, changes: changes, ignoredCount: ignored, firstIgnored: firstIgnored,
                hasSubmodules: false, headIsKept: true, lastCommit: now.addingTimeInterval(-7200), driveConnected: driveConnected, readError: readError
            )
        }

        var worktrees: [WorktreeEntry] {
            let changes = [ChangedFile(status: "M", path: "src/refunds/RefundForm.tsx"), ChangedFile(status: "?", path: "notes.md")]
            return [
                WorktreeEntry(name: "clean", details: details("billing-service", totals)),
                WorktreeEntry(name: "clean-ignored", details: details("api", Worktree(path: path("api-hotfix"), branch: "hotfix/token-refresh", head: "09fc5e1"),
                                                                     ignored: 1, firstIgnored: ".env")),
                WorktreeEntry(name: "changes", details: details("billing-service", refunds, changes: changes, ignored: 3, firstIgnored: ".env")),
                WorktreeEntry(name: "unreadable", details: details("web-app", Worktree(path: path("web-app-spike"), branch: "spike/charts", head: "e90b1d7"),
                                                                  readError: "Timed out")),
                WorktreeEntry(name: "locked", details: details("mobile-app", Worktree(path: path("mobile-app-release"), branch: "release/2.4", head: "5a2c8f1",
                                                                                      locked: "kept for the release build"))),
                WorktreeEntry(name: "gone", details: details("docs-site", Worktree(path: path("docs-site-search"), branch: "feature/search", head: "c3d9e04",
                                                                                  prunable: true))),
                WorktreeEntry(name: "drive", details: details("api", Worktree(path: "/Volumes/Backup/api-archive", branch: "old/experiment", head: "71ce0aa",
                                                                             prunable: true), driveConnected: false))
            ]
        }
    }

    @MainActor
    private static func renderOnboarding(model: AppModel, appearance: NSAppearance.Name, suffix: String, outDir: URL) {
        let onboarding = OnboardingModel(
            settings: model, start: .welcome, checkSetup: { readySetup }, requestGitInstall: {}, makeClient: { nil }, sleep: { _ in }
        )
        onboarding.folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Code")
        onboarding.showRepos(org: "example-org", choices: sampleRepoChoices())
        let steps = OnboardingStep.allCases

        func render(_ name: String, _ step: OnboardingStep, setup: SetupReport? = readySetup, installingGit: Bool = false,
                    folder: FolderStatus = .new) {
            onboarding.loadPreview(step: step, setup: setup, installingGit: installingGit, folderStatus: folder,
                                   history: Array(steps.prefix(step.rawValue)))
            snapshot(OnboardingView().environmentObject(onboarding).environmentObject(model), appearance: appearance,
                     to: outDir.appendingPathComponent("onboarding-\(name)-\(suffix).png"))
        }

        render("1-welcome", .welcome)
        render("2-checklist", .checklist)
        render("2-checklist-checking", .checklist, setup: nil)
        render("2-checklist-git-missing", .checklist, setup: SetupReport())
        render("2-checklist-git-installing", .checklist, setup: SetupReport(), installingGit: true)
        render("2-checklist-gh-missing", .checklist, setup: SetupReport(gitVersion: "2.54", gitInstalled: true))
        render("2-checklist-gh-signed-out", .checklist, setup: SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true))
        render("2-checklist-git-login", .checklist,
               setup: SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true, ghSignedIn: true))
        render("3-folder", .folder)
        render("3-folder-existing", .folder, folder: .repos(37))
        render("4-repos", .repos)
        onboarding.showRepos(org: "example-labs", choices: sampleRepoChoices())
        onboarding.showRepos(org: "example-org", choices: sampleRepoChoices())
        render("4-repos-orgs", .repos)

        var activity = CloneActivity()
        activity.begin(total: 74)
        for name in sampleRepoNames.prefix(25) { activity.started(name) }
        for name in sampleRepoNames.prefix(21) { activity.finished(name, outcome: .cloned) }
        model.showPreviewCloneActivity(activity)
        model.showPreviewProgress(done: 21, total: 74, cloning: true)
        render("5-cloning", .cloning)
        model.showPreviewCloneProblem(AppModel.StopReason.accessFailed)
        render("5-cloning-stopped", .cloning)
        model.showPreviewCloneProblem(nil)
        render("6-done", .done)
    }

    private static let readySetup = SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true, ghSignedIn: true, gitUsesLogin: true)

    private static let sampleRepoNames = [
        "admin-portal", "api-gateway", "billing-service", "booking-widget", "customer-web", "orders-ci",
        "orders-quotes", "orders-reservations", "orders-user", "data-warehouse", "driver-app",
        "driver-app-config", "email-templates", "fleet-tracker", "gpstracking", "infra-terraform", "invoice-exports",
        "marketplace", "notifications", "operator-portal", "payments", "pricing", "quote-engine", "reporting",
        "route-planner", "shuttle-mcp", "shuttle-mcp-tools", "shuttle-realtime", "support-tools", "trip-scheduler"
    ]

    private static func sampleRepoChoices() -> [RepoChoice] {
        let archived: Set<String> = ["api-legacy", "old-website", "php-admin", "quote-engine-v1"]
        let alreadyHere: Set<String> = ["orders-ci", "orders-quotes"]
        let generated = (1...44).map { String(format: "service-%02d", $0) }
        let names = sampleRepoNames + Array(archived) + generated
        let repos = names.enumerated().map { index, name in
            GitHubRepo(
                name: name, cloneURL: URL(string: "https://github.com/example-org/\(name).git")!,
                sizeKB: [98_000, 12_400, 41_000, 3_200, 26_000, 7_800][index % 6], archived: archived.contains(name),
                owner: "example-org"
            )
        }
        return OnboardingModel.choices(for: repos, present: alreadyHere, excluded: [], known: nil)
    }

    private static func sampleHistory() -> [SyncRun] {
        let now = Date()
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        let skipped = [SkippedRepo(name: "pricing", reason: "Uncommitted changes on main", behind: 3)]
        return [
            SyncRun(started: ago(0.2), duration: 8, trigger: .manual, repoCount: 78,
                    pulled: [
                        PulledRepo(name: "shuttle-mcp", count: 14, commits: [
                            Commit(sha: "4e1a9c2", subject: "Add trip lookup tool"),
                            Commit(sha: "b77d013", subject: "Handle missing driver phone numbers"),
                            Commit(sha: "09fc5e1", subject: "Bump MCP SDK")
                        ]),
                        PulledRepo(name: "orders-reservations", count: 1, commits: [
                            Commit(sha: "e90b1d7", subject: "Save changes before calling the billing service")
                        ])
                    ],
                    skipped: skipped,
                    cloned: ["shuttle-mcp-tools", "invoice-exports", "driver-app-config"]),
            SyncRun(started: ago(1), duration: 7, trigger: .schedule, repoCount: 78, skipped: skipped),
            SyncRun(started: ago(2), duration: 7, trigger: .schedule, repoCount: 78, skipped: skipped),
            SyncRun(started: ago(3), duration: 30, trigger: .schedule, repoCount: 78, stopped: "Couldn't reach GitHub"),
            SyncRun(started: ago(4), duration: 9, trigger: .schedule, repoCount: 78,
                    pulled: [PulledRepo(name: "gpstracking", count: 5, commits: [])]),
            SyncRun(started: ago(26), duration: 8, trigger: .schedule, repoCount: 78,
                    pulled: [PulledRepo(name: "pricing", count: 2, commits: [])]),
            SyncRun(started: ago(27), duration: 8, trigger: .schedule, repoCount: 78)
        ]
    }

    @MainActor
    private static func snapshot<V: View>(_ view: V, appearance: NSAppearance.Name, to url: URL) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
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
