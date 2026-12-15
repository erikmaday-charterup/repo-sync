import AppKit
import SwiftUI

struct RepoTableRow: Identifiable {
    let name: String
    let path: String
    let folder: String
    // The end of the folder's path that tells it from the others, matched by the filter; nil with one folder.
    let folderLabel: String?
    let branch: String
    let status: String
    let statusRank: Int
    let mark: Color?
    let symbol: StatusSymbol?
    let lastPulled: Date?
    let worktrees: String
    let isOffDefault: Bool
    let defaultBranch: String
    let isExcluded: Bool
    let change: GitHubChange?

    var id: String { path }
    var lastPulledSort: Date { lastPulled ?? .distantPast }
}

struct StatusSymbol: Equatable {
    enum Tone { case secondary, tertiary, orange, red }

    let name: String
    let tone: Tone

    var isProblem: Bool { tone == .red }

    var color: Color {
        switch tone {
        case .secondary: return .secondary
        case .tertiary: return Color(nsColor: .tertiaryLabelColor)
        case .orange: return Palette.attention
        case .red: return Palette.failure
        }
    }
}

// Rows, selection and exclusion go by path, since two folders can hold repos with one name.
enum RepoTable {
    static func rows(live: [RepoLive], statuses: [RepoStatus], exclusions: Set<String>, changes: [String: GitHubChange] = [:]) -> [RepoTableRow] {
        let byPath = RepoStatuses.byPath(statuses)
        let excludedKeys = Set(exclusions.map(RepoPaths.key))
        var seen = Set<String>()
        let folders = live.map { RepoPaths.folder(of: $0.path) }.filter { seen.insert(RepoPaths.key($0)).inserted }
        let labels = folders.count > 1 ? FolderHints.shortestDistinctHints(folders) : [:]
        return live.map { repo in
            let status = byPath[RepoPaths.key(repo.path)]
            let excluded = excludedKeys.contains(RepoPaths.key(repo.path))
            let (described, rank, mark) = excluded ? ("Excluded", 0, nil) : describe(status?.outcome)
            let change = changes[RepoPaths.key(repo.path)]
            let text = change.flatMap { !excluded && rank == 0 ? $0.status : nil } ?? described
            let symbol = excluded ? nil : statusSymbol(for: status?.outcome)
            return RepoTableRow(
                name: repo.name,
                path: repo.path,
                folder: RepoPaths.folder(of: repo.path).abbreviatingHome,
                folderLabel: labels[RepoPaths.key(RepoPaths.folder(of: repo.path))],
                branch: repo.branch,
                status: text,
                statusRank: rank,
                mark: mark,
                symbol: symbol,
                lastPulled: status?.lastPulled,
                worktrees: repo.worktrees.map(\.branch).joined(separator: ", "),
                isOffDefault: repo.isOffDefault,
                defaultBranch: repo.defaultBranch,
                isExcluded: excluded,
                change: change
            )
        }
    }

    // Excluded repos are left out: the segment is for finding archived repos that still sync.
    static func archived(_ rows: [RepoTableRow]) -> [RepoTableRow] {
        rows.filter { $0.change?.archived == true && !$0.isExcluded }
    }

    // Repeated names always span folders, so the Folder column tells them apart and the repo column needs no hint.
    static func showsFolderColumn(_ rows: [RepoTableRow]) -> Bool {
        Set(rows.map { RepoPaths.key(RepoPaths.folder(of: $0.path)) }).count > 1
    }

    static let filterPlaceholder = "Filter"

    static func filterPrompt(showsFolders: Bool) -> String {
        showsFolders ? "Filter repos, branches or folders" : "Filter repos or branches"
    }

    static func footer(shown: Int, total: Int) -> String {
        shown == total ? RepoCount.text(total) : "Showing \(shown) of \(RepoCount.text(total))"
    }

    static let hint = "Double-click to open in Terminal. Right-click for more."
    static let shortHint = "Right-click for more."

    static func offersBackToMain(_ row: RepoTableRow) -> Bool {
        row.isOffDefault && !row.isExcluded
    }

