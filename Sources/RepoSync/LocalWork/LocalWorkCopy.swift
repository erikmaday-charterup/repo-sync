import Foundation

enum LocalWorkCopy {
    static let folderMissing = "The folder isn't there"
    static let folderUnreadable = "macOS isn't letting Repo Sync read this folder"
    static let emptyTitle = "Nothing only on this Mac"
    static let emptyNote = "Every commit is on GitHub, and there are no uncommitted files or stashes."
    static let stashesPlace = "Stashes"
    static let worktreesUnlisted = "Couldn't list the worktrees"
    static let commitsUncounted = "Couldn't count the commits"
    static let commitsUnread = "Couldn't read the commits"
    static let gitFolderUnread = "Couldn't read a detached checkout's git folder"
    static let remotesUnread = "Couldn't read the remotes"
    static let branchUnreadable = "Couldn't read a branch"

    private static let day: TimeInterval = 86_400
    private static let weekDays = 7, monthDays = 30, yearDays = 365
    private static let weeksFrom = 14, monthsFrom = 60, yearsFrom = 730

    static let scopeTitle = "Local work"

    static func what(_ kind: LocalWorkKind) -> String {
        switch kind {
        case .commits(let count): return "\(plural(count, "commit")) not on GitHub"
        case .neverPushed(let count): return "Never pushed, \(plural(count, "commit"))"
        case .goneOnGitHub(let count): return "\(plural(count, "commit")) not on GitHub. Its GitHub branch is gone."
        case .detached(let count): return "Detached, \(plural(count, "commit")) no branch or tag keeps"
        case .uncommitted(let count): return plural(count, "uncommitted file")
        case .stashes(let count): return count == 1 ? "1 stash" : "\(count) stashes"
        }
    }

    static func place(_ item: LocalWorkItem) -> String {
        switch item.kind {
        case .stashes: return stashesPlace
        case .detached: return BackToMainItem.detachedLabel
        case .commits, .neverPushed, .goneOnGitHub, .uncommitted:
            let branch = item.branch ?? BackToMainItem.detachedLabel
            return item.worktreeName.map { "\(branch) (\($0))" } ?? branch
        }
    }

    static func couldNotCheck(_ failure: LocalWorkFailure) -> String {
        switch failure.part {
        case .folder: return "Couldn't check: \(failure.reason)"
        case .branches: return "Couldn't check branches: \(failure.reason)"
        case .uncommittedFiles: return "Couldn't check uncommitted files: \(failure.reason)"
        case .stashes: return "Couldn't check stashes: \(failure.reason)"
        case .worktrees: return "Couldn't check worktrees: \(failure.reason)"
        }
    }

    static func age(_ date: Date?, now: Date) -> String {
        age(date, now: now) { count, unit in plural(count, unit.rawValue) }
    }

    // For a column too narrow for the words.
    static func shortAge(_ date: Date?, now: Date) -> String {
        age(date, now: now) { count, unit in "\(count) \(unit.short)" }
    }

    private enum AgeUnit: String {
        case day, week, month, year

        var short: String {
            switch self {
            case .day: return "d"
            case .week: return "wk"
            case .month: return "mo"
            case .year: return "y"
            }
        }
    }

    private static func age(_ date: Date?, now: Date, _ said: (Int, AgeUnit) -> String) -> String {
        guard let date else { return "" }
        let days = Int(now.timeIntervalSince(date) / day)
        switch days {
        case ..<1: return "today"
        case 1..<weeksFrom: return said(days, .day)
        case weeksFrom..<monthsFrom: return said(days / weekDays, .week)
        case monthsFrom..<yearsFrom: return said(days / monthDays, .month)
        default: return said(days / yearDays, .year)
        }
    }

    static func menuRow(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return "\(count) \(count == 1 ? "branch has" : "branches have") had work off GitHub for over a week"
    }

    static func plural(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}
