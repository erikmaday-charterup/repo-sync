import Foundation

struct LegacySettings: Equatable {
    let folderPath: String?
    let filter: RepoFilter
    let organizations: String
    let cloneOrgs: [String]
}

enum SourcesMigration {
    static func migrate(_ legacy: LegacySettings) -> RepoSources? {
        guard let folder = legacy.folderPath else { return nil }
        var owners: [String] = []
        let candidates = legacy.cloneOrgs + (legacy.filter == .organizations ? OrganizationList.parse(legacy.organizations) : [])
        for owner in candidates where !owners.contains(where: { $0.caseInsensitiveCompare(owner) == .orderedSame }) {
            owners.append(owner)
        }
        return RepoSources(
            orgs: owners.map { owner in
                let cloned = legacy.cloneOrgs.contains { $0.caseInsensitiveCompare(owner) == .orderedSame }
                return OrgFolder(owner: owner, folderPath: folder, enabled: true, clones: cloned)
            },
            other: legacy.filter == .allGitHub ? OtherRepos(enabled: true, folderPath: folder) : nil
        )
    }
}
