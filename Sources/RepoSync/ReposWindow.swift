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
    let lastPulled: Date?
    let worktrees: String
    let isOffDefault: Bool
    let isExcluded: Bool

    var id: String { path }
    var lastPulledSort: Date { lastPulled ?? .distantPast }
}

// Rows, selection and exclusion go by path, since two folders can hold repos with one name.
enum RepoTable {
    static func rows(live: [RepoLive], statuses: [RepoStatus], exclusions: Set<String>) -> [RepoTableRow] {
        let byPath = RepoStatuses.byPath(statuses)
        let excludedKeys = Set(exclusions.map(RepoPaths.key))
        var seen = Set<String>()
        let folders = live.map { RepoPaths.folder(of: $0.path) }.filter { seen.insert(RepoPaths.key($0)).inserted }
        let labels = folders.count > 1 ? FolderHints.shortestDistinctHints(folders) : [:]
        return live.map { repo in
            let status = byPath[RepoPaths.key(repo.path)]
            let excluded = excludedKeys.contains(RepoPaths.key(repo.path))
            let (text, rank, mark) = excluded ? ("Excluded", 0, nil) : describe(status?.outcome)
            return RepoTableRow(
                name: repo.name,
                path: repo.path,
                folder: RepoPaths.folder(of: repo.path).abbreviatingHome,
                folderLabel: labels[RepoPaths.key(RepoPaths.folder(of: repo.path))],
                branch: repo.branch,
                status: text,
                statusRank: rank,
                mark: mark,
                lastPulled: status?.lastPulled,
                worktrees: repo.worktrees.map(\.branch).joined(separator: ", "),
                isOffDefault: repo.isOffDefault,
                isExcluded: excluded
            )
        }
    }

    // Repeated names always span folders, so the Folder column tells them apart and the repo column needs no hint.
    static func showsFolderColumn(_ rows: [RepoTableRow]) -> Bool {
        Set(rows.map { RepoPaths.key(RepoPaths.folder(of: $0.path)) }).count > 1
    }

    static func filterPrompt(showsFolders: Bool) -> String {
        showsFolders ? "Filter repos, branches or folders" : "Filter repos or branches"
    }

    static func footer(shown: Int, total: Int) -> String {
        shown == total ? RepoCount.text(total) : "Showing \(shown) of \(RepoCount.text(total))"
    }

    static func matches(_ row: RepoTableRow, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return [row.name, row.branch, row.worktrees, row.folderLabel ?? ""].contains { $0.localizedCaseInsensitiveContains(needle) }
    }

    static func target(of selection: Set<String>, in rows: [RepoTableRow]) -> RepoTableRow? {
        guard selection.count == 1, let path = selection.first else { return nil }
        let key = RepoPaths.key(path)
        return rows.first { RepoPaths.key($0.path) == key }
    }

    private static func describe(_ outcome: RepoOutcome?) -> (String, Int, Color?) {
        switch outcome {
        case nil: return ("Not synced yet", 0, nil)
        case .current: return ("Current", 0, nil)
        case .pulled(let commits): return ("Pulled \(commits) \(commits == 1 ? "commit" : "commits")", 0, nil)
        case .skipped(let reason, let behind):
            return (behind > 0 ? "\(reason), \(behind) behind" : reason, 1, .orange)
        case .failed(let reason): return (reason, 2, .red)
        }
    }
}

// Ideal widths fit the window's default 820 pt, so the Folder column takes its room from the others.
private struct ColumnWidths {
    static let folder: CGFloat = 100
    static let usual = ColumnWidths(repo: 190, branch: 120, status: 200, lastPulled: 95, worktrees: 130)
    static let withFolder = ColumnWidths(repo: 160, branch: 110, status: 140, lastPulled: 90, worktrees: 100)

    let repo: CGFloat
    let branch: CGFloat
    let status: CGFloat
    let lastPulled: CGFloat
    let worktrees: CGFloat
}

enum RepoScope: String, CaseIterable, Identifiable {
    case all, notPulled, offMain, worktrees
    var id: String { rawValue }
}

struct ReposView: View {
    @EnvironmentObject private var model: AppModel
    @State private var scope: RepoScope
    @State private var query = ""
    @State private var selection = Set<String>()
    @State private var sortOrder = [KeyPathComparator(\RepoTableRow.name, comparator: .localizedStandard)]

    init(scope: RepoScope = .all) {
        _scope = State(initialValue: scope)
    }

