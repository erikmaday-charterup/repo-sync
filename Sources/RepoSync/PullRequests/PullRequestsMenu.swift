import SwiftUI

enum PullMenuTab {
    static let sections: [PullGroup] = [.needsYou, .readyToMerge]

    static func showsTabs(watching: Bool) -> Bool {
        watching
    }

    static func shown(_ tab: MenuTab, watching: Bool) -> MenuTab {
        watching ? tab : .repos
    }

    static let showAllScope = RepoScope.pullRequests

    @MainActor static func showAll(model: AppModel) {
        ReposWindow.open(showAllScope, model: model)
    }
}

// A row's actions, also in its right-click menu and as VoiceOver actions.
enum PullRowAction: Hashable {
    case openOnGitHub, setAside, bringBack

    static func actions(in group: PullGroup) -> [PullRowAction] {
        switch group {
        case .needsYou: return [.openOnGitHub, .setAside]
        case .setAside: return [.openOnGitHub, .bringBack]
        default: return [.openOnGitHub]
        }
    }

    var title: String {
        switch self {
        case .openOnGitHub: return PullRequestsCopy.openOnGitHub
        case .setAside: return PullRequestsCopy.setAsideAction
        case .bringBack: return PullRequestsCopy.bringBack
        }
    }

    @MainActor func perform(on row: PullRow, model: AppModel) {
        switch self {
        case .openOnGitHub: model.openPull(row)
        case .setAside: model.setAside(row)
        case .bringBack: model.bringBack(row.id)
        }
    }
}

struct MenuTabBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let shown = PullMenuTab.shown(model.menuTab, watching: model.watchesPullRequests)
        HStack(spacing: 2) {
            MenuTabButton(title: PullRequestsCopy.reposTab, count: 0, isSelected: shown == .repos, shortcut: PullRequestsCopy.reposShortcut) {
                model.showMenuTab(.repos)
            }
            MenuTabButton(
                title: PullRequestsCopy.tabTitle, count: model.pullBoard.count, isSelected: shown == .pullRequests,
                shortcut: PullRequestsCopy.pullRequestsShortcut
            ) {
                model.showMenuTab(.pullRequests)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metric.rowInset)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
    }
}

private struct MenuTabButton: View {
    let title: String
    let count: Int
    let isSelected: Bool
    let shortcut: MenuShortcut
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).text(.body, isSelected ? .medium : .regular, isSelected ? Palette.ink : Palette.ink2)
                if count > 0 { Text("\(count)").text(.small, .regular, Palette.ink3).monospacedDigit() }
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: Metric.textAction)
            .background(RoundedRectangle(cornerRadius: Radius.m).fill(isSelected ? Palette.selected : hovering ? Palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .keyboardShortcut(shortcut.keyEquivalent, modifiers: .command)
        .help(shortcut.help(title))
        .accessibilityLabel(PullRequestsCopy.tabLabel(count: count))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct PullRequestsHeader: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(alignment: .leading, spacing: 1) {
                Text(PullRequestsCopy.tabTitle).text(.body, .semibold).accessibilityAddTraits(.isHeader)
                Text(PullRequestsCopy.checked(model.pullsChecked, now: context.date)).text(.small, .regular, Palette.ink2).monospacedDigit()
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metric.menuInset)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
    }
}

