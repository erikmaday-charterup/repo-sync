import SwiftUI

struct CleanUpPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var query: String
    @Binding var session: CleanUpSession
    @State private var selection = Set<String>()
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
                title: CleanUpCopy.title,
                note: CleanUpCopy.note(
                    items, canAskGitHub: model.canAskGitHub, startedEmpty: session.ticks.startedEmpty, hasTicks: !session.ticks.ticked(in: items).isEmpty
                )
            ) { FilterField(query: $query, help: CleanUpCopy.filterHelp) }
            if isOff {
                EmptyPage(title: MenuListCopy.nothingSyncs, note: MenuListCopy.turnOneOn)
            } else {
                if let empty { EmptyPage(title: empty.title, note: empty.note) } else { table(list, of: items) }
                if session.showsBar(items, hasResult: model.actionResult != nil, isRunning: model.countedRun != nil) { bar(list, items: items) }
            }
        }
        .onChange(of: items) { items in itemsChanged(to: items) }
        .onChange(of: session.ticks) { _ in follow(model.cleanUpItems) }
        .onChange(of: rows(list).map(\.id)) { ids in selection = selection.intersection(ids) }
        .onChange(of: session.question != nil) { isAsking in isListFocused = !isAsking }
        .onChange(of: session.spokenQuestion(under: list)) { spoken in spoken.map(VoiceOver.announce) }
        // A question can't wait out a run, since its red Delete would come back under the pointer.
        .onChange(of: model.countedRun != nil) { isRunning in if isRunning { session = session.closed(now: Date()) } }
        .onDisappear { session = session.cancelled() }
        .background(PressWatch())
    }

    private var isBusy: Bool { model.isSyncing || model.isActing }

    private func rows(_ list: CleanUpList) -> [CleanUpItem] {
        list.groups.filter { $0.group != .inUse || session.showsInUse }.flatMap(\.items)
    }

    // MARK: The list

    private func table(_ list: CleanUpList, of items: [CleanUpItem]) -> some View {
        let hints = model.folderHints
        return GeometryReader { geometry in
            let columns = CleanUpColumns(width: geometry.size.width - Metric.menuInset * 2, longestName: longestName(items, hints: hints))
            VStack(spacing: 0) {
                CleanUpHeads(columns: columns)
                List(selection: $selection) {
                    ForEach(list.groups, id: \.group) { section in
                        Section {
                            if section.group != .inUse || session.showsInUse {
                                ForEach(section.items) { item in row(item, columns: columns, hints: hints).plainListRow() }
                            }
                        } header: {
                            heading(section, unchecked: section.group == .lookFirst ? list.uncheckedIDs : [])
                                .padding(.top, section.group == list.groups.first?.group ? 0 : CleanUpHeading.gap)
                                .plainListRow()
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

    // Of every row on the page, shown or not, so the columns stay put while the person types or opens In use.
    private func longestName(_ items: [CleanUpItem], hints: FolderHints) -> CGFloat {
        let names = Dictionary(items.map { ($0.repoPath, $0.repoName) }) { first, _ in first }
        return names.map { path, name in RepoLabel.width(name, hint: hints.hint(for: path)) }.max() ?? 0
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
            checkTitle: CleanUpCopy.checkFolders(unchecked.count), isChecking: model.folderChecks > 0,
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
        Task {
            await model.checkFolders(ids)
            session.ticks = session.ticks.settled(afterChecking: ids, in: model.cleanUpItems)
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
            run: model.countedRun, progress: model.actionProgress,
            content: CleanUpBarContent.make(ticked: ticked, hidden: list.hidden(of: ticked)), asking: session.asking(under: list), isBusy: isBusy,
            delete: { press in take(session.asking(about: CleanUpQuestion(items: ticked), by: press, isBusy: isBusy, now: Date())) },
            confirm: { press in take(session.confirming(by: press, in: model.cleanUpItems, isBusy: isBusy, now: Date())) },
            cancel: { change(to: session.cancelled()) }
        )
    }

    private func deleteAlone(_ item: CleanUpItem) {
        guard item.needsFolderCheck else {
            return take(session.asking(about: CleanUpQuestion(items: [item], isAboutOneRow: true), by: .key, isBusy: isBusy, now: Date()))
        }
        session = session.awaiting(item)
        Task {
            await model.checkFolders([item.id])
            take(session.asking(afterChecking: item, in: model.cleanUpItems, isBusy: isBusy, now: Date()))
        }
    }

    private func follow(_ items: [CleanUpItem]) {
        let followed = session.following(items, now: Date())
        if followed.question != session.question { change(to: followed) }
    }

    private func take(_ step: CleanUpSession.Step) {
        change(to: step.session)
        model.cleanUp(step.deletes)
    }

    private func change(to next: CleanUpSession) {
        Motion.ease(reduceMotion: reduceMotion) { session = next }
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
    // The longest usual reasons, "Its folder hasn't been checked" and "128 commits only on this Mac".
    private static let longestReason: CGFloat = 165
    // A name of about 20 letters, such as "acme-web-storefront". Shorter names leave the rest to the branch.
    private static let longName: CGFloat = 129
    // As wide as the longest text in them, or the icon alone.
    private static let fullFolder: CGFloat = 50, fullAge: CGFloat = 60
    private static let compactFolder: CGFloat = 20, compactAge: CGFloat = 36, compactGutter: CGFloat = 8

    // True when whole reasons don't fit beside full columns. The folder is then its icon alone, branches have no mark, ages are short and the gutters are narrower.
    let isCompact: Bool
    let repo: CGFloat
    let branch: CGFloat
    let reason: CGFloat
    let folder: CGFloat
    let age: CGFloat
    let gutter: CGFloat
    // Where an opened row's commits start, in line with the reason above them.
    var commits: CGFloat { TickBox.width + repo + branch }

    init(width: CGFloat, longestName: @autoclosure () -> CGFloat) {
        let available = width - TickBox.width
        let full = ListTableRules.widths(shares: Self.shares, in: available - Self.fullFolder - Self.fullAge)
        isCompact = full[2] < Self.longestReason + ColumnFrame.gutter
        folder = isCompact ? Self.compactFolder : Self.fullFolder
        age = isCompact ? Self.compactAge : Self.fullAge
        gutter = isCompact ? Self.compactGutter : ColumnFrame.gutter
        reason = isCompact ? Self.longestReason + gutter : full[2]
        repo = isCompact ? min(max(longestName(), RepoLabel.width(CleanUpCopy.repoHead, hint: nil)), Self.longName) + gutter : full[0]
        branch = isCompact ? max(available - folder - age - reason - repo, 0) : full[1]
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
            head(columns.isCompact ? "" : CleanUpCopy.folderHead, width: columns.folder)
            head(CleanUpCopy.ageHead, width: columns.age, isTrailing: true)
        }
        .frame(height: 24)
        .overlay(alignment: .bottom) { LineRule() }
        .padding(.horizontal, Metric.menuInset)
    }

    private func head(_ title: String, width: CGFloat, isTrailing: Bool = false) -> some View {
        Text(title).text(.tiny, .medium, Palette.ink3).modifier(ColumnFrame(width: width, isTrailing: isTrailing, gutter: columns.gutter))
    }
}

private struct CleanUpHeading: View {
    // Above every heading but the first, so each group stands apart from the one before.
    static let gap: CGFloat = 12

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
                .modifier(ColumnFrame(width: columns.repo, isTrailing: false, gutter: columns.gutter))
            BranchLabel(name: item.name, isDefault: item.branch == nil, showsMark: !columns.isCompact)
                .modifier(ColumnFrame(width: columns.branch, isTrailing: false, gutter: columns.gutter))
            Text(CleanUpCopy.reason(item.reason)).text(.small, .regular, reasonColor).monospacedDigit().truncationMode(.tail)
                .help(CleanUpCopy.reason(item.reason))
                .modifier(ColumnFrame(width: columns.reason, isTrailing: false, gutter: columns.gutter))
            HStack(spacing: 0) { folder }.frame(width: columns.folder, alignment: .leading)
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let age = LocalWorkCopy.age(item.lastMoved, now: context.date)
                Text(columns.isCompact ? LocalWorkCopy.shortAge(item.lastMoved, now: context.date) : age)
                    .text(.small, .regular, Palette.ink3).monospacedDigit().help(age)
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
