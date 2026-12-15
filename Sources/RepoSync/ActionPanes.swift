import SwiftUI

struct Phrase: Equatable {
    enum Part: Equatable {
        case text(String)
        case code(String)
    }

    let parts: [Part]

    init(_ parts: Part...) {
        self.parts = parts
    }

    init(parts: [Part]) {
        self.parts = parts
    }

    var plain: String {
        parts.map { part in
            switch part {
            case .text(let value), .code(let value): return value
            }
        }.joined()
    }
}

enum ActionPaneCopy {
    static let stashAndMoveBack = "Stash and move back"
    static let stash = "Stash"
    static let skip = "Skip"
    private static let cleanRestore = " since you stashed. Restoring on a new branch from the commit you stashed on puts the changes back cleanly."

    static func fileCount(_ count: Int) -> String {
        count == 1 ? "1 file" : "\(count) files"
    }

    static func moveButton(count: Int) -> String {
        count == 1 ? "Move 1 repo back" : "Move \(count) repos back"
    }

    static func moving(done: Int, total: Int) -> String {
        "Moving \(done) of \(total)"
    }

    static func moreFiles(_ count: Int) -> String {
        "and \(count) more"
    }

    static let keepButton = "Stay on this branch"

    static func backToMainLead(repo: String, branch: String) -> Phrase {
        Phrase(.text("\(repo) has uncommitted changes on "), .code(branch), .text("."))
    }

    static func backToMainHint(branch: String) -> Phrase {
        Phrase(.text("Stashing keeps them in the Stashed list. Restore puts them back on "), .code(branch), .text("."))
    }

    static func backToMainUnpushed(branch: String, commits: Int) -> Phrase {
        Phrase(.code(branch), .text(commits == 1
            ? " has 1 commit that isn't on GitHub. It stays on that branch."
            : " has \(commits) commits that aren't on GitHub. They stay on that branch."))
    }

    static func restoreLead(_ mode: RestoreMode, stash: RepoSyncStash) -> Phrase {
        let count = stash.files.count
        let stashedBranch = stash.branch ?? "detached"
        switch mode {
        case .usual(let branch):
            let changed = count == 1 ? "1 changed file" : "\(count) changed files"
            return Phrase(.text("Switch \(stash.repoName) to "), .code(branch), .text(" and put back \(changed)."))
        case .inWorktree(let branch, _):
            let changed = count == 1 ? "the 1 changed file goes" : "the \(count) changed files go"
            return Phrase(.code(branch), .text(" is open in a worktree, so \(changed) back in that folder."))
        case .newBranch(_, .moved(let commits)):
            let moved: String
            switch commits {
            case 0: moved = " has moved"
            case 1: moved = " has 1 new commit"
            default: moved = " has \(commits) new commits"
            }
            return Phrase(.code(stashedBranch), .text(moved + cleanRestore))
        case .newBranch(_, .deleted):
            return Phrase(.code(stashedBranch), .text(" no longer exists."))
        case .newBranch(_, .detached):
            return Phrase(.text("This was stashed from a detached commit, so it goes back on a new branch."))
        case .waiting(let folder):
            return Phrase(.text("\(folder) has uncommitted changes, so these can't go back yet. Commit or stash them, then restore."))
        }
    }

    static func waitingRow(folder: String) -> String {
        "Can't restore yet: \(folder) has uncommitted changes"
    }

    static let inThisStash = "In this stash"

    static func lockedWorktree(reason: String) -> Phrase {
        let why = reason.isEmpty ? "Locked." : "Locked: \(reason)."
        return Phrase(.text("\(why) Unlock it with "), .code("git worktree unlock"), .text(" followed by the folder above, then remove it."))
    }

    static func blockedWorktree(reason: String, worktreeInside: String?) -> Phrase {
        switch reason {
        case WorktreeRemoval.holdsRepo:
            let found = WorktreeRemoval.repoInside(at: worktreeInside)
            return Phrase(.text("\(found). Removing this folder would delete that one too, so move it out or remove it first."))
        case WorktreeRemoval.rebasing:
            return Phrase(.text("\(reason). Finish or stop it, then remove this folder."))
        default:
            return Phrase(.text(reason))
        }
    }

    static func restoreLeadFolderGone(branch: String) -> Phrase {
        Phrase(.text("This was stashed from "), .code(branch), .text(", which is checked out in a worktree folder that no longer exists."))
    }

    static func restoreLead(branch: String, absence: WorktreeAbsence) -> Phrase {
        switch absence {
        case .folderGone:
            return restoreLeadFolderGone(branch: branch)
        case .cantTell:
            return Phrase(.text("This was stashed from "), .code(branch), .text(", which is checked out in a worktree folder Repo Sync can't find."))
        case .driveNotConnected(let drive?):
            return Phrase(.text("This was stashed from "), .code(branch), .text(", which is checked out in a worktree on \(drive). That drive isn't connected."))
        case .driveNotConnected(nil):
            return Phrase(.text("This was stashed from "), .code(branch), .text(", which is checked out in a worktree on a drive that isn't connected."))
        }
    }

