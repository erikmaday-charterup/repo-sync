import Darwin
import Foundation

// Whether a worktree folder git can't find is really gone, or only somewhere Repo Sync can't see.
enum FolderCheck: Equatable {
    case gone
    case unsure
}

// The file system reads behind FolderCheck, swappable so tests can stand in a share or another drive.
struct FolderProbe {
    struct Mount: Equatable {
        let isLocal: Bool
        let type: String
        let mountedOn: String
    }

    // nil when something is at the path, otherwise the errno lstat gave.
    var leafError: (String) -> Int32?
    // The parent folder's entries, or nil when it isn't a folder Repo Sync can list.
    var parentEntries: (String) -> [String]?
    var mount: (String) -> Mount?

    static let live = FolderProbe(
        leafError: { path in
            var info = stat()
            return lstat(path, &info) == 0 ? nil : errno
        },
        parentEntries: { path in
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            return try? FileManager.default.contentsOfDirectory(atPath: path)
        },
        mount: { path in
            var info = statfs()
            guard statfs(path, &info) == 0 else { return nil }
            return Mount(
                isLocal: info.f_flags & UInt32(MNT_LOCAL) != 0,
                type: cString(info.f_fstypename),
                mountedOn: cString(info.f_mntonname)
            )
        }
    )

    private static func cString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }
}

extension FolderCheck {
    // Only the startup disk is surely the same disk the folder was made on; any other drive or share could be a different one, or not there yet.
    static let startupMounts: Set<String> = ["/", "/System/Volumes/Data"]
    static let automounter = "autofs"

    // Gone only when nothing is at the path and its parent folder is there, readable, not empty and on the startup disk; anything else could be a folder Repo Sync just can't see.
    // An empty parent may be the mount point a share left behind, so it never counts as proof.
    static func of(_ path: String, probe: FolderProbe = .live) -> FolderCheck {
        guard probe.leafError(path) == ENOENT else { return .unsure }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        guard let entries = probe.parentEntries(parent), entries.contains(where: { !$0.hasPrefix(".") }), let mount = probe.mount(parent),
              mount.isLocal, mount.type != automounter, startupMounts.contains(mount.mountedOn)
        else { return .unsure }
        return .gone
    }
}

// A path as one shell word: under home it starts with ~, and anything else is single-quoted when it needs to be.
enum ShellWord {
    private static let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+@%,:")

    static func path(_ path: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        if path.unicodeScalars.allSatisfy(plain.contains) {
            if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
            return path
        }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
