import AppKit
import SwiftUI

struct ReposView: View {
    // Below this the sidebar shows only its icons.
    static let compactBelow: CGFloat = 720

    @EnvironmentObject private var model: AppModel
    @State private var scope: RepoScope
    @State private var query: String
    @State private var cleanUp: CleanUpSession
    // The window is kept, so its views live on while it's closed.
    @State private var isClosed = false

    init(scope: RepoScope = .all, query: String = "", cleanUp: CleanUpSession = CleanUpSession()) {
        _scope = State(initialValue: scope)
        _query = State(initialValue: query)
        _cleanUp = State(initialValue: cleanUp)
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                Sidebar(selection: $scope, groups: groups, isCompact: geometry.size.width < Self.compactBelow)
                VStack(spacing: 0) {
                    page.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // As tall as Clean up's own bar, whose place it takes.
                    ResultLine(minHeight: scope == .cleanUp ? Glass.controlHeight : nil)
                }
                .background(Palette.solid)
                .clipShape(RoundedRectangle(cornerRadius: Metric.sheetRadius, style: .continuous))
                .padding([.vertical, .trailing], Metric.sheetInset)
            }
        }
        .ignoresSafeArea()
        .windowSurface()
        .frame(minWidth: Metric.narrowWindow.width, minHeight: Metric.narrowWindow.height)
        .onChange(of: archivedCount) { count in if count == 0 && scope == .archived { scope = .all } }
        .onChange(of: model.watchesPullRequests) { watching in scope = PullRequestsPageRules.scope(scope, watching: watching) }
        .onReceive(NotificationCenter.default.publisher(for: ReposWindow.scopeRequested)) { note in
            if let requested = note.object as? RepoScope { scope = requested }
            isClosed = false
            readTicks()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard ReposWindow.isWindow(note.object) else { return }
            isClosed = true
            cleanUp = CleanUpSession()
        }
        .onChange(of: model.cleanUpItems) { _ in readTicks() }
        .onChange(of: model.cleanUpLoaded) { _ in readTicks() }
        .sheet(isPresented: showsMove) { MoveReposSheet() }
        .onAppear {
            readTicks()
            model.refreshLive()
        }
    }

    // Closed, it waits: the starting ticks come from what there is when it's opened again.
    private func readTicks() {
        guard !isClosed else { return }
        cleanUp.ticks = cleanUp.ticks.reading(model.cleanUpItems, loaded: model.cleanUpLoaded)
    }

    @ViewBuilder private var page: some View {
        switch scope {
        case .all, .notPulled, .offMain, .archived: ReposPage(scope: scope, title: title, query: $query)
        case .worktrees: WorktreesPage(query: $query)
        case .cleanUp: CleanUpPage(query: $query, session: $cleanUp)
        case .localWork: LocalWorkPage(query: $query)
        case .pullRequests: PullRequestsPage(query: $query)
        case .history: HistoryPage()
        case .settings: SettingsPage()
        }
    }

    private var title: String {
        groups.joined().first { $0.scope == scope }?.spokenTitle ?? SidebarCopy.all
    }

    private var showsMove: Binding<Bool> {
        Binding(
            get: { if case .moveRepos = model.pane { return model.pendingMove != nil } else { return false } },
            set: { if !$0, case .moveRepos = model.pane { model.pane = .main } }
        )
    }

    private var rows: [RepoTableRow] {
        RepoTable.rows(live: model.live, statuses: model.statuses, exclusions: model.exclusions, changes: model.githubChanges)
    }

    private var archivedCount: Int { RepoTable.archived(rows).count }

    private var groups: [[SidebarItem]] {
        let all = rows
        let off = model.live.filter(\.isOffDefault)
        let counts = ScopeCounts(
            all: all.count, notPulled: all.filter { $0.statusRank > 0 }.count, offMain: off.count, worktrees: model.worktreeDetails.count,
            cleanUp: model.readyToCleanUp, localWork: model.localWork.items.count, archived: RepoTable.archived(all).count,
            pullRequests: model.watchesPullRequests ? model.pullBoard.count : nil
        )
        return SidebarCopy.groups(counts, defaultBranches: (off.isEmpty ? model.live : off).map(\.defaultBranch))
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title).text(.title, .semibold).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                trailing
            }
            .frame(height: Glass.controlHeight)
            if let note { Text(note).text(.small, .regular, Palette.ink2).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.horizontal, Metric.menuInset)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