    static func restoreNextStep(_ absence: WorktreeAbsence) -> String {
        switch absence {
        case .folderGone: return "Clear the entry under Worktrees in the \(ReposWindow.title) window, then restore here."
        case .cantTell: return connectAndCheck
        case .driveNotConnected: return "Connect the drive, then restore here."
        }
    }

    static let cantTell = "Repo Sync can't tell if this folder is gone or on a drive or share that isn't connected, so it leaves the entry alone."

    static let clearEntry = "Clear entry"
    static let checkAgain = "Check again"
    static let connectAndCheck = "If it's on a drive or share, connect it and check again."
    static let unkeptCommits = "This folder is gone, but its last commits are on no branch, so clearing the entry would lose them."

    static let folderStillThere = "Nothing was cleared: the folder is still there."

    // On a folder that is there and clean, git would delete it with its ignored files, so the command acts only when nothing is at the path.
    static func removeEntryCommand(repo: String, path: String, home: String = DisplayHome.path) -> String {
        let folder = ShellWord.path(path, home: home)
        return "if [ -e \(folder) ] || [ -L \(folder) ]; then echo \"\(folderStillThere)\"; "
            + "else git -C \(ShellWord.path(repo, home: home)) worktree remove \(folder); fi"
    }

    // A name the person can paste as is; the commit's own short hash keeps it from clashing.
    static func keepCommitsCommand(repo: String, head: String) -> String {
        let short = head.prefix(7)
        return "git -C \(ShellWord.path(repo)) branch keep-\(short) \(short)"
    }

    // What the person can run themselves when Repo Sync won't clear the entry, or nil when it offers Clear entry or there's nothing to run.
    static func absentCommand(_ details: WorktreeDetails) -> (lead: String, command: String)? {
        guard let absence = WorktreeAbsence(details), !WorktreeListing.canClear(details) else { return nil }
        if case .driveNotConnected = absence { return nil }
        if WorktreeListing.losesCommits(details) {
            // The gone pane has already said the commits are on no branch.
            let lead = absence == .folderGone
                ? "Give them a branch first, then check again:"
                : "Its last commits are on no branch. Give them one first, then check again:"
            return (lead, keepCommitsCommand(repo: details.repoPath, head: details.worktree.head))
        }
        guard absence == .cantTell else { return nil }
        let stays = details.worktree.branch == WorktreeActions.detached ? "its commits stay" : "the branch stays"
        return ("If you're sure it's gone, this clears the entry; \(stays):", removeEntryCommand(repo: details.repoPath, path: details.worktree.path))
    }

    static func restoreCommand(repo: String, path: String) -> (lead: String, command: String) {
        ("If you're sure it's gone, this clears the entry so you can restore here; the branch stays:", removeEntryCommand(repo: repo, path: path))
    }

    static func absentWorktree(_ absence: WorktreeAbsence, branch: String, repo: String, locked: Bool = false) -> Phrase {
        let detached = branch == WorktreeActions.detached
        switch absence {
        case .folderGone:
            let stays: [Phrase.Part] = detached
                ? [.text("its commits stay in \(repo).")]
                : [.text("the branch "), .code(branch), .text(" stays in \(repo).")]
            return Phrase(parts: [
                .text("This folder is gone or was moved. If you moved it, run "), .code("git worktree repair"),
                .text(" in its new place instead. Clearing the entry removes it from the list; ")
            ] + stays)
        case .driveNotConnected(let drive):
            let name: [Phrase.Part] = detached
                ? [.text("This detached worktree in \(repo)")]
                : [.text("The "), .code(branch), .text(" worktree in \(repo)")]
            let place = drive.map { " is on \($0), which isn't connected" } ?? " is on a drive that isn't connected"
            let next = locked ? ", and it's locked. Connect the drive and unlock it to remove it." : ". Connect the drive to remove it."
            return Phrase(parts: name + [.text(place + next)])
        case .cantTell:
            return Phrase(.text(cantTell))
        }
    }

    static func restoreButton(_ mode: RestoreMode) -> String {
        switch mode {
        case .usual, .waiting: return "Restore"
        case .newBranch: return "Restore on new branch"
        case .inWorktree: return "Restore in its worktree folder"
        }
    }

    static func deleteStashQuestion(_ stash: RepoSyncStash) -> Phrase {
        let files = fileCount(stash.files.count)
        let gone = " in \(stash.repoName)? The changes are gone for good."
        guard let branch = stash.branch else {
            return Phrase(.text("Delete the stash of \(files) from a detached commit" + gone))
        }
        return Phrase(.text("Delete the stash of \(files) from "), .code(branch), .text(gone))
    }

    static func removeLead(branch: String, repo: String) -> Phrase {
        if branch == "detached" { return Phrase(.text("Deletes the folder below. Its commits stay in \(repo).")) }
        return Phrase(.text("Deletes the folder below. The branch "), .code(branch), .text(" stays in \(repo)."))
    }

