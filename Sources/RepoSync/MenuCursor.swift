import AppKit
import Carbon.HIToolbox
import SwiftUI

// The keys that work the menu's lists.
enum MenuKey: Equatable {
    case up, down, open

    private static let otherUses: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard modifiers.isDisjoint(with: Self.otherUses) else { return nil }
        switch Int(keyCode) {
        case kVK_UpArrow: self = .up
        case kVK_DownArrow: self = .down
        case kVK_Return, kVK_ANSI_KeypadEnter: self = .open
        default: return nil
        }
    }
}

enum MenuRowID: Hashable {
    case repo(MenuSection, path: String)
    case worktree(path: String)
    case stash(hash: String)
    case showAll(MenuSection)
    case pull(id: String)
    case pullGroupShowAll(PullGroup)
    case pullsShowAll
}

// Which rows the arrow keys reach, and in what order.
enum MenuCursor {
    struct Lists {
        var failed: [String]
        var notPulled: [String]
        var offMain: [(path: String, worktrees: [String])]
        var stashes: [String]
    }

    static func rows(_ lists: Lists, expanded: Set<MenuSection>) -> [MenuRowID] {
        MenuSection.order.flatMap { section -> [MenuRowID] in
            switch section {
            case .failed: return lists.failed.map { .repo(section, path: $0) }
            case .notPulled: return lists.notPulled.map { .repo(section, path: $0) }
            case .offMain:
                let repos = lists.offMain.map { repo in [.repo(section, path: repo.path)] + repo.worktrees.map { MenuRowID.worktree(path: $0) } }
                return Self.capped(repos, in: section, expanded: expanded.contains(section))
            case .stashed: return Self.capped(lists.stashes.map { [.stash(hash: $0)] }, in: section, expanded: expanded.contains(section))
            // A deleted repo has nothing to open.
            case .deleted: return []
            }
        }
    }

    static func pullRows(_ board: PullBoard, expanded: Set<PullGroup>) -> [MenuRowID] {
        let sections = PullMenuTab.sections.flatMap { group -> [MenuRowID] in
            let rows = board.groups[group] ?? []
            let isExpanded = expanded.contains(group)
            let shown = rows.prefix(SectionCap.shown(count: rows.count, expanded: isExpanded)).map { MenuRowID.pull(id: $0.id) }
            return SectionCap.showAll(count: rows.count, expanded: isExpanded) == nil ? shown : shown + [.pullGroupShowAll(group)]
        }
        return board.moreOpen > 0 ? sections + [.pullsShowAll] : sections
    }

    static func moved(_ current: MenuRowID?, _ key: MenuKey, in rows: [MenuRowID]) -> MenuRowID? {
        let index = current.flatMap(rows.firstIndex)
        switch key {
        case .up: return index.map { rows[max($0 - 1, 0)] } ?? rows.last
        case .down: return index.map { rows[min($0 + 1, rows.count - 1)] } ?? rows.first
        case .open: return index.map { rows[$0] }
        }
    }

    // One group per repo or stash, since the cap counts those and not their worktrees.
    private static func capped(_ groups: [[MenuRowID]], in section: MenuSection, expanded: Bool) -> [MenuRowID] {
        let shown = groups.prefix(SectionCap.shown(count: groups.count, expanded: expanded)).flatMap { $0 }
        return SectionCap.showAll(count: groups.count, expanded: expanded) == nil ? shown : shown + [.showAll(section)]
    }
}

// What the menu lists, read in one place for the rows it draws and the rows the keys reach.
struct MenuLists {
    let failed: [NotPulledRow]
    let notPulled: [NotPulledRow]
    let offMain: [RepoLive]
    let stashes: [RepoSyncStash]

    var cursor: MenuCursor.Lists {
        MenuCursor.Lists(
            failed: Self.paths(failed), notPulled: Self.paths(notPulled),
            offMain: offMain.map { ($0.path, $0.worktrees.map(\.path)) }, stashes: stashes.map(\.hash)
        )
    }

    // An organization's line stands for many repos, so it has no single one to open.
    private static func paths(_ rows: [NotPulledRow]) -> [String] {
        rows.compactMap { row in
            if case .repo(let status) = row { return status.path } else { return nil }
        }
    }
}

extension AppModel {
    var menuLists: MenuLists {
        let rows = notPulledRows
        return MenuLists(failed: rows.filter(\.isFailed), notPulled: rows.filter { !$0.isFailed }, offMain: offDefault, stashes: shownStashes)
    }

    var showsMenuLists: Bool {
        switch pane {
        case .main, .moveRepos: return hasSources
        case .backToMainAll, .backToMainOne, .restore, .deleteStash, .removeWorktree: return false
        }
    }
}

