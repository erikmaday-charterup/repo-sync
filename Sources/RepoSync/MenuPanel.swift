import SwiftUI

struct MenuPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            switch model.pane {
            case .main: MainPane()
            case .history: HistoryPane()
            case .run(let id): RunDetailPane(id: id)
            case .settings: SettingsPane()
            case .moveRepos(let org): MoveReposPane(org: org)
            case .backToMainAll: AllBackToMainPane()
            case .backToMainOne(let path): BackToMainPane(path: path)
            case .restore(let hash): RestorePane(hash: hash)
            case .deleteStash(let hash): DeleteStashPane(hash: hash)
            case .removeWorktree(let key): RemoveWorktreePane(key: key)
            }
        }
        .modifier(MenuPanelFrame())
    }
}

struct MenuPanelFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.top, 14)
            .padding(.bottom, 8)
            .frame(width: 360)
    }
}

// The main pane fits the screen it opens on: the lists scroll, and the header and footer stay in view.
enum PanelHeight {
    // The popover's arrow and a gap above the bottom of the screen.
    static let screenMargin: CGFloat = 24
    static let minimumList: CGFloat = 120
    // MenuPanelFrame's top and bottom padding.
    static let framePadding: CGFloat = 22

    // From the bottom of the menu bar button down to the bottom of the usable screen, so a hidden menu bar or the Dock don't count.
    static func limit(buttonBottom: CGFloat, screenBottom: CGFloat) -> CGFloat {
        buttonBottom - screenBottom - screenMargin
    }

    // nil when nothing limits the panel, so the lists don't scroll.
    static func listCap(limit: CGFloat?, fixed: CGFloat) -> CGFloat? {
        limit.map { max(minimumList, $0 - fixed) }
    }
}

// Stashed and Off main show their first rows, then a link to the rest; what needs the person is never capped.
enum SectionCap {
    static let rows = 5
    static let capped: Set<MenuSection> = [.stashed, .offMain]

    static func shown(count: Int, expanded: Bool) -> Int {
        expanded ? count : min(count, rows)
    }

    static func showAll(count: Int, expanded: Bool) -> String? {
        expanded || count <= rows ? nil : "Show all \(count)"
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
}

private struct MainPane: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.panelHeightLimit) private var heightLimit
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    var body: some View {
        ScrollViewReader { scroller in
            VStack(alignment: .leading, spacing: 0) {
                if !model.hasSources {
                    FinishSetupPrompt()
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ProblemSummaryLine {
                            withAnimation(.easeOut(duration: 0.25)) { scroller.scrollTo(MenuNotices.problemsID, anchor: .top) }
                        }
                        AccessBanner()
                        SyncHeader()
                        ResultLine()
                    }
                    .readingHeight { headerHeight = $0 }
                    lists
                }
                VStack(alignment: .leading, spacing: 0) {
                    Hairline()
                    Footer()
                }
                .readingHeight { footerHeight = $0 }
            }
        }
    }

    // The notices scroll with the lists, so however many show, the footer stays on screen.
    @ViewBuilder private var lists: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            MenuNotices()
            RepoLists()
        }
        .animation(.easeOut(duration: 0.2), value: model.offDefault.map(\.id))
        if let cap = PanelHeight.listCap(limit: heightLimit, fixed: headerHeight + footerHeight + PanelHeight.framePadding) {
            FittedScroll(maxHeight: cap) { content }
        } else {
            content
        }
    }
}

// MARK: Header

