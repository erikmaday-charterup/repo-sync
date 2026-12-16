import SwiftUI

// What the page holds until the window closes, so a visit to another page loses nothing.
struct CleanUpSession {
    // `subjects` is nil when git couldn't read them.
    struct Commits {
        let tip: String
        let unmerged: Int
        let subjects: [String]?

        func areOf(_ item: CleanUpItem) -> Bool {
            tip == item.tip && unmerged == item.unmergedCommits
        }
    }

    var ticks = CleanUpTicks()
    // Rows showing their commits.
    var opened = Set<String>()
    var commits: [String: Commits] = [:]
    var showsInUse = false
    var question: CleanUpQuestion?

    func commits(of item: CleanUpItem) -> OpenedCommits? {
        guard opened.contains(item.id), item.canOpen, let read = commits[item.id], read.areOf(item) else { return nil }
        return OpenedCommits(subjects: read.subjects, of: item)
    }
}

private extension CleanUpItem {
    var canOpen: Bool { reason.group == .lookFirst }
}

struct CleanUpPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var query: String
    @Binding var session: CleanUpSession
    @State private var selection = Set<String>()
    @State private var isCheckingFolders = false
    // The question's Delete comes up under the button that asked, so a double-click must not answer it too.
    @State private var askedAt = Date.distantPast
    @State private var pointed = PointedRow()
    @FocusState private var isListFocused: Bool

    var body: some View {
        // Nothing is shown as a whole list before the first one is.
        let items = model.cleanUpLoaded ? model.cleanUpItems : []
        let list = CleanUpList(items: items, query: query)
        let empty = RepoTable.emptyMessage(scope: .cleanUp, query: query, shown: list.shown.count, loaded: model.cleanUpLoaded)
        let isOff = model.sources.folders.isEmpty

        VStack(spacing: 0) {
            PageHeader(
                title: CleanUpCopy.title, note: CleanUpCopy.note(items, canAskGitHub: model.canAskGitHub, startedEmpty: session.ticks.startedEmpty)
            ) { FilterField(query: $query, help: CleanUpCopy.filterHelp) }
            if isOff {
                EmptyPage(title: MenuListCopy.nothingSyncs, note: MenuListCopy.turnOneOn)
            } else {
                if let empty { EmptyPage(title: empty.title, note: empty.note) } else { table(list) }
                if items.contains(where: \.canBeTicked) { bar(list, items: items) }
            }
        }
        .onChange(of: items) { items in itemsChanged(to: items) }
        .onChange(of: session.ticks) { _ in follow(model.cleanUpItems) }
        .onChange(of: rowIDs(list)) { ids in selection = selection.intersection(ids) }
        .onChange(of: session.question != nil) { isAsking in isListFocused = !isAsking }
        .onDisappear { session.question = nil }
    }

    private var isBusy: Bool { model.isSyncing || model.isActing }

    private func rowIDs(_ list: CleanUpList) -> [String] {
        list.groups.filter { $0.group != .inUse || session.showsInUse }.flatMap { $0.items.map(\.id) }
    }

    // MARK: The list

    private func table(_ list: CleanUpList) -> some View {
        let hints = model.folderHints
        return GeometryReader { geometry in
            let columns = CleanUpColumns(width: geometry.size.width - Metric.menuInset * 2)
            VStack(spacing: 0) {
                CleanUpHeads(columns: columns)
                List(selection: $selection) {
                    ForEach(list.groups, id: \.group) { section in
                        Section {
                            if section.group != .inUse || session.showsInUse {
                                ForEach(section.items) { item in row(item, columns: columns, hints: hints).plainListRow() }
                            }
                        } header: {
                            heading(section, unchecked: section.group == .lookFirst ? list.uncheckedIDs : []).plainListRow()
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, Metric.row)
                .environment(\.defaultMinListHeaderHeight, Metric.row)
                .focused($isListFocused)
                .contextMenu(forSelectionType: String.self) { ids in menu(ids) }
                .background(TableKeys { key in pressed(key) })
                .padding(.top, 3)
            }
        }
    }

    private func row(_ item: CleanUpItem, columns: CleanUpColumns, hints: FolderHints) -> some View {
        CleanUpRow(
            item: item, hint: hints.hint(for: item.repoPath), columns: columns, commits: session.commits(of: item), isTicked: session.ticks.contains(item),
            isSelected: selection.contains(item.id), isFocused: isListFocused, pointed: pointed, tick: { tick([item.id]) },
            toggle: item.canOpen ? { toggle(item) } : nil
        )
    }

    private func heading(_ section: CleanUpList.Section, unchecked: Set<String>) -> some View {
        CleanUpHeading(
            group: section.group, count: section.items.count, mark: session.ticks.mark(of: section.items), isOpen: session.showsInUse,
            checkTitle: CleanUpCopy.checkFolders(unchecked.count), isChecking: isCheckingFolders,
            tickAll: { session.ticks = session.ticks.togglingGroup(section.items) },
            toggle: { Motion.ease(reduceMotion: reduceMotion) { session.showsInUse.toggle() } },
            check: { checkFolders(unchecked) }
        )
    }

    @ViewBuilder private func menu(_ ids: Set<String>) -> some View {
        if ids.count == 1, let item = model.cleanUpItems.first(where: { ids.contains($0.id) }) {
            OpenMenuItems(path: item.folder?.worktree.path ?? item.repoPath)
            if let branch = item.branch {
                Button(CleanUpCopy.copyBranchName) { Clipboard.copy(branch) }
            }
            if item.canBeTicked {
                Divider()
                Button(CleanUpCopy.delete) { deleteAlone(item) }.disabled(isBusy)
            }
        }
    }

    // Return would otherwise beep. While the question is open its buttons have the keys.
    private func pressed(_ key: TableKeys.Key) -> Bool {
        if key == .space, session.question == nil { tick(selection) }
        return true
    }

    // MARK: Ticking and opening

    private func tick(_ ids: Set<String>) {
        let before = session.ticks, items = model.cleanUpItems
        session.ticks = before.toggling(ids, in: items)
        let added = session.ticks.ticked(in: items).filter { !before.contains($0) }
        added.filter(\.canOpen).forEach(open)
        checkFolders(Set(added.filter(\.needsFolderCheck).map(\.id)))
    }

    private func toggle(_ item: CleanUpItem) {
        if session.opened.contains(item.id) {
            Motion.ease(reduceMotion: reduceMotion) { _ = session.opened.remove(item.id) }
        } else {
            open(item)
        }
    }

    private func open(_ item: CleanUpItem) {
        Motion.ease(reduceMotion: reduceMotion) { _ = session.opened.insert(item.id) }
        read(item)
    }

    private func read(_ item: CleanUpItem) {
        guard session.commits[item.id]?.areOf(item) != true else { return }
        Task {
            let subjects = await CleanUpReader.subjects(of: item, limit: OpenedCommits.limit)
            let read = CleanUpSession.Commits(tip: item.tip, unmerged: item.unmergedCommits, subjects: subjects)
            Motion.ease(reduceMotion: reduceMotion) { session.commits[item.id] = read }
        }
    }

    private func checkFolders(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        isCheckingFolders = true
        Task {
            await model.checkFolders(ids)
            session.ticks = session.ticks.settled(afterChecking: ids, in: model.cleanUpItems)
            isCheckingFolders = false
        }
    }

    private func itemsChanged(to items: [CleanUpItem]) {
        session.opened.formIntersection(items.map(\.id))
        items.filter { session.opened.contains($0.id) && $0.canOpen }.forEach(read)
        follow(items)
    }

    // MARK: Deleting

    private func bar(_ list: CleanUpList, items: [CleanUpItem]) -> some View {
        let ticked = session.ticks.ticked(in: items)
        return CleanUpBar(
            content: CleanUpBarContent.make(ticked: ticked, hidden: list.hidden(of: ticked)), asking: session.question?.content, isBusy: isBusy,
            delete: { ask(about: CleanUpQuestion(items: ticked)) }, confirm: confirm, cancel: { show(nil) }
        )
    }

    private func ask(about question: CleanUpQuestion) {
        if question.content.question == nil { model.cleanUp(question.items) } else { show(question) }
    }

    private func deleteAlone(_ item: CleanUpItem) {
        guard item.needsFolderCheck else { return ask(about: CleanUpQuestion(items: [item], isAboutOneRow: true)) }
        Task {
            await model.checkFolders([item.id])
            guard let checked = model.cleanUpItems.first(where: { $0.id == item.id }), checked.canBeTicked, !checked.needsFolderCheck else { return }
            ask(about: CleanUpQuestion(items: [checked], isAboutOneRow: true))
        }
    }

    // Deletes only what the question says. When that has changed, the question as it is now takes its place.
    private func confirm() {
        guard !isBusy, let question = session.question, Date().timeIntervalSince(askedAt) > NSEvent.doubleClickInterval else { return }
        let now = question.following(session.ticks, in: model.cleanUpItems)
        show(now == question ? nil : now)
        if now == question { model.cleanUp(question.items) }
    }

    private func follow(_ items: [CleanUpItem]) {
        guard let question = session.question else { return }
        let now = question.following(session.ticks.reading(items, loaded: true), in: items)
        if now != question { show(now) }
    }

    private func show(_ question: CleanUpQuestion?) {
        let isNew = session.question == nil
        if question != nil { askedAt = Date() }
        Motion.ease(reduceMotion: reduceMotion) { session.question = question }
        if isNew, let spoken = question.flatMap({ CleanUpCopy.spokenQuestion($0.content) }) { VoiceOver.announce(spoken) }
    }
}

private extension View {
    func plainListRow() -> some View {
        listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

// MARK: Rows

struct CleanUpColumns {
    private static let shares: [CGFloat] = [110, 180, 195]

    let repo: CGFloat
    let branch: CGFloat
    let reason: CGFloat
    // As wide as their longest text needs, so only names and reasons give way in a narrow window.
    let folder: CGFloat = 50
    let age: CGFloat = 60
    // Where an opened row's commits start, in line with the reason above them.
    var commits: CGFloat { TickBox.width + repo + branch }

    init(width: CGFloat) {
        let widths = ListTableRules.widths(shares: Self.shares, in: width - TickBox.width - folder - age)
        repo = widths[0]
        branch = widths[1]
        reason = widths[2]
    }
}

private struct CleanUpHeads: View {
    let columns: CleanUpColumns

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: TickBox.width)
            head(CleanUpCopy.repoHead, width: columns.repo)
            head(CleanUpCopy.branchHead, width: columns.branch)
            head(CleanUpCopy.reasonHead, width: columns.reason)
            head(CleanUpCopy.folderHead, width: columns.folder)
            head(CleanUpCopy.ageHead, width: columns.age, isTrailing: true)
        }
        .frame(height: 24)
        .overlay(alignment: .bottom) { LineRule() }
        .padding(.horizontal, Metric.menuInset)
    }

    private func head(_ title: String, width: CGFloat, isTrailing: Bool = false) -> some View {
        Text(title).text(.tiny, .medium, Palette.ink3).modifier(ColumnFrame(width: width, isTrailing: isTrailing))
    }
}

