import SwiftUI

private struct WorktreeTableRow: Identifiable {
    let details: WorktreeDetails
    let changes: WorktreeChanges
    let folder: String
    let repoHint: String?

    init(_ details: WorktreeDetails, hints: FolderHints) {
        self.details = details
        changes = WorktreeChanges(details)
        folder = details.worktree.path.abbreviatingHome
        repoHint = hints.hint(for: details.repoPath)
    }

    var id: WorktreeKey { details.key }
    var repo: String { details.repoName }
    var branch: String { details.worktree.branch }
}

private struct RemovalTarget: Identifiable {
    let id: WorktreeKey
}

struct WorktreesPage: View {
    @EnvironmentObject private var model: AppModel
    @Binding var query: String
    @State private var selection = Set<WorktreeKey>()
    @State private var removing: RemovalTarget?
    @State private var sortOrder = [KeyPathComparator(\WorktreeTableRow.repo, comparator: .localizedStandard)]

    var body: some View {
        let all = model.worktreeDetails
        let hints = model.folderHints
        let shown = all.filter { WorktreeListing.matches($0, query: query) }.map { WorktreeTableRow($0, hints: hints) }.sorted(using: sortOrder)
        let missing = WorktreeListing.staleCount(all)
        let empty = RepoTable.emptyMessage(scope: .worktrees, query: query, shown: shown.count, loaded: model.liveLoaded)

        VStack(spacing: 0) {
            PageHeader(title: SidebarCopy.worktrees, note: empty == nil ? WorktreeListing.note : nil) {
                FilterField(query: $query, help: "Filter worktrees, repos or folders")
                if missing > 0 {
                    Button(WorktreeListing.clearTitle(missing)) { model.cleanUpStaleWorktrees() }
                        .buttonStyle(.pill)
                        .disabled(model.isSyncing || model.isActing)
                        .help(WorktreeListing.clearHelp)
                }
            }
            if let empty {
                EmptyPage(title: empty.title, note: empty.note)
            } else {
                ListTable(shown, columns: columns, selection: $selection, sortOrder: $sortOrder) { keys in
                    if let key = WorktreeListing.singlePath(keys, among: shown.map(\.id)) {
                        OpenMenuItems(path: key.path)
                        Divider()
                        Button("Remove worktree…") { removing = RemovalTarget(id: key) }
                    }
                } open: { keys in
                    if let key = WorktreeListing.singlePath(keys, among: shown.map(\.id)) { model.openInTerminal(key.path) }
                }
            }
        }
        .onChange(of: query) { _ in selection = selection.intersection(shown.map(\.id)) }
        .sheet(item: $removing) { RemoveWorktreeSheet(key: $0.id) }
    }

    private var columns: [ListColumn<WorktreeTableRow>] {
        [
            ListColumn("Repo", share: 120, sort: KeyPathComparator(\.repo, comparator: .localizedStandard)) { row, _ in
                RepoLabel.text(row.repo, hint: row.repoHint).text(.body, .medium).truncationMode(.middle)
            },
            ListColumn("Branch", share: 165, sort: KeyPathComparator(\.branch, comparator: .localizedStandard)) { row, _ in
                HStack(spacing: 6) {
                    BranchLabel(name: row.branch, isDefault: row.branch == WorktreeActions.detached)
                    if let lock = row.details.worktree.locked {
                        Text("Locked").text(.tiny, .regular, Palette.ink3).fixedSize().help(lock.isEmpty ? "Locked" : "Locked: \(lock)")
                    }
                }
            },
            ListColumn("Folder", share: 185, sort: KeyPathComparator(\.folder, comparator: .localizedStandard)) { row, _ in
                Text(row.folder).font(.uiMono).foregroundStyle(Palette.ink3).truncationMode(.middle).help(row.folder)
            },
            ListColumn("Changes", share: 124, isTrailing: true, sort: KeyPathComparator(\.changes.sortRank, order: .reverse)) { row, _ in
                changes(row)
            }
        ]
    }

    @ViewBuilder private func changes(_ row: WorktreeTableRow) -> some View {
        let text = row.changes.text
        switch row.changes {
        case .folderGone: MarkedText(text: text, mark: .attention)
        case .files: Text(text).text(.small).monospacedDigit().help(lastCommit(row))
        case .unreadable(let error): quiet(text, help: error)
        case .notChecked: quiet(text, help: WorktreeListing.notCheckedHelp(folderCount: model.sources.distinctFolderCount))
        case .cantTell: quiet(text, help: WorktreeListing.cantTellHelp)
        case .driveNotConnected: quiet(text, help: text)
        case .clean: quiet(text, help: lastCommit(row))
        }
    }

    private func quiet(_ text: String, help: String) -> some View {
        Text(text).text(.small, .regular, Palette.ink3).help(help)
    }

    private func lastCommit(_ row: WorktreeTableRow) -> String {
        row.details.lastCommit.map { "Last commit: \(RelativeTime.ago($0, now: Date()))" } ?? ""
    }
}