private struct SyncHeader: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let state = model.statusLineState
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    StatusDot(color: dotColor(StatusLine.tone(state)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(StatusLine.headline(state, now: context.date)).font(.rs(.callout, weight: .medium))
                        Text(StatusLine.detail(state, now: context.date)).font(.rs(.body)).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .monospacedDigit()
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    SyncButton()
                }
                if model.isSyncing {
                    SyncProgress(
                        done: model.progress.done, total: model.progress.total,
                        stop: model.canStopCloning ? { model.stopCloning() } : nil
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private func dotColor(_ tone: StatusLine.Tone) -> Color {
        switch tone {
        case .success: return Palette.success
        case .active: return Palette.accent
        case .failure: return Palette.failure
        case .attention: return Palette.attention
        case .neutral: return Palette.quiet
        }
    }
}

extension AppModel {
    var shownStashes: [RepoSyncStash] { StashSettling.rows(stashes, settling: settlingStash) }

    // Repos left alone on purpose, such as one with local changes, aren't problems.
    var showsProblem: Bool {
        hasFailure || accessGuidance != nil || !menuNoticeItems.isEmpty || (actionResult != nil && actionResultFailed)
    }
}

private extension AppModel {
    var restingLineState: RestingLine.State {
        let syncedRepos: [RepoRef] = repos.filter { !$0.excluded }
        let statusKeys = Set(statuses.map { RepoPaths.key($0.path) })
        return RestingLine.State(
            repoCount: syncedRepos.count, outcomes: statuses.map(\.outcome),
            unsyncedCount: syncedRepos.filter { !statusKeys.contains(RepoPaths.key($0.url.path)) }.count,
            liveLoaded: liveLoaded,
            lastRunClean: history.first.map { $0.stopped == nil && !$0.stoppedCloning && $0.failed.isEmpty && $0.skipped.isEmpty } ?? true,
            hasProblemNotices: !menuNoticeItems.isEmpty,
            hasCalmNotices: AccessGuidance.goneNotice(goneOrganizations) != nil || showsCloneHoldNote,
            hasAccessBanner: accessGuidance != nil,
            hasResult: actionResult != nil,
            hasOffMain: live.contains { $0.branch != $0.defaultBranch },
            hasStashes: !shownStashes.isEmpty,
            hasWorktrees: live.contains { !$0.worktrees.isEmpty },
            hasAttention: !notPulledRows.isEmpty,
            hasDeleted: !pendingDeletionPaths.isEmpty,
            isBusy: isSyncing || isCloning || isActing,
            isReachable: reachability == .reachable
        )
    }

    var statusLineState: StatusLine.State {
        StatusLine.State(
            isSyncing: isSyncing, isCloning: isCloning, isStoppingClones: isCloning && cloneActivity.stopped,
            done: progress.done, total: progress.total, resting: RestingLine.text(restingLineState), hasProblem: showsProblem,
            access: access, reachability: reachability, overHTTPS: accessCheckedOverHTTPS,
            lastSync: lastSync, nextSync: nextSync
        )
    }
}

private struct SyncButton: View {
    @EnvironmentObject private var model: AppModel
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pulses: Bool {
        if #available(macOS 14, *) { return !reduceMotion }
        return false
    }

    var body: some View {
        Button {
            model.syncNow()
        } label: {
            ZStack {
                if model.isSyncing && !pulses {
                    ProgressView().controlSize(.mini).statusCrossfade()
                } else {
                    Image(systemName: model.isSyncing ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                        .symbolRenderingMode(.hierarchical)
                        .font(.rs(.body, weight: .medium))
                        .foregroundStyle(hovering && !model.isSyncing ? .primary : .secondary)
                        .symbolReplace()
                        .pulsing(model.isSyncing && pulses)
                        .statusCrossfade()
                }
            }
            .animatingStatus(on: model.isSyncing)
            .frame(width: Size.control, height: Size.control)
            .background(RoundedRectangle(cornerRadius: Radius.control).fill(hovering && !model.isSyncing ? Surface.controlHover : .clear))
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Surface.controlBorder, lineWidth: Surface.borderWidth))
            .contentShape(RoundedRectangle(cornerRadius: Radius.control))
        }
        .buttonStyle(.plain)
        .help(model.isSyncing ? "Syncing" : "Sync now (⌘R)")
        .accessibilityLabel(model.isSyncing ? "Syncing" : "Sync now")
        .keyboardShortcut("r", modifiers: .command)
        .onHover { hovering = $0 }
    }
}

// The count it stands for reads in the status line above it.
private struct SyncProgress: View {
    let done: Int
    let total: Int
    var stop: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            ProgressBar(fraction: total == 0 ? nil : Double(done) / Double(total))
            if let stop {
                TextButton(title: StoppedCloningCopy.stop, action: stop)
                    .help(StoppedCloningCopy.stopHelp)
                    .padding(.trailing, -6)
            }
        }
    }
}

// What keeps Repo Sync from syncing, above the sync line, since it's the one thing to fix first.
private struct AccessBanner: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let guidance = model.accessGuidance {
            let stopped = guidance.syncStopped && !guidance.isQuiet
            BannerBox(stopped: stopped) {
                if guidance.command == nil && !guidance.offersSetup {
                    ProblemNote(text: guidance.message, warning: stopped, action: guidance.action)
                } else if stopped {
                    WarningText(text: guidance.message, tone: .failure)
                } else {
                    Text(guidance.message).font(.rs(.body)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                }
                if guidance.command != nil || guidance.offersSetup {
                    HStack(spacing: 8) {
                        if let command = guidance.command { CopyableCommand(command: command) }
                        if guidance.offersSetup {
                            Button("Open setup") { OnboardingWindow.openSetup(model: model) }
                                .controlSize(.small)
                                .fixedSize()
                        }
                    }
                }
                if (guidance.command != nil || guidance.offersSetup), let action = guidance.action { ProblemButton(action: action) }
            }
        }
    }
}

// One line at the top of the panel naming the red notices, which can sit below the fold; clicking it scrolls to them.
private struct ProblemSummaryLine: View {
    @EnvironmentObject private var model: AppModel
    let showProblems: () -> Void
    @State private var hovering = false

