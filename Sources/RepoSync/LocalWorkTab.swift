import AppKit
import SwiftUI

struct LocalWorkTab: View {
    @EnvironmentObject private var model: AppModel
    let query: String
    @State private var selection = Set<String>()

    var body: some View {
        let work = model.localWork
        let rows = LocalWorkRules.rows(work, query: query)
        let shownItems = rows.filter { !$0.isFailure }.count

        VStack(spacing: 0) {
            Table(rows, selection: $selection) {
                TableColumn("Repo") { row in
                    Text(row.repo).font(.rs(.callout))
                }
                .width(min: 100, ideal: 140)

                TableColumn("Where") { row in
                    Text(row.place).font(.rsMono(.body)).foregroundStyle(.secondary)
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
        let counts = LocalWorkRules.counts(work)
        return HStack(spacing: 12) {
            Text(LocalWorkCopy.footer(shown: shownItems, items: work.items.count, repos: counts.repos)).monospacedDigit()
            Spacer()
            if let failures = LocalWorkCopy.failureFooter(repos: counts.failedRepos, folders: counts.failedFolders) { Text(failures) }
        }
        .font(.rs(.caption))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    @ViewBuilder private func emptyState(work: LocalWork, shownItems: Int, shownRows: Int) -> some View {
        if model.liveLoaded && work.isAllClear {
            VStack(spacing: 4) {
                Text(LocalWorkCopy.emptyTitle)
                Text(LocalWorkCopy.emptyNote).font(.rs(.body)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
        } else if !work.isAllClear, let message = RepoTable.emptyMessage(scope: .localWork, query: query, shown: shownRows, loaded: model.liveLoaded) {
            Text(message).foregroundStyle(.secondary)
        }
    }
}
