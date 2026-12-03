import Foundation

struct SettlingStash: Equatable {
    let stash: RepoSyncStash
    let index: Int
}

enum StashSettling {
    static let hold: TimeInterval = 1
    static let ease: TimeInterval = 0.2

    // The restored stash is already gone from the list, so the row is put back where it was while its check shows.
    static func rows(_ stashes: [RepoSyncStash], settling: SettlingStash?) -> [RepoSyncStash] {
        guard let settling, !stashes.contains(where: { $0.hash == settling.stash.hash }) else { return stashes }
        var rows = stashes
        rows.insert(settling.stash, at: min(max(settling.index, 0), rows.count))
        return rows
    }

    // A restore onto the stashed branch says everything the check does; moves to a new branch or a worktree still get the banner.
    static func settlesOnRow(_ mode: RestoreMode) -> Bool {
        if case .usual = mode { return true }
        return false
    }
}

// Holds the restored row on screen for `StashSettling.hold`, then lets it go.
@MainActor
final class StashSettler {
    typealias Schedule = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

    private let schedule: Schedule
    private var cancelPending: (() -> Void)?
    private(set) var current: SettlingStash?

    init(schedule: @escaping Schedule = StashSettler.afterDelay) {
        self.schedule = schedule
    }

    var isSettling: Bool { current != nil }

    func begin(_ settling: SettlingStash, release: @escaping @MainActor () -> Void) {
        cancelPending?()
        current = settling
        cancelPending = schedule(StashSettling.hold) { [weak self] in
            self?.current = nil
            self?.cancelPending = nil
            release()
        }
    }

    func cancel() {
        cancelPending?()
        cancelPending = nil
        current = nil
    }

    static func afterDelay(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        }
        return { task.cancel() }
    }
}