    static func uncommittedWarning(_ count: Int) -> String {
        count == 1
            ? "This folder has 1 uncommitted file. Removing it deletes it for good."
            : "This folder has \(count) uncommitted files. Removing it deletes them for good."
    }

    static let unreadableWarning = "Couldn't check this folder for changes. Removing it deletes anything uncommitted for good."
    static let submodulesWarning = "This folder has submodules. Removing it deletes them and any changes or unpushed commits in them for good."
    private static let submodulesToo = "It also has submodules, which are deleted along with any changes or unpushed commits in them."

    static func removalWarning(_ details: WorktreeDetails) -> String {
        guard !details.changes.isEmpty || details.readError != nil else { return submodulesWarning }
        let warning = details.changes.isEmpty ? unreadableWarning : uncommittedWarning(details.changes.count)
        return details.hasSubmodules ? "\(warning) \(submodulesToo)" : warning
    }

    static func ignoredLine(count: Int, first: String?) -> String {
        let items = count == 1 ? "1 ignored item" : "\(count) ignored items"
        guard let first else { return "Also deletes \(items)." }
        return "Also deletes \(items), like \(first)."
    }
}

enum MovePaneCopy {
    static let title = "Move repos"
    static let leave = "Leave them"
    static let cancel = "Cancel"
    static let showAll = "Show all"
    static let note = "Close editors, terminals and coding agents open in these repos first. They'll lose track of the folder."
    static let waitingForSync = "A sync is running. You can move these when it finishes."
    private static let collapsedNames = 2

    static func lead(_ plan: MovePlan) -> Phrase {
        let count = plan.moving.count + plan.staying.count
        let to = RepoPaths.normalized(plan.to).abbreviatingHome
        if plan.moving.isEmpty {
            let start: Phrase.Part = count == 1 ? .text("The \(plan.org) repo in ") : .text("None of the \(count) \(plan.org) repos in ")
            let end = count == 1 ? ". The reason is below." : ". The reasons are below."
            let verb = count == 1 ? " can't move to " : " can move to "
            return Phrase(parts: [start] + folderParts(plan.from) + [.text(verb), .code(to), .text(end)])
        }
        let start: Phrase.Part = count == 1 ? .text("1 \(plan.org) repo is in ") : .text("\(count) \(plan.org) repos are in ")
        let ask = count == 1 ? ". Move it to " : ". Move them to "
        return Phrase(parts: [start] + folderParts(plan.from) + [.text(ask), .code(to), .text("?")])
    }

    // The move button is off while a sync runs, so the line by it says why.
    static func hint(isSyncing: Bool) -> String {
        isSyncing ? waitingForSync : note
    }

    // Leaving still changes the folder, which is where the org's new repos go.
    static func leaveNote(_ plan: MovePlan, changesFolder: Bool = true) -> Phrase {
        guard changesFolder else { return Phrase(.text("If you leave them, they keep syncing where they are.")) }
        return Phrase(
            .text("If you leave them, they keep syncing where they are, and \(plan.org)'s folder still changes to "),
            .code(RepoPaths.normalized(plan.to).abbreviatingHome), .text(".")
        )
    }

    static func movingTitle(_ plan: MovePlan) -> String {
        "Moving \(plan.moving.count)"
    }

    static func stayingTitle(_ plan: MovePlan) -> String {
        "Staying in \(MoveSummary.folders(MoveSummary.stayedFolders(plan, failed: [])))"
    }

    static func moveButton(count: Int) -> String {
        count == 1 ? "Move 1 repo" : "Move \(count) repos"
    }

    // A long list shows two names and a count, so the buttons stay in view.
    static func shownCount(total: Int, expanded: Bool) -> Int {
        expanded || total <= collapsedNames + 1 ? total : collapsedNames
    }

    static func more(_ count: Int) -> String {
        "and \(count) more"
    }

    static func worktrees(_ count: Int) -> String? {
        switch count {
        case 0: return nil
        case 1: return "and 1 worktree"
        default: return "and \(count) worktrees"
        }
    }

    private static func folderParts(_ folders: [String]) -> [Phrase.Part] {
        let paths = folders.map { RepoPaths.normalized($0).abbreviatingHome }
        return paths.enumerated().flatMap { index, path -> [Phrase.Part] in
            let joiner: [Phrase.Part]
            if index == 0 {
                joiner = []
            } else if index == paths.count - 1 {
                joiner = [.text(" and ")]
            } else {
                joiner = [.text(", ")]
            }
            return joiner + [.code(path)]
        }
    }
}

// MARK: Back to main

struct AllBackToMainPane: View {
    @EnvironmentObject private var model: AppModel
    @State private var stashing: Set<String>
    @State private var expanded: Set<String>
    @State private var starting = false