    // Nothing shows until the first live load, so an empty list that is only still loading says nothing.
    static func emptyMessage(scope: RepoScope, query: String, shown: Int, loaded: Bool = true, hasSynced: Bool = true) -> String? {
        guard shown == 0, loaded else { return nil }
        let needle = query.trimmingCharacters(in: .whitespaces)
        let noun: String
        switch scope {
        case .worktrees: noun = "worktrees"
        case .branches: noun = "branches"
        case .localWork: noun = "items"
        default: noun = "repos"
        }
        if !needle.isEmpty { return "No \(noun) match \"\(needle)\"." }
        switch scope {
        case .all: return "No repos yet."
        case .notPulled: return hasSynced ? "Everything was pulled on the last sync." : "Nothing to show until the first sync."
        case .offMain: return "Every repo is on its default branch."
        case .worktrees: return "No worktrees."
        case .branches: return BranchCopy.emptyTitle
        case .localWork: return LocalWorkCopy.emptyTitle
        case .archived: return "No archived repos."
        }
    }

    static func targets(of selection: Set<String>, in rows: [RepoTableRow]) -> [RepoTableRow] {
        let keys = Set(selection.map(RepoPaths.key))
        return rows.filter { keys.contains(RepoPaths.key($0.path)) }
    }

    static func matches(_ row: RepoTableRow, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return [row.name, row.branch, row.worktrees, row.folderLabel ?? ""].contains { $0.localizedCaseInsensitiveContains(needle) }
    }

    static func target(of selection: Set<String>, in rows: [RepoTableRow]) -> RepoTableRow? {
        let picked = targets(of: selection, in: rows)
        return picked.count == 1 ? picked.first : nil
    }

    // The selection can hold rows a filter or tab has since hidden, so it keeps only paths still in the rows shown.
    static func pruned(_ selection: Set<String>, to rows: [RepoTableRow]) -> Set<String> {
        let shownKeys = Set(rows.map { RepoPaths.key($0.path) })
        return selection.filter { shownKeys.contains(RepoPaths.key($0)) }
    }

    static func statusSymbol(for outcome: RepoOutcome?) -> StatusSymbol {
        switch outcome {
        case nil: return StatusSymbol(name: "circle.dashed", tone: .tertiary)
        case .current, .pulled: return StatusSymbol(name: "checkmark.circle", tone: .secondary)
        case .skipped: return StatusSymbol(name: "exclamationmark.triangle.fill", tone: .orange)
        case .failed: return StatusSymbol(name: "xmark.circle.fill", tone: .red)
        }
    }

    static func showsAsDefaultBranch(_ row: RepoTableRow) -> Bool {
        row.branch == row.defaultBranch
    }

    private static func describe(_ outcome: RepoOutcome?) -> (String, Int, Color?) {
        switch outcome {
        case nil: return ("Not synced yet", 0, nil)
        case .current: return ("Current", 0, nil)
        case .pulled(let commits): return ("Pulled \(commits) \(commits == 1 ? "commit" : "commits")", 0, nil)
        case .skipped(let reason, let behind):
            return (behind > 0 ? "\(reason), \(behind) behind" : reason, 1, Palette.attention)
        case .failed(let reason): return (reason, 2, Palette.failure)
        }
    }
}

// Ideal widths fit the window's default width, ReposView.minimumWidth. With the Folder column the other columns stop near their ideals,
// so Status takes the room that is left on resize.
struct ColumnWidths {
    struct Span {
        let min: CGFloat
        let ideal: CGFloat
        var max: CGFloat?
    }

    static let usual = ColumnWidths(
        repo: Span(min: 160, ideal: 175), folder: nil, branch: Span(min: 90, ideal: 120),
        status: Span(min: 120, ideal: 240), lastPulled: Span(min: 80, ideal: 95), worktrees: Span(min: 80, ideal: 105)
    )
    static let withFolder = ColumnWidths(
        repo: Span(min: 105, ideal: 130, max: 220), folder: Span(min: 80, ideal: 100, max: 100), branch: Span(min: 75, ideal: 80, max: 240),
        status: Span(min: 120, ideal: 255), lastPulled: Span(min: 70, ideal: 75, max: 75), worktrees: Span(min: 70, ideal: 75, max: 75)
    )

