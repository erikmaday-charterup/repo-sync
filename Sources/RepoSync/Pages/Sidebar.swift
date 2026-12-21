import AppKit
import SwiftUI

struct SidebarItem: Equatable {
    let scope: RepoScope
    let title: String
    let glyph: Glyph
    let count: Int?
    let spokenTitle: String

    init(scope: RepoScope, title: String, glyph: Glyph, count: Int? = nil, spokenTitle: String? = nil) {
        self.scope = scope
        self.title = title
        self.glyph = glyph
        self.count = count
        self.spokenTitle = spokenTitle ?? title
    }
}

struct ScopeCounts {
    let all: Int
    let notPulled: Int
    let offMain: Int
    let worktrees: Int
    let cleanUp: Int
    let localWork: Int
    let archived: Int
    // Nil hides the item, with watching off.
    let pullRequests: Int?
}

enum SidebarCopy {
    static let all = "All repos"
    static let notPulled = "Not pulled"
    static let worktrees = "Worktrees"
    static let offDefault = "Off default"
    static let history = "History"
    static let settings = "Settings"

    static func accessibilityLabel(_ item: SidebarItem) -> String {
        item.count.map { "\(item.spokenTitle), \($0)" } ?? item.spokenTitle
    }

    // Only the sidebar shortens it; the page's title, VoiceOver and the menu keep it whole.
    static func offMain(defaultBranches: [String], count: Int) -> SidebarItem {
        let full = BackToMainLabel.offTitle(defaultBranches: defaultBranches)
        let fits = titleWidth(full) <= titleWidth(offDefault)
        return SidebarItem(scope: .offMain, title: fits ? full : offDefault, glyph: .branch, count: count, spokenTitle: full)
    }

    static func titleWidth(_ title: String) -> CGFloat {
        TextSize.body.width(of: title, weight: .medium)
    }

    private static func pullRequests(count: Int) -> SidebarItem {
        SidebarItem(scope: .pullRequests, title: PullRequestsCopy.tabTitle, glyph: .pullRequest, count: count)
    }

    static func groups(_ counts: ScopeCounts, defaultBranches: [String]) -> [[SidebarItem]] {
        let archived = SidebarItem(scope: .archived, title: GitHubChangeCopy.archivedScopeTitle, glyph: .archived, count: counts.archived)
        return [
            [
                SidebarItem(scope: .all, title: all, glyph: .repos, count: counts.all),
                SidebarItem(scope: .notPulled, title: notPulled, glyph: .notPulled, count: counts.notPulled),
                offMain(defaultBranches: defaultBranches, count: counts.offMain),
                SidebarItem(scope: .worktrees, title: worktrees, glyph: .folder, count: counts.worktrees)
            ],
            [
                SidebarItem(scope: .localWork, title: LocalWorkCopy.scopeTitle, glyph: .localWork, count: counts.localWork),
                SidebarItem(scope: .cleanUp, title: CleanUpCopy.title, glyph: .branches, count: counts.cleanUp)
            ] + (counts.archived > 0 ? [archived] : []) + (counts.pullRequests.map { [pullRequests(count: $0)] } ?? []),
            [
                SidebarItem(scope: .history, title: history, glyph: .history),
                SidebarItem(scope: .settings, title: settings, glyph: .settings)
            ]
        ]
    }
}

struct Sidebar: View {
    static let compactWidth: CGFloat = 70
    static let statusWidth = Metric.sidebar - 2 * (inset + statusInset)
    private static let inset: CGFloat = 10
    private static let statusInset: CGFloat = 8
    // The window's close, minimize and zoom buttons sit above the first item.
    private static let topInset: CGFloat = 36

    @Binding var selection: RepoScope
    let groups: [[SidebarItem]]
    let isCompact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(groups.indices, id: \.self) { index in
                if index > 0 { LineRule(inset: isCompact ? 15 : 8).padding(.vertical, 7) }
                ForEach(groups[index], id: \.scope) { item in
                    SidebarRow(item: item, isSelected: selection == item.scope, isCompact: isCompact) { selection = item.scope }
                }
            }
            Spacer(minLength: 12)
            if !isCompact { SidebarStatus().padding(.horizontal, Self.statusInset) }
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, Self.topInset)
        .padding(.bottom, 14)
        .frame(width: isCompact ? Self.compactWidth : Metric.sidebar)
        .accessibilityElement(children: .contain)
    }
}

private struct SidebarRow: View {
    let item: SidebarItem
    let isSelected: Bool
    let isCompact: Bool
    let action: () -> Void
    @State private var hovering = false

    private var needsAttention: Bool { item.scope == .notPulled && (item.count ?? 0) > 0 }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                GlyphIcon(item.glyph).frame(width: 16).foregroundStyle(isSelected ? Palette.ink : Palette.ink2)
                if !isCompact {
                    Text(item.title).text(.body, isSelected ? .medium : .regular, isSelected ? Palette.ink : Palette.ink2)
                    Spacer(minLength: 4)
                    if let count = item.count {
                        Text("\(count)").text(.small, needsAttention ? .medium : .regular, needsAttention ? Palette.amberText : Palette.ink3).monospacedDigit()
                    }
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: Metric.row, maxHeight: Metric.row)
            .background(RoundedRectangle(cornerRadius: Radius.m).fill(isSelected ? Palette.selected : hovering ? Palette.hover : .clear))
            .overlay(alignment: .topTrailing) {
                if isCompact && needsAttention { KeySquare(color: Palette.amber).padding(5) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(isCompact || item.title != item.spokenTitle ? SidebarCopy.accessibilityLabel(item) : "")
        .accessibilityLabel(SidebarCopy.accessibilityLabel(item))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SidebarStatus: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let state = model.statusLineState
            VStack(alignment: .leading, spacing: 5) {
                Text(StatusLine.headline(state)).text(.small, .medium).fixedSize(horizontal: false, vertical: true)
                RepoBar(parts: StatusLine.parts(state))
                Text(StatusLine.shortDetail(state, now: context.date)).text(.tiny, .regular, Palette.ink3).lineLimit(1)
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
        }
    }
}