    init(stashing: Set<String> = [], expanded: Set<String> = []) {
        _stashing = State(initialValue: stashing)
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        let plan = model.backToMainPlan ?? BackToMainPlan(ready: [], needsChoice: [], blocked: [])
        let branches = (plan.ready + plan.needsChoice).map(\.defaultBranch)
        let count = plan.moveCount(stashing: stashing)
        let busy = model.isSyncing || model.isActing
        let hints = model.folderHints

        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(title: BackToMainLabel.paneTitle(defaultBranches: branches), back: .main)
            PaneLead(Phrase(.text(BackToMainLabel.lead(defaultBranches: branches))))
            if let note = BackToMainLabel.unpushedNote((plan.ready + plan.needsChoice).filter { $0.unpushedCommits > 0 }.count) {
                PaneHint(Phrase(.text(note)))
            }
            FittedScroll {
                VStack(alignment: .leading, spacing: 0) {
                    if !plan.ready.isEmpty {
                        ForEach(plan.ready) { ReadyRow(item: $0, folderHint: hints.hint(for: $0.path)) }
                    }
                    if !plan.needsChoice.isEmpty {
                        PaneSection("Uncommitted changes") {
                            TextButton(title: "Stash all") { stashing = Set(plan.needsChoice.map(\.path)) }.disabled(busy || starting)
                        }
                        ForEach(plan.needsChoice) { item in
                            ChoiceRow(item: item, folderHint: hints.hint(for: item.path), stash: binding(stashing, item.path) { stashing = $0 },
                                      expanded: binding(expanded, item.path) { expanded = $0 })
                                .disabled(busy || starting)
                        }
                    }
                    if !plan.blocked.isEmpty {
                        PaneSection("Can't move back")
                        ForEach(plan.blocked) { BlockedRow(item: $0, folderHint: hints.hint(for: $0.path)) }
                    }
                }
                .padding(.top, 10)
            }
            if model.isActing || starting {
                MoveProgress(done: model.isActing ? model.actionProgress.done : 0,
                             total: model.isActing ? model.actionProgress.total : count)
            } else {
                PaneButtons {
                    Button("Cancel") { model.pane = .main }
                    Button(ActionPaneCopy.moveButton(count: count)) {
                        starting = true
                        model.runBackToMain(shown: plan, stashing: stashing)
                    }
                    .buttonStyle(.pill(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(count == 0 || busy)
                }
            }
        }
        .onChange(of: model.isSyncing) { syncing in
            if syncing && !model.isActing { starting = false }
        }
    }

    private func binding(_ set: Set<String>, _ path: String, write: @escaping (Set<String>) -> Void) -> Binding<Bool> {
        Binding(
            get: { set.contains(path) },
            set: { isOn in write(isOn ? set.union([path]) : set.subtracting([path])) }
        )
    }
}

// A row between two lines, with the repo on the left and what happens to it on the right.
private struct PaneRow<Trailing: View>: View {
    let name: Text
    var dimmed = false
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            name.text(.body, dimmed ? .regular : .medium, dimmed ? Palette.ink3 : Palette.ink).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Spacer(minLength: 8)
            trailing
        }
        .frame(height: 32)
        .overlay(alignment: .top) { LineRule() }
        .padding(.horizontal, Metric.menuInset)
    }
}

private struct ReadyRow: View {
    let item: BackToMainItem
    let folderHint: String?

    var body: some View {
        PaneRow(name: RepoLabel.text(item.name, hint: folderHint)) { BranchLabel(name: item.branchLabel) }
    }
}

private struct ChoiceRow: View {
    let item: BackToMainItem
    let folderHint: String?
    @Binding var stash: Bool
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneRow(name: RepoLabel.text(item.name, hint: folderHint)) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 5) {
                        Text(ActionPaneCopy.fileCount(files.count)).text(.small, .regular, Palette.ink2)
                        GlyphIcon(expanded ? .up : .down).foregroundStyle(Palette.ink3)
                    }
                    .frame(height: Metric.textAction)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? "Hide files" : "Show files")
                .accessibilityLabel("\(expanded ? "Hide" : "Show") \(ActionPaneCopy.fileCount(files.count)) in \(item.name)")
                PopUpMenu(title: stash ? ActionPaneCopy.stash : ActionPaneCopy.skip, label: item.name) {
                    Picker(item.name, selection: $stash) {
                        Text(ActionPaneCopy.skip).tag(false)
                        Text(ActionPaneCopy.stashAndMoveBack).tag(true)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            if expanded { FileList(files: files).padding(.bottom, 9) }
        }
    }

    private var files: [ChangedFile] {
        if case .needsChoice(let files) = item.status { return files }
        return []
    }
}

private struct BlockedRow: View {
    let item: BackToMainItem
    let folderHint: String?

    var body: some View {
        PaneRow(name: RepoLabel.text(item.name, hint: folderHint), dimmed: true) {
            Text(reason).text(.small, .regular, Palette.ink3).lineLimit(1).truncationMode(.tail).help(reason)
        }
    }

    private var reason: String {
        if case .blocked(let reason) = item.status { return reason }
        return ""
    }
}

