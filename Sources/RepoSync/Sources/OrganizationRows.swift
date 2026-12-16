import Foundation

struct Memberships: Equatable {
    let logins: [String]
    let ssoHidden: [String]
    // Orgs single sign-on hid that couldn't be named, or pages that couldn't be read, so an org you're in may be missing.
    var unnamedHidden = 0

    var all: [String] { logins + ssoHidden }

    func contains(_ owner: String) -> Bool {
        all.contains { $0.caseInsensitiveCompare(owner) == .orderedSame }
    }

    func hides(_ owner: String) -> Bool {
        ssoHidden.contains { $0.caseInsensitiveCompare(owner) == .orderedSame }
    }
}

struct OrgRow: Equatable, Identifiable {
    let owner: String
    let folderPath: String
    let enabled: Bool
    let clones: Bool
    // false for an org you belong to that isn't in the settings yet.
    let isSaved: Bool
    // isMember is false until your memberships are listed; notMember only once a complete listing leaves the owner out.
    let notMember: Bool
    let isMember: Bool
    let ssoHidden: Bool
    // The GitHub account gh is signed in to, which has no org repos to choose from.
    var isOwnLogin = false
    // GitHub has no organization by this name, like a user account typed into an older version's list, or your own.
    var notOrganization = false
    // Its repos were listed before, so having no organization now means it was renamed or deleted.
    var wasOrganization = false
    // Cloning waits for Choose repos after Repo Sync lost its record of deleted repos.
    var cloneHeld = false

    var id: String { owner.lowercased() }

    var subtitle: String? {
        guard enabled else { return nil }
        if isOwnLogin { return OrganizationRows.ownAccountNote }
        if notOrganization { return wasOrganization ? OrganizationRows.goneOrganization(owner) : OrganizationRows.notOrganizationNote }
        if cloneHeld { return OrganizationRows.cloneHeldNote }
        if notMember { return clones ? OrganizationRows.notMemberCloningNote : OrganizationRows.notMemberSubtitle }
        return clones ? nil : OrganizationRows.notCloningSubtitle
    }

    // Cloning is only offered once the owner is known to be one of yours, or known not to be, and so can be chosen again.
    // A held org offers it too, since choosing its repos is what ends the hold.
    var offersChoosingRepos: Bool { enabled && !notOrganization && (cloneHeld || (!clones && (isMember || notMember))) }

    // Cloning carries on for an org you're not in until you stop it; it's never stopped for you.
    // A held org can stop cloning too, the way out when its repos never load.
    var offersStoppingCloning: Bool { enabled && clones && !notOrganization && (notMember || cloneHeld) }

    var removable: Bool { isSaved && (notMember || notOrganization) }
}

// Lowercased owners GitHub has no organization for, learned when listing their repos answers 404.
enum NotOrganizations {
    static func noting(_ owner: String, isOrganization: Bool, in owners: Set<String>) -> Set<String> {
        isOrganization ? owners.subtracting([owner.lowercased()]) : owners.union([owner.lowercased()])
    }

    static func updated<Listed: Sequence>(_ owners: Set<String>, listed: Listed, notFound: Set<String>) -> Set<String> where Listed.Element == String {
        owners.subtracting(listed.map { $0.lowercased() }).union(notFound)
    }
}

// An org's repos still in folders it left, so its row can offer to move them.
struct LeftRepos: Equatable {
    let folders: [String]
    let count: Int
    // Repos that could move into the org's folder: on the same drive and with their names free there.
    var movable = 0
}

struct ExcludedRepo: Equatable {
    let path: String
    let name: String
    // Enough of the folder to tell it apart, shown only when another excluded repo has the same name.
    let folderHint: String?
}

enum ExcludedRepos {
    static func rows(_ paths: [String]) -> [ExcludedRepo] {
        let hints = FolderHints(paths: paths)
        return paths
            .map { path in
                ExcludedRepo(path: path, name: URL(fileURLWithPath: path).lastPathComponent, folderHint: hints.hint(for: path))
            }
            .sorted { first, second in
                let order = first.name.localizedCaseInsensitiveCompare(second.name)
                return order == .orderedSame ? first.path < second.path : order == .orderedAscending
            }
    }

