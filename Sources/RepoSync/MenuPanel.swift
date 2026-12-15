import SwiftUI

struct MenuPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            switch model.pane {
            // Moving an organization's repos is a sheet over the window's Settings.
            case .main, .moveRepos: MainPane()
            case .backToMainAll: AllBackToMainPane()
            case .backToMainOne(let path): BackToMainPane(path: path)
            case .restore(let hash): RestorePane(hash: hash)
            case .deleteStash(let hash): DeleteStashPane(hash: hash)
            case .removeWorktree(let key): RemoveWorktreePane(key: key)
            }
        }
        .frame(width: Metric.menuWidth)
        .menuSurface()
    }
}

private struct PanelClosingsKey: EnvironmentKey {
    static let defaultValue = 0
}

private struct PanelHeightLimitKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    // Counts the panel's closings, so what was expanded collapses again for the next opening.
    var panelClosings: Int {
        get { self[PanelClosingsKey.self] }
        set { self[PanelClosingsKey.self] = newValue }
    }

    var panelHeightLimit: CGFloat? {
        get { self[PanelHeightLimitKey.self] }
        set { self[PanelHeightLimitKey.self] = newValue }
    }
}

private struct MeasuredHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private extension View {
    func readingHeight(_ update: @escaping (CGFloat) -> Void) -> some View {
        background(GeometryReader { Color.clear.preference(key: MeasuredHeightKey.self, value: $0.size.height) })
            .onPreferenceChange(MeasuredHeightKey.self, perform: update)
    }

    // Every block of the menu after the first starts with a line across the panel.
    func menuBlock() -> some View {
        overlay(alignment: .top) { LineRule() }
    }
}

private struct MainPane: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.panelHeightLimit) private var heightLimit
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    var body: some View {
        if model.hasSources {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    StatusHeader()
                    ResultLine()
                }
                .readingHeight { headerHeight = $0 }
                lists
                VStack(spacing: 0) {
                    UpdateOffer()
                    Footer()
                }
                .readingHeight { footerHeight = $0 }
            }
        } else {
            FinishSetupPane()
        }
    }

    // The notices scroll with the lists, so however many show, the footer stays on screen.
    @ViewBuilder private var lists: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            MenuNotices()
            RepoLists()
            Tips()
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.offDefault.map(\.id))
        if let cap = PanelHeight.listCap(limit: heightLimit, fixed: headerHeight + footerHeight) {
            FittedScroll(maxHeight: cap) { content }
        } else {
            content
        }
    }
}

// MARK: Header

extension AppModel {
    var shownStashes: [RepoSyncStash] { StashSettling.rows(stashes, settling: settlingStash) }

    var statusLineState: StatusLine.State {
        StatusLine.State(
            isSyncing: isSyncing, isCloning: isCloning, isStoppingClones: isCloning && cloneActivity.stopped,
            done: progress.done, total: progress.total, tally: repoTally,
            access: access, reachability: reachability, overHTTPS: accessCheckedOverHTTPS,
            lastSync: lastSync, nextSync: nextSync, hold: hold(at: Date())
        )
    }

    private var repoTally: RepoTally {
        RepoTally.count(paths: repos.filter { !$0.excluded }.map(\.url.path), statuses: statuses, live: live)
    }
}

private struct StatusHeader: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let state = model.statusLineState
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: Metric.statusSpacing) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(StatusLine.headline(state)).text(.title, .semibold)
                        Text(StatusLine.detail(state, now: context.date)).text(.small, .regular, Palette.ink2).frame(height: Metric.detailLine)
                    }
                    .lineLimit(1)
                    .monospacedDigit()
                    .accessibilityElement(children: .combine)
                    .overlay(alignment: .bottomLeading) { resume(state, detail: StatusLine.detail(state, now: context.date)) }
                    Spacer(minLength: 0)
                    SyncButton()
                }
                .frame(minHeight: Glass.controlHeight)
                RepoBar(parts: StatusLine.parts(state))
            }
            .padding(.horizontal, Metric.menuInset)
            .padding(.top, 13)
            .padding(.bottom, 14)
        }
    }
}

