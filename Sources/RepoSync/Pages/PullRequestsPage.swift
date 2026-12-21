import SwiftUI

enum PullRequestsPageRules {
    static let groupOrder: [PullGroup] = [.needsYou, .readyToMerge, .waiting, .teamReview, .drafts, .setAside]
    static let openAtFirst: Set<PullGroup> = [.needsYou, .readyToMerge]

    // Every group has a key, empty or not.
    static func rows(_ board: PullBoard, query: String) -> [PullGroup: [PullRow]] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return Dictionary(uniqueKeysWithValues: PullGroup.allCases.map { group in
            let rows = board.groups[group] ?? []
            return (group, needle.isEmpty ? rows : rows.filter { Self.matches($0, needle: needle) })
        })
    }

    static func total(_ rows: [PullGroup: [PullRow]]) -> Int {
        rows.values.reduce(0) { $0 + $1.count }
    }

    // Closed by default, so only the opened ones are saved.
    static func names(of open: Set<PullGroup>) -> [String] {
        groupOrder.filter { open.contains($0) && !Self.openAtFirst.contains($0) }.map(Self.name)
    }

    static func opened(from names: [String]) -> Set<PullGroup> {
        Set(groupOrder.filter { names.contains(Self.name($0)) })
    }

    static func scope(_ scope: RepoScope, watching: Bool) -> RepoScope {
        scope == .pullRequests && !watching ? .all : scope
    }

    private static func matches(_ row: PullRow, needle: String) -> Bool {
        [row.repo, "#\(row.number)", row.title, row.author].contains { $0.localizedCaseInsensitiveContains(needle) }
    }

    private static func name(_ group: PullGroup) -> String {
        switch group {
        case .needsYou: return "needsYou"
        case .readyToMerge: return "readyToMerge"
        case .waiting: return "waiting"
        case .teamReview: return "teamReview"
        case .drafts: return "drafts"
        case .setAside: return "setAside"
        }
    }
}

enum PullSettingsCopy {
    static let title = "Pull requests"
    static let watch = "Watch my pull requests"
    static let watchNote = "Shows pull requests that need you in the menu and here, from the organizations Repo Sync syncs."
    static let notify = "Notify me when they change"
    static let notifyNote = "Once when a pull request needs you or is ready to merge. Never reminders."
}

struct PullRequestsPage: View {
    @EnvironmentObject private var model: AppModel
    @Binding var query: String
    @State private var selection = Set<String>()
    @State private var open: Set<PullGroup>
    @State private var pointed = PointedRow()
    @FocusState private var isListFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(query: Binding<String>) {
        _query = query
        _open = State(initialValue: PullRequestsPageRules.openAtFirst)
    }

    var body: some View {
        let rows = PullRequestsPageRules.rows(model.pullBoard, query: query)
        let total = PullRequestsPageRules.total(rows)
        let empty = RepoTable.emptyMessage(scope: .pullRequests, query: query, shown: total)

        VStack(spacing: 0) {
            PageHeader(title: PullRequestsCopy.tabTitle) { FilterField(query: $query, help: PullRequestsCopy.filterHelp) }
            if let empty {
                EmptyPage(title: empty.title, note: empty.note)
            } else {
                table(rows)
            }
        }
        .onAppear { open = PullRequestsPageRules.openAtFirst.union(PullRequestsPageRules.opened(from: model.defaults.stringArray(forKey: AppModel.Key.pullGroupsOpened) ?? [])) }
        .onChange(of: shownIDs(rows)) { ids in selection = selection.intersection(ids) }
    }

    private func shownIDs(_ rows: [PullGroup: [PullRow]]) -> [String] {
        PullRequestsPageRules.groupOrder.flatMap { group in open.contains(group) ? (rows[group] ?? []).map(\.id) : [] }
    }

