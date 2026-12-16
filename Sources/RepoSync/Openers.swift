import AppKit
import Foundation

struct Editor: Equatable, Identifiable {
    let name: String
    let bundleIdentifier: String

    var id: String { bundleIdentifier }

    // In the order one is picked when none is chosen.
    static let known: [Editor] = [
        Editor(name: "Visual Studio Code", bundleIdentifier: "com.microsoft.VSCode"),
        Editor(name: "Cursor", bundleIdentifier: "com.todesktop.230313mzl4w4u92"),
        Editor(name: "Zed", bundleIdentifier: "dev.zed.Zed"),
        Editor(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode"),
        Editor(name: "IntelliJ IDEA", bundleIdentifier: "com.jetbrains.intellij"),
        Editor(name: "IntelliJ IDEA CE", bundleIdentifier: "com.jetbrains.intellij.ce"),
        Editor(name: "WebStorm", bundleIdentifier: "com.jetbrains.WebStorm"),
        Editor(name: "PyCharm", bundleIdentifier: "com.jetbrains.pycharm"),
        Editor(name: "Sublime Text", bundleIdentifier: "com.sublimetext.4"),
        Editor(name: "Windsurf", bundleIdentifier: "com.exafunction.windsurf"),
        Editor(name: "Nova", bundleIdentifier: "com.panic.Nova"),
        Editor(name: "BBEdit", bundleIdentifier: "com.barebones.bbedit"),
        Editor(name: "TextMate", bundleIdentifier: "com.macromates.TextMate")
    ]

    static func installed(locate: (String) -> URL?) -> [Editor] {
        known.filter { locate($0.bundleIdentifier) != nil }
    }

    // The chosen one while it's still installed, else the first installed.
    static func chosen(_ choice: String?, installed: [Editor]) -> Editor? {
        installed.first { $0.bundleIdentifier == choice } ?? installed.first
    }
}

struct GitHubIdentity: Hashable {
    let owner: String
    let name: String
}

enum GitHubWeb {
    private static let base = "https://github.com/"
    private static let host = "github.com"
    private static let webHost = "www.github.com"
    // An ssh config alias for a second account, like github.com-work.
    private static let aliasPrefix = "github.com-"
    private static let schemes = ["https://", "http://", "ssh://", "git://"]
    private static let gitSuffix = ".git"

    static func couldNotFind(_ name: String) -> String { "Couldn't find \(name) on GitHub" }

    // The repo's page on GitHub, from what its origin is set to.
    static func page(forRemote remote: String) -> URL? {
        identity(forRemote: remote).flatMap { URL(string: base + $0.owner + "/" + $0.name) }
    }

    // The owner and name the origin address names.
    static func identity(forRemote remote: String) -> GitHubIdentity? {
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = schemes.first { trimmed.lowercased().hasPrefix($0) }
        var rest = String(trimmed.dropFirst(scheme?.count ?? 0))
        let hostEnd = rest.firstIndex(of: "/") ?? rest.endIndex
        if let at = rest[..<hostEnd].lastIndex(of: "@") { rest = String(rest[rest.index(after: at)...]) }
        // git@host:owner/name has a colon where a URL has its first slash.
        if scheme == nil, let colon = rest.firstIndex(of: ":"), colon < (rest.firstIndex(of: "/") ?? rest.endIndex) {
            rest.replaceSubrange(colon...colon, with: "/")
        }
        while rest.hasSuffix("/") { rest.removeLast() }
        if rest.lowercased().hasSuffix(gitSuffix) { rest.removeLast(gitSuffix.count) }
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        let named = parts[0].lowercased()
        guard named == host || named == webHost || named.hasPrefix(aliasPrefix) else { return nil }
        return GitHubIdentity(owner: parts[1], name: parts[2])
    }
}

@MainActor
extension AppModel {
    var editor: Editor? { Editor.chosen(editorChoice, installed: installedEditors) }

    func chooseEditor(_ bundleIdentifier: String) {
        editorChoice = bundleIdentifier
    }

    func refreshEditors() {
        let found = Editor.installed(locate: locateApp)
        if found != installedEditors { installedEditors = found }
    }

    func openInEditor(_ path: String) {
        guard let editor, let app = locateApp(editor.bundleIdentifier) else { return }
        openFolder(URL(fileURLWithPath: path), app)
    }

    // The editor, or Terminal when there is none.
    func openPreferred(_ path: String) {
        if let editor, locateApp(editor.bundleIdentifier) != nil { openInEditor(path) } else { openInTerminal(path) }
    }

    @discardableResult
    func openOnGitHub(_ path: String) -> Task<Void, Never> {
        Task {
            let remote = await Git.run(["config", "--get", "remote.origin.url"], in: URL(fileURLWithPath: path), timeout: 10)
            guard remote.ok, let page = GitHubWeb.page(forRemote: remote.stdout) else {
                return showResult(GitHubWeb.couldNotFind(URL(fileURLWithPath: path).lastPathComponent), failed: true)
            }
            openURL(page)
        }
    }

    func announce(_ notice: FailureNotice?) {
        guard notifiesFailures, let notice else { return }
        notifier.post(notice)
    }

    // Turning it on asks macOS first; a no turns it back off, and Settings says where to allow it.
    @discardableResult
    func setNotifiesFailures(_ on: Bool) -> Task<Void, Never>? {
        notificationsRefused = false
        notifiesFailures = on
        guard on else { return nil }
        return Task {
            guard await !notifier.requestPermission() else { return }
            notifiesFailures = false
            notificationsRefused = true
        }
    }
}