    let repo: Span
    let folder: Span?
    let branch: Span
    let status: Span
    let lastPulled: Span
    let worktrees: Span

    var spans: [Span] { [repo, folder, branch, status, lastPulled, worktrees].compactMap { $0 } }
    var totalMin: CGFloat { spans.reduce(0) { $0 + $1.min } }
    var totalIdeal: CGFloat { spans.reduce(0) { $0 + $1.ideal } }
}

extension View {
    // macOS 13 has no switch for this, so its tables keep their stripes.
    @ViewBuilder func withoutStripedRows() -> some View {
        if #available(macOS 14, *) {
            alternatingRowBackgrounds(.disabled)
        } else {
            self
        }
    }
}

enum RepoScope: String, CaseIterable, Identifiable {
    case all, notPulled, offMain, worktrees, branches, localWork, archived
    var id: String { rawValue }
}

struct ReposView: View {
    static let minimumWidth: CGFloat = 840
    @EnvironmentObject private var model: AppModel
    @State private var scope: RepoScope
    @State private var query: String
    @FocusState private var filterFocused: Bool
    @State private var selection = Set<String>()
    @State private var sortOrder = [KeyPathComparator(\RepoTableRow.name, comparator: .localizedStandard)]

    init(scope: RepoScope = .all, query: String = "") {
        _scope = State(initialValue: scope)
        _query = State(initialValue: query)
    }