struct FilterField: View {
    @Binding var query: String
    var help = RepoTable.filterPlaceholder
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            GlyphIcon(.search).foregroundStyle(Palette.ink2)
            TextField(RepoTable.filterPlaceholder, text: $query)
                .textFieldStyle(.plain)
                .font(.ui(.small))
                .focused($isFocused)
                .onExitCommand { query = "" }
                .help(help)
                .accessibilityLabel(help)
            if query.isEmpty {
                Text("⌘F").text(.tiny, .regular, Palette.ink3).accessibilityHidden(true)
            } else {
                GlyphButton(glyph: .close, help: "Clear filter", width: 14, height: 14) { query = "" }
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 168, height: Glass.controlHeight)
        .background(RoundedRectangle(cornerRadius: Glass.controlRadius).fill(Palette.chip))
        .overlay { if isFocused { RoundedRectangle(cornerRadius: Glass.controlRadius).strokeBorder(Palette.accent, lineWidth: 1.5) } }
        .background(Button(RepoTable.filterPlaceholder) { isFocused = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true))
    }
}

private struct ReposPage: View {
    private static let byName = [KeyPathComparator(\RepoTableRow.name, comparator: .localizedStandard)]

    @EnvironmentObject private var model: AppModel
    let scope: RepoScope
    let title: String
    @Binding var query: String
    @State private var selection = Set<String>()
    @State private var sortOrder = Self.byName

    var body: some View {
        let all = RepoTable.rows(
            live: model.live, statuses: model.statuses, exclusions: model.exclusions, changes: model.githubChanges, syncing: model.singleSyncPath
        )
        let shown = RepoTable.shown(all, scope: scope, query: query).sorted(using: sortOrder)
        let empty = RepoTable.emptyMessage(
            scope: scope, query: query, shown: shown.count, loaded: model.liveLoaded, hasSynced: !model.statuses.isEmpty
        )

        VStack(spacing: 0) {
            PageHeader(title: title, note: scope == .archived && empty == nil ? GitHubChangeCopy.archivedNote : nil) {
                FilterField(query: $query, help: RepoTable.filterPrompt(showsFolders: all.contains { $0.folderLabel != nil }))
                if scope == .all { SyncButton() }
            }
            if let empty {
                EmptyPage(title: empty.title, note: empty.note)
            } else {
                ListTable(
                    shown, columns: columns(hints: model.folderHints), selection: $selection, sortOrder: $sortOrder,
                    dragURL: { FolderDrag.url(for: $0.path) }
                ) { paths in
                    menu(paths, shown: shown)
                } open: { paths in
                    if let row = RepoTable.target(of: paths, in: shown) { model.openInTerminal(row.path) }
                }
            }
        }
        .onChange(of: shown.map(\.id)) { _ in selection = RepoTable.pruned(selection, to: shown) }
        // Not pulled has no Last commit column, so it can't stay sorted by one.
        .onChange(of: scope) { scope in if scope == .notPulled && sortOrder.first?.keyPath == \.lastCommitSort { sortOrder = Self.byName } }
    }

    private func columns(hints: FolderHints) -> [ListColumn<RepoTableRow>] {
        // A reason needs the room more than the date does.
        let isReasons = scope == .notPulled
        let repo = ListColumn<RepoTableRow>("Repo", share: 132, sort: KeyPathComparator(\.name, comparator: .localizedStandard)) { row, _ in
            RepoLabel.text(row.name, hint: hints.hint(for: row.path)).text(.body, .medium, row.isExcluded ? Palette.ink3 : Palette.ink)
                .truncationMode(.middle)
                .help(row.path.abbreviatingHome)
        }
        let branch = ListColumn<RepoTableRow>("Branch", share: isReasons ? 110 : 152, sort: KeyPathComparator(\.branch, comparator: .localizedStandard)) { row, _ in
            BranchLabel(name: row.branch, isDefault: RepoTable.showsAsDefaultBranch(row))
        }
        let status = ListColumn<RepoTableRow>("Status", share: isReasons ? 355 : 228, sort: KeyPathComparator(\.statusRank, order: .reverse)) { row, _ in
            MarkedText(text: row.status, mark: row.mark, isQuiet: !row.isNews)
        }
        let commit = ListColumn<RepoTableRow>("Last commit", share: 85, isTrailing: true, sort: KeyPathComparator(\.lastCommitSort, order: .reverse)) { row, hovering in
            if hovering { OpenActions(path: row.path) } else { AgoText(date: row.lastCommit) }
        }
        return isReasons ? [repo, branch, status] : [repo, branch, status, commit]
    }

