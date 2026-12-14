import SwiftUI

// MARK: Shared pane pieces

struct PaneHeader: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let backTitle: String
    let back: Pane

    var body: some View {
        ZStack {
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).padding(.horizontal, 70)
            HStack {
                Button {
                    model.pane = back
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text(backTitle).font(.system(size: 13))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
}

// Scrolls only when the content is taller than the panel can show.
struct FittedScroll<Content: View>: View {
    var maxHeight: CGFloat = 440
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                })
        }
        .frame(height: min(max(height, 1), maxHeight))
        .onPreferenceChange(ContentHeightKey.self) { height = $0 }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct PaneSectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 3)
    }
}

enum DayLabel {
    static func title(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "MMMM d" : "MMMM d, yyyy"
        return formatter.string(from: date)
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: History

enum HistoryCopy {
    static func empty(syncsSomething: Bool, isSyncing: Bool, next: Date?, now: Date, reachability: Reachability) -> String {
        guard syncsSomething else { return "The first sync runs once an organization is ticked." }
        if isSyncing { return "The first sync is running now." }
        if reachability == .offline { return "The next sync runs when you're back online." }
        guard let next else { return "No sync is scheduled yet." }
        if next.timeIntervalSince(now) < 60 { return "The next sync runs in a moment." }
        return "The next sync runs \(RelativeTime.until(next, now: now))."
    }

    static let emptyTitle = "Nothing synced yet"
}

struct HistoryIssue: Equatable {
    let name: String
    let path: String?
    let reason: String
    let isFailure: Bool
}

enum HistoryRunMark {
    static func symbol(for run: SyncRun) -> StatusSymbol {
        if let stopped = run.stopped {
            return stopped == AppModel.StopReason.unreachable
                ? StatusSymbol(name: "wifi.slash", tone: .secondary)
                : StatusSymbol(name: "xmark.circle.fill", tone: .red)
        }
        if !run.failed.isEmpty { return StatusSymbol(name: "xmark.circle.fill", tone: .red) }
        if !run.skipped.isEmpty || run.stoppedCloning { return StatusSymbol(name: "exclamationmark.triangle.fill", tone: .orange) }
        return StatusSymbol(name: "checkmark.circle", tone: .secondary)
    }

    // Failures first, then skips; a stopped run has no per-repo detail to open.
    static func issues(in run: SyncRun) -> [HistoryIssue] {
        let failed = run.failed.map { HistoryIssue(name: $0.name, path: $0.path, reason: $0.reason, isFailure: true) }
        let skipped = run.skipped.map {
            HistoryIssue(name: $0.name, path: $0.path, reason: $0.behind > 0 ? "\($0.reason), \($0.behind) behind" : $0.reason, isFailure: false)
        }
        return failed + skipped
    }
}

struct HistoryPane: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Set<UUID>

    init(expanded: Set<UUID> = []) {
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(title: "Sync history", backTitle: "Back", back: .main)
            if model.history.isEmpty && model.actionHistory.isEmpty {
                emptyState
            } else {
                FittedScroll {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(days, id: \.title) { day in
                            PaneSectionLabel(day.title)
                            ForEach(day.notable) { entry in
                                switch entry {
                                case .sync(let run):
                                    RunRow(run: run, expanded: expanded.contains(run.id)) { toggle(run.id) }
                                case .action(let run): ActionRow(run: run)
                                }
                            }
                            if day.quiet > 0 {
                                Text(day.quiet == 1 ? "1 run with no changes" : "\(day.quiet) runs with no changes")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 2)
                            }
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
            Hairline()
            RawLogLink { model.openLog() }
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
        }
    }

    private var emptyState: some View {
        let syncsSomething = !model.sources.folders.isEmpty
        return VStack(spacing: 6) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 34, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
                .padding(.bottom, 4)
            Text(HistoryCopy.emptyTitle).font(.system(size: 13, weight: .medium))
            TimelineView(.periodic(from: .now, by: 15)) { context in
                Text(HistoryCopy.empty(syncsSomething: syncsSomething, isSyncing: model.isSyncing, next: model.nextSync, now: context.date, reachability: model.reachability))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if syncsSomething {
                Button("Sync now") { model.syncNow() }
                    .controlSize(.small)
                    .disabled(model.isSyncing)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 24)
    }

    private func toggle(_ id: UUID) {
        let change = {
            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        }
        if reduceMotion { change() } else { withAnimation(.easeOut(duration: 0.15), change) }
    }

    private var days: [HistoryDay] {
        HistoryDay.group(sync: model.history, actions: model.actionHistory, title: { DayLabel.title(for: $0) })
    }
}

private struct RawLogLink: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("Open raw log")
                .font(.system(size: 11))
                .foregroundStyle(hovering ? .primary : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct ActionRow: View {
    let run: ActionRun

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if run.failed { FailureMark() }
            Text(run.summary)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(DayLabel.time(run.started))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}

private struct RunRow: View {
    @EnvironmentObject private var model: AppModel
    let run: SyncRun
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let issues = HistoryRunMark.issues(in: run)
        let symbol = HistoryRunMark.symbol(for: run)
        VStack(alignment: .leading, spacing: 0) {
            HoverRow(verticalPadding: 4) { _ in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    disclosure(hasIssues: !issues.isEmpty)
                    Button {
                        model.pane = .run(run.id)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: symbol.name)
                                .statusSymbolRendering(problem: symbol.isProblem)
                                .font(.system(size: 12))
                                .foregroundStyle(symbol.color)
                                .accessibilityHidden(true)
                            Text(run.summary)
                                .font(.system(size: 12))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(DayLabel.time(run.started))
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if !run.notes.isEmpty { RunNotes(notes: run.notes) }
            if expanded && !issues.isEmpty {
                IssueList(issues: issues, hints: FolderHints(paths: run.listedPaths + model.live.map(\.path)))
            }
        }
    }

    @ViewBuilder private func disclosure(hasIssues: Bool) -> some View {
        if hasIssues {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 12, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "Hide repos" : "Show repos")
            .accessibilityLabel(expanded ? "Hide repos" : "Show repos")
        } else {
            Color.clear.frame(width: 12, height: 16)
        }
    }
}

private struct RunNotes: View {
    let notes: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 56)
        .padding(.trailing, 16)
        .padding(.top, 1)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IssueList: View {
    let issues: [HistoryIssue]
    let hints: FolderHints
    private static let limit = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(issues.prefix(Self.limit).enumerated()), id: \.offset) { _, issue in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    RepoLabel.text(issue.name, hint: issue.path.flatMap(hints.hint(for:)))
                        .font(.system(size: 12, weight: .medium))
                    Text(issue.reason)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if issues.count > Self.limit {
                Text("and \(issues.count - Self.limit) more, in the run's details")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.leading, 56)
        .padding(.trailing, 16)
        .padding(.top, 1)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RunDetailPane: View {
    @EnvironmentObject private var model: AppModel
    let id: UUID

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let run = model.run(id: id) {
                PaneHeader(
                    title: "\(DayLabel.title(for: run.started)) at \(DayLabel.time(run.started))",
                    backTitle: "Sync history",
                    back: .history
                )
                Text(subtitle(run))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                FittedScroll(maxHeight: 420) {
                    RunDetails(run: run, hints: FolderHints(paths: run.listedPaths + model.live.map(\.path))).padding(.bottom, 6)
                }
            } else {
                PaneHeader(title: "Sync history", backTitle: "Sync history", back: .history)
                Text("This run is no longer in the history.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
    }

    private func subtitle(_ run: SyncRun) -> String {
        let started = run.trigger == .manual ? "Started with Sync now." : "Ran on schedule."
        if let stopped = run.stopped { return "Stopped before pulling anything: \(stopped). \(started)" }
        let seconds = Int(run.duration.rounded())
        let duration = seconds == 1 ? "1 second" : "\(seconds) seconds"
        let checked = "Checked \(RepoCount.text(run.repoCount)) in \(duration). \(started)"
        guard let clones = run.clonesStopped else { return checked }
        return "Cloning stopped after \(clones.done) of \(clones.total). \(checked)"
    }
}

private struct RunDetails: View {
    let run: SyncRun
    let hints: FolderHints

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if run.stopped == nil && !run.stoppedCloning && run.cloned.isEmpty && run.pulled.isEmpty && run.skipped.isEmpty && run.failed.isEmpty {
                Text("Nothing changed. Every repo was already current.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }
            if !run.cloned.isEmpty {
                PaneSectionLabel("Cloned")
                ForEach(run.clonedRepos, id: \.self) { repo in
                    RepoLabel.text(repo.name, hint: hint(repo.path))
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !run.pulled.isEmpty {
                PaneSectionLabel("Pulled")
                ForEach(run.pulled, id: \.self) { repo in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            RepoLabel.text(repo.name, hint: hint(repo.path)).font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text(repo.count == 1 ? "1 commit" : "\(repo.count) commits")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(repo.commits, id: \.sha) { commit in
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(commit.sha).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                                Text(commit.subject).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.leading, 10)
                        }
                        if !repo.commits.isEmpty, repo.count > repo.commits.count {
                            Text("and \(repo.count - repo.commits.count) more")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 10)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
            }
            if !run.skipped.isEmpty {
                PaneSectionLabel("Skipped")
                ForEach(run.skipped, id: \.self) { repo in
                    IssueRow(name: repo.name, folderHint: hint(repo.path), detail: repo.reason, trailing: repo.behind > 0 ? "\(repo.behind) behind" : nil, color: .orange)
                }
            }
            if !run.failed.isEmpty {
                PaneSectionLabel("Failed")
                ForEach(run.failed) { repo in
                    IssueRow(name: repo.name, folderHint: hint(repo.path), detail: repo.reason, trailing: nil, color: .red)
                }
            }
        }
    }

    private func hint(_ path: String?) -> String? {
        path.flatMap(hints.hint(for:))
    }
}

private struct IssueRow: View {
    let name: String
    let folderHint: String?
    let detail: String
    let trailing: String?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 6, height: 6)
                RepoLabel.text(name, hint: folderHint).font(.system(size: 13, weight: .medium))
                Spacer()
                if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(.secondary) }
            }
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 14)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}

// MARK: Settings

struct SettingsPane: View {
    @EnvironmentObject private var model: AppModel
    var maxHeight: CGFloat = 500

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(title: "Settings", backTitle: "Back", back: .main)
            FittedScroll(maxHeight: maxHeight) { groups }
        }
        .padding(.bottom, 4)
        .task(id: model.setup?.isReady) { await model.loadMemberships() }
    }

    private var orgRows: [OrgRow] {
        OrganizationRows.rows(
            sources: model.sources, memberships: model.memberships, defaultFolder: model.defaultFolder, judging: model.judgesMemberships,
            login: model.githubLogin, notOrganizations: model.notOrganizations, listedOwners: model.listedOwners,
            heldOwners: Set(model.heldCloneOwners.map { $0.lowercased() })
        )
    }

    // gh not checked yet counts as still loading, since the listing waits for it.
    private var isLoadingOrganizations: Bool { model.isLoadingMemberships || model.setup == nil }

    private var organizationsCallout: String? {
        OrganizationRows.listCallout(
            memberships: model.memberships, sources: model.sources, isLoading: isLoadingOrganizations,
            login: model.githubLogin, notOrganizations: model.notOrganizations
        )
    }

    private var organizationsFooter: String {
        let note = OrganizationRows.listFooterNote(
            memberships: model.memberships, sources: model.sources, isLoading: isLoadingOrganizations,
            login: model.githubLogin, notOrganizations: model.notOrganizations
        )
        let count = OrganizationRows.footer(repoCount: model.repoCount, folderCount: model.sources.distinctFolderCount)
        return [note, count].compactMap { $0 }.joined(separator: "\n")
    }

    private var groups: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup(title: GitHubSettingsRows.title, footer: GitHubSettingsRows.footer) {
                githubRows
            }

            SettingsGroup(title: "Organizations", footer: organizationsFooter, callout: organizationsCallout.map { message in
                OrganizationsCallout(message: message, retrying: model.isLoadingMemberships) { Task { await model.loadMemberships() } }
            }) {
                ForEach(orgRows) { row in
                    OrgSettingsRow(row: row)
                    RowDivider()
                }
                OtherReposRow(other: model.sources.other, defaultFolder: model.defaultFolder)
                RowDivider()
                SettingsRow("Repos to clone") {
                    Button("Choose repos") { openOnboarding(at: .repos) }.controlSize(.small)
                }
            }

            SettingsGroup(title: "Schedule", footer: nil) {
                SettingsRow("Sync every") {
                    Picker("Sync every", selection: $model.intervalMinutes) {
                        ForEach(AppModel.intervalChoices, id: \.self) { Text(IntervalTitle.text($0)).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }
                RowDivider()
                SettingsRow("Open at login") {
                    Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
                RowNotes { RowNote(text: LoginItemCopy.reason) }.padding(.horizontal, 10)
            }

            SettingsGroup(title: "App", footer: nil) {
                SettingsRow(AppSettingsCopy.notify) {
                    Toggle(AppSettingsCopy.notify, isOn: Binding(get: { model.notifiesFailures }, set: { model.setNotifiesFailures($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
                if model.notificationsRefused {
                    RowNotes { RowNote(text: AppSettingsCopy.notifyRefused, warning: true) }.padding(.horizontal, 10)
                }
                if model.mode.checksForUpdates {
                    RowDivider()
                    SettingsRow(AppSettingsCopy.notifyUpdates) {
                        Toggle(AppSettingsCopy.notifyUpdates, isOn: Binding(get: { model.notifiesUpdates }, set: { model.setNotifiesUpdates($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                    if model.updateNotificationsRefused {
                        RowNotes { RowNote(text: AppSettingsCopy.notifyRefused, warning: true) }.padding(.horizontal, 10)
                    }
                }
                if let editor = model.editor {
                    RowDivider()
                    SettingsRow(AppSettingsCopy.editor) {
                        Picker(AppSettingsCopy.editor, selection: Binding(get: { editor.bundleIdentifier }, set: { model.chooseEditor($0) })) {
                            ForEach(model.installedEditors) { Text($0.name).tag($0.bundleIdentifier) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
                if model.mode.checksForUpdates {
                    RowDivider()
                    SettingsRow(AppSettingsCopy.updates) {
                        Button(AppSettingsCopy.checkForUpdates) { model.checkForUpdateNow() }
                            .controlSize(.small)
                            .disabled(model.updateCheck == .checking || model.isInstallingUpdate)
                    }
                    if let check = model.updateCheck {
                        RowNotes { RowNote(text: check.text) }.padding(.horizontal, 10)
                    }
                }
            }

            let excluded = ExcludedRepos.rows(Array(model.exclusions))
            SettingsGroup(title: "Excluded repos", footer: "Excluded repos are never cloned or synced.") {
                if excluded.isEmpty {
                    SettingsRow("None") { EmptyView() }
                } else {
                    ForEach(Array(excluded.enumerated()), id: \.element.path) { index, repo in
                        if index > 0 { RowDivider() }
                        HStack(spacing: 10) {
                            RepoLabel.text(repo.name, hint: repo.folderHint)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            TextButton(title: ExcludedRepos.include) { model.unexclude(path: repo.path) }
                                .help("Include \(repo.path.abbreviatingHome) again")
                                .accessibilityLabel(ExcludedRepos.includeLabel(repo))
                                .padding(.trailing, -6)
                        }
                        .frame(minHeight: 32)
                        .padding(.horizontal, 10)
                    }
                }
            }
        }
    }

    private var githubRows: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let lines = githubLines(now: context.date)
            VStack(spacing: 0) {
                GitHubStatusRow(line: lines.listing, pair: [lines.listing, lines.pulling])
                if let problem = model.setupProblem, GitHubSettingsRows.row(of: problem) == .listing { setupProblemNote(problem) }
                if let note = GitHubSettingsRows.listingNote(
                    setupChecked: model.setup != nil, isChecking: model.isCheckingSetup, problem: model.setupProblem, login: model.githubLogin
                ) {
                    RowNotes { RowNote(text: note) }.padding(.horizontal, 10)
                }
                RowDivider()
                GitHubStatusRow(line: lines.pulling, pair: [lines.listing, lines.pulling])
                if let problem = model.setupProblem, GitHubSettingsRows.row(of: problem) == .pulling { setupProblemNote(problem) }
                if let note = AccessGuidance.settingsNote(access: model.access, setupProblem: model.setupProblem, overHTTPS: model.accessCheckedOverHTTPS),
                   !model.isCheckingAccess {
                    RowNotes {
                        RowNote(text: note.message, warning: true, color: .red)
                        if let command = note.command { CopyableCommand(command: command).padding(.top, 2) }
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
    }

    private func githubLines(now: Date) -> (listing: GitHubStatusLine, pulling: GitHubStatusLine) {
        let listing = GitHubSettingsRows.listing(
            setupChecked: model.setup != nil, isChecking: model.isCheckingSetup, problem: model.setupProblem, login: model.githubLogin
        )
        let pulling = GitHubSettingsRows.pulling(
            access: model.access, reachability: model.reachability, overHTTPS: model.accessCheckedOverHTTPS, isChecking: model.isCheckingAccess,
            problem: model.setupProblem
        )
        return (
            GitHubStatusLine(
                label: GitHubSettingsRows.listingLabel, mark: listingMark, text: listing.text, checked: "",
                checkDisabled: model.isCheckingSetup, checkAgain: { model.checkSetupAgain() }
            ),
            GitHubStatusLine(
                label: GitHubSettingsRows.pullingLabel, mark: pullingMark, text: pulling.text, checked: checkedText(now: now),
                checkDisabled: false, checkAgain: { model.checkAccessNow() }
            )
        )
    }

    private func setupProblemNote(_ problem: SetupItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RowNotes {
                RowNote(text: GitHubSettingsRows.note(problem), warning: true, color: .red)
            }
            HStack(spacing: 8) {
                if let command = problem.command { CopyableCommand(command: command) }
                Spacer(minLength: 8)
                Button("Open setup") { openOnboarding(at: .checklist) }.controlSize(.small)
            }
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 10)
    }

    private func openOnboarding(at step: OnboardingStep) {
        PanelControl.close()
        OnboardingWindow.show(model: model, start: step)
    }

    private var listingMark: GitHubSettingsRows.Mark? {
        GitHubSettingsRows.listingMark(setupChecked: model.setup != nil, isChecking: model.isCheckingSetup, problem: model.setupProblem)
    }

    private var pullingMark: GitHubSettingsRows.Mark? {
        GitHubSettingsRows.pullingMark(
            access: model.access, reachability: model.reachability, isChecking: model.isCheckingAccess, problem: model.setupProblem
        )
    }

    private func checkedText(now: Date) -> String {
        guard let checked = model.accessChecked, !model.isCheckingAccess else { return "" }
        return RelativeTime.ago(checked, now: now)
    }
}

enum AppSettingsCopy {
    static let notify = "Notify when a repo stops syncing"
    static let notifyUpdates = "Notify about new versions"
    static let notifyRefused = "macOS isn't letting Repo Sync notify you. Allow it in System Settings, under Notifications."
    static let editor = "Open repos in"
    static let updates = "Updates"
    static let checkForUpdates = "Check for updates"
}

enum LoginItemCopy {
    static let reason = "Starts Repo Sync when you log in, so syncing keeps going."
}

private struct OrganizationsCallout: View {
    let message: String
    let retrying: Bool
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.hierarchical).foregroundStyle(.orange).font(.system(size: 11))
            Text(message).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(OrganizationRows.tryAgain, action: retry).controlSize(.small).disabled(retrying)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
    }
}

private struct GitHubStatusLine {
    let label: String
    let mark: GitHubSettingsRows.Mark?
    let text: String
    let checked: String
    let checkDisabled: Bool
    let checkAgain: () -> Void
}

// Each row measures itself against both rows' single line, so the pair wraps together and the marks share one column either way.
private struct GitHubStatusRow: View {
    let line: GitHubStatusLine
    let pair: [GitHubStatusLine]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ZStack(alignment: .leading) {
                ForEach(pair.indices, id: \.self) { singleLine(pair[$0]).hidden().accessibilityHidden(true) }
                singleLine(line)
            }
            twoLines
        }
        .padding(.horizontal, 10)
    }

    private func singleLine(_ shown: GitHubStatusLine) -> some View {
        HStack(spacing: 10) {
            ZStack(alignment: .leading) {
                ForEach(pair.indices, id: \.self) { Text(pair[$0].label).hidden().accessibilityHidden(true) }
                Text(shown.label)
            }
            .font(.system(size: 12))
            .fixedSize()
            status(shown).lineLimit(1)
            Spacer(minLength: 8)
            if !shown.checked.isEmpty { checked(shown) }
            checkAgain(shown)
        }
        .frame(minHeight: 32)
    }

    private var twoLines: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Text(line.label).font(.system(size: 12)).fixedSize()
                Spacer(minLength: 8)
                checkAgain(line)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                status(line).fixedSize(horizontal: false, vertical: true)
                if !line.checked.isEmpty { checked(line) }
            }
        }
        .padding(.vertical, 7)
    }

    private func status(_ shown: GitHubStatusLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            GitHubStatusMark(mark: shown.mark)
            Text(shown.text).font(.system(size: 12)).foregroundStyle(GitHubSettingsRows.emphasizesText(shown.mark) ? .primary : .secondary)
        }
    }

    private func checked(_ shown: GitHubStatusLine) -> some View {
        Text(shown.checked).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
    }

    private func checkAgain(_ shown: GitHubStatusLine) -> some View {
        Button(GitHubSettingsRows.checkAgain, action: shown.checkAgain).controlSize(.small).disabled(shown.checkDisabled)
    }
}

private struct GitHubStatusMark: View {
    let mark: GitHubSettingsRows.Mark?

    var body: some View {
        Group {
            if let mark {
                Image(systemName: mark.symbol)
                    .statusSymbolRendering(problem: mark.isProblem)
                    .foregroundStyle(color(mark.tone))
                    .symbolReplace()
                    .statusCrossfade()
            } else {
                ProgressView().controlSize(.mini).statusCrossfade()
            }
        }
        .animatingStatus(on: mark?.symbol)
        .font(.system(size: 12))
        .frame(width: 14)
        .accessibilityHidden(true)
    }

    private func color(_ tone: GitHubSettingsRows.Mark.Tone) -> Color {
        switch tone {
        case .good: return .green
        case .problem: return .red
        case .unknown: return .secondary
        }
    }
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

private struct SettingsGroup<Content: View, Callout: View>: View {
    let title: String
    let footer: String?
    let callout: Callout?
    @ViewBuilder let content: Content

    init(title: String, footer: String?, callout: Callout?, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.callout = callout
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 5)
            VStack(spacing: 0) {
                content
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.045)))
            .padding(.horizontal, 12)
            if let callout {
                callout.padding(.horizontal, 12).padding(.top, 6)
            }
            if let footer {
                Text(footer)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.top, 5)
            }
        }
    }
}

extension SettingsGroup where Callout == EmptyView {
    init(title: String, footer: String?, @ViewBuilder content: () -> Content) {
        self.init(title: title, footer: footer, callout: nil, content: content)
    }
}

private struct SettingsRow<Control: View>: View {
    let label: String
    let truncatesLabel: Bool
    @ViewBuilder let control: Control

    init(_ label: String, truncatesLabel: Bool = false, @ViewBuilder control: () -> Control) {
        self.label = label
        self.truncatesLabel = truncatesLabel
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            if truncatesLabel {
                Text(label).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            } else {
                Text(label).font(.system(size: 12)).fixedSize()
            }
            Spacer(minLength: 8)
            control
        }
        .frame(minHeight: 32)
        .padding(.horizontal, 10)
    }
}

// MARK: Organizations

private struct OrgSettingsRow: View {
    @EnvironmentObject private var model: AppModel
    let row: OrgRow
    @State private var showsSteps = false
    @Environment(\.singleSignOnStepsOpen) private var stepsOpen

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Another folder change would drop the move being worked out.
            SourceRowHeader(label: row.owner, enabled: row.enabled, folder: row.folderPath, locked: model.planningMove != nil, toggle: tick) { folder in
                model.changeFolder(of: row.owner, to: folder)
            }
            if hasDetails {
                RowNotes {
                    if let planning {
                        RowNote(text: OrganizationRows.checking(planning.folder))
                        TextButton(title: OrganizationRows.cancelPlanning) { model.cancelPlanning() }.padding(.leading, -6)
                    }
                    if let subtitle = row.subtitle { RowNote(text: subtitle) }
                    if row.offersStoppingCloning {
                        TextButton(title: OrganizationRows.stopCloning) { model.stopCloning(row.owner) }.padding(.leading, -6)
                    }
                    if let reposLeft {
                        RowNote(text: OrganizationRows.stillIn(reposLeft))
                        if reposLeft.movable > 0 {
                            TextButton(title: OrganizationRows.moveThem(count: reposLeft.movable)) { model.moveLeftRepos(of: row.owner) }
                                .padding(.leading, -6)
                                .disabled(model.planningMove != nil)
                        }
                    }
                    if offersChoosingRepos {
                        TextButton(title: OrganizationRows.chooseReposToClone) { chooseRepos() }.padding(.leading, -6)
                    }
                    if row.removable {
                        TextButton(title: OrganizationRows.remove) { model.removeOrg(row.owner) }.padding(.leading, -6)
                    }
                    problemNote
                    ForEach(missingLeftFolders, id: \.self) { folder in
                        RowNote(text: OrganizationRows.leftFolderMissing(folder))
                        TextButton(title: OrganizationRows.forgetFolder) { model.forgetLeftFolder(folder, of: row.owner) }.padding(.leading, -6)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
        .contextMenu {
            if row.removable { Button(OrganizationRows.remove) { model.removeOrg(row.owner) } }
        }
    }

    private var hasDetails: Bool {
        planning != nil || row.subtitle != nil || reposLeft != nil || offersChoosingRepos || row.removable || showsSingleSignOn
            || accessNote != nil || folderIsMissing || !missingLeftFolders.isEmpty
    }

    private var planning: MovePlanning? {
        model.planningMove.flatMap { $0.owner.caseInsensitiveCompare(row.owner) == .orderedSame ? $0 : nil }
    }

    private var reposLeft: LeftRepos? {
        model.reposLeft(of: row.owner)
    }

    // An org GitHub won't list for now can't load in Choose repos either.
    private var offersChoosingRepos: Bool {
        row.offersChoosingRepos && !showsSingleSignOn && accessNote == nil
    }

    private var missingLeftFolders: [String] {
        OrganizationRows.missingLeftFolders(of: row.owner, in: model.sources, missing: model.missingFolders.subtracting(model.unreadableFolders))
    }

    private func tick(_ ticked: Bool) {
        model.setTicked(row, ticked)
        if ticked && OrganizationRows.choosesReposWhenTicked(row) { chooseRepos() }
    }

    // Cloning starts for this org only when the Choose repos step finishes, so closing the window clones nothing.
    private func chooseRepos() {
        PanelControl.close()
        OnboardingWindow.show(model: model, start: .repos, choosing: [row.owner])
    }

    private var showsSingleSignOn: Bool {
        if case .ssoRequired = model.orgProblems[row.id] { return true }
        return row.ssoHidden
    }

    private var folderIsMissing: Bool {
        row.enabled && model.missingFolders.contains(RepoPaths.key(row.folderPath))
    }

    private var accessNote: (message: String, command: String?)? {
        OrganizationRows.accessNote(
            model.orgProblems[row.id], overHTTPS: model.usesHTTPS(owner: row.owner), setupProblem: model.setupProblem
        )
    }

    @ViewBuilder private var problemNote: some View {
        if folderIsMissing {
            RowNote(text: OrganizationRows.folderNote(row.folderPath, unreadable: model.unreadableFolders), warning: true)
        } else if showsSingleSignOn {
            RowNote(text: OrganizationRows.ssoNote, warning: true)
            TextButton(title: OrganizationRows.howToFix) { howToFix() }.padding(.leading, -6)
            if showsSteps || stepsOpen { SingleSignOnSteps(size: 11).padding(.top, 2) }
        } else if let accessNote {
            // Being offline isn't something to fix, so it's a plain note.
            RowNote(text: accessNote.message, warning: model.orgProblems[row.id] != .unreachable)
            if let command = accessNote.command { CopyableCommand(command: command).padding(.top, 2) }
        }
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
        let missing = enabled && model.missingFolders.contains(RepoPaths.key(folder))
        VStack(alignment: .leading, spacing: 0) {
            SourceRowHeader(
                label: OrganizationRows.otherReposLabel, enabled: enabled, folder: folder, toggle: { model.setOtherRepos(enabled: $0, folder: folder) }
            ) { model.setOtherRepos(enabled: enabled, folder: $0) }
            if enabled {
                RowNotes {
                    if let subtitle = OrganizationRows.otherSubtitle(other) { RowNote(text: subtitle) }
                    if missing { RowNote(text: OrganizationRows.folderNote(folder, unreadable: model.unreadableFolders), warning: true) }
                }
            }
        }
        .padding(.horizontal, 10)
    }
}

// The checkbox, name and folder menu that start every row in Organizations.
private struct SourceRowHeader: View {
    @EnvironmentObject private var model: AppModel
    let label: String
    let enabled: Bool
    let folder: String
    var locked = false
    let toggle: (Bool) -> Void
    let choose: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle(label, isOn: Binding(get: { enabled }, set: toggle))
                .toggleStyle(.checkbox)
                .labelsHidden()
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(enabled ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            FolderMenu(
                current: folder, choices: OrganizationRows.folderChoices(in: model.sources, current: folder), dimmed: !enabled || locked, owner: label,
                select: choose
            )
            .disabled(locked)
        }
        .frame(minHeight: 32)
    }
}

// A row's notes get the row's full width under its name and folder menu, lined up with the name.
struct RowNotes<Content: View>: View {
    static var indent: CGFloat { 22 }
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Self.indent)
            .padding(.top, -5)
            .padding(.bottom, 8)
    }
}

private struct RowNote: View {
    let text: String
    var warning = false
    var color: Color = .orange

    var body: some View {
        if warning {
            WarningText(text: text, color: color, size: 11)
        } else {
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct FolderMenu: View {
    @EnvironmentObject private var model: AppModel
    let current: String
    let choices: [String]
    let dimmed: Bool
    let owner: String
    var reopensPanel = true
    let select: (String) -> Void

    var body: some View {
        Menu {
            ForEach(choices, id: \.self) { folder in
                Toggle(folder.abbreviatingHome, isOn: Binding(
                    get: { RepoPaths.key(folder) == RepoPaths.key(current) },
                    set: { if $0 { select(folder) } }
                ))
            }
            Divider()
            Button(OrganizationRows.chooseFolder) { choose() }
        } label: {
            Text(current.abbreviatingHome)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: 140)
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .opacity(dimmed ? 0.5 : 1)
        .accessibilityLabel(OrganizationRows.folderMenuLabel(owner))
        .accessibilityValue(current.abbreviatingHome)
    }

    // The open panel can close the menu, so it opens again on the pane that follows.
    private func choose() {
        let picked = model.pickFolder(message: "Choose the folder for \(owner)", startingAt: URL(fileURLWithPath: current, isDirectory: true))
        if let picked { select(picked) }
        if reopensPanel { PanelControl.show() }
    }
}