    var body: some View {
        if let summary = model.problemSummary {
            Button(action: showProblems) {
                // WarningText's look, held to one line so it never pushes the stats down.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    FailureMark(tone: .failure)
                    Text(summary).font(.rs(.body)).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.rs(.micro, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: Radius.m).fill(Color.primary.opacity(hovering ? 0.06 : 0)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(ProblemSummary.help)
            .accessibilityHint(ProblemSummary.help)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
    }
}

// The parts of what's configured that aren't syncing or cloning, at the top of the lists.
private struct MenuNotices: View {
    static let problemsID = "menu-problems"
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if !model.menuNoticeItems.isEmpty {
            BannerBox(stopped: true) {
                ForEach(model.menuNoticeItems, id: \.self) { notice in
                    ProblemNote(text: notice.message, warning: true, action: notice.action)
                }
            }
            .id(Self.problemsID)
        }
        if let gone = AccessGuidance.goneNotice(model.goneOrganizations) {
            BannerBox(stopped: false) {
                Text(gone).font(.rs(.body)).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if model.showsCloneHoldNote {
            BannerBox(stopped: false) {
                Text(CloneHoldCopy.note(owners: model.heldCloneOwners)).font(.rs(.body)).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
                TextButton(title: CloneHoldCopy.chooseRepos) {
                    PanelControl.close()
                    OnboardingWindow.show(model: model, start: .repos, choosing: model.heldCloneOwners)
                }
                .padding(.leading, -6)
            }
        }
    }
}

// The action trails the text on one line when both fit, and sits below it otherwise.
private struct ProblemNote: View {
    let text: String
    let warning: Bool
    let action: ProblemAction?

    var body: some View {
        if let action {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    message
                    Spacer(minLength: 8)
                    ProblemButton(action: action, inline: true)
                }
                VStack(alignment: .leading, spacing: 7) {
                    message
                    ProblemButton(action: action)
                }
            }
        } else {
            message
        }
    }

    @ViewBuilder private var message: some View {
        if warning {
            WarningText(text: text, tone: .failure)
        } else {
            Text(text).font(.rs(.body)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// Left-aligned with the text above, since a text button carries its own padding.
private struct ProblemButton: View {
    @EnvironmentObject private var model: AppModel
    let action: ProblemAction
    var inline = false

    var body: some View {
        TextButton(title: action.title) {
            action.perform(showSettings: { model.pane = .settings }, open: { NSWorkspace.shared.open($0) })
        }
        .padding(.leading, inline ? 0 : -6)
        .padding(.trailing, inline ? -6 : 0)
    }
}

private struct BannerBox<Content: View>: View {
    let stopped: Bool
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .card(problem: stopped)
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
    }
}

private struct Card: ViewModifier {
    let problem: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.l)
        content
            .background(shape.fill(problem ? Palette.failure.opacity(Surface.problemCard) : Surface.card))
            .overlay(shape.strokeBorder(problem ? Palette.failure.opacity(Surface.problemCardBorder) : Surface.cardBorder, lineWidth: Surface.borderWidth))
    }
}

private extension View {
    func card(problem: Bool = false) -> some View {
        modifier(Card(problem: problem))
    }
}

// MARK: Lists

enum BackToMainLabel {
    static func row(defaultBranch: String) -> String {
        "Back to \(defaultBranch)"
    }

    static func one(name: String, defaultBranch: String) -> String {
        "\(name) back to \(defaultBranch)"
    }

    static func all(count: Int, defaultBranches: [String]) -> String {
        "All \(count) back to \(sharedName(defaultBranches))"
    }

    struct SectionLink: Equatable {
        let title: String
        // The one repo the link moves, which goes straight to it as its row's button does.
        let onlyPath: String?
    }

    // The section's visible way in, from one repo that can go back.
    static func sectionLink(_ plan: BackToMainPlan?) -> SectionLink? {
        let eligible = plan.map { $0.ready + $0.needsChoice } ?? []
        guard let first = eligible.first else { return nil }
        guard eligible.count > 1 else { return SectionLink(title: one(name: first.name, defaultBranch: first.defaultBranch), onlyPath: first.path) }
        return SectionLink(title: all(count: eligible.count, defaultBranches: eligible.map(\.defaultBranch)), onlyPath: nil)
    }

    static func paneTitle(defaultBranches: [String]) -> String {
        "All back to \(sharedName(defaultBranches))"
    }

    static func lead(defaultBranches: [String]) -> String {
        "Each repo's folder goes back to \(sharedName(defaultBranches)) and gets pulled. Worktrees stay as they are."
    }

    static func unpushedNote(_ branches: Int) -> String? {
        switch branches {
        case ..<1: return nil
        case 1: return "1 of these branches has commits that aren't on GitHub. They stay on that branch."
        default: return "\(branches) of these branches have commits that aren't on GitHub. They stay on those branches."
        }
    }

    static func offTitle(defaultBranches: [String]) -> String {
        "Off \(sharedName(defaultBranches))"
    }

    static func sharedName(_ defaultBranches: [String]) -> String {
        let distinct = Set(defaultBranches)
        return distinct.count == 1 ? distinct.first ?? "main" : "the default branch"
    }
}

enum MenuListCopy {
    static let nothingTicked = "Nothing is set to sync. Tick an organization in Settings."

    static func allCurrent(defaultBranches: [String]) -> String {
        "Every repo is on \(BackToMainLabel.sharedName(defaultBranches)) and up to date"
    }

    static func noRepos(folders: [String]) -> String {
        switch folders.count {
        case 0: return nothingTicked
        case 1: return "No GitHub repos found in \(RepoPaths.normalized(folders[0]).abbreviatingHome)"
        default: return "No GitHub repos found in your folders"
        }
    }

    static func removed(from path: String) -> String {
        "is gone from \(RepoPaths.folder(of: path).abbreviatingHome)."
    }

    static let allReposShortcut = MenuShortcut(key: "o")
    static let historyShortcut = MenuShortcut(key: "l")
    static let settingsShortcut = MenuShortcut(key: ",")
    static let quitShortcut = MenuShortcut(key: "q")

    static let availableAfterSync = "Available when the sync finishes"
    static let availableAfterAction = "Available when the current action finishes"

    static func disabledHelp(syncing: Bool, acting: Bool) -> String {
        if syncing { return availableAfterSync }
        return acting ? availableAfterAction : ""
    }

    static func help(_ idle: String, syncing: Bool, acting: Bool) -> String {
        let busy = disabledHelp(syncing: syncing, acting: acting)
        return busy.isEmpty ? idle : busy
    }

    // A pull that couldn't reach GitHub is tried again by the next sync, which the stored reason doesn't say.
    static func attentionReason(_ reason: String) -> String {
        reason == SyncEngine.unreachableReason ? "\(reason). It tries again on the next sync." : reason
    }
}

// One calm line for when nothing in the panel needs the person and the last sync left every repo current or pulled.
enum RestingLine {
    struct State {
        var repoCount = 0
        var outcomes: [RepoOutcome] = []
        var unsyncedCount = 0
        var liveLoaded = true
        var lastRunClean = true
        var hasProblemNotices = false
        var hasCalmNotices = false
        var hasAccessBanner = false
        var hasResult = false
        var hasOffMain = false
        var hasStashes = false
        var hasWorktrees = false
        var hasAttention = false
        var hasDeleted = false
        var isBusy = false
        var isReachable = true
    }

    static func text(_ state: State) -> String? {
        guard state.repoCount > 0, !state.outcomes.isEmpty, state.unsyncedCount == 0, state.liveLoaded, state.lastRunClean else { return nil }
        let quiet = !(state.hasProblemNotices || state.hasCalmNotices || state.hasAccessBanner || state.hasResult || state.hasOffMain
            || state.hasStashes || state.hasWorktrees || state.hasAttention || state.hasDeleted || state.isBusy) && state.isReachable
        guard quiet, state.outcomes.allSatisfy({ !$0.needsAttention }) else { return nil }
        return state.repoCount == 1 ? "Your repo is up to date." : "All \(state.repoCount) repos are up to date."
    }
}

// What needs the person comes first; what's parked comes after.
enum MenuSection: Hashable {
    case notPulled, deleted, stashed, offMain

    static let order: [MenuSection] = [.notPulled, .deleted, .stashed, .offMain]

    // Restore and the other row actions keep working when access fails, so only the sections that depend on it fade.
    var dimsWhenAccessRefused: Bool {
        self == .notPulled || self == .offMain
    }
}

// A row's hover icons, also in its right-click menu and as VoiceOver actions, so neither the pointer nor sight is needed to reach them.
enum MenuRowAction: Equatable {
    case backToMain(defaultBranch: String)
    case openInTerminal
    case showInFinder
    case removeWorktree(repoPath: String)
    case exclude
    case openInEditor(name: String)
    case openOnGitHub

    // The other ways to open a folder sit right after Finder, wherever the row offers it.
    static func withOpeners(_ actions: [MenuRowAction], editor: String?) -> [MenuRowAction] {
        guard let finder = actions.firstIndex(of: .showInFinder) else { return actions }
        var all = actions
        all.insert(contentsOf: (editor.map { [.openInEditor(name: $0)] } ?? []) + [.openOnGitHub], at: finder + 1)
        return all
    }

    // A repo that failed can be left out for good; one that is only waiting on the person can't.
    static func attention(_ outcome: RepoOutcome) -> [MenuRowAction] {
        if case .failed = outcome { return notPulled + [.exclude] }
        return notPulled
    }

    static let notPulled: [MenuRowAction] = [.openInTerminal, .showInFinder]
    static func worktree(repoPath: String) -> [MenuRowAction] {
        [.openInTerminal, .showInFinder, .removeWorktree(repoPath: repoPath)]
    }

    static func offMain(_ item: BackToMainItem?) -> [MenuRowAction] {
        switch item?.status {
        case .ready?, .needsChoice?: return [.backToMain(defaultBranch: item?.defaultBranch ?? "main")] + notPulled
        default: return notPulled
        }
    }

    var title: String {
        switch self {
        case .backToMain(let defaultBranch): return BackToMainLabel.row(defaultBranch: defaultBranch)
        case .openInTerminal: return "Open in Terminal"
        case .showInFinder: return "Show in Finder"
        case .removeWorktree: return "Remove worktree…"
        case .exclude: return "Exclude"
        case .openInEditor(let name): return "Open in \(name)"
        case .openOnGitHub: return "Open on GitHub"
        }
    }

    // Changing a repo waits for a sync or another action to finish; opening it never does.
    var waitsForIdle: Bool {
        switch self {
        case .backToMain, .removeWorktree: return true
        case .openInTerminal, .showInFinder, .exclude, .openInEditor, .openOnGitHub: return false
        }
    }

    @MainActor func perform(on path: String, model: AppModel) {
        switch self {
        case .backToMain: model.backToMain(path: path)
        case .openInTerminal: model.openInTerminal(path)
        case .showInFinder: model.showInFinder(path)
        case .removeWorktree(let repoPath): model.pane = .removeWorktree(WorktreeKey(repoPath: repoPath, path: path))
        case .exclude: model.exclude(path: path)
        case .openInEditor: model.openInEditor(path)
        case .openOnGitHub: model.openOnGitHub(path)
        }
    }
}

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

private struct RepoLists: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.panelClosings) private var closings
    @State private var expanded: Set<MenuSection> = []

    @ViewBuilder private func showAll(_ section: MenuSection, count: Int) -> some View {
        if let title = SectionCap.showAll(count: count, expanded: expanded.contains(section)) {
            TextButton(title: title) { expanded.insert(section) }
                .padding(.horizontal, 10)
                .padding(.top, 2)
        }
    }

    var body: some View {
        let attention = model.notPulledRows
        let offDefault = model.offDefault
        let deleted = model.pendingDeletionPaths
        let stashes = model.shownStashes
        let plan = model.backToMainPlan
        let items = Dictionary((plan.map { $0.ready + $0.needsChoice + $0.blocked } ?? []).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let hints = model.folderHints

        ForEach(MenuSection.order, id: \.self) { section in
            Group { switch section {
            case .notPulled:
                if !attention.isEmpty {
                    SectionLabel("Not pulled")
                    ForEach(attention) { row in
                        switch row {
                        case .repo(let status): AttentionRow(status: status, folderHint: hints.hint(for: status.path))
                        case .org(let owner, let count, let reason): BlockedOrgRow(owner: owner, count: count, reason: reason)
                        }
                    }
                }
            case .deleted:
                if !deleted.isEmpty {
                    SectionLabel("Deleted")
                    ForEach(deleted, id: \.self) { DeletedRow(path: $0) }
                }
            case .stashed:
                if !stashes.isEmpty {
                    SectionLabel("Stashed")
                    ForEach(stashes.prefix(SectionCap.shown(count: stashes.count, expanded: expanded.contains(.stashed)))) {
                        StashRow(stash: $0, folderHint: hints.hint(for: $0.repoPath), restored: $0.hash == model.settlingStash?.stash.hash)
                            .transition(.opacity)
                    }
                    showAll(.stashed, count: stashes.count)
                }
            case .offMain:
                if !offDefault.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionLabel(BackToMainLabel.offTitle(defaultBranches: offDefault.map(\.defaultBranch))) {
                            if let link = BackToMainLabel.sectionLink(plan) {
                                TextButton(title: link.title, truncates: true) {
                                    if let path = link.onlyPath { model.backToMain(path: path) } else { model.openBackToMainAll() }
                                }
                                .disabled(model.isSyncing || model.isActing)
                                .help(MenuListCopy.disabledHelp(syncing: model.isSyncing, acting: model.isActing))
                                .padding(.trailing, -6)
                            }
                        }
                        ForEach(offDefault.prefix(SectionCap.shown(count: offDefault.count, expanded: expanded.contains(.offMain)))) { repo in
                            VStack(alignment: .leading, spacing: 0) {
                                RepoRow(name: repo.name, folderHint: hints.hint(for: repo.path), path: repo.path, branch: repo.branch, item: items[repo.path])
                                ForEach(Array(repo.worktrees.enumerated()), id: \.element.id) { index, tree in
                                    WorktreeRow(tree: tree, repoPath: repo.path, isLast: index == repo.worktrees.count - 1)
                                }
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        showAll(.offMain, count: offDefault.count)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            } }
            .opacity(model.accessRefused && section.dimsWhenAccessRefused ? 0.55 : 1)
        }
        .onChange(of: closings) { _ in expanded = [] }

        if attention.isEmpty && offDefault.isEmpty && deleted.isEmpty && model.repoCount > 0 && RestingLine.text(model.restingLineState) == nil {
            Text(MenuListCopy.allCurrent(defaultBranches: model.live.map(\.defaultBranch)))
                .font(.rs(.body))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 4)
        }

        if model.repoCount == 0 && !model.isSyncing && !model.folderMissing {
            Text(MenuListCopy.noRepos(folders: model.sources.folders))
                .font(.rs(.body))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 4)
        }
    }
}

struct SectionLabel<Trailing: View>: View {
    let text: String
    @ViewBuilder let trailing: Trailing

    init(_ text: String, @ViewBuilder trailing: () -> Trailing) {
        self.text = text
        self.trailing = trailing()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title
                Spacer(minLength: 8)
                trailing
            }
            VStack(alignment: .leading, spacing: 2) {
                title
                trailing.padding(.leading, -6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 3)
    }
}

extension SectionLabel {
    private var title: some View {
        Text(text).font(.rs(.caption, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).accessibilityAddTraits(.isHeader)
    }
}

extension SectionLabel where Trailing == EmptyView {
    init(_ text: String) {
        self.init(text) { EmptyView() }
    }
}

private struct StashRow: View {
    @EnvironmentObject private var model: AppModel
    let stash: RepoSyncStash
    let folderHint: String?
    let restored: Bool

    var body: some View {
        HoverRow(verticalPadding: 4) { _ in
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    RepoLabel.text(stash.repoName, hint: folderHint).font(.rs(.callout)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    // The button stays in layout, hidden, so the check leaves the row exactly as tall and wide.
                    TextButton(title: "Restore", quiet: true) { model.pane = .restore(hash: stash.hash) }
                        .disabled(model.isSyncing || model.isActing)
                        .help(MenuListCopy.disabledHelp(syncing: model.isSyncing, acting: model.isActing))
                        .opacity(restored ? 0 : 1)
                        .allowsHitTesting(!restored)
                        .accessibilityHidden(restored)
                        .overlay(alignment: .trailing) {
                            if restored {
                                Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.hierarchical)
                                    .font(.rs(.callout)).foregroundStyle(Palette.success).padding(.trailing, 6)
                                    .accessibilityLabel("Restored")
                            }
                        }
                }
                detail
                    .font(.rs(.body))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
        }
    }

    private var detail: Text {
        if case .waiting(let folder) = model.restoreModes[stash.hash] { return Text(ActionPaneCopy.waitingRow(folder: folder)) }
        let count = stash.files.count
        let rest = " · \(count) \(count == 1 ? "file" : "files") · \(RelativeTime.ago(stash.created, now: Date()).lowercased())"
        return Text(stash.branch ?? "detached").font(.rsMono(.body)) + Text(rest)
    }
}

private struct ResultLine: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let result = model.actionResult {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if model.actionResultFailed {
                    FailureMark()
                } else {
                    Image(systemName: "checkmark").symbolRenderingMode(.hierarchical).font(.rs(.caption, weight: .semibold)).foregroundStyle(Palette.success)
                }
                Text(LineBreaks.keepingNamesWhole(result))
                    .font(.rs(.body))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button { model.dismissActionResult() } label: {
                    Image(systemName: "xmark").font(.rs(.caption2)).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .card()
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
    }
}

// One line for an org whose repos all failed its access check; the Repos window still lists each repo.
private struct BlockedOrgRow: View {
    let owner: String
    let count: Int
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Circle().fill(Palette.failure).frame(width: 6, height: 6)
                RepoLabel.text(owner, hint: NotPulled.count(count)).font(.rs(.callout, weight: .medium)).lineLimit(1).truncationMode(.middle)
            }
            Text(reason).font(.rs(.body)).foregroundStyle(.secondary).padding(.leading, 14).lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AttentionRow: View {
    @EnvironmentObject private var model: AppModel
    let status: RepoStatus
    let folderHint: String?

    var body: some View {
        HoverRow(verticalPadding: 5) { hovering in
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                    RepoLabel.text(status.name, hint: folderHint).font(.rs(.callout, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    if hovering {
                        RowActions(path: status.path)
                    } else if let behind {
                        Text(behind).font(.rs(.body)).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: MenuRowMetrics.actionHeight)
                Text(reason)
                    .font(.rs(.body))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 14)
                    .lineLimit(3)
                if let since = FailingSince.text(status, now: Date()) {
                    Text(since).font(.rs(.body)).foregroundStyle(.tertiary).padding(.leading, 14)
                }
            }
        }
        .menuRowActions(MenuRowAction.attention(status.outcome), path: status.path)
    }

    private var dotColor: Color {
        if case .failed = status.outcome { return Palette.failure }
        return Palette.attention
    }

    private var behind: String? {
        if case .skipped(_, let count) = status.outcome, count > 0 { return "\(count) behind" }
        return nil
    }

    private var reason: String {
        switch status.outcome {
        case .skipped(let reason, _), .failed(let reason): return MenuListCopy.attentionReason(reason)
        default: return ""
        }
    }
}

private struct DeletedRow: View {
    @EnvironmentObject private var model: AppModel
    let path: String

    private var name: String { URL(fileURLWithPath: path).lastPathComponent }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(Palette.attention).frame(width: 6, height: 6)
                Text("\(Text(name).fontWeight(.medium).foregroundColor(.primary)) \(MenuListCopy.removed(from: path))")
                    .font(.rs(.callout))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                TextButton(title: "Clone again", quiet: true) { model.recloneDeleted(path: path) }
                TextButton(title: "Exclude", quiet: true) { model.exclude(path: path) }
            }
            .padding(.leading, 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
    }
}

private struct RepoRow: View {
    @EnvironmentObject private var model: AppModel
    let name: String
    let folderHint: String?
    let path: String
    let branch: String
    let item: BackToMainItem?