private struct MoveProgress: View {
    let done: Int
    let total: Int

    var body: some View {
        HStack(spacing: 10) {
            RepoBar(parts: StatusLine.parts(StatusLine.State(isSyncing: true, done: done, total: total)))
            Text(ActionPaneCopy.moving(done: done, total: total)).text(.small, .regular, Palette.ink2).monospacedDigit().fixedSize()
        }
        .frame(height: Glass.controlHeight)
        .padding(.horizontal, Metric.menuInset)
        .padding(.vertical, 12)
    }
}

struct BackToMainPane: View {
    @EnvironmentObject private var model: AppModel
    let path: String

    var body: some View {
        let item = model.backToMainPlan?.needsChoice.first { $0.path == path }
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(title: BackToMainLabel.row(defaultBranch: item?.defaultBranch ?? "main"), back: .main)
            if let item, case .needsChoice(let files) = item.status {
                PaneLead(ActionPaneCopy.backToMainLead(repo: item.name, branch: item.branchLabel))
                FileList(files: files)
                PaneHint(ActionPaneCopy.backToMainHint(branch: item.branchLabel))
                if item.unpushedCommits > 0 {
                    PaneHint(ActionPaneCopy.backToMainUnpushed(branch: item.branchLabel, commits: item.unpushedCommits))
                }
                PaneButtons {
                    Button(ActionPaneCopy.keepButton) { model.pane = .main }
                    Button(ActionPaneCopy.stashAndMoveBack) { model.backToMain(path: path, stash: true) }
                        .buttonStyle(.pill(.primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.isSyncing || model.isActing)
                        .fixedSize()
                }
            } else {
                PaneLead(Phrase(.text("This repo has nothing to stash now.")))
                    .padding(.bottom, 8)
            }
        }
    }
}

// MARK: Moving repos

struct MoveReposPane: View {
    @EnvironmentObject private var model: AppModel
    let org: String
    @State private var showsAll: Bool

