import Foundation

// The rows the page shows under its filter, by group.
struct CleanUpList {
    struct Section {
        let group: CleanUpGroup
        let items: [CleanUpItem]
    }

    let shown: [CleanUpItem]
    let groups: [Section]

    init(items: [CleanUpItem], query: String) {
        let needle = query.trimmingCharacters(in: .whitespaces)
        shown = needle.isEmpty ? items : items.filter { Self.matches($0, needle: needle) }
        let byGroup = Dictionary(grouping: shown, by: \.reason.group)
        groups = CleanUpGroup.allCases.compactMap { group in byGroup[group].map { Section(group: group, items: $0) } }
    }

    var uncheckedIDs: Set<String> {
        Set(shown.filter { $0.canBeTicked && $0.needsFolderCheck }.map(\.id))
    }

    func hidden(of ticked: [CleanUpItem]) -> Int {
        let ids = Set(shown.map(\.id))
        return ticked.filter { !ids.contains($0.id) }.count
    }

    private static func matches(_ item: CleanUpItem, needle: String) -> Bool {
        [item.repoName, item.name].contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

// What an opened row says about the commits that aren't on the default branch.
struct OpenedCommits: Equatable {
    private static let shown = 5
    // One more than fits, which tells whether there are more when git couldn't count them.
    static let limit = shown + 1

    let lines: [String]
    let note: String?

    var isEmpty: Bool { lines.isEmpty && note == nil }

    init(lines: [String], note: String?) {
        self.lines = lines
        self.note = note
    }

    // `subjects` is nil when git couldn't read them.
    init(subjects: [String]?, of item: CleanUpItem) {
        guard let subjects else {
            self.init(lines: [], note: CleanUpCopy.commitsUnreadable)
            return
        }
        let lines = Array(subjects.prefix(Self.shown))
        let known = item.isUnmergedCounted && !lines.isEmpty ? item.unmergedCommits : 0
        let more = max(known, subjects.count) - lines.count
        self.init(lines: lines, note: more > 0 ? CleanUpCopy.moreCommits(item.isUnmergedCounted ? more : nil) : nil)
    }
}
