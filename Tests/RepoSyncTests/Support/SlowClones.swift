import Foundation

// Holds clones in git's own post-checkout hook, so a test can stop one that's really running with its folder written.
// The hook marks the folder when it starts and writes a late file if it's ever left to finish.
enum SlowClones {
    static let startedMarker = "hook-started"
    static let lateFile = "late-file"
    private static let templateKey = "init.templateDir"

    // Only clones whose folder name contains `marker` are held.
    static func makeTemplate(in root: URL, marker: String) throws -> URL {
        let template = root.appendingPathComponent("slow-template", isDirectory: true)
        let hooks = template.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        let hook = hooks.appendingPathComponent("post-checkout")
        let script = """
        #!/bin/sh
        case "$(basename "$PWD")" in
          *\(marker)*) touch "$PWD/\(startedMarker)"; sleep 30; touch "$PWD/\(lateFile)" ;;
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