    init(org: String, showsAll: Bool = false) {
        self.org = org
        _showsAll = State(initialValue: showsAll)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(MovePaneCopy.title)
            if let plan = model.pendingMove?.plan, plan.org == org {
                content(plan)
            } else {
                PaneLead(Phrase(.text("There's nothing to move now.")))
                    .padding(.bottom, 8)
            }
        }
    }

    @ViewBuilder private func content(_ plan: MovePlan) -> some View {
        let shown = MovePaneCopy.shownCount(total: plan.moving.count, expanded: showsAll)
        let busy = model.isSyncing || model.isActing
        PaneLead(MovePaneCopy.lead(plan))
        FittedScroll {
            VStack(alignment: .leading, spacing: 0) {
                if !plan.moving.isEmpty {
                    PaneSection(MovePaneCopy.movingTitle(plan)) {
                        if shown < plan.moving.count {
                            TextButton(title: MovePaneCopy.showAll) { showsAll = true }
                        }
                    }
                    ForEach(plan.moving.prefix(shown)) { item in
                        MoveRow(name: item.repo.name, detail: MovePaneCopy.worktrees(item.worktreesInside)).padding(.horizontal, Metric.menuInset)
                    }
                    if shown < plan.moving.count {
                        MoveRow(name: MovePaneCopy.more(plan.moving.count - shown), detail: nil, quiet: true).padding(.horizontal, Metric.menuInset)
                    }
                }
                if !plan.staying.isEmpty {
                    PaneSection(MovePaneCopy.stayingTitle(plan))
                    ForEach(Array(plan.staying.enumerated()), id: \.offset) { _, entry in
                        MoveRow(name: entry.name, detail: entry.reason).padding(.horizontal, Metric.menuInset)
                    }
                }
            }
        }
        if !plan.moving.isEmpty { PaneHint(Phrase(.text(MovePaneCopy.hint(isSyncing: model.isSyncing)))) }
        PaneHint(MovePaneCopy.leaveNote(plan, changesFolder: model.pendingMove?.changesFolder ?? true))
        PaneButtons {
            Button(MovePaneCopy.cancel) { model.pane = .main }.keyboardShortcut(.cancelAction)
            Button(MovePaneCopy.leave) { model.leaveRepos() }
                .keyboardShortcut(plan.moving.isEmpty ? .defaultAction : nil)
            if !plan.moving.isEmpty {
                Button(MovePaneCopy.moveButton(count: plan.moving.count)) { model.moveRepos() }
                    .buttonStyle(.pill(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
            }
        }
    }
}

// MARK: Stashes

struct RestorePane: View {
    @EnvironmentObject private var model: AppModel
    let hash: String
    @State private var editedBranch: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let stash = model.stashes.first(where: { $0.hash == hash }), let mode = model.restoreModes[hash] {
                PaneHeader(title: "Restore \(stash.repoName)", back: .main)
                PaneLead(lead(mode: mode, stash: stash))
                details(mode: mode, stash: stash)
                // A long button puts Delete stash on a line of its own.
                ViewThatFits(in: .horizontal) {
                    PaneButtons {
                        deleteLink
                        Spacer(minLength: 8)
                        restoreButtons(mode, repoPath: stash.repoPath)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        deleteLink.padding(.horizontal, Metric.menuInset).padding(.top, 9)
                        PaneButtons { restoreButtons(mode, repoPath: stash.repoPath) }
                    }
                }
            } else {
                PaneHeader(title: "Restore", back: .main)
                PaneLead(Phrase(.text("This stash is no longer here.")))
                    .padding(.bottom, 8)
            }
        }
    }

    private var deleteLink: some View {
        TextButton(title: "Delete stash…", destructive: true) { model.pane = .deleteStash(hash: hash) }
            .disabled(busy)
            .fixedSize()
    }

    @ViewBuilder private func restoreButtons(_ mode: RestoreMode, repoPath: String) -> some View {
        Button("Cancel") { model.pane = .main }
            .fixedSize()
        Button(ActionPaneCopy.restoreButton(mode)) { model.restore(hash: hash, newBranch: newBranchArgument(mode)) }
            .buttonStyle(.pill(.primary))
            .keyboardShortcut(.defaultAction)
            .disabled(!canRestore(mode, repoPath: repoPath))
            .fixedSize()
    }

    @ViewBuilder private func details(mode: RestoreMode, stash: RepoSyncStash) -> some View {
        switch mode {
        case .usual:
            FileList(files: stash.files)
        case .waiting:
            Text(ActionPaneCopy.inThisStash)
                .text(.small, .medium, Palette.ink2)
                .padding(.horizontal, Metric.menuInset)
                .padding(.top, 9)
            FileList(files: stash.files)
        case .inWorktree(_, let path):
            PathBox(path: path)
            FileList(files: stash.files)
            if let absence = WorktreeAbsence.of(mode, repoPath: stash.repoPath, in: model.worktreeDetails) {
                PaneHint(Phrase(.text(ActionPaneCopy.restoreNextStep(absence))))
                if absence == .cantTell {
                    let step = ActionPaneCopy.restoreCommand(repo: stash.repoPath, path: path)
                    PaneCommand(lead: step.lead, command: step.command)
                }
                if absence != .folderGone { CheckAgain().disabled(busy) }
            }
        case .newBranch(let suggested, _):
            Text("New branch")
                .text(.small, .medium, Palette.ink2)
                .padding(.horizontal, Metric.menuInset)
                .padding(.top, 9)
            TextField("New branch", text: Binding(get: { editedBranch ?? suggested }, set: { editedBranch = $0 }))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.uiMono)
                .padding(.horizontal, Metric.menuInset)
                .padding(.top, 5)
        }
    }

    private var busy: Bool { model.isSyncing || model.isActing }

    private func lead(mode: RestoreMode, stash: RepoSyncStash) -> Phrase {
        if case .inWorktree(let branch, _) = mode, let absence = WorktreeAbsence.of(mode, repoPath: stash.repoPath, in: model.worktreeDetails) {
            return ActionPaneCopy.restoreLead(branch: branch, absence: absence)
        }
        return ActionPaneCopy.restoreLead(mode, stash: stash)
    }

    private func newBranchArgument(_ mode: RestoreMode) -> String? {
        guard case .newBranch(let suggested, _) = mode else { return nil }
        return (editedBranch ?? suggested).trimmingCharacters(in: .whitespaces)
    }

    private func canRestore(_ mode: RestoreMode, repoPath: String) -> Bool {
        guard !busy else { return false }
        switch mode {
        case .usual: return true
        case .waiting: return false
        case .inWorktree: return WorktreeAbsence.of(mode, repoPath: repoPath, in: model.worktreeDetails) == nil
        case .newBranch: return !(newBranchArgument(mode) ?? "").isEmpty
        }
    }
}

struct DeleteStashPane: View {
    @EnvironmentObject private var model: AppModel
    let hash: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(title: "Delete stash", back: .restore(hash: hash))
            if let stash = model.stashes.first(where: { $0.hash == hash }) {
                PaneLead(ActionPaneCopy.deleteStashQuestion(stash))
                PaneButtons {
                    Button("Cancel") { model.pane = .restore(hash: hash) }
                        .keyboardShortcut(.defaultAction)
                    DestructiveButton(title: "Delete stash") { model.deleteStash(hash: hash) }
                        .disabled(model.isSyncing || model.isActing)
                }
            } else {
                PaneLead(Phrase(.text("This stash is no longer here.")))
                    .padding(.bottom, 8)
            }
        }
    }
}

// MARK: Worktrees

struct RemoveWorktreePane: View {
    @EnvironmentObject private var model: AppModel
    let key: WorktreeKey

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(title: "Remove worktree", back: .main)
            RemoveWorktreeContent(key: key, cancel: { model.pane = .main }, confirm: { model.removeWorktree($0) }, clear: { model.clearWorktreeEntry($0) })
        }
    }
}