// Resume sits after the status text but outside its combined element, so VoiceOver reads the status as one sentence and finds Resume as its own button.
private extension StatusHeader {
    @ViewBuilder
    func resume(_ state: StatusLine.State, detail: String) -> some View {
        if state.isPaused {
            HStack(spacing: Metric.resumeSpacing) {
                Text(detail).text(.small, .regular).lineLimit(1).monospacedDigit().hidden().accessibilityHidden(true)
                TextButton(title: SyncHoldCopy.resume) { model.resumeSyncing() }
            }
            .frame(height: Metric.detailLine)
            .fixedSize()
        }
    }
}

// While a sync runs there's nothing to press, except Stop while it clones.
struct SyncButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if !model.isSyncing {
            Button { model.syncNow() } label: {
                HStack(spacing: 5) {
                    GlyphIcon(.sync)
                    Text("Sync")
                }
            }
            .buttonStyle(.pill)
            .keyboardShortcut("r", modifiers: .command)
            .help("Sync now (⌘R)")
            .accessibilityLabel("Sync now")
        } else if model.canStopCloning {
            Button(StoppedCloningCopy.stop) { model.stopCloning() }
                .buttonStyle(.pill)
                .help(StoppedCloningCopy.stopHelp)
        }
    }
}

// MARK: Notices

// What keeps something from syncing, one block each, right under the header.
private struct MenuNotices: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let guidance = model.accessGuidance {
            Notice(text: guidance.message, mark: guidance.syncStopped && !guidance.isQuiet ? Palette.failure : nil) {
                if let command = guidance.command { CopyableCommand(command: command) }
                if guidance.offersSetup { TextButton(title: "Open setup") { OnboardingWindow.openSetup(model: model) } }
                if let action = guidance.action { ProblemButton(action: action) }
            }
        }
        ForEach(model.menuNoticeItems, id: \.self) { notice in
            Notice(text: notice.message, mark: Palette.failure) { ProblemButton(action: notice.action) }
        }
        if let gone = AccessGuidance.goneNotice(model.goneOrganizations) {
            Notice(text: gone, mark: Palette.amber) { EmptyView() }
        }
        if model.showsCloneHoldNote {
            Notice(text: CloneHoldCopy.note(owners: model.heldCloneOwners), mark: Palette.amber) {
                TextButton(title: CloneHoldCopy.chooseRepos) {
                    PanelControl.close()
                    OnboardingWindow.show(model: model, start: .repos, choosing: model.heldCloneOwners)
                }
            }
        }
    }
}

private struct Notice<Actions: View>: View {
    let text: String
    let mark: Color?
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let mark { GlyphIcon(.warning).foregroundStyle(mark) }
            VStack(alignment: .leading, spacing: 3) {
                Text(text).text(.body).fixedSize(horizontal: false, vertical: true)
                actions
            }
        }
        .padding(.horizontal, Metric.menuInset)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuBlock()
    }
}

private struct ProblemButton: View {
    @EnvironmentObject private var model: AppModel
    let action: ProblemAction

    var body: some View {
        TextButton(title: action.title) {
            action.perform(showSettings: { ReposWindow.open(.settings, model: model) }, open: { NSWorkspace.shared.open($0) })
        }
    }
}

// Says what the last action did, in the menu and at the foot of the window.
struct ResultLine: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let result = model.actionResult {
            HStack(alignment: .top, spacing: 8) {
                GlyphIcon(model.actionResultFailed ? .warning : .check)
                    .foregroundStyle(model.actionResultFailed ? Palette.amber : Palette.success)
                Text(LineBreaks.keepingNamesWhole(result)).text(.body).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                GlyphButton(glyph: .close, help: "Dismiss", width: 16, height: 16) { model.dismissActionResult() }
            }
            .padding(.horizontal, Metric.menuInset)
            .padding(.vertical, 10)
            .menuBlock()
        }
    }
}

