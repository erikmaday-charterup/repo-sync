import Foundation

// The menu's one line of state: a headline, one sentence under it, and the tone of the dot beside them.
enum StatusLine {
    enum Tone: Equatable {
        case active, failure, attention, success, neutral
    }

    struct State {
        var isSyncing = false
        var isCloning = false
        var isStoppingClones = false
        var done = 0
        var total = 0
        // RestingLine's text when everything is up to date.
        var resting: String?
        var hasProblem = false
        var access: AccessState = .working
        var reachability: Reachability = .reachable
        var overHTTPS = true
        var lastSync: Date?
        var nextSync: Date?
    }

    static let syncing = "Syncing"
    static let cloning = "Cloning"
    static let checkingGitHub = "Checking GitHub"
    static let notSynced = "Not synced yet"

    static func headline(_ state: State, now: Date) -> String {
        if state.isSyncing { return state.isCloning ? cloning : syncing }
        if let resting = state.resting { return withoutFullStop(resting) }
        if hasGitHubProblem(state) {
            return "GitHub \(lowercasingFirst(AccessStatusText.header(state.access, reachability: state.reachability, overHTTPS: state.overHTTPS)))"
        }
        return synced(state, now: now)
    }

    static func detail(_ state: State, now: Date) -> String {
        if state.isSyncing {
            if state.isStoppingClones { return StoppedCloningCopy.stopping }
            return state.total == 0 ? checkingGitHub : "\(state.done) of \(state.total) repos"
        }
        let next = "Next sync \(lowercasingFirst(NextSyncText.text(next: state.nextSync, now: now, reachability: state.reachability)))"
        if state.resting != nil || hasGitHubProblem(state) { return "\(synced(state, now: now)). \(next)." }
        return next
    }

    static func tone(_ state: State) -> Tone {
        if state.isSyncing { return .active }
        if hasGitHubProblem(state) { return .failure }
        if state.hasProblem { return .attention }
        return state.resting == nil ? .neutral : .success
    }

    static func hasGitHubProblem(_ state: State) -> Bool {
        switch state.access {
        case .refused, .unreachable: return true
        case .unknown, .working: return false
        }
    }

    private static func synced(_ state: State, now: Date) -> String {
        guard state.lastSync != nil else { return notSynced }
        return "Synced \(lowercasingFirst(RelativeTime.ago(state.lastSync, now: now)))"
    }

    private static func withoutFullStop(_ text: String) -> String {
        text.hasSuffix(".") ? String(text.dropLast()) : text
    }

    private static func lowercasingFirst(_ text: String) -> String {
        text.prefix(1).lowercased() + text.dropFirst()
    }
}
