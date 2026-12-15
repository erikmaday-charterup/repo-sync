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
    // An org that clones already keeps doing so when its repos can't load here.
    var clonesAlready = false

    var id: String { org.lowercased() }

    // The org checkbox counts what its row's count does: repos that would clone, or with none, the ones already here.
    var selection: OrgSelection {
        let counted = cloneable.isEmpty ? choices.filter(\.isSelectable) : cloneable
        let ticked = counted.filter(\.selected).count
        if ticked == 0 { return .none }
        return ticked == counted.count ? .all : .some
    }

    // Repos that clone when ticked: on GitHub, not archived and not here yet.
    var cloneable: [RepoChoice] { choices.filter(\.clones) }
    var cloneCount: Int { cloneable.filter(\.selected).count }
    var cloneSize: Int { cloneable.filter(\.selected).reduce(0) { $0 + $1.repo.sizeKB } }
    var hereCount: Int { choices.filter(\.alreadyHere).count }
    // Unticking a repo that's here excludes it, so it stops syncing.
    var wontSyncCount: Int { choices.filter { $0.alreadyHere && !$0.selected }.count }

    func toggled() -> OrgRepos {
        selecting(selection != .all)
    }

    // Only repos that would clone; a repo that's here stops syncing only when unticked on its own row.
    func selecting(_ selected: Bool) -> OrgRepos {
        var changed = self
        changed.choices = choices.map { choice in
            guard choice.clones else { return choice }
            var updated = choice
            updated.selected = selected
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

// What's on disk for one org's rows, read the way the clone planner reads it.
struct ChoiceDisk: Equatable {
    // Name key to where the org's own repo is.
    var here: [String: String] = [:]
    // Name key to the owner of a different repo holding that name in the org's folder.
    var takenBy: [String: String] = [:]
    // Name keys of entries in the org's folder that aren't GitHub repos, which are never cloned over.
    var inTheWay: Set<String> = []
    // Name keys of repos known or last seen in a configured folder that can't be read now, which the next sync leaves alone.
    var inMissingFolder: Set<String> = []
    // The ones among them whose folder is there but can't be read.
    var inUnreadableFolder: Set<String> = []

    // `folders` is the org's folder then the ones it left; `entries` are the names in its folder.
    static func reading(owner: String, folders: [String], repos: [RepoRef], entries: Set<String>) -> ChoiceDisk {
        guard let folder = folders.first else { return ChoiceDisk() }
        let folderKey = RepoPaths.key(folder)
        let rank = { (repo: RepoRef) -> Int in folders.firstIndex { RepoPaths.key($0) == RepoPaths.key(repo.folder) } ?? folders.count }
        let own = repos.filter { $0.owner.caseInsensitiveCompare(owner) == .orderedSame }.sorted { rank($0) < rank($1) }
        let inFolder = repos.filter { RepoPaths.key($0.folder) == folderKey }
        var here: [String: String] = [:]
        for repo in own where here[RepoName.key(repo.name)] == nil { here[RepoName.key(repo.name)] = repo.url.path }
        let reposInFolder = RepoName.keys(inFolder.map(\.name))
        let inTheWay = RepoName.keys(entries).filter { !reposInFolder.contains($0) && here[$0] == nil }
        var takenBy: [String: String] = [:]
        for repo in inFolder where here[RepoName.key(repo.name)] == nil && takenBy[RepoName.key(repo.name)] == nil {
            takenBy[RepoName.key(repo.name)] = repo.owner
        }
        for repo in own where here[RepoName.key(repo.githubName)] == nil { here[RepoName.key(repo.githubName)] = repo.url.path }
        return ChoiceDisk(here: here, takenBy: takenBy, inTheWay: inTheWay)
    }
}

enum ChooseRepos {
    static let title = "Choose repos"
    static let intro = "Untick anything you don't want. You can change this later in Settings."
    static let introFromSettings = "Untick anything you don't want to clone."
    static let introHeld = "Tick the repos you want to clone."
    static let loading = "Loading…"
    static let failed = "Couldn't load these repos"
    static let tryAgain = "Try again"
    static let tickAll = "Tick all"
    static let untickAll = "Untick all"
    static let withoutCloning = "Continue without cloning"
    static let continueTitle = "Continue"
    static let nothingTickedYet = "Nothing is ticked yet, so nothing will be cloned."
    static let noOrganizations = "Your GitHub account isn't in any organizations, so there's nothing to clone."
    static let notCloningYet = "Not cloning yet. Choose its repos later in Settings."
    static let alreadyHere = "Already here"
    static let folderInTheWay = "Folder in the way"
    static let inMissingFolder = "In a missing folder"
    static let inUnreadableFolder = "In a folder Repo Sync can't read"
    static let wontSync = "Won't sync"
    static let archived = "Archived"
    static let noRepos = "No repos"
    private static let namedLimit = 3

    static func introText(newInstall: Bool, orgs: [OrgRepos]) -> String {
        if orgs.contains(where: { $0.choices.contains(where: \.inDoubt) }) { return introHeld }
        return newInstall ? intro : introFromSettings
    }

    static func offersBulkTicking(_ orgs: [OrgRepos]) -> Bool {
        orgs.contains { $0.state == .loaded && !$0.cloneable.isEmpty }
    }

    // What an empty step says: owners GitHub has no organization for, no organizations at all, or nothing ticked.
    static func emptyText(noOrganizations: Bool, leftOut: [String], inSettings: Bool) -> String {
        if let only = leftOut.first, leftOut.count == 1 { return "GitHub has no organization named \(only), so there's nothing to choose." }
        if !leftOut.isEmpty { return "GitHub has no organizations named \(MoveSummary.names(leftOut)), so there's nothing to choose." }
        return noOrganizations ? self.noOrganizations : nothingTicked(inSettings: inSettings)
    }

    static func nothingTicked(inSettings: Bool) -> String {
        inSettings
            ? "No organizations are turned on in Settings, so there's nothing to clone."
            : "No organizations are turned on, so there's nothing to clone."
    }

    // With several orgs every row starts collapsed, so each org and its count shows without scrolling.
    static func startsExpanded(organizations: Int) -> Bool {
        organizations == 1
    }

    static func disclosureLabel(org: String, expanded: Bool) -> String {
        "\(expanded ? "Hide" : "Show") \(org)'s repos"
    }

    // Counts and sizes cover only what would clone; repos already here are counted on their own. nil until an org loads.
    static func summary(_ orgs: [OrgRepos]) -> String? {
        let loaded = orgs.filter { $0.state == .loaded }
        guard !loaded.isEmpty else { return nil }
        let cloneable = loaded.reduce(0) { $0 + $1.cloneable.count }
        let here = loaded.reduce(0) { $0 + $1.hereCount }
        let dropped = loaded.reduce(0) { $0 + $1.wontSyncCount }
        guard cloneable > 0 else {
            if here == 0 { return noRepos }
            return noting(here == 1 ? "1 repo is already here" : "All \(here) repos are already here", wontSync: dropped)
        }
        let ticked = loaded.reduce(0) { $0 + $1.cloneCount }
        let size = loaded.reduce(0) { $0 + $1.cloneSize }
        var parts = ["\(ticked) of \(cloneable) ticked"]
        if size > 0 { parts.append("about \(RepoSize.text(kilobytes: size))") }
        if here > 0 { parts.append(noting("\(here) already here", wontSync: dropped)) }
        return parts.joined(separator: ", ")
    }

    // nil when the row says something else instead, like why it couldn't load.
    static func meta(_ org: OrgRepos) -> String? {
        switch org.state {
        case .loading: return loading
        case .failed, .ssoRequired: return nil
        case .loaded:
            let cloneable = org.cloneable.count
            let here = org.hereCount
            guard cloneable > 0 else {
                if here == 0 { return noRepos }
                if here == 1 { return org.wontSyncCount == 1 ? "\(alreadyHere), won't sync" : alreadyHere }
                return noting("All \(here) already here", wontSync: org.wontSyncCount)
            }
            var parts = ["\(org.cloneCount) of \(cloneable) ticked"]
            if org.cloneSize > 0 { parts.append(RepoSize.text(kilobytes: org.cloneSize)) }
            if here > 0 { parts.append(noting("\(here) already here", wontSync: org.wontSyncCount)) }
            return parts.joined(separator: ", ")
        }
    }

    private static func noting(_ text: String, wontSync count: Int) -> String {
        count > 0 ? "\(text), \(count) won't sync" : text
    }

    // Held orgs start with their uncertain repos unticked. Until a tick changes, nothing was chosen, so the step says nothing will clone.
    static func startsUnticked(_ orgs: [OrgRepos], ticksChanged: Bool) -> Bool {
        let loaded = orgs.filter { $0.state == .loaded }
        return !ticksChanged && loaded.contains { $0.choices.contains(where: \.inDoubt) } && loaded.allSatisfy { $0.cloneCount == 0 }
    }

    // "Without cloning" is for someone who unticked what was ticked; a step that began unticked just continues.
    static func buttonTitle(cloneCount: Int, startsUnticked: Bool = false) -> String {
        switch cloneCount {
        case 0: return startsUnticked ? continueTitle : withoutCloning
        case 1: return "Clone 1 repo"
        default: return "Clone \(cloneCount) repos"
        }
    }

    static func trailing(_ choice: RepoChoice) -> String {
        if choice.alreadyHere { return choice.selected ? alreadyHere : wontSync }
        if choice.inMissingFolder { return choice.inUnreadableFolder ? inUnreadableFolder : inMissingFolder }
        if let owner = choice.takenBy ?? choice.claimedBy { return "Name used by \(owner)" }
        if choice.inTheWay { return folderInTheWay }
        if choice.repo.archived { return archived }
        return RepoSize.text(kilobytes: choice.repo.sizeKB)
    }

    // A clash's reason is otherwise only in a tooltip, which the keyboard and VoiceOver can't reach.
    static func trailingLabel(_ choice: RepoChoice, folder: String) -> String {
        clashHelp(choice, folder: folder).map { "\(trailing(choice)). \($0)" } ?? trailing(choice)
    }

    // nil when nothing else holds the name.
    static func clashHelp(_ choice: RepoChoice, folder: String) -> String? {
        let path = RepoPaths.path(of: choice.repo.name, in: folder).abbreviatingHome
        if choice.takenBy != nil || choice.claimedBy != nil {
            return "\(path) is a different repo with the same name. Give one of them its own folder in Settings."
        }
        return choice.inTheWay ? "\(path) is already there and isn't this repo, so it can't be cloned there." : nil
    }

    // Orgs in the order the clone planner takes them: the first org that could clone a name into a folder decides it, ticked or not,
    // since exclusions are by path and the folder has one path for the name.
    static func claiming(_ orgs: [OrgRepos]) -> [OrgRepos] {
        var claimed: [String: [String: String]] = [:]
        return orgs.map { org in
            let folderKey = RepoPaths.key(org.folder)
            var changed = org
            changed.choices = org.choices.map { choice in
                var updated = choice
                updated.claimedBy = choice.alreadyHere ? nil : claimed[folderKey]?[RepoName.key(choice.repo.name)]
                return updated
            }
            guard changed.state == .loaded else { return changed }
            for choice in changed.choices where choice.clones {
                claimed[folderKey, default: [:]][RepoName.key(choice.repo.name)] = claimed[folderKey]?[RepoName.key(choice.repo.name)] ?? org.org
            }
            return changed
        }
    }

    static let heldNote = "Unticked because Repo Sync can't tell if you deleted them."

    // Orgs still waiting for Choose repos after it finished, like one whose repos couldn't load.
    static func stillHeldNote(_ orgs: [String]) -> String? {
        guard let first = orgs.first else { return nil }
        if orgs.count == 1 { return "\(first) still isn't cloning new repos until its repos load in Choose repos." }
        let who = orgs.count <= namedLimit ? MoveSummary.names(orgs) : "\(orgs.count) organizations"
        return "\(who) still aren't cloning new repos until their repos load in Choose repos."
    }

    // Orgs whose repos weren't shown when the step finished, so they sync without cloning for now.
    static func notCloning(_ orgs: [OrgRepos]) -> [String] {
        orgs.filter { $0.state != .loaded && !$0.clonesAlready }.map(\.org)
    }

    static func notCloningNote(_ orgs: [String]) -> String? {
        guard let first = orgs.first else { return nil }
        if orgs.count == 1 {
            return "\(first) isn't cloning yet because its repos couldn't load. Choose its repos later in Settings."
        }
        let who = orgs.count <= namedLimit ? MoveSummary.names(orgs) : "\(orgs.count) organizations"
        return "\(who) aren't cloning yet because their repos couldn't load. Choose their repos later in Settings."
    }
}

enum RepoSize {
    private static let unit = 1000.0

    // Whole megabytes and one decimal for gigabytes, like "98 MB" and "2.1 GB".
    static func text(kilobytes: Int) -> String {
        let bytes = Double(kilobytes) * 1024
        let megabytes = bytes / unit / unit
        if megabytes < 1 { return "\(Int((bytes / unit).rounded())) KB" }
        if megabytes < unit { return "\(Int(megabytes.rounded())) MB" }
        return String(format: "%.1f GB", megabytes / unit)
    }
}

struct VolumeSpace: Equatable {
    // Folders on one volume share its space, so they're added up by this.
    let volume: String
    let availableBytes: Int64
    // nil for the startup volume, which the copy calls this Mac.
    var name: String?
}

enum FreeSpace {
    // A folder that isn't there yet is cloned into once it's made, so its nearest existing parent says which volume it's on.
    // Reads the disk, which can block on a sleeping or network drive, so it's never called on the main thread.
    static func read(folder: String) -> VolumeSpace? {
        guard let existing = nearestExisting(folder, exists: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey, .volumeURLKey, .volumeLocalizedNameKey, .volumeIsRootFileSystemKey
        ]
        guard let values = try? URL(fileURLWithPath: existing, isDirectory: true).resourceValues(forKeys: keys),
              let available = values.volumeAvailableCapacityForImportantUsage else { return nil }
        let volume = values.volume?.path ?? existing
        let name = values.volumeIsRootFileSystem == true ? nil : values.volumeLocalizedName ?? URL(fileURLWithPath: volume).lastPathComponent
        return VolumeSpace(volume: volume, availableBytes: available, name: name)
    }

    static func nearestExisting(_ folder: String, exists: (String) -> Bool) -> String? {
        var path = (folder as NSString).standardizingPath
        while !exists(path) {
            let parent = (path as NSString).deletingLastPathComponent
            guard !parent.isEmpty, parent != path else { return nil }
            path = parent
        }
        return path
    }
}

extension ChooseRepos {
    private static let bytesPerKilobyte: Int64 = 1024
    // GitHub's size is about the packed history; the checked-out files come on top and are often as big again.
    private static let checkoutFactor: Int64 = 2

    // Only a warning, so Continue stays open. `spaces` is keyed by folder; nil when the repos fit or the space wasn't read.
    static func freeSpaceWarning(_ orgs: [OrgRepos], spaces: [String: VolumeSpace]) -> String? {
        var needed: [String: Int64] = [:]
        var volumes: [String: VolumeSpace] = [:]
        for org in orgs where org.state == .loaded && org.cloneSize > 0 {
            guard let volume = spaces[RepoPaths.key(org.folder)] else { continue }
            needed[volume.volume, default: 0] += Int64(org.cloneSize) * bytesPerKilobyte * checkoutFactor
            volumes[volume.volume] = volume
        }
        let short = needed.compactMap { id, bytes in volumes[id].flatMap { bytes > $0.availableBytes ? (space: $0, needed: bytes) : nil } }
        guard let tightest = short.min(by: { $0.space.availableBytes < $1.space.availableBytes }) else { return nil }
        let free = RepoSize.text(kilobytes: Int(tightest.space.availableBytes / bytesPerKilobyte))
        let need = RepoSize.text(kilobytes: Int(tightest.needed / bytesPerKilobyte))
        return "Only \(free) free on \(tightest.space.name ?? "this Mac"). Checked out, these may need about \(need)."
    }
}