private struct CleanUpHeading: View {
    let group: CleanUpGroup
    let count: Int
    let mark: CleanUpTicks.Mark
    let isOpen: Bool
    let checkTitle: String?
    let isChecking: Bool
    let tickAll: () -> Void
    let toggle: () -> Void
    let check: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            switch group {
            case .ready:
                TickBox(mark: mark, action: tickAll)
                    .accessibilityLabel(CleanUpCopy.tickGroup)
                    .accessibilityValue(CleanUpCopy.spoken(mark))
                name
            case .lookFirst:
                Color.clear.frame(width: TickBox.width)
                name
            case .inUse:
                Button(action: toggle) {
                    HStack(spacing: 0) {
                        GlyphIcon(isOpen ? .down : .right).foregroundStyle(Palette.ink3).frame(width: TickBox.width, alignment: .leading)
                        name
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? CleanUpCopy.expanded : CleanUpCopy.collapsed)
            }
            Spacer(minLength: 12)
            if let checkTitle { TextButton(title: checkTitle, action: check).disabled(isChecking) }
        }
        .padding(.horizontal, Metric.menuInset)
        .frame(height: Metric.row)
        .background(FlatSelection())
    }

    private var name: some View {
        HStack(spacing: 6) {
            Text(CleanUpCopy.group(group)).text(.small, .medium, Palette.ink2)
            Text("\(count)").text(.small, .regular, Palette.ink3).monospacedDigit()
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CleanUpCopy.spokenGroup(group, count: count))
        .accessibilityAddTraits(.isHeader)
    }
}

