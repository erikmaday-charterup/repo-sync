import Foundation

struct Memberships: Equatable {
    let logins: [String]
    let ssoHidden: [String]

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
    // Both false until your memberships are listed.
    let notMember: Bool
    let isMember: Bool
    let ssoHidden: Bool

    var id: String { owner.lowercased() }

    var subtitle: String? {
        guard enabled else { return nil }
        if notMember { return OrganizationRows.notMemberSubtitle }
        return clones ? nil : OrganizationRows.notCloningSubtitle
    }

    // A login that isn't an org can't be listed, so cloning is only offered once it's known to be one of yours.
    var offersChoosingRepos: Bool { enabled && !clones && isMember }

    var removable: Bool { isSaved && notMember }
}

// An org's repos still in folders it left, so its row can offer to move them.
struct LeftRepos: Equatable {
    let folders: [String]
    let count: Int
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
    static let notCloningSubtitle = "Repos already here keep syncing. Nothing new is cloned."
    static let otherReposSubtitle = "Other repos in this folder keep syncing. Nothing is cloned."
    static let otherReposLabel = "Other GitHub repos"
    static let chooseReposToClone = "Choose repos to clone"
    static let ssoNote = "GitHub hides this organization's repos until gh's login is approved for its single sign-on."
    static let howToFix = "How to fix"
    static let ssoSteps = [
        "1. Open github.com and sign in.",
        "2. Open the organization's page and sign in through its single sign-on.",
        "3. In Terminal, run the command below (or gh auth login again) so gh's login is approved for the organization.",
        "4. Come back and try again, or wait for the next sync."
    ]
    static let ssoCommand = "gh auth refresh -h github.com"
    static let remove = "Remove"
    static let missingFolder = "This folder is missing."
    static let forgetFolder = "Forget this folder"
    static let accessRefused = "GitHub refused access to this organization, so its repos weren't pulled."
    static let unreachable = "Couldn't reach GitHub for this organization, so its repos weren't pulled."
    static let usesGhLogin = "This makes git use gh's login:"
    static let chooseFolder = "Choose folder…"
    static let listLoading = "Getting your organizations from GitHub…"
    static let listIncomplete = "Couldn't get your organizations from GitHub, so some may be missing."

    static func checking(_ folder: String) -> String {
        "Checking \(RepoPaths.normalized(folder).abbreviatingHome)…"
    }

    static func stillIn(_ left: LeftRepos) -> String {
        let repos = left.count == 1 ? "1 repo is" : "\(left.count) repos are"
        return "\(repos) still in \(MoveSummary.folders(left.folders))."
    }

    static func moveThem(count: Int) -> String {
        count == 1 ? "Move it" : "Move them"
    }

    // Until memberships are known the rows are only the saved ones, so the list may be missing some.
    static func listNote(memberships: Memberships?, isLoading: Bool) -> String? {
        guard memberships == nil else { return nil }
        return isLoading ? listLoading : listIncomplete
    }

    static func folderMenuLabel(_ owner: String) -> String {
        "Folder for \(owner)"
    }

    static func rows(sources: RepoSources, memberships: Memberships?, defaultFolder: String) -> [OrgRow] {
        let saved = sources.orgs.map { org in
            OrgRow(
                owner: org.owner, folderPath: org.folderPath, enabled: org.enabled, clones: org.clones, isSaved: true,
                notMember: memberships.map { !$0.contains(org.owner) } ?? false, isMember: memberships?.contains(org.owner) ?? false,
                ssoHidden: memberships?.hides(org.owner) ?? false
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
        return updating(row.owner, in: sources) { org in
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
        updating(owner, in: sources) { org in
            var unticked = org
            unticked.enabled = false
            return unticked
        }
    }

    static func cloningNewRepos(_ owner: String, in sources: RepoSources) -> RepoSources {
        updating(owner, in: sources) { org in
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
        return updating(owner, in: sources) { org in
            var moved = org
            moved.folderPath = RepoPaths.normalized(folder)
            moved.leftIn = left
            return moved
        }
    }

    // Folders still holding an org's repos keep syncing for it; an org that isn't saved has nothing to keep.
    static func keepingLeft(_ folders: [String], of owner: String, in sources: RepoSources) -> RepoSources {
        updating(owner, in: sources) { org in
            var kept = org
            var seen = Set([RepoPaths.key(org.folderPath)] + org.leftIn.map(RepoPaths.key))
            kept.leftIn = org.leftIn + folders.map(RepoPaths.normalized).filter { seen.insert(RepoPaths.key($0)).inserted }
            return kept
        }
    }

    // A ticked org's repos in the folders it left; missing folders have their own note.
    static func reposLeft(of owner: String, in sources: RepoSources, repos: [RepoRef]) -> LeftRepos? {
        guard let org = sources.orgs.first(where: { $0.id == owner.lowercased() }), org.enabled else { return nil }
        let leftKeys = Set(org.leftIn.map(RepoPaths.key)).subtracting([RepoPaths.key(org.folderPath)])
        let left = repos.filter { $0.owner.caseInsensitiveCompare(owner) == .orderedSame && leftKeys.contains(RepoPaths.key($0.folder)) }
        guard !left.isEmpty else { return nil }
        let folders = org.leftIn.filter { folder in left.contains { RepoPaths.key($0.folder) == RepoPaths.key(folder) } }
        return LeftRepos(folders: folders.map(RepoPaths.normalized), count: left.count)
    }

    // GitHub lists an org's public repos to anyone, so an org you're no longer in stops cloning until you choose its repos again.
    static func stoppingCloning(notIn memberships: Memberships, in sources: RepoSources) -> RepoSources {
        RepoSources(
            orgs: sources.orgs.map { org in
                guard org.clones, !memberships.contains(org.owner) else { return org }
                var stopped = org
                stopped.clones = false
                return stopped
            },
            other: sources.other
        )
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

    private static func updating(_ owner: String, in sources: RepoSources, _ change: (OrgFolder) -> OrgFolder) -> RepoSources {
        let id = owner.lowercased()
        return RepoSources(orgs: sources.orgs.map { $0.id == id ? change($0) : $0 }, other: sources.other)
    }
}
