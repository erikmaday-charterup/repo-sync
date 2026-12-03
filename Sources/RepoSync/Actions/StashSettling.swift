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

    // The check says everything only when the changes came back in the main checkout and it stayed on its branch;
    // a branch switch, a new branch or a worktree still gets the banner.
    static func settlesOnRow(_ outcome: RestoreOutcome, mode: RestoreMode) -> Bool {
        guard case .usual = mode, case .restored(_, _, _, let switchedBranch) = outcome else { return false }
        return !switchedBranch
    }
}

// Keeps the restored row's check on screen until the list has reloaded and at least `StashSettling.hold` has passed, then lets it go.
@MainActor
final class StashSettler {
    typealias Schedule = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

    private let schedule: Schedule
    private var cancelPending: (() -> Void)?
    private var release: (@MainActor () -> Void)?
    private var holding = false
    private var reloading = false
    private(set) var current: SettlingStash?

    init(schedule: @escaping Schedule = StashSettler.afterDelay) {
        self.schedule = schedule
    }

    var isSettling: Bool { current != nil }

    // Called as the check appears, before the list reloads; a settle already showing is dropped without its ease.
    func begin(_ settling: SettlingStash, release: @escaping @MainActor () -> Void) {
        cancelPending?()
        current = settling
        self.release = release
        holding = true
        reloading = true
        cancelPending = schedule(StashSettling.hold) { [weak self] in
            guard let self, current == settling else { return }
            cancelPending = nil
            holding = false
            releaseIfDone()
        }
    }

    func reloadFinished(_ settling: SettlingStash) {
        guard current == settling else { return }
        reloading = false
        releaseIfDone()
    }

    // Nobody sees the check with the panel closed, so the row goes as soon as the list no longer has it.
    func panelClosed() {
        guard current != nil else { return }
        cancelPending?()
        cancelPending = nil
        holding = false
        releaseIfDone()
    }

    func cancel() {
        cancelPending?()
        cancelPending = nil
        release = nil
        current = nil
    }

    private func releaseIfDone() {
        guard current != nil, !holding, !reloading else { return }
        let release = release
        self.release = nil
        current = nil
        release?()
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