    var body: some View {
        let moving = model.movingPaths.contains(path)
        HoverRow(verticalPadding: 3) { hovering in
            HStack(spacing: 8) {
                RepoLabel.text(name, hint: folderHint).font(.rs(.callout)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Spacer(minLength: 8)
                if moving {
                    ProgressView().controlSize(.mini)
                }
                if hovering && !moving {
                    hoverActions
                } else {
                    Text(branch)
                        .font(.rsMono(.body))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(minHeight: MenuRowMetrics.actionHeight)
        }
        .menuRowActions(MenuRowAction.offMain(item), path: path)
    }

    @ViewBuilder private var hoverActions: some View {
        if let item {
            switch item.status {
            case .ready, .needsChoice:
                TextButton(title: BackToMainLabel.row(defaultBranch: item.defaultBranch), quiet: true, truncates: true) { model.backToMain(path: path) }
                    .disabled(model.isSyncing || model.isActing)
                    .help(MenuListCopy.disabledHelp(syncing: model.isSyncing, acting: model.isActing))
            case .blocked(let reason):
                Text(reason)
                    .font(.rs(.body))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(reason)
            case .onDefault:
                EmptyView()
            }
        }
        RowActions(path: path)
    }
}

private struct WorktreeRow: View {
    @EnvironmentObject private var model: AppModel
    let tree: Worktree
    let repoPath: String
    let isLast: Bool
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tree.branch).font(.rsMono(.body))
                if tree.showsFolder {
                    Text(tree.folderName).font(.rs(.body)).foregroundStyle(.tertiary)
                }
            }
            .lineLimit(1)
            .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if hovering {
                HStack(spacing: 4) {
                    RowActions(path: tree.path)
                    Color.clear.frame(width: 8, height: 1)
                    IconButton(symbol: "trash", help: MenuListCopy.help("Remove worktree", syncing: model.isSyncing, acting: model.isActing)) { model.pane = .removeWorktree(WorktreeKey(repoPath: repoPath, path: tree.path)) }
                        .disabled(model.isSyncing || model.isActing)
                }
            }
        }
        .padding(.leading, 36)
        .padding(.trailing, 16)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.m).fill(hovering ? Color.primary.opacity(0.05) : .clear).padding(.horizontal, 6))
        .background(alignment: .leading) {
            Rail(isLast: isLast)
                .stroke(Color.primary.opacity(0.22), lineWidth: 1)
                .frame(width: 34)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(tree.path)
        .menuRowActions(MenuRowAction.worktree(repoPath: repoPath), path: tree.path)
    }
}

