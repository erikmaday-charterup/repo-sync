import Foundation

// `RepoSync --sandbox <folder>` runs the whole app, onboarding included, against <folder> with its own settings and a stand-in GitHub.
enum RunMode: Equatable {
    case live
    case preview
    case sandbox(root: URL)

    static let sandboxFlag = "--sandbox"
    static let sandboxSettingsSuite = "com.erikmaday.RepoSync.sandbox"
    static let previewSettingsSuite = "com.erikmaday.RepoSync.preview"
    static let reposFolderName = "Code"

    private static let supportFolderName = "RepoSync"
    private static let previewFolderName = "RepoSyncPreview"
    private static let sandboxSupportFolderName = "support"
    private static let logName = "RepoSync.log"

    // nil when the flag is there without a folder, so a typo never falls back to the real settings and repos.
    static func from(arguments: [String]) -> RunMode? {
        guard let flag = arguments.firstIndex(of: sandboxFlag) else { return .live }
        guard arguments.indices.contains(flag + 1), !arguments[flag + 1].hasPrefix("-") else { return nil }
        return .sandbox(root: URL(fileURLWithPath: arguments[flag + 1], isDirectory: true).standardizedFileURL)
    }

    var isLive: Bool { self == .live }
    // The sandbox has no releases to check; preview only shows the button.
    var checksForUpdates: Bool {
        if case .sandbox = self { return false }
        return true
    }
    var syncs: Bool { self != .preview }

    // The sandbox only ever works inside its own folder, so choosing a real repos folder there is refused.
    func allowsFolder(_ path: String) -> Bool {
        guard case .sandbox(let root) = self else { return true }
        return FolderScope.contains(root.path, path)
    }

    // Checks unticked rows too, so ticking one later can't reach outside the sandbox.
    func allowsSources(_ sources: RepoSources) -> Bool {
        (sources.orgs.flatMap { [$0.folderPath] + $0.leftIn } + [sources.other?.folderPath].compactMap { $0 }).allSatisfy(allowsFolder)
    }

    func folders(applicationSupport: URL, home: URL, temporary: URL) -> RunFolders {
        switch self {
        case .live:
            return RunFolders(
                support: applicationSupport.appendingPathComponent(Self.supportFolderName, isDirectory: true),
                log: home.appendingPathComponent("Library/Logs").appendingPathComponent(Self.logName),
                home: home,
                repos: nil
            )
        case .preview:
            let support = temporary.appendingPathComponent(Self.previewFolderName, isDirectory: true)
            return RunFolders(
                support: support,
                log: support.appendingPathComponent(Self.logName),
                home: support,
                repos: support.appendingPathComponent(Self.reposFolderName, isDirectory: true)
            )
        case .sandbox(let root):
            let support = root.appendingPathComponent(Self.sandboxSupportFolderName, isDirectory: true)
            return RunFolders(support: support, log: support.appendingPathComponent(Self.logName), home: root, repos: nil)
        }
    }
}

struct RunFolders: Equatable {
    let support: URL
    let log: URL
    // Where onboarding suggests the repos folder.
    let home: URL
    // A fixed repos folder; nil means it comes from settings.
    let repos: URL?
}