    var body: some View {
        let all = rows
        let shown = filtered(all).sorted(using: sortOrder)
        let filterPrompt = RepoTable.filterPrompt(showsFolders: scope == .worktrees || RepoTable.showsFolderColumn(all))

        VStack(spacing: 0) {
            HStack(spacing: Toolbar.spacing) {
                ScopeTabs(selection: $scope, tabs: ScopeTabCopy.tabs(counts(all), defaultBranches: offDefaultBranches))

                Spacer(minLength: 0)

                HStack(spacing: Toolbar.filterIconSpacing) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField(RepoTable.filterPlaceholder, text: $query)
                        .textFieldStyle(.plain)
                        .focused($filterFocused)
                        .onExitCommand { query = "" }
                        .help(filterPrompt)
                        .accessibilityLabel(filterPrompt)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                            .buttonStyle(.plain)
                            .help("Clear filter")
                            .accessibilityLabel("Clear filter")
                    }
                }
                .font(.rs(.body))
                .padding(.horizontal, Toolbar.filterPadding)
                .frame(minWidth: Toolbar.filterMinWidth, idealWidth: Toolbar.filterIdealWidth, maxWidth: Toolbar.filterIdealWidth)
                .frame(height: Toolbar.height)
                .background(RoundedRectangle(cornerRadius: Radius.m).fill(Surface.subtle))
                .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Surface.controlBorder, lineWidth: Surface.borderWidth))
                .background(Button(RepoTable.filterPlaceholder) { filterFocused = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true))
                .background(Button("Clear filter") { query = "" }.keyboardShortcut(.escape, modifiers: []).disabled(query.isEmpty).opacity(0).accessibilityHidden(true))
            }
            .padding(.horizontal, Toolbar.horizontalInset)
            .padding(.vertical, Toolbar.verticalInset)

            if scope == .worktrees {
                WorktreesTab(query: query)
            } else if scope == .branches {
                BranchesTab(query: query)
            } else if scope == .localWork {
                LocalWorkTab(query: query)
            } else {
                reposTable(all: all, shown: shown)
            }
        }
        .frame(minWidth: Self.minimumWidth, minHeight: 320)
        .onChange(of: query) { _ in selection = RepoTable.pruned(selection, to: filtered(rows)) }
        .onChange(of: scope) { _ in selection = RepoTable.pruned(selection, to: filtered(rows)) }
        .onChange(of: archivedCount) { count in if count == 0 && scope == .archived { scope = .all } }
        .onReceive(NotificationCenter.default.publisher(for: ReposWindow.scopeRequested)) { note in
            if let requested = note.object as? RepoScope { scope = requested }
        }
        .onAppear { model.refreshLive() }
    }

    @ViewBuilder private func reposTable(all: [RepoTableRow], shown: [RepoTableRow]) -> some View {
        VStack(spacing: 0) {
            Group {
                if RepoTable.showsFolderColumn(all) {
                    Table(shown, selection: $selection, sortOrder: $sortOrder) {
                        repoColumn(.withFolder)
                        folderColumn(.withFolder)
                        branchColumn(.withFolder)
                        statusColumn(.withFolder)
                        lastPulledColumn(.withFolder)
                        worktreesColumn(.withFolder)
                    }
                } else {
                    Table(shown, selection: $selection, sortOrder: $sortOrder) {
                        repoColumn(.usual)
                        branchColumn(.usual)
                        statusColumn(.usual)
                        lastPulledColumn(.usual)
                        worktreesColumn(.usual)
                    }
                }
            }
            .withoutStripedRows()
            .overlay {
                if let message = RepoTable.emptyMessage(scope: scope, query: query, shown: shown.count, loaded: model.liveLoaded, hasSynced: !model.statuses.isEmpty) {
                    Text(message).foregroundStyle(.secondary)
                }
            }
            .contextMenu(forSelectionType: String.self) { paths in
                let picked = RepoTable.targets(of: paths, in: shown)
                if let row = RepoTable.target(of: paths, in: shown) {
                    Button("Open in Terminal") { model.openInTerminal(row.path) }
                    Button("Show in Finder") { model.showInFinder(row.path) }
                    if let editor = model.editor {
                        Button(MenuRowAction.openInEditor(name: editor.name).title) { model.openInEditor(row.path) }
                    }
                    Button(MenuRowAction.openOnGitHub.title) { model.openOnGitHub(row.path) }
                    Button("Copy path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(row.path, forType: .string)
                    }
                    Divider()
                    if RepoTable.offersBackToMain(row) {
                        Button(BackToMainLabel.row(defaultBranch: row.defaultBranch)) { model.backToMain(path: row.path, revealingPanel: true) }
                            .disabled(model.isSyncing || model.isActing)
                    }
                    if row.change?.renamedTo != nil, row.change?.movedTo == nil {
                        Button(GitHubChangeCopy.useNewAddress) { model.useNewAddress(path: row.path) }
                            .disabled(model.isSyncing || model.isActing)
                    }
                    if row.isExcluded {
                        Button("Include") { model.unexclude(path: row.path) }
                    } else {
                        Button("Exclude") { model.exclude(path: row.path) }
                    }
                } else if picked.count > 1 {
                    Button("Copy paths") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(picked.map(\.path).joined(separator: "\n"), forType: .string)
                    }
                    Divider()
                    let included = picked.filter { !$0.isExcluded }
                    let excluded = picked.filter(\.isExcluded)
                    if !included.isEmpty { Button("Exclude \(included.count) repos") { included.forEach { model.exclude(path: $0.path) } } }
                    if !excluded.isEmpty { Button("Include \(excluded.count) repos") { excluded.forEach { model.unexclude(path: $0.path) } } }
                }
            } primaryAction: { paths in
                if let row = RepoTable.target(of: paths, in: shown) {
                    model.openInTerminal(row.path)
                }
            }

            HStack {
                Text(RepoTable.footer(shown: shown.count, total: all.count)).monospacedDigit()
                Spacer()
                Text(RepoTable.hint)
            }
            .font(.rs(.caption))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
    }

    private func repoColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Repo", value: \.name, comparator: .localizedStandard) { row in
            HStack(spacing: 7) {
                Circle().fill(row.mark ?? .clear).frame(width: 6, height: 6)
                Text(row.name).font(.rs(.callout))
            }
        }
        .width(min: widths.repo.min, ideal: widths.repo.ideal, max: widths.repo.max)
    }

    private func folderColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Folder", value: \.folder, comparator: .localizedStandard) { row in
            Text(row.folder).font(.rsMono(.body)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(row.folder)
        }
        .width(min: widths.folder?.min ?? 80, ideal: widths.folder?.ideal ?? 100, max: widths.folder?.max)
    }

    private func branchColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Branch", value: \.branch, comparator: .localizedStandard) { row in
            Text(row.branch).font(.rsMono(.body))
                .foregroundStyle(RepoTable.showsAsDefaultBranch(row) ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
        }
        .width(min: widths.branch.min, ideal: widths.branch.ideal, max: widths.branch.max)
    }

    private func statusColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Status", value: \.statusRank) { row in
            HStack(spacing: 6) {
                Group {
                    if let symbol = row.symbol {
                        Image(systemName: symbol.name)
                            .statusSymbolRendering(problem: symbol.isProblem)
                            .foregroundStyle(symbol.color)
                            .accessibilityHidden(true)
                    }
                }
                .font(.rs(.body))
                .frame(width: 14)
                Text(row.status).foregroundStyle(row.statusRank > 0 ? .primary : .secondary).help(row.status)
            }
        }
        .width(min: widths.status.min, ideal: widths.status.ideal, max: widths.status.max)
    }

    private func lastPulledColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Last pulled", value: \.lastPulledSort) { row in
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(RelativeTime.ago(row.lastPulled, now: context.date)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .width(min: widths.lastPulled.min, ideal: widths.lastPulled.ideal, max: widths.lastPulled.max)
    }

    private func worktreesColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Worktrees", value: \.worktrees, comparator: .localizedStandard) { row in
            Text(row.worktrees).font(.rsMono(.body)).foregroundStyle(.secondary).help(row.worktrees)
        }
        .width(min: widths.worktrees.min, ideal: widths.worktrees.ideal, max: widths.worktrees.max)
    }

    private var offDefaultBranches: [String] {
        let off = model.live.filter(\.isOffDefault)
        return (off.isEmpty ? model.live : off).map(\.defaultBranch)
    }

    private var rows: [RepoTableRow] {
        RepoTable.rows(live: model.live, statuses: model.statuses, exclusions: model.exclusions, changes: model.githubChanges)
    }

    private var archivedCount: Int {
        RepoTable.archived(rows).count
    }

    private func counts(_ all: [RepoTableRow]) -> ScopeCounts {
        ScopeCounts(
            all: all.count, notPulled: all.filter { $0.statusRank > 0 }.count, offMain: all.filter(\.isOffDefault).count,
            worktrees: model.worktreeDetails.count, branches: model.leftoverBranches.count, localWork: model.localWork.items.count,
            archived: RepoTable.archived(all).count
        )
    }

    private func filtered(_ rows: [RepoTableRow]) -> [RepoTableRow] {
        let scoped: [RepoTableRow]
        switch scope {
        case .all, .worktrees, .branches, .localWork: scoped = rows
        case .notPulled: scoped = rows.filter { $0.statusRank > 0 }
        case .offMain: scoped = rows.filter(\.isOffDefault)
        case .archived: scoped = RepoTable.archived(rows)
        }
        return scoped.filter { RepoTable.matches($0, query: query) }
    }
}