// MARK: Lists

private struct MenuRowActions: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let listed: [MenuRowAction]
    let path: String

    private var actions: [MenuRowAction] { MenuRowAction.withOpeners(listed, editor: model.editor?.name) }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                ForEach(actions, id: \.title) { action in
                    Button(action.title) { perform(action) }.disabled(!isAvailable(action))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityActions {
                ForEach(actions.filter(isAvailable), id: \.title) { action in
                    Button(action.title) { perform(action) }
                }
            }
    }

    private func isAvailable(_ action: MenuRowAction) -> Bool {
        !action.waitsForIdle || !(model.isSyncing || model.isActing)
    }

    private func perform(_ action: MenuRowAction) {
        action.perform(on: path, model: model)
    }
}

private extension View {
    func menuRowActions(_ actions: [MenuRowAction], path: String) -> some View {
        modifier(MenuRowActions(listed: actions, path: path))
    }
}

private struct MenuList<Trailing: View, Rows: View>: View {
    let title: String
    let count: Int
    var key: Color?
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let key { KeySquare(color: key) }
                Text(title).text(.small, .medium, Palette.ink2).accessibilityAddTraits(.isHeader)
                Text("\(count)").text(.small, .regular, Palette.ink3).monospacedDigit()
                Spacer(minLength: 8)
                trailing
            }
            .lineLimit(1)
            .frame(height: Metric.textAction)
            .padding(.horizontal, Metric.menuInset)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityElement(children: .contain)
            rows
        }
        .padding(.bottom, 6)
        .menuBlock()
    }
}