    var body: some View {
        let all = rows
        let shown = filtered(all).sorted(using: sortOrder)

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Show", selection: $scope) {
                    Text("All \(all.count)").tag(RepoScope.all)
                    Text("Not pulled \(all.filter { $0.statusRank > 0 }.count)").tag(RepoScope.notPulled)
                    Text("\(offTitle) \(all.filter(\.isOffDefault).count)").tag(RepoScope.offMain)
                    Text("Worktrees \(model.worktreeDetails.count)").tag(RepoScope.worktrees)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Spacer()

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField(RepoTable.filterPrompt(showsFolders: scope == .worktrees || RepoTable.showsFolderColumn(all)), text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                            .buttonStyle(.plain)
                            .help("Clear filter")
                            .accessibilityLabel("Clear filter")
                    }
                }
                .font(.system(size: 12))
                .padding(.horizontal, 7)
                .frame(width: 220, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            if scope == .worktrees {
                WorktreesTab(query: query)
            } else {
                reposTable(all: all, shown: shown)
            }
        }
        .frame(minWidth: 620, minHeight: 320)
        .onAppear { model.refreshLive() }
    }

    @ViewBuilder private func reposTable(all: [RepoTableRow], shown: [RepoTableRow]) -> some View {
        VStack(spacing: 0) {
            Group {
                if RepoTable.showsFolderColumn(all) {
                    Table(shown, selection: $selection, sortOrder: $sortOrder) {
                        repoColumn(.withFolder)
                        folderColumn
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
            .contextMenu(forSelectionType: String.self) { paths in
                if let row = RepoTable.target(of: paths, in: all) {
                    Button("Open in Terminal") { model.openInTerminal(row.path) }
                    Button("Show in Finder") { model.showInFinder(row.path) }
                    Button("Copy path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(row.path, forType: .string)
                    }
                    Divider()
                    if row.isExcluded {
                        Button("Include") { model.unexclude(path: row.path) }
                    } else {
                        Button("Exclude") { model.exclude(path: row.path) }
                    }
                }
            } primaryAction: { paths in
                if let row = RepoTable.target(of: paths, in: all) {
                    model.openInTerminal(row.path)
                }
            }

            HStack {
                Text(RepoTable.footer(shown: shown.count, total: all.count))
                Spacer()
                Text("Double-click a repo to open it in Terminal")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
    }

    private func repoColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Repo", value: \.name, comparator: .localizedStandard) { row in
            HStack(spacing: 7) {
                Circle().fill(row.mark ?? .clear).frame(width: 6, height: 6)
                Text(row.name)
            }
        }
        .width(min: 160, ideal: widths.repo)
    }

    private var folderColumn: some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Folder", value: \.folder, comparator: .localizedStandard) { row in
            Text(row.folder).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(row.folder)
        }
        .width(min: 80, ideal: ColumnWidths.folder)
    }

    private func branchColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Branch", value: \.branch, comparator: .localizedStandard) { row in
            Text(row.branch).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
        }
        .width(min: 90, ideal: widths.branch)
    }

    private func statusColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Status", value: \.statusRank) { row in
            Text(row.status).foregroundStyle(row.statusRank > 0 ? .primary : .secondary).help(row.status)
        }
        .width(min: 120, ideal: widths.status)
    }

    private func lastPulledColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Last pulled", value: \.lastPulledSort) { row in
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(RelativeTime.ago(row.lastPulled, now: context.date)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .width(min: 80, ideal: widths.lastPulled)
    }

    private func worktreesColumn(_ widths: ColumnWidths) -> some TableColumnContent<RepoTableRow, KeyPathComparator<RepoTableRow>> {
        TableColumn("Worktrees", value: \.worktrees, comparator: .localizedStandard) { row in
            Text(row.worktrees).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).help(row.worktrees)
        }
        .width(min: 80, ideal: widths.worktrees)
    }

    private var offTitle: String {
        let off = model.live.filter(\.isOffDefault)
        return BackToMainLabel.offTitle(defaultBranches: (off.isEmpty ? model.live : off).map(\.defaultBranch))
    }

    private var rows: [RepoTableRow] {
        RepoTable.rows(live: model.live, statuses: model.statuses, exclusions: model.exclusions)
    }

    private func filtered(_ rows: [RepoTableRow]) -> [RepoTableRow] {
        let scoped: [RepoTableRow]
        switch scope {
        case .all, .worktrees: scoped = rows
        case .notPulled: scoped = rows.filter { $0.statusRank > 0 }
        case .offMain: scoped = rows.filter(\.isOffDefault)
        }
        return scoped.filter { RepoTable.matches($0, query: query) }
    }
}

@MainActor
enum ReposWindow {
    private static var window: NSWindow?

    static func show(model: AppModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: ReposView().environmentObject(model))
            // Only the minimum size, so the resizable window never chases SwiftUI's preferred size (see OnboardingWindow).
            hosting.sizingOptions = [.minSize]
            let newWindow = NSWindow(contentViewController: hosting)
            newWindow.title = "Repos"
            newWindow.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            newWindow.isReleasedWhenClosed = false
            newWindow.setContentSize(NSSize(width: 820, height: 560))
            newWindow.center()
            newWindow.setFrameAutosaveName("ReposWindow")
            window = newWindow
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