private struct CleanUpRow: View {
    let item: CleanUpItem
    let hint: String?
    let columns: CleanUpColumns
    // Nil while they aren't shown.
    let commits: OpenedCommits?
    let isTicked: Bool
    let isSelected: Bool
    let isFocused: Bool
    @ObservedObject var pointed: PointedRow
    let tick: () -> Void
    // Nil for a row with no commits to show.
    let toggle: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                if item.canBeTicked {
                    TickBox(mark: isTicked ? .all : .none, action: tick)
                } else {
                    Color.clear.frame(width: TickBox.width)
                }
                cells
            }
            .frame(height: Metric.row)
            if let commits, !commits.isEmpty { opened(commits) }
        }
        .padding(.horizontal, Metric.rowInset)
        .background(RoundedRectangle(cornerRadius: Metric.rowRadius).fill(fill))
        .padding(.horizontal, Metric.rowInset)
        .contentShape(Rectangle())
        .background(FlatSelection())
        .background(SlimScrollBars())
        .background(RowClick(action: toggle))
        .onContinuousHover { pointed.hover(item.id, $0) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CleanUpCopy.spoken(item, repo: RepoLabel.spoken(item.repoName, hint: hint), isTicked: isTicked))
        .accessibilityValue(commits.map { CleanUpCopy.spoken($0) } ?? "")
        .accessibilityAction { if item.canBeTicked { tick() } }
        .accessibilityActions {
            if item.canBeTicked { Button(isTicked ? CleanUpCopy.untick : CleanUpCopy.tick, action: tick) }
            if let toggle { Button(commits == nil ? CleanUpCopy.showCommits : CleanUpCopy.hideCommits, action: toggle) }
        }
    }

    private var cells: some View {
        HStack(spacing: 0) {
            RepoLabel.text(item.repoName, hint: hint).text(.body, .medium).truncationMode(.middle).help(item.repoPath.abbreviatingHome)
                .modifier(ColumnFrame(width: columns.repo, isTrailing: false))
            BranchLabel(name: item.name, isDefault: item.branch == nil).modifier(ColumnFrame(width: columns.branch, isTrailing: false))
            Text(CleanUpCopy.reason(item.reason)).text(.small, .regular, reasonColor).monospacedDigit().truncationMode(.tail)
                .help(CleanUpCopy.reason(item.reason))
                .modifier(ColumnFrame(width: columns.reason, isTrailing: false))
            folder.modifier(ColumnFrame(width: columns.folder, isTrailing: false))
            TimelineView(.periodic(from: .now, by: 60)) { context in
                Text(LocalWorkCopy.age(item.lastMoved, now: context.date)).text(.small, .regular, Palette.ink3).monospacedDigit()
            }
            .modifier(ColumnFrame(width: columns.age, isTrailing: true))
        }
        .frame(maxHeight: .infinity)
    }

    private var reasonColor: Color {
        if case .onlyHere = item.reason { return Palette.amberText }
        return item.reason.group == .inUse ? Palette.ink3 : Palette.ink
    }

    @ViewBuilder private var folder: some View {
        if let folder = item.folder {
            GlyphIcon(.folder).foregroundStyle(Palette.ink3).contentShape(Rectangle()).help(folder.worktree.path.abbreviatingHome)
        }
    }

    private func opened(_ commits: OpenedCommits) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(commits.lines.enumerated()), id: \.offset) { _, subject in
                Text(subject).text(.small, .regular, Palette.ink2).lineLimit(1).truncationMode(.tail).help(subject)
            }
            if let note = commits.note { Text(note).text(.small, .regular, Palette.ink3) }
        }
        .padding(.leading, columns.commits)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }

    private var fill: Color {
        if isSelected { return isFocused ? Palette.selectedRow : Palette.selected }
        return pointed.id == AnyHashable(item.id) ? Palette.hover : .clear
    }
}