private struct RepoLists: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.panelClosings) private var closings
    @State private var expanded: Set<MenuSection> = []

    var body: some View {
        let rows = model.notPulledRows
        let plan = model.backToMainPlan
        let hints = model.folderHints

        ForEach(MenuSection.order, id: \.self) { section in
            Group {
                switch section {
                case .failed: attention(rows.filter(\.isFailed), title: "Failed", key: Palette.failure, hints: hints)
                case .notPulled: attention(rows.filter { !$0.isFailed }, title: "Not pulled", key: Palette.amber, hints: hints)
                case .offMain: offMain(model.offDefault, plan: plan, hints: hints)
                case .stashed: stashed(model.shownStashes, hints: hints)
                case .deleted: deleted(model.pendingDeletionPaths)
                }
            }
            .opacity(model.accessRefused && section.dimsWhenAccessRefused ? 0.55 : 1)
        }
        .onChange(of: closings) { _ in expanded = [] }

        if model.repoCount == 0 && !model.isSyncing && !model.folderMissing {
            Text(MenuListCopy.noRepos(folders: model.sources.folders))
                .text(.body, .regular, Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Metric.menuInset)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .menuBlock()
        }
    }

    @ViewBuilder private func attention(_ rows: [NotPulledRow], title: String, key: Color, hints: FolderHints) -> some View {
        if !rows.isEmpty {
            MenuList(title: title, count: rows.count, key: key) {} rows: {
                ForEach(rows) { row in
                    switch row {
                    case .repo(let status): AttentionRow(status: status, folderHint: hints.hint(for: status.path))
                    case .org(let owner, let count, let reason):
                        MenuRow(name: RepoLabel.text(owner, hint: nil), detail: Text("\(NotPulled.count(count)). \(reason)")) { _ in EmptyView() }
                    }
                }
            }
        }
    }

    @ViewBuilder private func offMain(_ repos: [RepoLive], plan: BackToMainPlan?, hints: FolderHints) -> some View {
        if !repos.isEmpty {
            let items = Dictionary((plan.map { $0.ready + $0.needsChoice + $0.blocked } ?? []).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            MenuList(title: BackToMainLabel.offTitle(defaultBranches: repos.map(\.defaultBranch)), count: repos.count, key: Palette.offDefault) {
                if let link = BackToMainLabel.sectionLink(plan) {
                    TextButton(title: link.title, truncates: true) {
                        if let path = link.onlyPath { model.backToMain(path: path) } else { model.openBackToMainAll() }
                    }
                    .disabled(model.isSyncing || model.isActing)
                    .help(MenuListCopy.disabledHelp(syncing: model.isSyncing, acting: model.isActing))
                }
            } rows: {
                ForEach(repos.prefix(SectionCap.shown(count: repos.count, expanded: expanded.contains(.offMain)))) { repo in
                    VStack(alignment: .leading, spacing: 0) {
                        RepoRow(repo: repo, folderHint: hints.hint(for: repo.path), item: items[repo.path])
                        ForEach(Array(repo.worktrees.enumerated()), id: \.element.id) { index, tree in
                            WorktreeRow(tree: tree, repoPath: repo.path, isLast: index == repo.worktrees.count - 1)
                        }
                    }
                    .transition(.opacity)
                }
                showAll(.offMain, count: repos.count)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private func stashed(_ stashes: [RepoSyncStash], hints: FolderHints) -> some View {
        if !stashes.isEmpty {
            MenuList(title: "Stashed", count: stashes.count) {} rows: {
                ForEach(stashes.prefix(SectionCap.shown(count: stashes.count, expanded: expanded.contains(.stashed)))) {
                    StashRow(stash: $0, folderHint: hints.hint(for: $0.repoPath), restored: $0.hash == model.settlingStash?.stash.hash)
                        .transition(.opacity)
                }
                showAll(.stashed, count: stashes.count)
            }
        }
    }

    @ViewBuilder private func deleted(_ paths: [String]) -> some View {
        if !paths.isEmpty {
            MenuList(title: "Deleted", count: paths.count) {} rows: {
                ForEach(paths, id: \.self) { DeletedRow(path: $0) }
            }
        }
    }

    @ViewBuilder private func showAll(_ section: MenuSection, count: Int) -> some View {
        if let title = SectionCap.showAll(count: count, expanded: expanded.contains(section)) {
            Button { expanded.insert(section) } label: {
                HStack(spacing: 5) {
                    Text(title).text(.small, .medium, Palette.ink2)
                    GlyphIcon(.down).foregroundStyle(Palette.ink3)
                }
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .padding(.horizontal, Metric.menuInset)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// A name, what there is to know about it, and what can be done with it on the right.
private struct MenuRow<Trailing: View>: View {
    let name: Text
    var detail: Text?
    @ViewBuilder let trailing: (Bool) -> Trailing
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                name.text(.body, .medium).lineLimit(1).truncationMode(.middle)
                if let detail { detail.text(.small, .regular, Palette.ink2).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
            }
            .layoutPriority(detail == nil ? 0 : 1)
            Spacer(minLength: 8)
            trailing(hovering)
        }
        .padding(.horizontal, Metric.rowInset)
        .padding(.vertical, detail == nil ? 0 : 4)
        .frame(minHeight: detail == nil ? Metric.row : Metric.twoLineRow)
        .background(RoundedRectangle(cornerRadius: Metric.rowRadius).fill(hovering ? Palette.hover : .clear))
        .contentShape(Rectangle())
        .padding(.horizontal, Metric.rowInset)
        .onHover { hovering = $0 }
    }
}

private struct AttentionRow: View {
    let status: RepoStatus
    let folderHint: String?

    var body: some View {
        MenuRow(name: RepoLabel.text(status.name, hint: folderHint), detail: Text(detail)) { hovering in
            // Kept in layout, so pointing at a row never rewraps its reason.
            RowActions(path: status.path).opacity(hovering ? 1 : 0)
        }
        .menuRowActions(MenuRowAction.attention(status.outcome), path: status.path)
    }

    private var detail: String {
        let reason = MenuListCopy.reason(status.outcome)
        return FailingSince.text(status, now: Date()).map { "\(reason)\n\($0)" } ?? reason
    }
}

private struct DeletedRow: View {
    @EnvironmentObject private var model: AppModel
    let path: String

    var body: some View {
        MenuRow(name: Text(URL(fileURLWithPath: path).lastPathComponent), detail: Text(MenuListCopy.removed(from: path))) { _ in
            HStack(spacing: 12) {
                TextButton(title: "Exclude") { model.exclude(path: path) }
                TextButton(title: "Clone again") { model.recloneDeleted(path: path) }
            }
        }
    }
}

private struct RepoRow: View {
    @EnvironmentObject private var model: AppModel
    let repo: RepoLive
    let folderHint: String?
    let item: BackToMainItem?

    var body: some View {
        let moving = model.movingPaths.contains(repo.path)
        MenuRow(name: RepoLabel.text(repo.name, hint: folderHint)) { hovering in
            if moving {
                ProgressView().controlSize(.mini)
            } else if hovering {
                hoverActions
            } else {
                BranchLabel(name: repo.branch, isDefault: repo.branch == repo.defaultBranch)
            }
        }
        .menuRowActions(MenuRowAction.offMain(item), path: repo.path)
    }

    @ViewBuilder private var hoverActions: some View {
        switch item?.status {
        case .ready?, .needsChoice?:
            TextButton(title: BackToMainLabel.row(defaultBranch: repo.defaultBranch), truncates: true) { model.backToMain(path: repo.path) }
                .disabled(model.isSyncing || model.isActing)
                .help(MenuListCopy.disabledHelp(syncing: model.isSyncing, acting: model.isActing))
        case .blocked(let reason)?:
            Text(reason).text(.small, .regular, Palette.ink2).lineLimit(1).truncationMode(.tail).help(reason)
            RowActions(path: repo.path)
        case .onDefault?, nil:
            RowActions(path: repo.path)
        }
    }
}

private struct WorktreeRow: View {
    @EnvironmentObject private var model: AppModel
    let tree: Worktree
    let repoPath: String
    let isLast: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(tree.branch).font(.uiMono).foregroundStyle(Palette.ink2).lineLimit(1).truncationMode(.middle)
            if tree.showsFolder {
                Text(tree.folderName).text(.small, .regular, Palette.ink3).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if hovering {
                RowActions(path: tree.path)
                GlyphButton(glyph: .trash, help: MenuListCopy.help("Remove worktree", syncing: model.isSyncing, acting: model.isActing)) {
                    model.pane = .removeWorktree(WorktreeKey(repoPath: repoPath, path: tree.path))
                }
                .disabled(model.isSyncing || model.isActing)
            }
        }
        .padding(.leading, 33)
        .padding(.trailing, Metric.menuInset)
        .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Metric.rowRadius).fill(hovering ? Palette.hover : .clear).padding(.leading, 26).padding(.trailing, Metric.rowInset))
        .background(alignment: .leading) { Rail(isLast: isLast).stroke(Palette.edge, lineWidth: 1).frame(width: 30) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(tree.path)
        .menuRowActions(MenuRowAction.worktree(repoPath: repoPath), path: tree.path)
    }
}

private struct Rail: Shape {
    let isLast: Bool

    // On half points, so the 1 point line fills whole pixels.
    func path(in rect: CGRect) -> Path {
        let x: CGFloat = 20.5, middle = rect.midY.rounded(.down) + 0.5
        return Path { path in
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: isLast ? middle : rect.maxY))
            path.move(to: CGPoint(x: x, y: middle))
            path.addLine(to: CGPoint(x: x + 7, y: middle))
        }
    }
}

private struct StashRow: View {
    @EnvironmentObject private var model: AppModel
    let stash: RepoSyncStash
    let folderHint: String?
    let restored: Bool

    var body: some View {
        MenuRow(name: RepoLabel.text(stash.repoName, hint: folderHint), detail: Text(detail)) { _ in
            // The button stays in layout, hidden, so the check leaves the row exactly as tall and wide.
            TextButton(title: "Restore") { model.pane = .restore(hash: stash.hash) }
                .disabled(model.isSyncing || model.isActing)
                .help(MenuListCopy.disabledHelp(syncing: model.isSyncing, acting: model.isActing))
                .opacity(restored ? 0 : 1)
                .allowsHitTesting(!restored)
                .accessibilityHidden(restored)
                .overlay(alignment: .trailing) {
                    if restored { GlyphIcon(.check).foregroundStyle(Palette.success).accessibilityHidden(false).accessibilityLabel("Restored") }
                }
        }
    }

    private var detail: String {
        if case .waiting(let folder) = model.restoreModes[stash.hash] { return ActionPaneCopy.waitingRow(folder: folder) }
        let age = RelativeTime.ago(stash.created, now: Date()).lowercased()
        return "\(ActionPaneCopy.fileCount(stash.files.count)), \(stash.branch ?? "detached"), \(age)"
    }
}

private struct RowActions: View {
    @EnvironmentObject private var model: AppModel
    let path: String

    var body: some View {
        HStack(spacing: 2) {
            GlyphButton(glyph: .terminal, help: "Open in Terminal") { model.openInTerminal(path) }
            GlyphButton(glyph: .folder, help: "Show in Finder") { model.showInFinder(path) }
        }
    }
}

// MARK: Tips and footer

// Things worth a look when there's time, after everything that needs doing.
private struct Tips: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let branches = BranchCopy.menuRow(model.deletableBranches.count)
        let localWork = LocalWorkCopy.menuRow(model.staleLocalBranches())
        if branches != nil || localWork != nil {
            VStack(spacing: 0) {
                if let branches { tip(branches, scope: .branches) }
                if let localWork { tip(localWork, scope: .localWork) }
            }
            .padding(.vertical, 4)
            .menuBlock()
        }
    }

    private func tip(_ text: String, scope: RepoScope) -> some View {
        HStack(spacing: 8) {
            Text(text).text(.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            TextButton(title: "Review") { ReposWindow.open(scope, model: model) }.accessibilityLabel("Review \(text)")
        }
        .padding(.vertical, 4)
        .frame(minHeight: 30)
        .padding(.horizontal, Metric.menuInset)
    }
}

