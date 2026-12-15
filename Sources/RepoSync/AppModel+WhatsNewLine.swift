import Foundation

@MainActor
extension AppModel {
    // Versions up to 1.2.0 stored no version, so a person with settings saved before this launch is coming from one of them.
    func noteLaunch(of current: Version?, wasSetUp: Bool) {
        guard !isPreview, let current else { return }
        let stored = defaults.string(forKey: Key.lastRunVersion)
        let pending = defaults.string(forKey: Key.updatedTo).flatMap(Version.init)
        let isNewer = stored.map { Version($0).map { $0 < current } ?? false } ?? wasSetUp
        updatedTo = isNewer ? current : pending.flatMap { $0 <= current ? $0 : nil }
        defaults.set(current.description, forKey: Key.lastRunVersion)
    }

    // Read before the sources load, which migrates 1.0.x's settings and saves them. 1.0.x kept one folder and no sources.
    static func wasSetUp(in defaults: UserDefaults, isPreview: Bool) -> Bool {
        guard !isPreview else { return false }
        return defaults.data(forKey: Key.repoSources) != nil || defaults.string(forKey: Key.folderPath) != nil
    }

    func openWhatsNew() {
        guard let version = updatedTo else { return }
        if let page = Updater.releasePage(version) { openURL(page) }
        updatedTo = nil
    }

    func dismissWhatsNew() {
        updatedTo = nil
    }

    func saveUpdatedTo() {
        guard !isPreview else { return }
        defaults.set(updatedTo?.description, forKey: Key.updatedTo)
    }
}
