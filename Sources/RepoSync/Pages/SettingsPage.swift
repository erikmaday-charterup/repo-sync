import AppKit
import SwiftUI

enum AppSettingsCopy {
    static let notify = "Notify when a repo stops syncing"
    static let notifyUpdates = "Notify about new versions"
    static let notifyRefused = "macOS isn't letting Repo Sync notify you. Allow it in System Settings, under Notifications."
    static let editor = "Open repos in"
    static let checkForUpdates = "Check for updates"

    static func version(_ version: Version?) -> String {
        version.map { "Version \($0)" } ?? "Updates"
    }
}

enum LoginItemCopy {
    static let title = "Open at login"
    static let reason = "Starts Repo Sync when you log in, so syncing keeps going."
}

enum IntervalTitle {
    static func text(_ minutes: Int) -> String {
        switch minutes {
        case 60: return "Hour"
        case let m where m % 60 == 0: return "\(m / 60) hours"
        default: return "\(minutes) minutes"
        }
    }
}

struct SettingsPage: View {
    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: SidebarCopy.settings) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    GitHubSettings()
                    OrganizationSettings()
                    ScheduleSettings()
                    PullSettings()
                    AppSettings()
                    ExcludedSettings()
                }
                .padding(.horizontal, Metric.menuInset)
                .padding(.top, 2)
                .padding(.bottom, Metric.menuInset)
                .background(SlimScrollBars())
            }
        }
    }
}

struct MoveReposSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if case .moveRepos(let org) = model.pane {
            MoveReposPane(org: org).frame(width: Metric.sheetWidth).background(Palette.solid)
        }
    }
}

private enum SettingsSheets {
    @MainActor
    static func open(_ step: OnboardingStep, model: AppModel, choosing: [String]? = nil) {
        PanelControl.close()
        OnboardingWindow.show(model: model, start: step, choosing: choosing)
    }
}

// MARK: Rows

private struct SettingsGroup<Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).text(.small, .medium, Palette.ink2).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            content
            if let footer {
                LineRule()
                Text(footer).text(.small, .regular, Palette.ink3).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsRow<Control: View, Notes: View>: View {
    let title: String
    var isQuiet = false
    @ViewBuilder let control: Control
    @ViewBuilder let notes: Notes

    init(_ title: String, isQuiet: Bool = false, @ViewBuilder control: () -> Control, @ViewBuilder notes: () -> Notes) {
        self.title = title
        self.isQuiet = isQuiet
        self.control = control()
        self.notes = notes()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LineRule()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).text(.body, .regular, isQuiet ? Palette.ink2 : Palette.ink).lineLimit(1).truncationMode(.middle)
                    notes
                }
                .padding(.vertical, 6)
                Spacer(minLength: 8)
                control
            }
            .frame(minHeight: 32)
        }
    }
}

extension SettingsRow where Notes == EmptyView {
    init(_ title: String, @ViewBuilder control: () -> Control) {
        self.init(title, control: control, notes: { EmptyView() })
    }
}

// A line under a row's title, with what to do about it right after it.
private struct SettingsNote<Action: View>: View {
    let text: String
    var mark: RowMark?
    @ViewBuilder let action: Action

    init(_ text: String, mark: RowMark? = nil, @ViewBuilder action: () -> Action) {
        self.text = text
        self.mark = mark
        self.action = action()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if let mark { KeySquare(color: mark.color) }
                Text(text).text(.small, .regular, mark?.textColor ?? Palette.ink2).fixedSize(horizontal: false, vertical: true)
            }
            action.frame(height: 14)
        }
    }
}

extension SettingsNote where Action == EmptyView {
    init(_ text: String, mark: RowMark? = nil) {
        self.init(text, mark: mark) { EmptyView() }
    }
}

private struct SettingsSwitch: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(title, isOn: $isOn).labelsHidden().smallSwitch()
    }
}

struct FolderMenu: View {
    private static let width: CGFloat = 170

    @EnvironmentObject private var model: AppModel
    let current: String
    let choices: [String]
    let owner: String
    let select: (String) -> Void