private struct Rail: Shape {
    let isLast: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let x: CGFloat = 26.5
        path.move(to: CGPoint(x: x, y: rect.minY))
        path.addLine(to: CGPoint(x: x, y: isLast ? rect.midY : rect.maxY))
        path.move(to: CGPoint(x: x, y: rect.midY))
        path.addLine(to: CGPoint(x: x + 6, y: rect.midY))
        return path
    }
}

private struct RowActions: View {
    @EnvironmentObject private var model: AppModel
    let path: String

    var body: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "terminal", help: "Open in Terminal") { model.openInTerminal(path) }
            IconButton(symbol: "folder", help: "Show in Finder") { model.showInFinder(path) }
        }
    }
}

private struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.rs(.body))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 22, height: MenuRowMetrics.actionHeight)
                .background(RoundedRectangle(cornerRadius: Radius.xs).fill(hovering ? Color.primary.opacity(0.08) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hovering = $0 }
    }
}

enum MenuRowMetrics {
    // The tallest thing a row swaps in on hover, so resting and hovered rows are the same height.
    static let actionHeight: CGFloat = 18
}

enum TextButtonTint: Equatable {
    case accent, secondary, tertiary

    // Repeating row actions rest quiet and take the accent when pointed at or focused; disabled reads the same either way.
    static func resolve(quiet: Bool, enabled: Bool, active: Bool) -> TextButtonTint {
        if !enabled { return .tertiary }
        return quiet && !active ? .secondary : .accent
    }