    static let include = "Include"

    static func includeLabel(_ repo: ExcludedRepo) -> String {
        repo.folderHint.map { "Include \(repo.name) in \($0) again" } ?? "Include \(repo.name) again"
    }
}

enum OrganizationRows {
    static let notMemberSubtitle = "Not one of your organizations. Repos already here keep syncing. Nothing new is cloned."
    static let notMemberCloningNote = "You're not a member of this organization, so only repos you can still see are cloned."
    static let notOrganizationNote = "GitHub has no organization by this name, so nothing is cloned for it. Repos already here keep syncing."
    static let ownAccountNote = "This is your GitHub account, not an organization. Repos already here keep syncing."

    static func goneOrganization(_ owner: String) -> String {
        "GitHub can't find \(owner) anymore. If it was renamed, turn on its new name below, then remove this row."
    }

    // Ticked organizations whose repos listed before and that GitHub has no organization for now.
    static func gone(_ sources: RepoSources, notOrganizations: Set<String>, listedOwners: Set<String>) -> [String] {
        sources.orgs.filter { $0.enabled && notOrganizations.contains($0.id) && listedOwners.contains($0.id) }.map(\.owner)
    }
    static let stopCloning = "Stop cloning"
    static let cloneHeldNote = "Not cloning new repos until you choose them. If its repos won't load, approve \(SSOText.phrase) or stop cloning to end this."
    static let notCloningSubtitle = "Repos already here keep syncing. Nothing new is cloned."
    static let otherReposSubtitle = "Other repos in this folder keep syncing. Nothing is cloned."
    static let otherReposLabel = "Other GitHub repos"
    static let chooseReposToClone = "Choose repos to clone"
    static let ssoNote = "GitHub hides this organization's repos until gh's login is approved for its \(SSOText.phrase)."
    static let howToFix = "How to fix"
    static let ssoSteps = [
        "1. Open github.com and sign in.",
        "2. Open the organization's page and sign in through its \(SSOText.phrase).",
        "3. In Terminal, run the command below (or gh auth login again) so gh's login is approved for the organization.",
        "4. Come back and try again, or wait for the next sync."
    ]
    static let ssoCommand = "gh auth refresh -h github.com"
    static let remove = "Remove"
    static let missingFolder = "This folder is missing."
    static let allowFolderAccess = "Allow access in System Settings > Privacy & Security > Files and Folders."
    static let forgetFolder = "Forget this folder"
    static let cancelPlanning = "Cancel"
    static let accessRefused = "GitHub refused access to this organization, so its repos weren't pulled."
    static let unreachable = "Couldn't reach GitHub for this organization, so its repos weren't pulled."
    static let usesGhLogin = "This makes git use gh's login:"
    static let chooseFolder = "Choose folder…"
    static let listLoading = "Getting your organizations from GitHub…"
    static let listIncomplete = "Couldn't get your organizations from GitHub, so some may be missing."

    static func checking(_ folder: String) -> String {
        "Looking for repos to move to \(RepoPaths.normalized(folder).abbreviatingHome)…"
    }

    static func stillIn(_ left: LeftRepos) -> String {
        let repos = left.count == 1 ? "1 repo is" : "\(left.count) repos are"
        return "\(repos) still in \(MoveSummary.folders(left.folders))."
    }

    static func moveThem(count: Int) -> String {
        count == 1 ? "Move it" : "Move them"
    }

    // Until a complete listing arrives the rows may be missing some of your orgs.
    static func listNote(
        memberships: Memberships?, sources: RepoSources, isLoading: Bool, login: String? = nil, notOrganizations: Set<String> = []
    ) -> String? {
        guard let memberships else { return isLoading ? listLoading : listIncomplete }
        return isComplete(memberships, sources: sources, login: login, notOrganizations: notOrganizations) ? nil : listIncomplete
    }

    static let tryAgain = "Try again"