    var body: some View {
        PopUpMenu(title: current.abbreviatingHome, label: OrganizationRows.folderMenuLabel(owner), mono: true, maxWidth: Self.width) {
            ForEach(choices, id: \.self) { folder in
                Toggle(folder.abbreviatingHome, isOn: Binding(
                    get: { RepoPaths.key(folder) == RepoPaths.key(current) },
                    set: { if $0 { select(folder) } }
                ))
            }
            Divider()
            Button(OrganizationRows.chooseFolder) { choose() }
        }
    }

    private func choose() {
        let picked = model.pickFolder(message: "Choose the folder for \(owner)", startingAt: URL(fileURLWithPath: current, isDirectory: true))
        if let picked { select(picked) }
    }
}

// MARK: GitHub

private struct GitHubSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        SettingsGroup(title: GitHubSettingsRows.title, footer: GitHubSettingsRows.footer) {
            SettingsRow(GitHubSettingsRows.listingLabel) {
                TextButton(title: GitHubSettingsRows.checkAgain) { model.checkSetupAgain() }.disabled(model.isCheckingSetup)
            } notes: {
                SettingsNote(listing.text, mark: mark(listingMark))
                if let problem = model.setupProblem, GitHubSettingsRows.row(of: problem) == .listing { fix(problem) }
                if let note = GitHubSettingsRows.listingNote(
                    setupChecked: model.setup != nil, isChecking: model.isCheckingSetup, problem: model.setupProblem, login: model.githubLogin
                ) {
                    SettingsNote(note)
                }
            }
            SettingsRow(GitHubSettingsRows.pullingLabel) {
                TextButton(title: GitHubSettingsRows.checkAgain) { model.checkAccessNow() }
            } notes: {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    SettingsNote(pulling.text + checked(now: context.date), mark: mark(pullingMark))
                }
                if let problem = model.setupProblem, GitHubSettingsRows.row(of: problem) == .pulling { fix(problem) }
                if let note = AccessGuidance.settingsNote(access: model.access, setupProblem: model.setupProblem, overHTTPS: model.accessCheckedOverHTTPS),
                   !model.isCheckingAccess {
                    SettingsNote(note.message)
                    if let command = note.command { CopyableCommand(command: command).padding(.top, 4) }
                }
            }
        }
    }

    @ViewBuilder private func fix(_ problem: SetupItem) -> some View {
        SettingsNote(GitHubSettingsRows.note(problem)) {
            TextButton(title: "Open setup") { SettingsSheets.open(.checklist, model: model) }
        }
        if let command = problem.command { CopyableCommand(command: command).padding(.top, 4) }
    }

    private func mark(_ mark: GitHubSettingsRows.Mark?) -> RowMark? {
        mark?.isProblem == true ? .failure : nil
    }

    private func checked(now: Date) -> String {
        guard let checked = model.accessChecked, !model.isCheckingAccess else { return "" }
        let ago = RelativeTime.ago(checked, now: now)
        return ", checked \(ago.prefix(1).lowercased() + ago.dropFirst())"
    }

    private var listing: GitHubSettingsRows.Value {
        GitHubSettingsRows.listing(
            setupChecked: model.setup != nil, isChecking: model.isCheckingSetup, problem: model.setupProblem, login: model.githubLogin
        )
    }

    private var pulling: GitHubSettingsRows.Value {
        GitHubSettingsRows.pulling(
            access: model.access, reachability: model.reachability, overHTTPS: model.accessCheckedOverHTTPS, isChecking: model.isCheckingAccess,
            problem: model.setupProblem
        )
    }

    private var listingMark: GitHubSettingsRows.Mark? {
        GitHubSettingsRows.listingMark(setupChecked: model.setup != nil, isChecking: model.isCheckingSetup, problem: model.setupProblem)
    }

    private var pullingMark: GitHubSettingsRows.Mark? {
        GitHubSettingsRows.pullingMark(
            access: model.access, reachability: model.reachability, isChecking: model.isCheckingAccess, problem: model.setupProblem
        )
    }
}

// MARK: Organizations

