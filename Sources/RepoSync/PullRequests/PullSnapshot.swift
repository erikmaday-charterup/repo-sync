import Foundation

struct SetAside: Codable, Equatable {
    let state: PullState
    let head: String
}

struct PullMemory: Codable, Equatable {
    // As last read, before settling.
    var pull: WatchedPull
    // Computed from the settled pull.
    var state: PullState
    // The last result other than .pending, for this head.
    var checks: WatchedPull.Checks
    // The last value other than .unknown on this head.
    var mergeable: WatchedPull.Mergeable
    // States already notified, or already known, on `head`.
    var notified: Set<PullState>
    var head: String
    // The round that first saw `head`.
    var headSeen: Date
    // The settled-pushes notice for `head` went out, or isn't owed.
    var commitsNotified: Bool
    var seenReviews: Set<String>
    // The last change worth the Updated mark.
    var updated: Date?
    // Someone else's PR not read since this round; forgotten after `PullChanges.missingGrace`.
    var missingSince: Date?
}

struct PullSnapshot: Codable, Equatable {
    static let version = 1

    var version: Int
    var login: String
    var pulls: [String: PullMemory]
    var setAside: [String: SetAside]
}

extension PullSnapshot {
    func settingAside(id: String) -> PullSnapshot {
        guard let memory = pulls[id] else { return self }
        var copy = self
        copy.setAside[id] = SetAside(state: memory.state, head: memory.head)
        return copy
    }

    func bringingBack(_ id: String) -> PullSnapshot {
        var copy = self
        copy.setAside[id] = nil
        return copy
    }
}
