import Foundation

// What the bottom bar says, and whether Delete asks first.
struct CleanUpBarContent: Equatable {
    struct Question: Equatable {
        let title: String
        let details: [String]
    }

    // What to do when nothing is ticked.
    let hint: String?
    let button: String?
    // Commits on this Mac alone.
    let warning: String?
    let hiddenNote: String?
    // Nil when everything ticked can go at once.
    let question: Question?
    // A ticked row's folder is still being read.
    let isReading: Bool

    // `named` is the only row it's about, when it was asked from that row's menu.
    static func make(ticked: [CleanUpItem], hidden: Int, named: CleanUpItem? = nil) -> CleanUpBarContent {
        guard !ticked.isEmpty else {
            return CleanUpBarContent(hint: CleanUpCopy.nothingTicked, button: nil, warning: nil, hiddenNote: nil, question: nil, isReading: false)
        }
        let delete = named.map(CleanUpCopy.delete)
            ?? CleanUpCopy.delete(branches: ticked.filter { $0.branch != nil }.count, folders: ticked.filter { $0.folder != nil }.count)
        // A settled row's changes are all on the default branch, whatever its own commits are called.
        let unsettled = ticked.filter { !$0.isSettled }
        let onlyHere = CommitCount(unsettled.map { ($0.onlyHereCommits, $0.isOnlyHereCounted) })
        let unmerged = CommitCount(unsettled.map { ($0.unmergedCommits, $0.isUnmergedCounted) })
        return CleanUpBarContent(
            hint: nil, button: delete, warning: onlyHere.isNone ? nil : CleanUpCopy.onlyHere(onlyHere.known),
            hiddenNote: hidden > 0 ? CleanUpCopy.hidden(hidden) : nil,
            question: question(delete, about: ticked, unmerged: unmerged, onlyHere: onlyHere), isReading: ticked.contains(where: \.needsFolderCheck)
        )
    }

    private static func question(_ delete: String, about ticked: [CleanUpItem], unmerged: CommitCount, onlyHere: CommitCount) -> Question? {
        let folders = ticked.compactMap(\.folder), missing = ticked.compactMap(\.missingEntry).count
        guard !folders.isEmpty || missing > 0 || !unmerged.isNone || !onlyHere.isNone else { return nil }
        // The amber line already covers commits that are on this Mac alone.
        let saysUnmerged = !unmerged.isNone && unmerged != onlyHere
        let details = [
            saysUnmerged ? CleanUpCopy.unmerged(unmerged.known) : nil,
            folders.isEmpty ? nil : CleanUpCopy.foldersGo(folders.count, ignored: IgnoredFiles.toName(in: folders.flatMap(\.ignored))),
            missing > 0 ? CleanUpCopy.missingFolders(missing) : nil,
            ticked.contains { $0.branch != nil } ? CleanUpCopy.canBePutBack : nil
        ]
        return Question(title: "\(delete)?", details: details.compactMap { $0 })
    }

    private struct CommitCount: Equatable {
        let isNone: Bool
        // Nil when git couldn't count some of them.
        let known: Int?

        init(_ counts: [(count: Int, isCounted: Bool)]) {
            let total = counts.map(\.count).reduce(0, +)
            isNone = total == 0
            known = counts.allSatisfy(\.isCounted) ? total : nil
        }
    }
}

// The question in the bar, and exactly what it's about.
struct CleanUpQuestion: Equatable {
    let items: [CleanUpItem]
    // Asked from one row's menu, so the other ticks have no part in it.
    var isAboutOneRow = false

    var isNeeded: Bool { content(hidden: 0).question != nil }
    var isReading: Bool { content(hidden: 0).isReading }

    func content(hidden: Int) -> CleanUpBarContent {
        CleanUpBarContent.make(ticked: items, hidden: hidden, named: isAboutOneRow ? items.first : nil)
    }

    // The same question about what's there now, or nil when nothing is left to ask about.
    func following(_ ticks: CleanUpTicks, in items: [CleanUpItem]) -> CleanUpQuestion? {
        let now = isAboutOneRow ? items.filter(isStillAbout) : ticks.ticked(in: items)
        let question = CleanUpQuestion(items: now, isAboutOneRow: isAboutOneRow)
        return question.isNeeded ? question : nil
    }

    private func isStillAbout(_ item: CleanUpItem) -> Bool {
        items.contains { $0.id == item.id && $0.tip == item.tip && $0.reason.group == item.reason.group } && item.canBeTicked && !item.needsFolderCheck
    }
}

// Which of the files git ignores to name, as git lists them: a folder ends with a slash.
enum IgnoredFiles {
    private static let settingsStart = ".env"
    private static let separator = "/"
    private static let copyStart = "._"
    private static let madeByMacOS: Set<String> = [
        ".DS_Store", ".localized", "Icon\r", ".apdisk", ".VolumeIcon.icns", ".com.apple.timemachine.donotpresent", ".AppleDB", ".AppleDesktop",
        ".AppleDouble", ".DocumentRevisions-V100", ".Spotlight-V100", ".TemporaryItems", ".Trashes", ".fseventsd"
    ]

    // Nil when only files macOS makes by itself are there.
    static func toName(in paths: [String]) -> String? {
        let own = paths.filter { !isMadeByMacOS($0) }
        let files = own.filter { !$0.hasSuffix(separator) }
        return files.first { name(of: $0).hasPrefix(settingsStart) } ?? files.first ?? own.first
    }

    private static func isMadeByMacOS(_ path: String) -> Bool {
        let name = name(of: path)
        return madeByMacOS.contains(name) || name.hasPrefix(copyStart)
    }

    private static func name(of path: String) -> String {
        path.split(separator: separator).last.map(String.init) ?? path
    }
}