private struct OrganizationSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        SettingsGroup(title: "Organizations", footer: footer) {
            if let callout {
                LineRule()
                SettingsNote(callout, mark: .attention) {
                    TextButton(title: OrganizationRows.tryAgain) { Task { await model.loadMemberships() } }.disabled(model.isLoadingMemberships)
                }
                .padding(.vertical, 8)
            }
            ForEach(rows) { OrganizationRow(row: $0) }
            OtherReposRow(other: model.sources.other, defaultFolder: model.defaultFolder)
            SettingsRow("Repos to clone") {
                TextButton(title: "Choose repos") { SettingsSheets.open(.repos, model: model) }
            } notes: {
                SettingsNote(OrganizationRows.footer(repoCount: model.repoCount, folderCount: model.sources.distinctFolderCount))
            }
        }
        .task(id: model.setup?.isReady) { await model.loadMemberships() }
    }

    private var rows: [OrgRow] {
        OrganizationRows.rows(
            sources: model.sources, memberships: model.memberships, defaultFolder: model.defaultFolder, judging: model.judgesMemberships,
            login: model.githubLogin, notOrganizations: model.notOrganizations, listedOwners: model.listedOwners,
            heldOwners: Set(model.heldCloneOwners.map { $0.lowercased() })
        )
    }

    // gh not checked yet counts as still loading, since the listing waits for it.
    private var isLoading: Bool { model.isLoadingMemberships || model.setup == nil }

    private var callout: String? {
        OrganizationRows.listCallout(
            memberships: model.memberships, sources: model.sources, isLoading: isLoading, login: model.githubLogin, notOrganizations: model.notOrganizations
        )
    }

    private var footer: String? {
        OrganizationRows.listFooterNote(
            memberships: model.memberships, sources: model.sources, isLoading: isLoading, login: model.githubLogin, notOrganizations: model.notOrganizations
        )
    }
}

// A folder and a switch, at the end of every row that syncs something.
private struct SourceControls: View {
    @EnvironmentObject private var model: AppModel
    let owner: String
    let folder: String
    let enabled: Bool
    let toggle: (Bool) -> Void
    let choose: (String) -> Void

    var body: some View {
        HStack(spacing: 12) {
            FolderMenu(current: folder, choices: OrganizationRows.folderChoices(in: model.sources, current: folder), owner: owner, select: choose)
                // Another folder change would drop the move being worked out.
                .disabled(model.planningMove != nil)
                .opacity(enabled && model.planningMove == nil ? 1 : 0.5)
            SettingsSwitch(title: owner, isOn: Binding(get: { enabled }, set: toggle))
        }
    }
}

private struct OrganizationRow: View {
    @EnvironmentObject private var model: AppModel
    let row: OrgRow
    @State private var showsSteps = false
    @Environment(\.singleSignOnStepsOpen) private var stepsOpen