struct RemoveWorktreeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    let key: WorktreeKey

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Remove worktree")
            RemoveWorktreeContent(key: key, cancel: { dismiss() }, confirm: {
                model.removeWorktree($0)
                dismiss()
            }, clear: {
                model.clearWorktreeEntry($0)
                dismiss()
            })
        }
        .frame(width: Metric.sheetWidth)
        .background(Palette.solid)
    }
}

struct RemoveWorktreeContent: View {
    @EnvironmentObject private var model: AppModel
    let key: WorktreeKey
    let cancel: () -> Void
    let confirm: (WorktreeDetails) -> Void
    let clear: (WorktreeDetails) -> Void

    var body: some View {
        Group {
            if let details = WorktreeListing.entry(key, in: model.worktreeDetails) {
                content(details)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    PaneLead(Phrase(.text("This worktree is no longer here.")))
                        .padding(.bottom, 8)
                    PaneButtons { Button("Cancel", action: cancel).keyboardShortcut(.defaultAction) }
                }
            }
        }
        .task(id: key) { await model.inspectWorktree(key) }
    }

    private var path: String { key.path }

    @ViewBuilder private func content(_ details: WorktreeDetails) -> some View {
        let busy = model.isSyncing || model.isActing
        let lead = ActionPaneCopy.removeLead(branch: details.worktree.branch, repo: details.repoName)
        switch WorktreeActions.removal(for: details) {
        case .clean:
            PaneLead(lead)
            PathBox(path: path)
            ignoredLine(details)
            PaneButtons {
                Button("Cancel", action: cancel)
                Button("Remove") { confirm(details) }
                    .buttonStyle(.pill(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
            }
        case .withChanges:
            PaneLead(lead)
            PathBox(path: path)
            Warning(text: ActionPaneCopy.removalWarning(details))
            if !details.changes.isEmpty { FileList(files: details.changes) }
            ignoredLine(details)
            PaneButtons {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.defaultAction)
                DestructiveButton(title: "Remove anyway") { confirm(details) }
                    .disabled(busy)
            }
        case .absent(let absence):
            PathBox(path: path)
            if WorktreeListing.losesCommits(details) && absence == .folderGone {
                PaneHint(Phrase(.text(ActionPaneCopy.unkeptCommits)))
            } else {
                PaneHint(ActionPaneCopy.absentWorktree(
                    absence, branch: details.worktree.branch, repo: details.repoName, locked: details.worktree.locked != nil
                ))
            }
            if absence == .cantTell { PaneHint(Phrase(.text(ActionPaneCopy.connectAndCheck))) }
            if let step = ActionPaneCopy.absentCommand(details) {
                PaneCommand(lead: step.lead, command: step.command)
            }
            if !WorktreeListing.canClear(details) {
                CheckAgain().disabled(busy)
            }
            PaneButtons {
                if WorktreeListing.canClear(details) {
                    Button("Cancel", action: cancel)
                    Button(ActionPaneCopy.clearEntry) { clear(details) }
                        .buttonStyle(.pill(.primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy)
                } else {
                    Button("Cancel", action: cancel)
                        .keyboardShortcut(.defaultAction)
                }
            }
        case .blocked(let reason):
            PathBox(path: path)
            PaneHint(details.worktree.locked.map(ActionPaneCopy.lockedWorktree) ?? ActionPaneCopy.blockedWorktree(reason: reason, worktreeInside: details.worktreeInside))
            PaneButtons {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    @ViewBuilder private func ignoredLine(_ details: WorktreeDetails) -> some View {
        if details.ignoredCount > 0 {
            PaneHint(Phrase(.text(ActionPaneCopy.ignoredLine(count: details.ignoredCount, first: details.firstIgnored))))
        }
    }
}

// MARK: Shared pieces

struct FileList: View {
    private static let limit = 8
    let files: [ChangedFile]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(files.prefix(Self.limit).enumerated()), id: \.offset) { _, file in
                HStack(spacing: 10) {
                    Text(file.status).foregroundStyle(Palette.ink3).frame(width: 10, alignment: .leading)
                    Text(file.path).foregroundStyle(Palette.ink).lineLimit(1).truncationMode(.middle)
                }
                .font(.uiMono)
            }
            if files.count > Self.limit {
                Text(ActionPaneCopy.moreFiles(files.count - Self.limit)).text(.small, .regular, Palette.ink3).padding(.leading, 20)
            }
        }
        .modifier(PaneBox())
    }
}

struct PaneHeader: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let back: Pane

    var body: some View {
        HStack(spacing: 2) {
            GlyphButton(glyph: .back, help: "Back") { model.pane = back }.keyboardShortcut(.cancelAction)
            Text(title).text(.body, .semibold).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.leading, 11)
        .padding(.trailing, Metric.menuInset)
        .frame(height: 38)
        .overlay(alignment: .bottom) { LineRule() }
        .padding(.bottom, 2)
    }
}

