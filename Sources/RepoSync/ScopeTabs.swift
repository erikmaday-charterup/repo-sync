import AppKit
import SwiftUI

struct ScopeTabItem: Equatable {
    let scope: RepoScope
    let title: String
    let count: Int
    let spokenTitle: String

    init(scope: RepoScope, title: String, count: Int, spokenTitle: String? = nil) {
        self.scope = scope
        self.title = title
        self.count = count
        self.spokenTitle = spokenTitle ?? title
    }
}

struct ScopeCounts {
    let all: Int
    let notPulled: Int
    let offMain: Int
    let worktrees: Int
    let branches: Int
    let localWork: Int
    let archived: Int
}

enum ScopeTabCopy {
    static let all = "All"
    static let notPulled = "Not pulled"
    static let worktrees = "Worktrees"
    static let offDefault = "Off default"

    static func accessibilityLabel(_ tab: ScopeTabItem) -> String {
        "\(tab.spokenTitle), \(tab.count)"
    }

    // Only the tab is shortened; VoiceOver and the menu keep the full title.
    static func offTab(defaultBranches: [String], count: Int) -> ScopeTabItem {
        let full = BackToMainLabel.offTitle(defaultBranches: defaultBranches)
        let fits = titleWidth(full) <= titleWidth(offDefault)
        return ScopeTabItem(scope: .offMain, title: fits ? full : offDefault, count: count, spokenTitle: full)
    }

    // Measured in the selected tab's medium weight, the width every tab reserves.
    static func titleWidth(_ title: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: TextRole.body.size, weight: .medium)
        return (title as NSString).size(withAttributes: [.font: font]).width
    }

    static func tabs(_ counts: ScopeCounts, defaultBranches: [String]) -> [ScopeTabItem] {
        let always = [
            ScopeTabItem(scope: .all, title: all, count: counts.all),
            ScopeTabItem(scope: .notPulled, title: notPulled, count: counts.notPulled),
            offTab(defaultBranches: defaultBranches, count: counts.offMain),
            ScopeTabItem(scope: .worktrees, title: worktrees, count: counts.worktrees),
            ScopeTabItem(scope: .branches, title: BranchCopy.scopeTitle, count: counts.branches),
            ScopeTabItem(scope: .localWork, title: LocalWorkCopy.scopeTitle, count: counts.localWork)
        ]
        let archived = ScopeTabItem(scope: .archived, title: GitHubChangeCopy.archivedScopeTitle, count: counts.archived)
        return counts.archived > 0 ? always + [archived] : always
    }
}

struct ScopeTabs: View {
    @Binding var selection: RepoScope
    let tabs: [ScopeTabItem]

    var body: some View {
        HStack(spacing: Toolbar.tabSpacing) {
            ForEach(tabs, id: \.scope) { tab in
                ScopeTab(tab: tab, selected: selection == tab.scope) { selection = tab.scope }
            }
        }
        .fixedSize()
    }
}

private struct ScopeTab: View {
    let tab: ScopeTabItem
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: Toolbar.tabCountSpacing) {
                // Sized by the medium weight so selecting a tab never moves its neighbours.
                Text(tab.title).font(.rs(.body, weight: .medium)).hidden()
                    .overlay(
                        Text(tab.title)
                            .font(.rs(.body, weight: selected ? .medium : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                    )
                Text("\(tab.count)")
                    .font(.rs(.caption))
                    .monospacedDigit()
                    .foregroundStyle(tab.count == 0 ? .tertiary : .secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, Toolbar.tabPadding)
            .frame(height: Toolbar.height)
            .background(RoundedRectangle(cornerRadius: Radius.m).fill(highlight))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: Motion.hover), value: hovering)
        .animation(reduceMotion ? nil : .easeOut(duration: Motion.hover), value: selected)
        .accessibilityLabel(ScopeTabCopy.accessibilityLabel(tab))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var highlight: Color {
        selected ? Surface.selected : hovering ? Surface.subtle : .clear
    }
}