private struct UpdateOffer: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let update = model.availableUpdate {
            UpdateRow(
                version: update.version, installing: model.isInstallingUpdate, failed: model.updateFailed,
                install: { model.installUpdate() }, showNotes: { model.openReleaseNotes() }
            )
        }
    }
}

private struct UpdateRow: View {
    let version: Version
    let installing: Bool
    let failed: Bool
    let install: () -> Void
    let showNotes: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if failed && !installing { GlyphIcon(.warning).foregroundStyle(Palette.failure) }
            Text(UpdateCopy.title(version: version, installing: installing, failed: failed)).text(.body).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if !installing {
                if !failed { TextButton(title: UpdateCopy.notes, action: showNotes) }
                TextButton(title: UpdateCopy.button(failed: failed), action: install)
            }
        }
        .padding(.vertical, 5)
        .frame(minHeight: 36)
        .padding(.horizontal, Metric.menuInset)
        .menuBlock()
    }
}

private struct Footer: View {
    @EnvironmentObject private var model: AppModel
    @State private var hoveringAll = false

    var body: some View {
        HStack(spacing: 2) {
            Button { ReposWindow.open(.all, model: model) } label: {
                HStack(spacing: 6) {
                    GlyphIcon(.repos).foregroundStyle(Palette.ink2)
                    Text("All repos").text(.body, .medium)
                }
                .padding(.horizontal, Metric.rowInset)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: Radius.m).fill(hoveringAll ? Palette.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringAll = $0 }
            .shortcut(MenuListCopy.allReposShortcut, name: "All repos")
            Spacer(minLength: 8)
            GlyphButton(glyph: .history, help: MenuListCopy.historyShortcut.help("History"), width: 28, height: 26) { ReposWindow.open(.history, model: model) }
                .shortcut(MenuListCopy.historyShortcut, name: "History")
            GlyphButton(glyph: .settings, help: MenuListCopy.settingsShortcut.help("Settings"), width: 28, height: 26) { ReposWindow.open(.settings, model: model) }
                .shortcut(MenuListCopy.settingsShortcut, name: "Settings")
            MoreMenu()
        }
        .padding(.horizontal, Metric.rowInset)
        .frame(height: Metric.menuFooter)
        .background(Palette.band)
        .background(QuitShortcut())
        .menuBlock()
    }
}