@MainActor
enum ReposWindow {
    nonisolated static let title = "All repos"
    nonisolated static let scopeRequested = Notification.Name("ReposWindowScopeRequested")
    private static var window: NSWindow?

    // Only a row that asks for a tab moves an open window off the tab it shows.
    nonisolated static func scopeToRequest(alreadyOpen: Bool, asked: RepoScope?) -> RepoScope? {
        alreadyOpen ? asked : nil
    }

    static func show(model: AppModel) {
        show(model: model, scope: nil)
    }

    static func show(model: AppModel, scope: RepoScope?) {
        let opened = window != nil
        if window == nil {
            let hosting = NSHostingController(rootView: ReposView(scope: scope ?? .all).environmentObject(model))
            // Only the minimum size, so the resizable window never chases SwiftUI's preferred size (see OnboardingWindow).
            hosting.sizingOptions = [.minSize]
            let newWindow = NSWindow(contentViewController: hosting)
            newWindow.title = title
            newWindow.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            newWindow.isReleasedWhenClosed = false
            newWindow.setContentSize(NSSize(width: ReposView.minimumWidth, height: 560))
            newWindow.center()
            newWindow.setFrameAutosaveName("ReposWindow")
            window = newWindow
        }
        if let request = scopeToRequest(alreadyOpen: opened, asked: scope) { NotificationCenter.default.post(name: scopeRequested, object: request) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