    // The incomplete-list warning is its own callout with Try again; the loading line stays footer text.
    static func listCallout(
        memberships: Memberships?, sources: RepoSources, isLoading: Bool, login: String? = nil, notOrganizations: Set<String> = []
    ) -> String? {
        let note = listNote(memberships: memberships, sources: sources, isLoading: isLoading, login: login, notOrganizations: notOrganizations)
        return note == listIncomplete ? note : nil
    }

    static func listFooterNote(
        memberships: Memberships?, sources: RepoSources, isLoading: Bool, login: String? = nil, notOrganizations: Set<String> = []
    ) -> String? {
        let note = listNote(memberships: memberships, sources: sources, isLoading: isLoading, login: login, notOrganizations: notOrganizations)
        return note == listIncomplete ? nil : note
    }

    // A hidden org that couldn't be named, or an empty list while any org is ticked (as a fine-grained token gets), can leave out an org you're in.
    // Your own account and owners GitHub has no organization for aren't organizations, so they don't count as ticked orgs.
    static func isComplete(_ memberships: Memberships, sources: RepoSources, login: String? = nil, notOrganizations: Set<String> = []) -> Bool {
        let tickedOrg = sources.orgs.contains { org in
            org.enabled && !notOrganizations.contains(org.id) && login.map { $0.caseInsensitiveCompare(org.owner) != .orderedSame } != false
        }
        return memberships.unnamedHidden == 0 && !(memberships.all.isEmpty && tickedOrg)
    }

    static func folderMenuLabel(_ owner: String) -> String {
        "Folder for \(owner)"
    }

    // `judging` is false until What's new has been decided, so nothing is said about memberships before then.
    // `notOrganizations` holds lowercased owners GitHub has no organization for; `listedOwners` those whose repos ever listed.
    static func rows(
        sources: RepoSources, memberships: Memberships?, defaultFolder: String, judging: Bool = true, login: String? = nil,
        notOrganizations: Set<String> = [], listedOwners: Set<String> = [], heldOwners: Set<String> = []
    ) -> [OrgRow] {
        let trusted = memberships.flatMap {
            judging && isComplete($0, sources: sources, login: login, notOrganizations: notOrganizations) ? $0 : nil
        }
        let saved = sources.orgs.map { org in
            let isOwnLogin = login.map { $0.caseInsensitiveCompare(org.owner) == .orderedSame } ?? false
            return OrgRow(
                owner: org.owner, folderPath: org.folderPath, enabled: org.enabled, clones: org.clones, isSaved: true,
                notMember: trusted.map { !$0.contains(org.owner) } ?? false, isMember: memberships?.contains(org.owner) ?? false,
                ssoHidden: memberships?.hides(org.owner) ?? false,
                isOwnLogin: isOwnLogin, notOrganization: isOwnLogin || notOrganizations.contains(org.id),
                wasOrganization: listedOwners.contains(org.id), cloneHeld: org.enabled && org.clones && heldOwners.contains(org.id)
            )
        }
        guard let memberships else { return saved }
        let folder = mostUsedFolder(in: sources) ?? defaultFolder
        var seen = Set(saved.map(\.id))
        let added = memberships.all
            .filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { owner in
                OrgRow(
                    owner: owner, folderPath: folder, enabled: false, clones: false, isSaved: false, notMember: false, isMember: true,
                    ssoHidden: memberships.hides(owner)
                )
            }
        return saved + added
    }

    static func mostUsedFolder(in sources: RepoSources) -> String? {
        var counts: [String: Int] = [:]
        var order: [(key: String, folder: String)] = []
        for org in sources.orgs where org.enabled {
            let key = RepoPaths.key(org.folderPath)
            if counts[key] == nil { order.append((key, RepoPaths.normalized(org.folderPath))) }
            counts[key, default: 0] += 1
        }
        let best = order.map { counts[$0.key] ?? 0 }.max()
        return order.first { counts[$0.key] == best }?.folder
    }