    var body: some View {
        SettingsRow(row.owner, isQuiet: !row.enabled) {
            SourceControls(owner: row.owner, folder: row.folderPath, enabled: row.enabled, toggle: tick) { model.changeFolder(of: row.owner, to: $0) }
        } notes: {
            if let planning {
                SettingsNote(OrganizationRows.checking(planning.folder)) { TextButton(title: OrganizationRows.cancelPlanning) { model.cancelPlanning() } }
            }
            if let subtitle = row.subtitle {
                SettingsNote(subtitle) { subtitleAction }
            } else {
                subtitleAction
            }
            if let reposLeft {
                SettingsNote(OrganizationRows.stillIn(reposLeft)) {
                    if reposLeft.movable > 0 {
                        TextButton(title: OrganizationRows.moveThem(count: reposLeft.movable)) { model.moveLeftRepos(of: row.owner) }
                            .disabled(model.planningMove != nil)
                    }
                }
            }
            problemNote
            ForEach(missingLeftFolders, id: \.self) { folder in
                SettingsNote(OrganizationRows.leftFolderMissing(folder)) {
                    TextButton(title: OrganizationRows.forgetFolder) { model.forgetLeftFolder(folder, of: row.owner) }
                }
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if row.removable { Button(OrganizationRows.remove) { model.removeOrg(row.owner) } }
        }
    }

    @ViewBuilder private var subtitleAction: some View {
        if row.offersStoppingCloning || offersChoosingRepos || row.removable {
            HStack(spacing: 12) {
                if row.offersStoppingCloning { TextButton(title: OrganizationRows.stopCloning) { model.stopCloning(row.owner) } }
                if offersChoosingRepos { TextButton(title: OrganizationRows.chooseReposToClone) { chooseRepos() } }
                if row.removable { TextButton(title: OrganizationRows.remove) { model.removeOrg(row.owner) } }
            }
        }
    }

    @ViewBuilder private var problemNote: some View {
        if folderIsMissing {
            SettingsNote(OrganizationRows.folderNote(row.folderPath, unreadable: model.unreadableFolders), mark: .attention)
        } else if showsSingleSignOn {
            SettingsNote(OrganizationRows.ssoNote, mark: .attention) { TextButton(title: OrganizationRows.howToFix) { howToFix() } }
            if showsSteps || stepsOpen { SingleSignOnSteps().padding(.top, 2) }
        } else if let accessNote {
            // Being offline isn't something to fix, so it's a plain note.
            SettingsNote(accessNote.message, mark: model.orgProblems[row.id] == .unreachable ? nil : .attention)
            if let command = accessNote.command { CopyableCommand(command: command).padding(.top, 4) }
        }
    }

    private var planning: MovePlanning? {
        model.planningMove.flatMap { $0.owner.caseInsensitiveCompare(row.owner) == .orderedSame ? $0 : nil }
    }

    private var reposLeft: LeftRepos? { model.reposLeft(of: row.owner) }

    // An org GitHub won't list for now can't load in Choose repos either.
    private var offersChoosingRepos: Bool { row.offersChoosingRepos && !showsSingleSignOn && accessNote == nil }

    private var missingLeftFolders: [String] {
        OrganizationRows.missingLeftFolders(of: row.owner, in: model.sources, missing: model.missingFolders.subtracting(model.unreadableFolders))
    }

    private var showsSingleSignOn: Bool {
        if case .ssoRequired = model.orgProblems[row.id] { return true }
        return row.ssoHidden
    }

    private var folderIsMissing: Bool { row.enabled && model.missingFolders.contains(RepoPaths.key(row.folderPath)) }

    private var accessNote: (message: String, command: String?)? {
        OrganizationRows.accessNote(
            model.orgProblems[row.id], overHTTPS: model.usesHTTPS(owner: row.owner), setupProblem: model.setupProblem
        )
    }

    private func tick(_ ticked: Bool) {
        model.setTicked(row, ticked)
        if ticked && OrganizationRows.choosesReposWhenTicked(row) { chooseRepos() }
    }

    // Cloning starts for this org only when the Choose repos step finishes, so closing that window clones nothing.
    private func chooseRepos() {
        SettingsSheets.open(.repos, model: model, choosing: [row.owner])
    }

    // GitHub's approval link expires after an hour, so it's read when clicked.
    private func howToFix() {
        if case .ssoRequired(let url?) = model.orgProblems[row.id] {
            NSWorkspace.shared.open(url)
        } else {
            showsSteps.toggle()
        }
    }
}

private struct OtherReposRow: View {
    @EnvironmentObject private var model: AppModel
    let other: OtherRepos?
    let defaultFolder: String