    @ViewBuilder private func menu(_ paths: Set<String>, shown: [RepoTableRow]) -> some View {
        let picked = RepoTable.targets(of: paths, in: shown)
        if let row = RepoTable.target(of: paths, in: shown) {
            if RepoTable.offersSync(row) {
                Button(SingleSyncCopy.title) { model.syncThisRepo(path: row.path) }.disabled(model.isSyncing || model.isActing)
                Divider()
            }
            OpenMenuItems(path: row.path)
            Divider()
            if RepoTable.offersBackToMain(row) {
                Button(BackToMainLabel.row(defaultBranch: row.defaultBranch)) { model.backToMain(path: row.path, revealingPanel: true) }
                    .disabled(model.isSyncing || model.isActing)
            }
            if row.change?.renamedTo != nil, row.change?.movedTo == nil {
                Button(GitHubChangeCopy.useNewAddress) { model.useNewAddress(path: row.path) }.disabled(model.isSyncing || model.isActing)
            }
            if row.isExcluded {
                Button("Include") { model.unexclude(path: row.path) }
            } else {
                Button("Exclude") { model.exclude(path: row.path) }
            }
        } else if picked.count > 1 {
            Button("Copy paths") { Clipboard.copy(picked.map(\.path).joined(separator: "\n")) }
            Divider()
            let included = picked.filter { !$0.isExcluded }
            let excluded = picked.filter(\.isExcluded)
            if !included.isEmpty { Button("Exclude \(included.count) repos") { included.forEach { model.exclude(path: $0.path) } } }
            if !excluded.isEmpty { Button("Include \(excluded.count) repos") { excluded.forEach { model.unexclude(path: $0.path) } } }
        }
    }
}

private struct OpenActions: View {
    @EnvironmentObject private var model: AppModel
    let path: String

    var body: some View {
        HStack(spacing: 2) {
            GlyphButton(glyph: .terminal, help: "Open in Terminal") { model.openInTerminal(path) }
            if let editor = model.editor {
                GlyphButton(glyph: .editor, help: MenuRowAction.openInEditor(name: editor.name).title) { model.openInEditor(path) }
            }
            GlyphButton(glyph: .open, help: MenuRowAction.openOnGitHub.title) { model.openOnGitHub(path) }
        }
        .padding(.trailing, -4)
    }
}

struct OpenMenuItems: View {
    @EnvironmentObject private var model: AppModel
    let path: String

    var body: some View {
        Button("Open in Terminal") { model.openInTerminal(path) }
        Button("Show in Finder") { model.showInFinder(path) }
        if let editor = model.editor {
            Button(MenuRowAction.openInEditor(name: editor.name).title) { model.openInEditor(path) }
        }
        Button(MenuRowAction.openOnGitHub.title) { model.openOnGitHub(path) }
        Button("Copy path") { Clipboard.copy(path) }
    }
}

@MainActor
enum ReposWindow {
    nonisolated static let title = "Repo Sync"
    nonisolated static let scopeRequested = Notification.Name("ReposWindowScopeRequested")
    private static let frameName = "MainWindow"
    private static var window: NSWindow?

    static func isWindow(_ object: Any?) -> Bool {
        object.map { $0 as AnyObject === window } ?? false
    }

    static func open(_ scope: RepoScope, model: AppModel) {
        PanelControl.close()
        let isNew = window == nil
        if isNew {
            window = makeWindow(model: model, scope: scope)
        } else {
            NotificationCenter.default.post(name: scopeRequested, object: scope)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        // AppKit gives a new window's first field the focus, which would open it with the filter lit.
        if isNew { window?.makeFirstResponder(nil) }
    }

    private static func makeWindow(model: AppModel, scope: RepoScope) -> NSWindow {
        let hosting = NSHostingController(rootView: ReposView(scope: scope).environmentObject(model))
        // Only the minimum size, so the resizable window never chases SwiftUI's preferred size (see OnboardingWindow).
        hosting.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.makeGlassReady()
        window.isReleasedWhenClosed = false
        window.setContentSize(Metric.window)
        window.center()
        window.setFrameAutosaveName(frameName)
        return window
    }
}