    var style: AnyShapeStyle {
        switch self {
        case .accent: return AnyShapeStyle(Palette.accent)
        case .secondary: return AnyShapeStyle(.secondary)
        case .tertiary: return AnyShapeStyle(.tertiary)
        }
    }
}

struct TextButton: View {
    let title: String
    var quiet = false
    var truncates = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    init(title: String, quiet: Bool = false, truncates: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.quiet = quiet
        self.truncates = truncates
        self.action = action
    }

    var body: some View {
        let tint = TextButtonTint.resolve(quiet: quiet, enabled: isEnabled, active: hovering || isFocused)
        Button(action: action) {
            Text(title)
                .font(.rs(.body))
                // Disabled reads like the app's other unavailable text, which stays legible in dark mode.
                .foregroundStyle(tint.style)
                .lineLimit(1)
                // A title built from repo and branch names truncates instead of widening the panel past its edges.
                .fixedSize(horizontal: !truncates, vertical: false)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: Radius.s).fill(Palette.accent.opacity((hovering || isFocused) && isEnabled ? 0.10 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .layoutPriority(truncates ? 1 : 0)
        .focused($isFocused)
        .onHover { hovering = $0 }
    }
}

// MARK: Footer and prompts

private struct Footer: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let update = model.availableUpdate {
                UpdateRow(
                    version: update.version, installing: model.isInstallingUpdate, failed: model.updateFailed,
                    install: { model.installUpdate() }, showNotes: { model.openReleaseNotes() }
                )
            }
            if let row = BranchCopy.menuRow(model.deletableBranches.count) {
                FooterItem(title: row) {
                    PanelControl.close()
                    ReposWindow.show(model: model, scope: .branches)
                }
            }
            if let row = LocalWorkCopy.menuRow(model.staleLocalBranches()) {
                FooterItem(title: row) {
                    PanelControl.close()
                    ReposWindow.show(model: model, scope: .localWork)
                }
            }
            if model.hasSources && model.repoCount > 0 {
                FooterItem(title: "All repos", count: model.repoCount, shortcut: MenuListCopy.allReposShortcut) {
                    PanelControl.close()
                    ReposWindow.show(model: model)
                }
            }
            FooterItem(title: "Sync history", shortcut: MenuListCopy.historyShortcut) { model.pane = .history }
            FooterItem(title: "Settings", shortcut: MenuListCopy.settingsShortcut) { model.pane = .settings }
            FooterItem(title: "Quit", shortcut: MenuListCopy.quitShortcut) { NSApp.terminate(nil) }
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
        HStack(spacing: 4) {
            if failed && !installing {
                WarningText(text: title, tone: .failure)
            } else {
                Text(title).font(.rs(.body)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !failed && !installing {
                TextButton(title: UpdateCopy.notes, action: showNotes)
            }
            Button(UpdateCopy.button(failed: failed && !installing), action: install)
                .controlSize(.small)
                .disabled(installing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 2)
    }

    private var title: String {
        UpdateCopy.title(version: version, installing: installing, failed: failed)
    }
}

enum UpdateCopy {
    static let notes = "What's new"
    static let failed = "Couldn't update. The download page opened in your browser."

    static func title(version: Version, installing: Bool, failed: Bool) -> String {
        if installing { return "Updating…" }
        return failed ? Self.failed : "Update available: \(version.description)"
    }

    static func button(failed: Bool) -> String {
        failed ? "Try again" : "Update"
    }
}

// A footer shortcut is always the Command key and one more.
struct MenuShortcut: Equatable {
    let key: Character

    var label: String { "⌘" + String(key).uppercased() }
    var keyEquivalent: KeyEquivalent { KeyEquivalent(key) }
}

struct FooterItem: View {
    let title: String
    var count: Int?
    var shortcut: MenuShortcut?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverRow(verticalPadding: 2) { _ in
                HStack(spacing: 6) {
                    Text(title).font(.rs(.callout)).foregroundStyle(.primary)
                    // A row with nothing on the right gives its title the full width, so the longest one stays on one line.
                    if count != nil || shortcut != nil { Spacer() }
                    if let count {
                        Text("\(count)").font(.rs(.body)).foregroundStyle(.tertiary).monospacedDigit()
                    }
                    if let shortcut { Keycap(label: shortcut.label) }
                }
            }
        }
        .buttonStyle(.plain)
        .modifier(FooterShortcut(shortcut: shortcut))
    }
}

private struct FooterShortcut: ViewModifier {
    let shortcut: MenuShortcut?