private struct MoreMenu: View {
    @EnvironmentObject private var model: AppModel
    @State private var hovering = false

    var body: some View {
        Menu {
            if model.mode.checksForUpdates {
                Button(AppSettingsCopy.checkForUpdates) {
                    model.checkForUpdateNow()
                    ReposWindow.open(.settings, model: model)
                }
                .disabled(model.updateCheck == .checking || model.isInstallingUpdate)
            }
            if model.activePause(at: Date()) != nil {
                Button(SyncHoldCopy.resumeMenu) { model.resumeSyncing() }
            } else {
                Menu(SyncHoldCopy.pauseMenu) {
                    Button(SyncHoldCopy.oneHour) { model.pauseSyncing(.oneHour(from: Date())) }
                    Button(SyncHoldCopy.tomorrow) { model.pauseSyncing(.tomorrowMorning(from: Date(), calendar: .current)) }
                    Button(SyncHoldCopy.untilResumed) { model.pauseSyncing(.untilResumed) }
                }
            }
            Button(HistoryCopy.openLog) { model.openLog() }
            Divider()
            Button("Quit Repo Sync") { NSApp.terminate(nil) }
        } label: {
            GlyphIcon(.more)
                .foregroundStyle(hovering ? Palette.ink : Palette.ink2)
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: Radius.s).fill(hovering ? Palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help("More")
        .accessibilityLabel("More")
    }
}

// A shortcut inside a closed menu isn't heard, so Quit's sits on a button that never shows.
private struct QuitShortcut: View {
    var body: some View {
        Button("Quit Repo Sync") { NSApp.terminate(nil) }
            .keyboardShortcut(MenuListCopy.quitShortcut.keyEquivalent, modifiers: .command)
            .opacity(0)
            .accessibilityHidden(true)
    }
}

private extension View {
    func shortcut(_ shortcut: MenuShortcut, name: String) -> some View {
        keyboardShortcut(shortcut.keyEquivalent, modifiers: .command).help(shortcut.help(name)).accessibilityLabel(name)
    }
}

// Setup was closed before it saved anything, so the menu sends the person back to it.
struct FinishSetupPane: View {
    var body: some View {
        VStack(spacing: 0) {
            FinishSetupPrompt()
            UpdateOffer()
            Footer()
        }
    }
}

private struct FinishSetupPrompt: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Finish setting up").text(.title, .semibold).padding(.bottom, 2)
            Text("Pick the organizations to sync and where they go.").text(.small, .regular, Palette.ink2).padding(.bottom, 12)
            Button("Open setup") {
                PanelControl.close()
                OnboardingWindow.show(model: model, start: .welcome)
            }
            .buttonStyle(.pill(.primary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Metric.menuInset)
    }
}

// MARK: Shared pieces

struct CopyableCommand: View {
    private static let copiedSeconds: UInt64 = 2

    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 12) {
            Text(command).font(.uiMono).foregroundStyle(Palette.ink).lineLimit(1).textSelection(.enabled)
            TextButton(title: copied ? "Copied" : "Copy") { copy() }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: Radius.m).fill(Palette.band))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Palette.line, lineWidth: 1))
        .fixedSize()
    }

    private func copy() {
        Clipboard.copy(command)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.copiedSeconds * 1_000_000_000)
            copied = false
        }
    }
}
