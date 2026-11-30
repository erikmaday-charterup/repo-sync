import Foundation

struct WhatsNewRow: Equatable, Identifiable {
    let owner: String
    let folderPath: String
    let enabled: Bool
    let subtitle: String?
    let ssoHidden: Bool

    var id: String { owner.lowercased() }
}

struct FolderTarget: Equatable {
    let owner: String
    let folder: String
    let checksMoves: Bool
    let changesFolder: Bool
}

struct WhatsNewCommit: Equatable {
    let sources: RepoSources
    let folders: [FolderTarget]
    // Orgs whose repos are chosen next; they start cloning when that step finishes.
    let choosing: [String]
}

enum WhatsNew {
    static let title = "Sync more than one organization"
    static let smallPrint = "Nothing moves or changes until you press Continue."
    static let notNow = "Not now"
    private static let minimumOrganizations = 2

    static func body(organizations: Int) -> String {
        "You're in \(organizations) organizations on GitHub. Tick the ones to sync and pick a folder for each. They can all share one folder."
    }

    // nil memberships means the listing failed, so it waits for a launch where it works.
    static func shouldShow(shown: Bool, hasSources: Bool, memberships: [String]?) -> Bool {
        guard !shown, hasSources, let memberships else { return false }
        return hasSeveral(memberships)
    }

    static func hasSeveral(_ memberships: [String]) -> Bool {
        Set(memberships.map { $0.lowercased() }).count >= minimumOrganizations
    }

    static func draft(sources: RepoSources, memberships: Memberships, defaultFolder: String) -> RepoSources {
        let rows = OrganizationRows.rows(sources: sources, memberships: memberships, defaultFolder: defaultFolder)
        let saved = Dictionary(sources.orgs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return RepoSources(
            orgs: rows.map { saved[$0.id] ?? OrgFolder(owner: $0.owner, folderPath: $0.folderPath, enabled: false) },
            other: sources.other
        )
    }

    static func rows(draft: RepoSources, saved: RepoSources, memberships: Memberships, local: [RepoRef], repoCounts: [String: Int]) -> [WhatsNewRow] {
        draft.orgs.map { org in
            let before = saved.orgs.first { $0.id == org.id }
            let onDisk = local.filter { $0.owner.caseInsensitiveCompare(org.owner) == .orderedSame }
            let subtitle: String?
            if before != nil && !memberships.contains(org.owner) {
                subtitle = OrganizationRows.notMemberSubtitle
            } else if let before, before.enabled {
                subtitle = before.clones ? syncingSubtitle(onDisk.count) : OrganizationRows.notCloningSubtitle
            } else {
                subtitle = newOrgSubtitle(repoCount: repoCounts[org.id], onDisk: onDisk)
            }
            return WhatsNewRow(
                owner: org.owner, folderPath: org.folderPath, enabled: org.enabled, subtitle: subtitle, ssoHidden: memberships.hides(org.owner)
            )
        }
    }

    static func ownersToCount(draft: RepoSources, saved: RepoSources, memberships: Memberships) -> [String] {
        draft.orgs
            .filter { org in
                let syncing = saved.orgs.contains { $0.id == org.id && $0.enabled }
                return !syncing && memberships.contains(org.owner) && !memberships.hides(org.owner)
            }
            .map(\.owner)
    }

    static func committing(draft: RepoSources, saved: RepoSources, memberships: Memberships) -> WhatsNewCommit {
        var orgs: [OrgFolder] = []
        var folders: [FolderTarget] = []
        var choosing: [String] = []
        for org in draft.orgs {
            let folder = RepoPaths.normalized(org.folderPath)
            guard let before = saved.orgs.first(where: { $0.id == org.id }) else {
                guard org.enabled else { continue }
                orgs.append(OrgFolder(owner: org.owner, folderPath: folder, enabled: true, clones: false))
                folders.append(FolderTarget(owner: org.owner, folder: folder, checksMoves: true, changesFolder: false))
                choosing.append(org.owner)
                continue
            }
            var kept = before
            kept.enabled = org.enabled
            if org.enabled && memberships.contains(org.owner) && (!before.enabled || !before.clones) {
                kept.clones = false
                choosing.append(org.owner)
            }
            orgs.append(kept)
            if RepoPaths.key(folder) != RepoPaths.key(before.folderPath) {
                folders.append(FolderTarget(owner: org.owner, folder: folder, checksMoves: org.enabled, changesFolder: true))
            }
        }
        return WhatsNewCommit(sources: RepoSources(orgs: orgs, other: saved.other), folders: folders, choosing: choosing)
    }

    // A move is offered when an org has repos on disk outside the folder it will use.
    static func expectsMoves(_ commit: WhatsNewCommit, local: [RepoRef]) -> Bool {
        commit.folders.contains { target in
            target.checksMoves && local.contains { repo in
                repo.owner.caseInsensitiveCompare(target.owner) == .orderedSame && RepoPaths.key(repo.folder) != RepoPaths.key(target.folder)
            }
        }
    }

    private static func syncingSubtitle(_ count: Int) -> String? {
        switch count {
        case 0: return nil
        case 1: return "Syncing 1 repo now"
        default: return "Syncing \(count) repos now"
        }
    }

    private static func newOrgSubtitle(repoCount: Int?, onDisk: [RepoRef]) -> String? {
        var seen = Set<String>()
        let folders = onDisk.map { RepoPaths.normalized($0.folder) }.filter { seen.insert(RepoPaths.key($0)).inserted }
        let place = "already in \(MoveSummary.folders(folders))"
        switch (repoCount, onDisk.count) {
        case (nil, 0): return nil
        case (nil, let here): return "\(repos(here)) \(place)"
        case (let total?, 0): return repos(total)
        case (let total?, let here): return "\(repos(total)), \(here) \(place)"
        }
    }

    private static func repos(_ count: Int) -> String {
        count == 1 ? "1 repo" : "\(count) repos"
    }
}

// Ticks and folders picked in onboarding, kept apart from the settings until the step's Continue.
enum OrgDraft {
    static func ticking(_ owner: String, _ ticked: Bool, in draft: RepoSources) -> RepoSources {
        updating(owner, in: draft) { org in
            var changed = org
            changed.enabled = ticked
            return changed
        }
    }