struct PullRequestsLists: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var highlight: MenuHighlight

    var body: some View {
        let board = model.pullBoard
        VStack(alignment: .leading, spacing: 0) {
            if board.count == 0 {
                VStack(alignment: .leading, spacing: 2) {
                    Text(PullRequestsCopy.menuEmptyTitle).text(.body, .medium)
                    Text(PullRequestsCopy.menuEmptyNote).text(.small, .regular, Palette.ink2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Metric.menuInset)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .menuBlock()
            }
            ForEach(PullMenuTab.sections, id: \.self) { group in
                section(group, rows: board.groups[group] ?? [])
            }
            if board.moreOpen > 0 { MoreOpenRow(count: board.moreOpen) }
        }
    }

    @ViewBuilder private func section(_ group: PullGroup, rows: [PullRow]) -> some View {
        if !rows.isEmpty {
            let isExpanded = highlight.expandedPulls.contains(group)
            MenuList(title: PullRequestsCopy.group(group), count: rows.count) {} rows: {
                ForEach(rows.prefix(SectionCap.shown(count: rows.count, expanded: isExpanded))) { row in
                    PullMenuRow(row: row, group: group).cursorRow(.pull(id: row.id))
                }
                if let title = SectionCap.showAll(count: rows.count, expanded: isExpanded) {
                    SectionShowAll(title: title) { highlight.expand(group) }.cursorRow(.pullGroupShowAll(group))
                }
            }
        }
    }
}

private struct PullMenuRow: View {
    @EnvironmentObject private var model: AppModel
    let row: PullRow
    let group: PullGroup

    private var actions: [PullRowAction] { PullRowAction.actions(in: group) }

    var body: some View {
        LitRow { lit in
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).text(.body, .medium).lineLimit(1).truncationMode(.tail)
                    HStack(spacing: 0) {
                        if let detail = detail(now: Date()) {
                            detail.foregroundColor(Palette.ink2).fixedSize()
                            Text(PullRequestsCopy.detailSeparator)
                        }
                        Text(row.repo).truncationMode(.middle)
                        Text(PullRequestsCopy.number(row)).monospacedDigit().fixedSize()
                    }
                    .text(.small, .regular, Palette.ink3)
                    .lineLimit(1)
                }
                .allowsHitTesting(false)
                Spacer(minLength: 0)
                if lit {
                    HStack(spacing: 6) {
                        GlyphButton(glyph: .open, help: PullRequestsCopy.openOnGitHub) { model.openPull(row) }
                        if actions.contains(.setAside) { TextButton(title: PullRequestsCopy.setAsideAction) { model.setAside(row) } }
                    }
                }
            }
            .padding(.horizontal, Metric.rowInset)
            .padding(.vertical, 4)
            .frame(minHeight: Metric.twoLineRow)
            .rowFill(lit)
            .contentShape(Rectangle())
            .padding(.horizontal, Metric.rowInset)
        }
        .onTapGesture { model.openPull(row) }
        .contextMenu {
            ForEach(actions, id: \.self) { action in
                Button(action.title) { action.perform(on: row, model: model) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            ForEach(actions, id: \.self) { action in
                Button(action.title) { action.perform(on: row, model: model) }
            }
        }
    }

    // Ready to merge says the state in its header.
    private func detail(now: Date) -> Text? {
        let state = group == .needsYou ? PullRequestsCopy.state(row.state) : nil
        let updated = row.updated.map { PullRequestsCopy.updated($0, now: now) }
        switch (state, updated) {
        case let (state?, updated?): return Text(state) + Text(PullRequestsCopy.detailSeparator + updated).foregroundColor(Palette.ink3)
        case let (state?, nil): return Text(state)
        case let (nil, updated?): return Text(updated).foregroundColor(Palette.ink3)
        case (nil, nil): return nil
        }
    }
}

private struct MoreOpenRow: View {
    @EnvironmentObject private var model: AppModel
    let count: Int

    var body: some View {
        LitRow { lit in
            HStack(spacing: 8) {
                Text(PullRequestsCopy.moreOpen(count)).text(.small, .medium, Palette.ink2)
                Spacer(minLength: 8)
                TextButton(title: PullRequestsCopy.showAll) { PullMenuTab.showAll(model: model) }
            }
            .frame(minHeight: Metric.row)
            .padding(.horizontal, Metric.rowInset)
            .rowFill(lit)
            .contentShape(Rectangle())
            .padding(.horizontal, Metric.rowInset)
        }
        .onTapGesture { PullMenuTab.showAll(model: model) }
        .cursorRow(.pullsShowAll)
        .padding(.vertical, 4)
        .menuBlock()
    }
}