    var body: some View {
        let folder = other?.folderPath ?? defaultFolder
        let enabled = other?.enabled == true
        SettingsRow(OrganizationRows.otherReposLabel, isQuiet: !enabled) {
            SourceControls(owner: OrganizationRows.otherReposLabel, folder: folder, enabled: enabled, toggle: {
                model.setOtherRepos(enabled: $0, folder: folder)
            }, choose: {
                model.setOtherRepos(enabled: enabled, folder: $0)
            })
        } notes: {
            if enabled {
                if let subtitle = OrganizationRows.otherSubtitle(other) { SettingsNote(subtitle) }
                if model.missingFolders.contains(RepoPaths.key(folder)) {
                    SettingsNote(OrganizationRows.folderNote(folder, unreadable: model.unreadableFolders), mark: .attention)
                }
            }
        }
    }
}

// MARK: Schedule, app and excluded repos

private struct ScheduleSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        SettingsGroup(title: "Schedule") {
            SettingsRow("Sync every") {
                PopUpMenu(title: IntervalTitle.text(model.intervalMinutes), label: "Sync every") {
                    Picker("Sync every", selection: $model.intervalMinutes) {
                        ForEach(AppModel.intervalChoices, id: \.self) { Text(IntervalTitle.text($0)).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.inline)
                }
            }
            SettingsRow(LoginItemCopy.title) {
                SettingsSwitch(title: LoginItemCopy.title, isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
            } notes: {
                SettingsNote(LoginItemCopy.reason)
            }
            SettingsRow(SyncHoldCopy.lowPowerSwitch) {
                SettingsSwitch(title: SyncHoldCopy.lowPowerSwitch, isOn: $model.waitsInLowPower)
            } notes: {
                SettingsNote(SyncHoldCopy.lowPowerNote)
            }
            SettingsRow(SyncHoldCopy.hotspotSwitch) {
                SettingsSwitch(title: SyncHoldCopy.hotspotSwitch, isOn: $model.waitsOnHotspots)
            } notes: {
                SettingsNote(SyncHoldCopy.hotspotNote)
            }
        }
    }
}

private struct PullSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        SettingsGroup(title: PullSettingsCopy.title) {
            SettingsRow(PullSettingsCopy.watch) {
                SettingsSwitch(title: PullSettingsCopy.watch, isOn: Binding(get: { model.watchesPullRequests }, set: { model.setWatchesPullRequests($0) }))
            } notes: {
                SettingsNote(PullSettingsCopy.watchNote)
            }
            SettingsRow(PullSettingsCopy.notify) {
                SettingsSwitch(title: PullSettingsCopy.notify, isOn: Binding(get: { model.notifiesPullRequests }, set: { model.setNotifiesPullRequests($0) }))
                    .disabled(!model.watchesPullRequests)
            } notes: {
                SettingsNote(PullSettingsCopy.notifyNote)
                if model.pullNotificationsRefused { SettingsNote(AppSettingsCopy.notifyRefused, mark: .attention) }
            }
        }
    }
}

private struct AppSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        SettingsGroup(title: "App") {
            SettingsRow(AppSettingsCopy.notify) {
                SettingsSwitch(title: AppSettingsCopy.notify, isOn: Binding(get: { model.notifiesFailures }, set: { model.setNotifiesFailures($0) }))
            } notes: {
                if model.notificationsRefused { SettingsNote(AppSettingsCopy.notifyRefused, mark: .attention) }
            }
            if model.mode.checksForUpdates {
                SettingsRow(AppSettingsCopy.notifyUpdates) {
                    SettingsSwitch(title: AppSettingsCopy.notifyUpdates, isOn: Binding(get: { model.notifiesUpdates }, set: { model.setNotifiesUpdates($0) }))
                } notes: {
                    if model.updateNotificationsRefused { SettingsNote(AppSettingsCopy.notifyRefused, mark: .attention) }
                }
            }
            if let editor = model.editor {
                SettingsRow(AppSettingsCopy.editor) {
                    PopUpMenu(title: editor.name, label: AppSettingsCopy.editor) {
                        Picker(AppSettingsCopy.editor, selection: Binding(get: { editor.bundleIdentifier }, set: { model.chooseEditor($0) })) {
                            ForEach(model.installedEditors) { Text($0.name).tag($0.bundleIdentifier) }
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    }
                }
            }
            if model.mode.checksForUpdates {
                SettingsRow(AppSettingsCopy.version(Updater.currentVersion())) {
                    TextButton(title: AppSettingsCopy.checkForUpdates) { model.checkForUpdateNow() }
                        .disabled(model.updateCheck == .checking || model.isInstallingUpdate)
                } notes: {
                    if let check = model.updateCheck { SettingsNote(check.text) }
                }
            }
        }
    }
}

private struct ExcludedSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let excluded = ExcludedRepos.rows(Array(model.exclusions))
        if !excluded.isEmpty {
            SettingsGroup(title: "Excluded repos", footer: "Excluded repos are never cloned or synced.") {
                ForEach(excluded, id: \.path) { repo in
                    SettingsRow(repo.name) {
                        TextButton(title: ExcludedRepos.include) { model.unexclude(path: repo.path) }
                            .help("Include \(repo.path.abbreviatingHome) again")
                            .accessibilityLabel(ExcludedRepos.includeLabel(repo))
                    } notes: {
                        SettingsNote(repo.path.abbreviatingHome)
                    }
                }
            }
        }
    }
}