    @ViewBuilder func body(content: Content) -> some View {
        if let shortcut {
            content.keyboardShortcut(shortcut.keyEquivalent, modifiers: .command)
        } else {
            content
        }
    }
}

// Setup was closed before it saved anything, so the menu sends the person back to it.
struct FinishSetupPrompt: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Finish setting up").font(.rs(.callout, weight: .medium))
            Text("Pick the organizations to sync and where their repos go.")
                .font(.rs(.body))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open setup") {
                PanelControl.close()
                OnboardingWindow.show(model: model, start: .welcome)
            }
                .controlSize(.small)
                .padding(.top, 6)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }
}

// MARK: Shared pieces

enum RepoLabel {
    static func text(_ name: String, hint: String?) -> Text {
        Text(name) + hintText(hint)
    }

    static func hintText(_ hint: String?) -> Text {
        Text(hint.map { " · \($0)" } ?? "").foregroundColor(Color(nsColor: .tertiaryLabelColor))
    }
}

struct CopyableCommand: View {
    private static let copiedSeconds: UInt64 = 2

    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 6) {
            Text(command)
                .font(.rsMono(.caption))
                .lineLimit(1)
                .fixedSize()
                .textSelection(.enabled)
            Button(copied ? "Copied" : "Copy") { copy() }
                .controlSize(.small)
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: Radius.m).fill(Color.primary.opacity(0.06)))
        .fixedSize()
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.copiedSeconds * 1_000_000_000)
            copied = false
        }
    }
}

struct HoverRow<Content: View>: View {
    var verticalPadding: CGFloat = 3
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        content(hovering)
            .padding(.horizontal, 10)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.m).fill(hovering ? Color.primary.opacity(0.05) : .clear))
            .contentShape(Rectangle())
            .padding(.horizontal, 6)
            .onHover { hovering = $0 }
    }
}

struct Hairline: View {
    var body: some View {
        HairlineRule(opacity: 0.06)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
    }
}

enum CloneHoldCopy {
    private static let namedLimit = 3

    static func note(owners: [String]) -> String {
        let who = owners.count == 1 ? owners[0]
            : owners.count <= namedLimit ? MoveSummary.names(owners) : "\(owners.count) organizations"
        return "Repo Sync lost its record of which repos you deleted, so it isn't cloning new repos for \(who) until you look through \(chooseRepos)."
    }
    static let chooseRepos = "Choose repos"
}
