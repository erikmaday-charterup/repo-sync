import AppKit
import SwiftUI

private struct LocalWorkRow: Identifiable {
    let id: String
    let repo: String
    let place: String
    let what: String
    let lastTouched: Date?
    let folder: String
    let repoPath: String
    let isFailure: Bool
}

struct LocalWorkTab: View {
    @EnvironmentObject private var model: AppModel
    let query: String
    @State private var selection = Set<String>()

    var body: some View {
        let work = model.localWork
        let rows = Self.rows(work, query: query)
        let shownItems = rows.filter { !$0.isFailure }.count

        VStack(spacing: 0) {
            Table(rows, selection: $selection) {
                TableColumn("Repo") { row in
                    Text(row.repo)
                }
                .width(min: 100, ideal: 140)

                TableColumn("Where") { row in
                    Text(row.place).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(row.place)
                }
                .width(min: 130, ideal: 190)

                TableColumn("What") { row in
                    Text(row.what).foregroundStyle(row.isFailure ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.middle).help(row.what)
                }
                .width(min: 150, ideal: 280)

                TableColumn("Age") { row in
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(LocalWorkCopy.age(row.lastTouched, now: context.date)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .width(min: 60, ideal: 70)
            }
            .withoutStripedRows()
            .overlay { emptyState(work: work, shownItems: shownItems, shownRows: rows.count) }
            .contextMenu(forSelectionType: String.self) { ids in
                if let row = rows.first(where: { ids.count == 1 && ids.contains($0.id) }) { menu(for: row) }
            }

            footer(work: work, shownItems: shownItems)
        }
    }

    @ViewBuilder private func menu(for row: LocalWorkRow) -> some View {
        if !row.isFailure {
            Button("Open in Terminal") { model.openInTerminal(row.folder) }
        }
        Button("Show in Finder") { model.showInFinder(row.folder) }
        if !row.isFailure, let editor = model.editor {
            Button(MenuRowAction.openInEditor(name: editor.name).title) { model.openInEditor(row.folder) }
        }
        if !row.isFailure {
            Button(MenuRowAction.openOnGitHub.title) { model.openOnGitHub(row.repoPath) }
        }
        Button("Copy path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.folder, forType: .string)
        }
    }

    private func footer(work: LocalWork, shownItems: Int) -> some View {
        let repos = Set(work.items.map { RepoPaths.key($0.repoPath) }).count
        let unreadable = work.failures.filter { $0.part != .folder }
        let failedRepos = Set(unreadable.map { RepoPaths.key($0.path) }).count
        let failedFolders = work.failures.count - unreadable.count
        return HStack(spacing: 12) {
            Text(LocalWorkCopy.footer(shown: shownItems, items: work.items.count, repos: repos))
            Spacer()
            if let failures = LocalWorkCopy.failureFooter(repos: failedRepos, folders: failedFolders) { Text(failures) }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    @ViewBuilder private func emptyState(work: LocalWork, shownItems: Int, shownRows: Int) -> some View {
        if model.liveLoaded && work.isAllClear {
            VStack(spacing: 4) {
                Text(LocalWorkCopy.emptyTitle)
                Text(LocalWorkCopy.emptyNote).font(.system(size: 12)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
        } else if !work.isAllClear, let message = RepoTable.emptyMessage(scope: .localWork, query: query, shown: shownRows, loaded: model.liveLoaded) {
            Text(message).foregroundStyle(.secondary)
        }
    }

    // Failures come first so a repo that couldn't be checked is never missed behind a long list.
    private static func rows(_ work: LocalWork, query: String) -> [LocalWorkRow] {
        let failures = work.failures
            .filter { LocalWorkRules.matches($0, query: query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { LocalWorkRow(id: $0.id, repo: $0.name, place: "", what: LocalWorkCopy.couldNotCheck($0), lastTouched: nil, folder: $0.path, repoPath: $0.path, isFailure: true) }
        let items = LocalWorkRules.ordered(work.items)
            .filter { LocalWorkRules.matches($0, query: query) }
            .map { LocalWorkRow(id: $0.id, repo: $0.repoName, place: LocalWorkCopy.place($0), what: LocalWorkCopy.what($0.kind), lastTouched: $0.lastTouched, folder: $0.folder, repoPath: $0.repoPath, isFailure: false) }
        return failures + items
    }
}