    private func table(_ rows: [PullGroup: [PullRow]]) -> some View {
        GeometryReader { geometry in
            let widths = Self.widths(in: geometry.size.width - Metric.menuInset * 2)
            VStack(spacing: 0) {
                heads(widths)
                List(selection: $selection) {
                    ForEach(PullRequestsPageRules.groupOrder.filter { !(rows[$0] ?? []).isEmpty }, id: \.self) { group in
                        let groupRows = rows[group] ?? []
                        Section {
                            if open.contains(group) {
                                ForEach(groupRows) { row in
                                    PullPageRow(row: row, group: group, widths: widths, isSelected: selection.contains(row.id), isFocused: isListFocused, pointed: pointed)
                                        .plainListRow()
                                }
                            }
                        } header: {
                            PullGroupHeading(group: group, count: groupRows.count, isOpen: open.contains(group)) { toggle(group) }
                                .padding(.top, group == firstGroup(rows) ? 0 : Self.groupGap)
                                .plainListRow()
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, Metric.row)
                .environment(\.defaultMinListHeaderHeight, Metric.row)
                .focused($isListFocused)
                .contextMenu(forSelectionType: String.self) { ids in
                    menu(ids)
                } primaryAction: { ids in
                    if let found = find(ids) { model.openPull(found.row) }
                }
                .padding(.top, 3)
            }
        }
    }

    private static let groupGap: CGFloat = 8
    static let updatedRefresh: TimeInterval = 30

    private func firstGroup(_ rows: [PullGroup: [PullRow]]) -> PullGroup? {
        PullRequestsPageRules.groupOrder.first { !(rows[$0] ?? []).isEmpty }
    }

    private func toggle(_ group: PullGroup) {
        Motion.ease(reduceMotion: reduceMotion) {
            if open.contains(group) { open.remove(group) } else { open.insert(group) }
        }
        model.defaults.set(PullRequestsPageRules.names(of: open), forKey: AppModel.Key.pullGroupsOpened)
    }

    private func find(_ ids: Set<String>) -> (row: PullRow, group: PullGroup)? {
        guard ids.count == 1, let id = ids.first else { return nil }
        for group in PullRequestsPageRules.groupOrder {
            if let row = model.pullBoard.groups[group]?.first(where: { $0.id == id }) { return (row, group) }
        }
        return nil
    }

    @ViewBuilder private func menu(_ ids: Set<String>) -> some View {
        if let found = find(ids) {
            ForEach(PullRowAction.actions(in: found.group), id: \.self) { action in
                Button(action.title) { action.perform(on: found.row, model: model) }
            }
        }
    }

    // MARK: Columns

    // Title has no width of its own and takes what the others leave.
    // State fits "Changes requested"; activity fits "Updated 12 min" with its mark.
    static let columns: [PullColumn] = [
        PullColumn(title: PullRequestsCopy.titleColumn, width: nil),
        PullColumn(title: PullRequestsCopy.stateColumn, width: 132),
        PullColumn(title: PullRequestsCopy.activityColumn, width: 116, isTrailing: true)
    ]

    static let rowHeight: CGFloat = 44

    static func widths(in available: CGFloat) -> [CGFloat] {
        let fixed = columns.compactMap(\.width).reduce(0, +)
        let rest = max(available - fixed, 0).rounded(.down)
        return columns.map { $0.width ?? rest }
    }

    // The last column has nothing after it to keep apart from.
    static func gutter(_ index: Int) -> CGFloat {
        index == columns.count - 1 ? 0 : ColumnFrame.gutter
    }

    private func heads(_ widths: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            ForEach(Self.columns.indices, id: \.self) { index in
                Text(Self.columns[index].title).text(.tiny, .medium, Palette.ink3)
                    .modifier(ColumnFrame(width: widths[index], isTrailing: Self.columns[index].isTrailing, gutter: Self.gutter(index)))
            }
        }
        .frame(height: 24)
        .overlay(alignment: .bottom) { LineRule() }
        .padding(.horizontal, Metric.menuInset)
    }
}

struct PullColumn {
    let title: String
    // nil for the one column that takes the rest.
    let width: CGFloat?
    var isTrailing = false
}

private extension View {
    func plainListRow() -> some View {
        listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

private struct PullGroupHeading: View {
    let group: PullGroup
    let count: Int
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 0) {
                GlyphIcon(isOpen ? .down : .right).foregroundStyle(Palette.ink3).frame(width: 18, alignment: .leading)
                Text(PullRequestsCopy.group(group)).text(.small, .medium, Palette.ink2)
                Text("\(count)").text(.small, .regular, Palette.ink3).monospacedDigit().padding(.leading, 6)
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .padding(.horizontal, Metric.menuInset)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(height: Metric.row)
        .background(FlatSelection())
        .accessibilityLabel("\(PullRequestsCopy.group(group)), \(count)")
        .accessibilityValue(isOpen ? CleanUpCopy.expanded : CleanUpCopy.collapsed)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct PullPageRow: View {
    @EnvironmentObject private var model: AppModel
    let row: PullRow
    let group: PullGroup
    let widths: [CGFloat]
    let isSelected: Bool
    let isFocused: Bool
    @ObservedObject var pointed: PointedRow

    private var hovering: Bool { pointed.id == AnyHashable(row.id) }

    var body: some View {
        HStack(spacing: 0) {
            cell(0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).text(.body, .medium).truncationMode(.tail).help(row.title)
                    HStack(spacing: 0) {
                        Text(row.repo).truncationMode(.middle)
                        Text(PullRequestsCopy.number(row)).monospacedDigit().fixedSize()
                        Text(PullRequestsCopy.detailSeparator + PullRequestsCopy.byAuthor(row.author)).fixedSize()
                    }
                    .text(.small, .regular, Palette.ink3)
                }
            }
            cell(1) { Text(PullRequestsCopy.state(row.state)).text(.small, .regular, Palette.ink2) }
            cell(2) { trailing }
        }
        .padding(.horizontal, Metric.rowInset)
        .frame(height: PullRequestsPage.rowHeight)
        .background(RoundedRectangle(cornerRadius: Metric.rowRadius).fill(fill))
        .padding(.horizontal, Metric.rowInset)
        .contentShape(Rectangle())
        .background(FlatSelection())
        .onContinuousHover { pointed.hover(row.id, $0) }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            ForEach(PullRowAction.actions(in: group), id: \.self) { action in
                Button(action.title) { action.perform(on: row, model: model) }
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        if hovering, group == .needsYou || group == .setAside {
            TextButton(title: group == .needsYou ? PullRequestsCopy.setAsideAction : PullRequestsCopy.bringBack) {
                (group == .needsYou ? PullRowAction.setAside : PullRowAction.bringBack).perform(on: row, model: model)
            }
        } else if let updated = row.updated {
            TimelineView(.periodic(from: .now, by: PullRequestsPage.updatedRefresh)) { context in
                MarkedText(text: PullRequestsCopy.updated(updated, now: context.date), mark: .attention, isQuiet: false)
            }
        } else {
            AgoText(date: row.lastActivity)
        }
    }

    private func cell<Content: View>(_ index: Int, @ViewBuilder _ content: () -> Content) -> some View {
        content().modifier(ColumnFrame(width: widths[index], isTrailing: PullRequestsPage.columns[index].isTrailing, gutter: PullRequestsPage.gutter(index)))
    }

    private var fill: Color {
        if isSelected { return isFocused ? Palette.selectedRow : Palette.selected }
        return hovering ? Palette.hover : .clear
    }
}
