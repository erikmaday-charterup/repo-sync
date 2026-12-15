import SwiftUI

private extension LocalWorkRow {
    var isOnBranch: Bool { ![LocalWorkCopy.stashesPlace, BackToMainItem.detachedLabel, ""].contains(place) }
}

struct LocalWorkPage: View {
    @EnvironmentObject private var model: AppModel
    @Binding var query: String
    @State private var selection = Set<String>()

    var body: some View {
        let rows = LocalWorkRules.rows(model.localWork, query: query)
        let empty = RepoTable.emptyMessage(scope: .localWork, query: query, shown: rows.count, loaded: model.liveLoaded)

        VStack(spacing: 0) {
            PageHeader(title: LocalWorkCopy.scopeTitle) { FilterField(query: $query, help: "Filter work, repos or branches") }
            if let empty {
                EmptyPage(title: empty.title, note: empty.note)
            } else {
                ListTable(rows, columns: columns, selection: $selection) { ids in
                    if let row = rows.first(where: { ids.count == 1 && ids.contains($0.id) }) { menu(for: row) }
                } open: { ids in
                    if let row = rows.first(where: { ids.count == 1 && ids.contains($0.id) }), !row.isFailure { model.openInTerminal(row.folder) }
                }
            }
        }
        .onChange(of: rows.map(\.id)) { ids in selection = selection.intersection(ids) }
    }

    private var columns: [ListColumn<LocalWorkRow>] {
        [
            ListColumn("Repo", share: 130) { row, _ in Text(row.repo).text(.body, .medium).truncationMode(.middle).help(row.folder.abbreviatingHome) },
            ListColumn("Where", share: 178) { row, _ in BranchLabel(name: row.place, isDefault: !row.isOnBranch) },
            ListColumn("What's only on this Mac", share: 220) { row, _ in MarkedText(text: row.what, mark: row.isFailure ? .attention : nil, isQuiet: false) },
            ListColumn("Age", share: 68, isTrailing: true) { row, _ in
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(LocalWorkCopy.age(row.lastTouched, now: context.date)).text(.small, .regular, Palette.ink3).monospacedDigit()
                }
            }
        ]
    }

    @ViewBuilder private func menu(for row: LocalWorkRow) -> some View {
        if row.isFailure {
            Button("Show in Finder") { model.showInFinder(row.folder) }
            Button("Copy path") { Clipboard.copy(row.folder) }
        } else {
            OpenMenuItems(path: row.folder)
        }
    }
}