    static func otherSubtitle(_ other: OtherRepos?) -> String? {
        other?.enabled == true ? otherReposSubtitle : nil
    }

    // Folders already in use, then the row's own when it's somewhere else.
    static func folderChoices(in sources: RepoSources, current: String) -> [String] {
        var seen = Set<String>()
        return (sources.folders + [current]).map(RepoPaths.normalized).filter { seen.insert(RepoPaths.key($0)).inserted }
    }

    // Ticking only syncs what's already there; cloning starts once the org's repos were shown and chosen.
    static func ticking(_ row: OrgRow, in sources: RepoSources) -> RepoSources {
        guard row.isSaved else {
            return RepoSources(
                orgs: sources.orgs + [OrgFolder(owner: row.owner, folderPath: row.folderPath, enabled: true, clones: false)],
                other: sources.other
            )
        }
        return sources.updatingOrg(row.owner) { org in
            var ticked = org
            ticked.enabled = true
            ticked.clones = false
            return ticked
        }
    }

    static func choosesReposWhenTicked(_ row: OrgRow) -> Bool {
        row.isMember
    }

    static func unticking(_ owner: String, in sources: RepoSources) -> RepoSources {
        sources.updatingOrg(owner) { org in
            var unticked = org
            unticked.enabled = false
            return unticked
        }
    }

    static func cloningNewRepos(_ owner: String, in sources: RepoSources) -> RepoSources {
        sources.updatingOrg(owner) { org in
            var cloning = org
            cloning.clones = true
            return cloning
        }
    }

    static func needsMovePlan(owner: String, to folder: String, in sources: RepoSources) -> Bool {
        guard let org = sources.orgs.first(where: { $0.id == owner.lowercased() }) else { return false }
        return org.enabled && RepoPaths.key(org.folderPath) != RepoPaths.key(folder)
    }

    static func oldFolders(of owner: String, in sources: RepoSources) -> [String] {
        sources.orgs.first { $0.id == owner.lowercased() }.map { [$0.folderPath] + $0.leftIn } ?? []
    }

    static func foldersUsed(byOthersThan owner: String, in sources: RepoSources) -> [String] {
        let others = sources.orgs.filter { $0.id != owner.lowercased() }.flatMap { [$0.folderPath] + $0.leftIn }
        return others + [sources.other?.folderPath].compactMap { $0 }
    }

    // Old folders are remembered as left so repos there keep syncing; an org you belong to that isn't saved yet is added unticked.
    static func changingFolder(of owner: String, to folder: String, in sources: RepoSources) -> RepoSources {
        let newKey = RepoPaths.key(folder)
        var seen: Set<String> = [newKey]
        let left = oldFolders(of: owner, in: sources).map(RepoPaths.normalized).filter { seen.insert(RepoPaths.key($0)).inserted }
        guard sources.orgs.contains(where: { $0.id == owner.lowercased() }) else {
            return RepoSources(
                orgs: sources.orgs + [OrgFolder(owner: owner, folderPath: RepoPaths.normalized(folder), enabled: false)],
                other: sources.other
            )
        }
        return sources.updatingOrg(owner) { org in
            var moved = org
            moved.folderPath = RepoPaths.normalized(folder)
            moved.leftIn = left
            return moved
        }
    }

    // Folders still holding an org's repos keep syncing for it; an org that isn't saved has nothing to keep.
    static func keepingLeft(_ folders: [String], of owner: String, in sources: RepoSources) -> RepoSources {
        sources.updatingOrg(owner) { org in
            var kept = org
            var seen = Set([RepoPaths.key(org.folderPath)] + org.leftIn.map(RepoPaths.key))
            kept.leftIn = org.leftIn + folders.map(RepoPaths.normalized).filter { seen.insert(RepoPaths.key($0)).inserted }
            return kept
        }
    }