struct SheetTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).text(.title, .semibold).padding(.horizontal, Metric.menuInset).padding(.top, Metric.menuInset).accessibilityAddTraits(.isHeader)
    }
}

private struct PaneSection<Trailing: View>: View {
    let text: String
    @ViewBuilder let trailing: Trailing

    init(_ text: String, @ViewBuilder trailing: () -> Trailing) {
        self.text = text
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(text).text(.small, .medium, Palette.ink2).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
        }
        .frame(height: Metric.textAction)
        .padding(.horizontal, Metric.menuInset)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}

extension PaneSection where Trailing == EmptyView {
    init(_ text: String) { self.init(text) { EmptyView() } }
}

// A value picked from a menu, shown as text with a small up and down mark.
struct PopUpMenu<Content: View>: View {
    let title: String
    let label: String
    var mono = false
    var maxWidth: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        Menu { content } label: { PopUpLabel(title: title, mono: mono).frame(maxWidth: maxWidth, alignment: .trailing) }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(label)
            .accessibilityValue(title)
    }
}

private struct PaneLead: View {
    let phrase: Phrase
    init(_ phrase: Phrase) { self.phrase = phrase }

    var body: some View {
        PhraseText(phrase: phrase)
            .text(.body, .regular, Palette.ink2)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metric.menuInset)
            .padding(.top, 9)
    }
}

// Where copied text goes; tests hand in a recorder so they never touch the real pasteboard.
struct TextPasteboard {
    let write: (String) -> Void

    static let general = TextPasteboard(write: Clipboard.copy)
}

enum PaneCommandCopy {
    static let copy = "Copy command"
    static let copied = "Copied"
    static let show = "Show command"
    static let hide = "Hide command"

    // The command goes out exactly as generated, so what runs is what was reviewed.
    static func copy(_ command: String, to pasteboard: TextPasteboard) {
        pasteboard.write(command)
    }
}

// A long guarded command stays out of the way: Copy command takes it as is, and Show command opens it to read or select.
private struct PaneCommand: View {
    private static let copiedSeconds: UInt64 = 2

    let lead: String
    let command: String
    var pasteboard = TextPasteboard.general
    @State private var showing = false
    @State private var copied = false

    var body: some View {
        PaneHint(Phrase(.text(lead)))
        HStack(spacing: 12) {
            TextButton(title: copied ? PaneCommandCopy.copied : PaneCommandCopy.copy) { copy() }
            TextButton(title: showing ? PaneCommandCopy.hide : PaneCommandCopy.show) { showing.toggle() }
        }
        .padding(.leading, Metric.menuInset)
        .padding(.top, 3)
        if showing {
            Text(command)
                .font(.uiMono)
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .modifier(PaneBox())
        }
    }

    private func copy() {
        PaneCommandCopy.copy(command, to: pasteboard)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.copiedSeconds * 1_000_000_000)
            copied = false
        }
    }
}

// Reads the worktrees again, for when a drive or share was connected or the person cleared or branched it themselves.
private struct CheckAgain: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TextButton(title: ActionPaneCopy.checkAgain) { model.refreshLive() }
            .padding(.leading, Metric.menuInset)
            .padding(.top, 3)
    }
}

private struct PaneHint: View {
    let phrase: Phrase
    init(_ phrase: Phrase) { self.phrase = phrase }

    var body: some View { PaneLead(phrase) }
}

struct PhraseText: View {
    let phrase: Phrase

    var body: some View { text }

    var text: Text {
        phrase.parts.reduce(Text("")) { text, part in
            switch part {
            case .text(let value): return text + Text(value)
            case .code(let value): return text + Text(LineBreaks.keepingNamesWhole(value)).fontWeight(.semibold)
            }
        }
    }
}

enum LineBreaks {
    private static let longestWholeName = 36

    // A word joiner after each slash and hyphen keeps a name on one line; a name longer than a line keeps its break points.
    static func keepingNamesWhole(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false).map { word in
            guard word.count <= longestWholeName else { return String(word) }
            return word.replacingOccurrences(of: "/", with: "/\u{2060}").replacingOccurrences(of: "-", with: "-\u{2060}")
        }.joined(separator: " ")
    }
}

private struct PathBox: View {
    let path: String

    var body: some View {
        Text(path.abbreviatingHome)
            .font(.uiMono)
            .foregroundStyle(Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.horizontal, Metric.menuInset)
            .padding(.top, 9)
    }
}

private struct PaneBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.m).fill(Palette.band))
            .padding(.horizontal, Metric.menuInset)
            .padding(.top, 9)
    }
}

private struct Warning: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            GlyphIcon(.warning).foregroundStyle(Palette.failure)
            Text(text).text(.body).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Metric.menuInset)
        .padding(.top, 9)
    }
}

struct PaneButtons<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .buttonStyle(.pill)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, Metric.menuInset)
            .padding(.vertical, 12)
    }
}

private struct DestructiveButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action).buttonStyle(.pill(.destructive))
    }
}