    static func choosingFolder(_ folder: String, for owner: String, in draft: RepoSources) -> RepoSources {
        updating(owner, in: draft) { org in
            var changed = org
            changed.folderPath = RepoPaths.normalized(folder)
            return changed
        }
    }

    private static func updating(_ owner: String, in draft: RepoSources, _ change: (OrgFolder) -> OrgFolder) -> RepoSources {
        let id = owner.lowercased()
        return RepoSources(orgs: draft.orgs.map { $0.id == id ? change($0) : $0 }, other: draft.other)
    }
}

enum NewInstall {
    static let title = "Where should your repos live?"
    static let body = "Pick the organizations to sync and a folder for each. Repo Sync leaves repos that are already there alone."

    // With one org there's nothing to choose, so it starts ticked; with none, other repos are all there is.
    static func draft(memberships: Memberships, folder: String) -> RepoSources {
        var seen = Set<String>()
        let owners = memberships.all
            .filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let path = RepoPaths.normalized(folder)
        return RepoSources(
            orgs: owners.map { OrgFolder(owner: $0, folderPath: path, enabled: owners.count == 1) },
            other: OtherRepos(enabled: owners.isEmpty, folderPath: path)
        )
    }

    static func canContinue(_ draft: RepoSources) -> Bool {
        draft.orgs.contains(where: \.enabled) || draft.other?.enabled == true
    }

    // Orgs start cloning only once their repos were shown and chosen.
    static func committing(_ draft: RepoSources) -> RepoSources {
        RepoSources(
            orgs: draft.orgs.filter(\.enabled).map {
                OrgFolder(owner: $0.owner, folderPath: RepoPaths.normalized($0.folderPath), enabled: true, clones: false)
            },
            other: draft.other?.enabled == true ? draft.other : nil
        )
    }
}