    // A ticked org's repos in the folders it left, and how many of them could move into its folder; missing folders have their own note.
    static func reposLeft(
        of owner: String, in sources: RepoSources, repos: [RepoRef], existingNames: Set<String>, sameVolume: (String, String) -> Bool
    ) -> LeftRepos? {
        guard let org = sources.orgs.first(where: { $0.id == owner.lowercased() }), org.enabled else { return nil }
        let left = repos.filter { $0.owner.caseInsensitiveCompare(owner) == .orderedSame && leftFolderKeys(of: org).contains(RepoPaths.key($0.folder)) }
        guard !left.isEmpty else { return nil }
        let folders = org.leftIn.filter { folder in left.contains { RepoPaths.key($0.folder) == RepoPaths.key(folder) } }
        let plan = MovePlanner.plan(org: org.owner, repos: left, to: org.folderPath, existingNames: existingNames, sameVolume: sameVolume)
        return LeftRepos(folders: folders.map(RepoPaths.normalized), count: left.count, movable: plan.moving.count)
    }

    // The folders an org left, other than its own, which is all "Move them" counts and moves from.
    static func leftFolders(of org: OrgFolder) -> [String] {
        org.leftIn.filter { RepoPaths.key($0) != RepoPaths.key(org.folderPath) }
    }

    private static func leftFolderKeys(of org: OrgFolder) -> Set<String> {
        Set(leftFolders(of: org).map(RepoPaths.key))
    }

    static func stoppingCloning(_ owner: String, in sources: RepoSources) -> RepoSources {
        sources.updatingOrg(owner) { org in
            var stopped = org
            stopped.clones = false
            return stopped
        }
    }

    // The repos stay on disk; they just stop syncing.
    static func removing(_ owner: String, in sources: RepoSources) -> RepoSources {
        RepoSources(orgs: sources.orgs.filter { $0.id != owner.lowercased() }, other: sources.other)
    }

    static func settingOther(enabled: Bool, folder: String, in sources: RepoSources) -> RepoSources {
        RepoSources(orgs: sources.orgs, other: OtherRepos(enabled: enabled, folderPath: RepoPaths.normalized(folder)))
    }

    static func footer(repoCount: Int, folderCount: Int) -> String {
        let repos = repoCount == 1 ? "1 repo" : "\(repoCount) repos"
        let folders = folderCount == 1 ? "1 folder" : "\(folderCount) folders"
        return "\(repos) in \(folders)."
    }

    // A folder whose key is in `unreadable` is there but can't be read; any other missing folder is gone.
    static func folderNote(_ folder: String, unreadable: Set<String>) -> String {
        unreadable.contains(RepoPaths.key(folder)) ? unreadableFolder(folder) : missingFolder
    }

    static func unreadableFolder(_ folder: String) -> String {
        unreadable(RepoPaths.normalized(folder).abbreviatingHome)
    }

    static func unreadable(_ what: String) -> String {
        "Repo Sync can't read \(what). \(allowFolderAccess)"
    }

    static func leftFolderMissing(_ folder: String) -> String {
        "Some of this organization's repos were left in \(RepoPaths.normalized(folder).abbreviatingHome), which is missing."
    }

    // `missing` holds folder keys; only a ticked org's left folders are ever checked.
    static func missingLeftFolders(of owner: String, in sources: RepoSources, missing: Set<String>) -> [String] {
        guard let org = sources.orgs.first(where: { $0.id == owner.lowercased() }), org.enabled else { return [] }
        return org.leftIn.filter { missing.contains(RepoPaths.key($0)) && RepoPaths.key($0) != RepoPaths.key(org.folderPath) }
    }

    // A row speaks for its own org; the menu's wording is about everything.
    static func accessNote(_ problem: OrgProblem?, overHTTPS: Bool, setupProblem: SetupItem?) -> (message: String, command: String?)? {
        switch problem {
        case .ssoRequired, nil:
            return nil
        case .unreachable:
            return (unreachable, nil)
        case .accessRefused:
            // A login git saved earlier can outlive the GitHub token behind it; a setup problem has its own fix at the top of Settings.
            guard overHTTPS, setupProblem == nil else { return (accessRefused, nil) }
            return ("\(accessRefused) \(usesGhLogin)", SetupItem.gitLogin.command)
        }
    }
}