// The row the keys are on and the sections they opened. The panel takes the keys and the rows draw from this.
@MainActor
final class MenuHighlight: ObservableObject {
    @Published private(set) var row: MenuRowID?
    @Published private(set) var expanded: Set<MenuSection> = []
    @Published private(set) var expandedPulls: Set<PullGroup> = []
    private let pointer: () -> CGPoint
    private var pointerAtKey: CGPoint?

    init(row: MenuRowID? = nil, pointer: @escaping () -> CGPoint = { NSEvent.mouseLocation }) {
        self.row = row
        self.pointer = pointer
    }

    // Only one row is ever lit, so the pointer's waits while the keys have one.
    var showsHover: Bool { row == nil }

    func expand(_ section: MenuSection) {
        expanded.insert(section)
    }

    func expand(_ group: PullGroup) {
        expandedPulls.insert(group)
    }

    func clear() {
        row = nil
        expanded = []
        expandedPulls = []
    }

    // The rows of the tab that's up.
    func rows(on model: AppModel) -> [MenuRowID] {
        model.showsPullRequestsTab
            ? MenuCursor.pullRows(model.pullBoard, expanded: expandedPulls)
            : MenuCursor.rows(model.menuLists.cursor, expanded: expanded)
    }

    // A row that left the menu can't stay highlighted, or it would keep the pointer's light off.
    func keep(in rows: [MenuRowID]) {
        if let row, !rows.contains(row) { self.row = nil }
    }

    // A list scrolling under a resting pointer also reports hovers, so only a pointer that moved takes over.
    func pointed() {
        guard row != nil, pointer() != pointerAtKey else { return }
        row = nil
    }

    // False leaves the key to whatever else wants it.
    func press(_ key: MenuKey, on model: AppModel) -> Bool {
        guard model.showsMenuLists else { return false }
        let shown = rows(on: model)
        guard let target = MenuCursor.moved(row, key, in: shown) else { return false }
        pointerAtKey = pointer()
        if key == .open { open(target, on: model, rows: shown) } else { row = target }
        return true
    }

    private func open(_ target: MenuRowID, on model: AppModel, rows: [MenuRowID]) {
        switch target {
        case .repo(_, let path), .worktree(let path): model.openPreferred(path)
        case .stash(let hash):
            guard !model.isSyncing, !model.isActing, hash != model.settlingStash?.stash.hash else { return }
            model.pane = .restore(hash: hash)
        case .showAll(let section):
            expand(section)
            reveal(target, on: model, rows: rows)
        case .pull(let id):
            if let pull = model.pullBoard.row(id: id) { model.openPull(pull) }
        case .pullGroupShowAll(let group):
            expand(group)
            reveal(target, on: model, rows: rows)
        case .pullsShowAll: PullMenuTab.showAll(model: model)
        }
    }

    // The first row it revealed takes its place.
    private func reveal(_ target: MenuRowID, on model: AppModel, rows: [MenuRowID]) {
        let revealed = self.rows(on: model)
        row = rows.firstIndex(of: target).map { revealed[$0] }
    }
}

// MARK: Views

private struct IsRowHighlightedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isRowHighlighted: Bool {
        get { self[IsRowHighlightedKey.self] }
        set { self[IsRowHighlightedKey.self] = newValue }
    }
}

private struct CursorRow: ViewModifier {
    @EnvironmentObject private var highlight: MenuHighlight
    let id: MenuRowID

    func body(content: Content) -> some View {
        let isHighlighted = highlight.row == id
        content
            .environment(\.isRowHighlighted, isHighlighted)
            .accessibilityAddTraits(isHighlighted ? .isSelected : [])
            .id(id)
    }
}

extension View {
    // Makes a row one the arrow keys can reach.
    func cursorRow(_ id: MenuRowID) -> some View {
        modifier(CursorRow(id: id))
    }
}

// A row that lights up under the pointer or the keys, and tells its content so it can show its actions.
struct LitRow<Content: View>: View {
    @EnvironmentObject private var highlight: MenuHighlight
    @Environment(\.isRowHighlighted) private var isHighlighted
    @EnvironmentObject private var pointed: PointedRow
    @State private var id = UUID()
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(isHighlighted || (pointed.id == AnyHashable(id) && highlight.showsHover))
            .onContinuousHover { phase in
                pointed.hover(id, phase)
                if case .active = phase { highlight.pointed() }
            }
    }
}

// Keeps the highlighted row in view.
struct CursorScroll<Content: View>: View {
    @EnvironmentObject private var highlight: MenuHighlight
    @ViewBuilder let content: Content

    var body: some View {
        ScrollViewReader { proxy in
            content.onChange(of: highlight.row) { row in
                if let row { proxy.scrollTo(row) }
            }
        }
    }
}
