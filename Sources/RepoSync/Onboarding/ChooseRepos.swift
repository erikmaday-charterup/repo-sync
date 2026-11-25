import Foundation

enum OrgSelection: Equatable {
    case all, some, none
}

struct OrgRepos: Identifiable, Equatable {
    let org: String
    let folder: String
    var state: ReposLoadState
    var choices: [RepoChoice]
    var expanded: Bool

    var id: String { org.lowercased() }

    var selection: OrgSelection {
        let selectable = choices.filter(\.isSelectable)
        let ticked = selectable.filter(\.selected).count
        if ticked == 0 { return .none }
        return ticked == selectable.count ? .all : .some
    }

    var selectedCount: Int { choices.filter(\.selected).count }
    var selectedSize: Int { choices.filter(\.selected).reduce(0) { $0 + $1.repo.sizeKB } }
    var cloneCount: Int { choices.filter { $0.selected && $0.isSelectable && !$0.alreadyHere }.count }

    func toggled() -> OrgRepos {
        selecting(selection != .all)
    }

    func selecting(_ selected: Bool) -> OrgRepos {
        var changed = self
        changed.choices = choices.map { choice in
            var updated = choice
            updated.selected = selected && choice.isSelectable
            return updated
        }
        return changed
    }

    func setting(_ name: String, selected: Bool) -> OrgRepos {
        var changed = self
        changed.choices = choices.map { choice in
            guard choice.repo.name == name else { return choice }
            var updated = choice
            updated.selected = selected && choice.isSelectable
            return updated
        }
        return changed
    }
}

enum ChooseRepos {
    static let title = "Choose repos"
    static let intro = "Untick anything you don't want; you can change this later in Settings."
    static let loading = "Loading…"
    static let failed = "Couldn't load these repos"
    static let tryAgain = "Try again"
    static let withoutCloning = "Continue without cloning"
    static let noOrganizations = "Your GitHub account isn't in any organizations, so there's nothing to clone."
    static let nothingTicked = "No organizations are ticked, so there's nothing to clone."
    static let alreadyHere = "Already here"
    static let archived = "Archived"

    // With several orgs every row starts collapsed, so each org and its count shows without scrolling.
    static func startsExpanded(organizations: Int) -> Bool {
        organizations == 1
    }

    static func disclosureLabel(org: String, expanded: Bool) -> String {
        "\(expanded ? "Hide" : "Show") \(org)'s repos"
    }

    static func summary(_ orgs: [OrgRepos]) -> String {
        let loaded = orgs.filter { $0.state == .loaded }
        let selected = loaded.reduce(0) { $0 + $1.selectedCount }
        let total = loaded.reduce(0) { $0 + $1.choices.count }
        let size = loaded.reduce(0) { $0 + $1.selectedSize }
        let counts = "\(selected) of \(total) selected"
        return size > 0 ? "\(counts), about \(RepoSize.text(kilobytes: size))" : counts
    }

    // nil when the row says something else instead, like why it couldn't load.
    static func meta(_ org: OrgRepos) -> String? {
        switch org.state {
        case .loading: return loading
        case .failed, .ssoRequired: return nil
        case .loaded:
            let counts = "\(org.selectedCount) of \(org.choices.count) selected"
            return org.selectedSize > 0 ? "\(counts) · \(RepoSize.text(kilobytes: org.selectedSize))" : counts
        }
    }

    static func buttonTitle(cloneCount: Int) -> String {
        switch cloneCount {
        case 0: return withoutCloning
        case 1: return "Clone 1 repo"
        default: return "Clone \(cloneCount) repos"
        }
    }

    static func trailing(_ choice: RepoChoice) -> String {
        if choice.alreadyHere { return alreadyHere }
        if choice.repo.archived { return archived }
        return RepoSize.text(kilobytes: choice.repo.sizeKB)
    }
}
