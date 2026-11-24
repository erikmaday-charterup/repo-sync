import Foundation

enum SourcesStorage {
    // Migrates from the old keys only while `repoSources` is missing, and leaves the old keys as they are for downgrades.
    static func load(defaults: UserDefaults) -> RepoSources? {
        if let data = defaults.data(forKey: AppModel.Key.repoSources) {
            return (try? JSONDecoder().decode(RepoSources.self, from: data)).map(normalized)
        }
        guard let migrated = derived(from: legacy(in: defaults)) else { return nil }
        save(migrated, defaults: defaults)
        return migrated
    }

    static func save(_ sources: RepoSources, defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(normalized(sources)) else { return }
        defaults.set(data, forKey: AppModel.Key.repoSources)
    }

    // Older versions read only the first folder and the names excluded in it; exclusions are nil when the first folder didn't change.
    static func save(_ sources: RepoSources, lastFolder: String?, exclusions: Set<String>?, defaults: UserDefaults) {
        save(sources, defaults: defaults)
        if let lastFolder { defaults.set(lastFolder, forKey: AppModel.Key.folderPath) }
        if let exclusions {
            saveExclusions(exclusions, firstFolder: sources.folders.first ?? lastFolder.map(RepoPaths.normalized), defaults: defaults)
        }
    }

    static func derived(from legacy: LegacySettings) -> RepoSources? {
        SourcesMigration.migrate(legacy).map(normalized)
    }

    static func normalized(_ sources: RepoSources) -> RepoSources {
        RepoSources(
            orgs: sources.orgs.map {
                OrgFolder(
                    owner: $0.owner, folderPath: RepoPaths.normalized($0.folderPath), enabled: $0.enabled, clones: $0.clones,
                    leftIn: $0.leftIn.map(RepoPaths.normalized)
                )
            },
            other: sources.other.map { OtherRepos(enabled: $0.enabled, folderPath: RepoPaths.normalized($0.folderPath)) }
        )
    }

    static func legacy(in defaults: UserDefaults) -> LegacySettings {
        LegacySettings(
            folderPath: defaults.string(forKey: AppModel.Key.folderPath),
            filter: RepoFilter(rawValue: defaults.string(forKey: AppModel.Key.filter) ?? "") ?? .allGitHub,
            organizations: defaults.string(forKey: AppModel.Key.organizations) ?? "",
            cloneOrgs: defaults.stringArray(forKey: AppModel.Key.cloneOrgs) ?? []
        )
    }

    // Until exclusions are first saved by path, the old names stand for repos in the first folder.
    static func loadExclusions(defaults: UserDefaults, firstFolder: String?) -> Set<String> {
        if let paths = defaults.stringArray(forKey: AppModel.Key.pathExclusions) { return Set(paths) }
        guard let firstFolder else { return [] }
        return Set((defaults.stringArray(forKey: AppModel.Key.exclusions) ?? []).map { RepoPaths.path(of: $0, in: firstFolder) })
    }

    static func saveExclusions(_ paths: Set<String>, firstFolder: String?, defaults: UserDefaults) {
        defaults.set(paths.sorted(), forKey: AppModel.Key.pathExclusions)
        guard let firstFolder else { return }
        defaults.set(RepoPaths.names(in: firstFolder, of: paths).sorted(), forKey: AppModel.Key.exclusions)
    }
}
