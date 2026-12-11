import AppKit
import SwiftUI

private struct WorktreeRow: Identifiable {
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
    var path: String { details.worktree.path }
    var repo: String { details.repoName }
    var branch: String { details.worktree.branch }
    var lastCommit: Date { details.lastCommit ?? .distantPast }
}

private struct RemovalTarget: Identifiable {
    let id: WorktreeKey
}

struct WorktreesTab: View {
    @EnvironmentObject private var model: AppModel
    let query: String
    @State private var selection = Set<WorktreeKey>()
    @State private var removing: RemovalTarget?
    @State private var sortOrder = [KeyPathComparator(\WorktreeRow.repo, comparator: .localizedStandard)]

    var body: some View {
        let all = model.worktreeDetails
        let hints = model.folderHints
        let shown = all.filter { WorktreeListing.matches($0, query: query) }.map { WorktreeRow($0, hints: hints) }.sorted(using: sortOrder)
        let stale = WorktreeListing.staleCount(all)

        VStack(spacing: 0) {
            Text("A worktree is a second folder for the same repo, checked out on its own branch. You don't switch to it: open its folder to work on that branch.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)

            Table(shown, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Repo", value: \.repo, comparator: .localizedStandard) { row in
                    HStack(spacing: 7) {
                        Circle().fill(row.changes == .folderGone ? Color.orange : .clear).frame(width: 6, height: 6)
                        RepoLabel.text(row.repo, hint: row.repoHint)
                    }
                }
                .width(min: 100, ideal: 120)

                TableColumn("Branch", value: \.branch, comparator: .localizedStandard) { row in
                    HStack(spacing: 4) {
                        Text(row.branch).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        if let lock = row.details.worktree.locked {
                            Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.tertiary)
                                .help(lock.isEmpty ? "Locked" : "Locked: \(lock)")
                                .accessibilityLabel(lock.isEmpty ? "Locked" : "Locked: \(lock)")
                        }
                    }
                }
                .width(min: 110, ideal: 150)

                TableColumn("Folder", value: \.folder, comparator: .localizedStandard) { row in
                    Text(row.folder).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(row.folder)
                }
                .width(min: 140, ideal: 190)

                TableColumn("Changes", value: \.changes.sortRank) { row in
                    changesCell(row.changes)
                }
                .width(min: 130, ideal: 130)

                TableColumn("Last commit", value: \.lastCommit) { row in
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(row.details.lastCommit == nil ? "–" : RelativeTime.ago(row.details.lastCommit, now: context.date))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .width(min: 80, ideal: 85)
            }
            .withoutStripedRows()
            .overlay {
                if let message = RepoTable.emptyMessage(scope: .worktrees, query: query, shown: shown.count, loaded: model.liveLoaded) {
                    Text(message).foregroundStyle(.secondary)
                }
            }
            .contextMenu(forSelectionType: WorktreeKey.self) { keys in
                if let key = WorktreeListing.singlePath(keys, among: shown.map(\.id)) {
                    let path = key.path
                    Button("Open in Terminal") { model.openInTerminal(path) }
                    Button("Show in Finder") { model.showInFinder(path) }
                    if let editor = model.editor {
                        Button(MenuRowAction.openInEditor(name: editor.name).title) { model.openInEditor(path) }
                    }
                    Button(MenuRowAction.openOnGitHub.title) { model.openOnGitHub(path) }
                    Button("Copy path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(path, forType: .string)
                    }
                    Divider()
                    Button("Remove worktree…") { removing = RemovalTarget(id: key) }
                }
            } primaryAction: { keys in
                if let key = WorktreeListing.singlePath(keys, among: shown.map(\.id)) { model.openInTerminal(key.path) }
            }

            HStack(spacing: 12) {
                Text(WorktreeListing.footer(shown: shown.count, all: all))
                Spacer()
                if stale > 0 {
                    CleanUpButton(title: WorktreeListing.cleanUpTitle(stale: stale)) { model.cleanUpStaleWorktrees() }
                        .disabled(model.isSyncing || model.isActing)
                }
                Text(stale > 0 ? RepoTable.shortHint : RepoTable.hint)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .onChange(of: query) { _ in selection = selection.intersection(shown.map(\.id)) }
        .sheet(item: $removing) { target in
            RemoveWorktreeSheet(key: target.id)
        }
    }

    @ViewBuilder private func changesCell(_ changes: WorktreeChanges) -> some View {
        switch changes {
        case .folderGone:
            Text(changes.text).foregroundStyle(Color.orange)
        case .unreadable(let error):
            Text(changes.text).foregroundStyle(.secondary).help(error)
        case .notChecked:
            Text(changes.text).foregroundStyle(.tertiary).help(WorktreeListing.notCheckedHelp(folderCount: model.sources.distinctFolderCount))
        case .cantTell:
            Text(changes.text).foregroundStyle(.secondary).help(WorktreeListing.cantTellHelp)
        case .driveNotConnected, .clean:
            Text(changes.text).foregroundStyle(.secondary)
        case .files:
            Text(changes.text)
        }
    }
}

private struct CleanUpButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Color.accentColor.opacity(enabled ? 1 : 0.4))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(hovering && enabled ? 0.1 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
