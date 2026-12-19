import Foundation

struct PullRow: Identifiable, Equatable {
    let id: String
    let repo: String
    let number: Int
    let title: String
    let url: URL
    let state: PullState
    let author: String
    let lastActivity: Date
    // Only within the last 24 hours.
    let updated: Date?
}

struct PullBoard: Equatable {
    static let updatedFor: TimeInterval = 86_400

    // Every group has a key, empty or not.
    var groups: [PullGroup: [PullRow]]
    // needsYou + readyToMerge.
    var count: Int
    // waiting + teamReview + drafts + setAside.
    var moreOpen: Int

    static let empty = PullBoard(groups: Dictionary(uniqueKeysWithValues: PullGroup.allCases.map { ($0, []) }), count: 0, moreOpen: 0)

    static func make(_ snapshot: PullSnapshot, me: String, now: Date) -> PullBoard {
        var board = empty
        for (id, memory) in snapshot.pulls where memory.missingSince == nil {
            let group = snapshot.setAside[id] != nil ? PullGroup.setAside : PullStates.group(of: memory.state)
            board.groups[group, default: []].append(row(memory, now: now))
        }
        for group in PullGroup.allCases {
            board.groups[group]?.sort { ($0.lastActivity, $1.id) > ($1.lastActivity, $0.id) }
        }
        board.count = rows(board, [.needsYou, .readyToMerge])
        board.moreOpen = rows(board, [.waiting, .teamReview, .drafts, .setAside])
        return board
    }

    func row(id: String) -> PullRow? {
        groups.values.lazy.compactMap { $0.first { $0.id == id } }.first
    }

    private static func rows(_ board: PullBoard, _ groups: [PullGroup]) -> Int {
        groups.reduce(0) { $0 + (board.groups[$1]?.count ?? 0) }
    }

    private static func row(_ memory: PullMemory, now: Date) -> PullRow {
        let pull = memory.pull
        let updated = memory.updated.flatMap { now.timeIntervalSince($0) < Self.updatedFor ? $0 : nil }
        return PullRow(
            id: pull.id, repo: pull.repo, number: pull.number, title: pull.title, url: pull.url, state: memory.state,
            author: pull.author, lastActivity: pull.updatedAt, updated: updated
        )
    }
}
