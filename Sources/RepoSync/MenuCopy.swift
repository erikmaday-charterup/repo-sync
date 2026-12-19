import SwiftUI

// The menu's wording and rules, apart from the views that show them.

// The main pane fits the screen it opens on: the lists scroll, and the header and footer stay in view.
enum PanelHeight {
    // The gap under the menu bar and one above the bottom of the screen.
    static let screenMargin = MenuPlacement.gap + 15
    static let minimumList: CGFloat = 120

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
    static let dismiss = "Dismiss"
    static let syncNow = "Sync now"
    static let nothingSyncs = "Nothing is set to sync"
    static let turnOneOn = "Turn on an organization in Settings."
    static let nothingTicked = "\(nothingSyncs). \(turnOneOn)"

    static func noRepos(folders: [String]) -> String {
        switch folders.count {
        case 0: return nothingTicked
        case 1: return "No GitHub repos found in \(RepoPaths.normalized(folders[0]).abbreviatingHome)"
        default: return "No GitHub repos found in your folders"
        }
    }

    static func removed(from path: String) -> String {
        "Gone from \(RepoPaths.folder(of: path).abbreviatingHome)"
    }

    static func reason(_ outcome: RepoOutcome) -> String {
        switch outcome {
        case .skipped(let reason, let behind): return behind > 0 ? "\(reason), \(behind) behind" : attentionReason(reason)
        case .failed(let reason): return attentionReason(reason)
        case .current, .pulled: return ""
        }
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

// What needs the person comes first; what's parked comes after.
enum MenuSection: Hashable {
    case failed, notPulled, offMain, stashed, deleted

    static let order: [MenuSection] = [.failed, .notPulled, .deleted, .offMain, .stashed]

    // Restore and the other row actions keep working when access fails, so only the sections that depend on it fade.
    var dimsWhenAccessRefused: Bool {
        self == .failed || self == .notPulled || self == .offMain
    }
}

// A row's hover icons, also in its right-click menu and as VoiceOver actions, so neither the pointer nor sight is needed to reach them.
enum MenuRowAction: Equatable {
    case syncRepo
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

    private static let openers: [MenuRowAction] = [.openInTerminal, .showInFinder]
    static let notPulled: [MenuRowAction] = [.syncRepo] + openers
    static func worktree(repoPath: String) -> [MenuRowAction] {
        openers + [.removeWorktree(repoPath: repoPath)]
    }

    // Off main lists excluded repos too, which never sync.
    static func offMain(_ item: BackToMainItem?, isExcluded: Bool = false) -> [MenuRowAction] {
        let sync: [MenuRowAction] = isExcluded ? [] : [.syncRepo]
        switch item?.status {
        case .ready?, .needsChoice?: return sync + [.backToMain(defaultBranch: item?.defaultBranch ?? "main")] + openers
        default: return sync + openers
        }
    }

    var title: String {
        switch self {
        case .syncRepo: return SingleSyncCopy.title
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
        case .syncRepo, .backToMain, .removeWorktree: return true
        case .openInTerminal, .showInFinder, .exclude, .openInEditor, .openOnGitHub: return false
        }
    }

    @MainActor func perform(on path: String, model: AppModel) {
        switch self {
        case .syncRepo: model.syncThisRepo(path: path)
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

    static func updated(_ version: Version) -> String { "Updated to \(version.description)" }
}

// A footer shortcut is always the Command key and one more.
struct MenuShortcut: Equatable {
    let key: Character

    var label: String { "⌘" + String(key).uppercased() }
    var keyEquivalent: KeyEquivalent { KeyEquivalent(key) }

    func help(_ name: String) -> String { "\(name) (\(label))" }
}

enum RepoLabel {
    static func text(_ name: String, hint: String?) -> Text {
        Text(name) + hintText(hint)
    }

    static func width(_ name: String, hint: String?) -> CGFloat {
        ceil(TextSize.body.width(of: name, weight: .medium) + (hint.map { TextSize.small.width(of: Self.spaced($0)) } ?? 0))
    }

    static func spoken(_ name: String, hint: String?) -> String {
        [name, hint].compactMap { $0 }.joined(separator: " ")
    }

    static func hintText(_ hint: String?) -> Text {
        Text(hint.map(spaced) ?? "").font(.ui(.small)).foregroundColor(Palette.ink3)
    }

    private static func spaced(_ hint: String) -> String { "  \(hint)" }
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
