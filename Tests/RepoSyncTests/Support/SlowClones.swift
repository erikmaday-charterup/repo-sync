import Foundation

// Holds clones in git's own post-checkout hook, so a test can stop one that's really running with its folder written.
// The hook writes its own pid and its sleep's, then marks the folder.
enum SlowClones {
    static let startedMarker = "hook-started"
    static let hookPidFile = "hook-pid"
    static let sleepPidFile = "sleep-pid"
    private static let templateKey = "init.templateDir"

    // Only clones whose folder name contains `marker` are held. `ignoringTerm` makes the hook and its sleep ignore SIGTERM.
    static func makeTemplate(in root: URL, marker: String, ignoringTerm: Bool = false) throws -> URL {
        let template = root.appendingPathComponent(ignoringTerm ? "stubborn-template" : "slow-template", isDirectory: true)
        let hooks = template.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        let hook = hooks.appendingPathComponent("post-checkout")
        let script = """
        #!/bin/sh
        case "$(basename "$PWD")" in
          *\(marker)*)
            \(ignoringTerm ? "trap '' TERM" : ":")
            sleep 30 &
            echo $! > "$PWD/\(sleepPidFile)"
            echo $$ > "$PWD/\(hookPidFile)"
            touch "$PWD/\(startedMarker)"
            wait ;;
        esac

        """
        try script.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        return template
    }

    // Adds the template to the config entries the environment already passes.
    static func environment(_ base: [String: String], template: URL) -> [String: String] {
        var environment = base
        let index = Int(base["GIT_CONFIG_COUNT"] ?? "") ?? 0
        environment["GIT_CONFIG_KEY_\(index)"] = templateKey
        environment["GIT_CONFIG_VALUE_\(index)"] = template.path
        environment["GIT_CONFIG_COUNT"] = String(index + 1)
        return environment
    }

    static func pids(in folder: URL) -> [pid_t] {
        [hookPidFile, sleepPidFile].compactMap { name in
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    static func isGone(_ pid: pid_t) -> Bool {
        kill(pid, 0) != 0
    }

    // Polls instead of sleeping a fixed time; false when `condition` never held.
    static func wait(seconds: Double = 20, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }
}
