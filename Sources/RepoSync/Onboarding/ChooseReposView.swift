import AppKit
import SwiftUI

struct ReposStep: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        StepPage(ChooseRepos.title, lead: lead) {
            if onboarding.orgRepos.isEmpty {
                StepMessage {
                    Text(ChooseRepos.emptyText(
                        noOrganizations: onboarding.memberships?.all.isEmpty == true, leftOut: onboarding.leftOut,
                        inSettings: onboarding.flow != .newInstall
                    ))
                    .text(.body, .regular, Palette.ink2)
                    .multilineTextAlignment(.center)
                }
            } else {
                HStack(spacing: 14) {
                    Text(ChooseRepos.summary(onboarding.orgRepos) ?? "").text(.small, .medium, Palette.ink2).monospacedDigit()
                    Spacer()
                    if ChooseRepos.offersBulkTicking(onboarding.orgRepos) {
                        TextButton(title: ChooseRepos.tickAll) { onboarding.selectAll() }
                        TextButton(title: ChooseRepos.untickAll) { onboarding.selectNone() }
                    }
                }
                .frame(height: Metric.textAction)
                .padding(.bottom, 4)
                if let warning = onboarding.freeSpaceWarning { WarningText(text: warning).padding(.bottom, 8) }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(onboarding.orgRepos) { org in
                            OrgReposRow(org: org)
                            if org.expanded && org.state == .loaded {
                                ForEach(org.choices) { RepoChoiceRow(org: org.org, folder: org.folder, choice: $0) }
                            }
                        }
                    }
                    .background(SlimScrollBars())
                }
                if onboarding.startsUnticked {
                    Text(ChooseRepos.nothingTickedYet).text(.small, .regular, Palette.ink2).padding(.top, 10)
                }
            }
        }
        .task { await onboarding.refreshFreeSpace() }
    }

    private var lead: String {
        onboarding.orgRepos.isEmpty ? "" : ChooseRepos.introText(newInstall: onboarding.flow == .newInstall, orgs: onboarding.orgRepos)
    }
}

private struct OrgReposRow: View {
    private static let noteInset: CGFloat = 43

    @EnvironmentObject private var onboarding: OnboardingModel
    let org: OrgRepos

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LineRule()
            HStack(spacing: 10) {
                DisclosureButton(expanded: org.expanded, label: ChooseRepos.disclosureLabel(org: org.org, expanded: org.expanded)) {
                    onboarding.setExpanded(org.org, !org.expanded)
                }
                Checkbox(selection: org.selection, enabled: canTick, label: org.org) { onboarding.toggleOrg(org.org) }
                // Clicking the rest of the row opens it too; the two controls keep their own clicks.
                HStack(spacing: 8) {
                    Text(org.org).text(.body).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    trailing
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { onboarding.setExpanded(org.org, !org.expanded) }
            }
            .frame(height: OnboardingLayout.row - 1)
            if hasNotes {
                VStack(alignment: .leading, spacing: 3) {
                    if case .ssoRequired(let url) = org.state { SingleSignOnHelp(url: url) }
                    if org.state == .loaded && org.choices.contains(where: \.inDoubt) { note(ChooseRepos.heldNote) }
                    if showsNotCloning { note(ChooseRepos.notCloningYet) }
                }
                .padding(.leading, Self.noteInset)
                .padding(.bottom, 8)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).text(.small, .regular, Palette.ink2).fixedSize(horizontal: false, vertical: true)
    }

    private var hasNotes: Bool {
        if case .ssoRequired = org.state { return true }
        return showsNotCloning || org.state == .loaded && org.choices.contains(where: \.inDoubt)
    }

    private var canTick: Bool {
        org.state == .loaded && !org.cloneable.isEmpty
    }

    private var showsNotCloning: Bool {
        switch org.state {
        case .failed, .ssoRequired: return !org.clonesAlready
        case .loading, .loaded: return false
        }
    }

    @ViewBuilder private var trailing: some View {
        switch org.state {
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(ChooseRepos.loading).text(.small, .regular, Palette.ink3)
            }
        case .loaded:
            // With one org the line above already says this.
            if onboarding.orgRepos.count > 1 {
                Text(ChooseRepos.meta(org) ?? "").text(.small, .regular, Palette.ink3).monospacedDigit()
            }
        case .failed:
            HStack(spacing: 10) {
                WarningText(text: ChooseRepos.failed).fixedSize()
                TextButton(title: ChooseRepos.tryAgain) { onboarding.retry(org.org) }
            }
        case .ssoRequired:
            TextButton(title: ChooseRepos.tryAgain) { onboarding.retry(org.org) }
        }
    }
}

private struct RepoChoiceRow: View {
    @EnvironmentObject private var onboarding: OnboardingModel
    let org: String
    let folder: String
    let choice: RepoChoice

    var body: some View {
        HStack(spacing: 10) {
            Checkbox(selection: choice.selected ? .all : .none, enabled: choice.isSelectable, label: choice.repo.name) { toggle() }
            Text(choice.repo.name).text(.body, .regular, choice.isSelectable ? Palette.ink : Palette.ink3).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(ChooseRepos.trailing(choice))
                .text(.small, .regular, Palette.ink3)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
                .help(ChooseRepos.clashHelp(choice, folder: folder) ?? "")
                .accessibilityLabel(ChooseRepos.trailingLabel(choice, folder: folder))
        }
        .padding(.leading, 43)
        .frame(height: 26)
        .contentShape(Rectangle())
        .onTapGesture { if choice.isSelectable { toggle() } }
    }

    private func toggle() {
        onboarding.setSelected(!choice.selected, repo: choice.repo.name, in: org)
    }
}

private struct Checkbox: View {
    static let size: CGFloat = 13

    let selection: OrgSelection
    var enabled = true
    let label: String
    let action: () -> Void

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(selection == .none ? Color.clear : Palette.filled)
            .overlay { if selection == .none { RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.edge, lineWidth: 1) } }
            .overlay {
                switch selection {
                case .all: GlyphIcon(.check).foregroundStyle(.white)
                case .some: Rectangle().fill(.white).frame(width: 7, height: 1)
                case .none: EmptyView()
                }
            }
            .frame(width: Self.size, height: Self.size)
            .opacity(enabled ? 1 : 0.4)
            .overlay(TriStateCheckbox(selection: selection, enabled: enabled, label: label, action: action).frame(width: 18, height: 18))
    }
}

// The real checkbox, drawn see-through over our own: it brings the keyboard, VoiceOver and the dash for some ticked.
private struct TriStateCheckbox: NSViewRepresentable {
    let selection: OrgSelection
    let enabled: Bool
    let label: String
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: "", target: context.coordinator, action: #selector(Coordinator.clicked))
        button.allowsMixedState = true
        button.isTransparent = true
        button.setAccessibilityLabel(label)
        button.isEnabled = enabled
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        switch selection {
        case .all: button.state = .on
        case .some: button.state = .mixed
        case .none: button.state = .off
        }
        button.isEnabled = enabled
    }

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func clicked() {
            action()
        }
    }
}

private struct DisclosureButton: View {
    let expanded: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        GlyphIcon(expanded ? .down : .right)
            .foregroundStyle(Palette.ink3)
            .overlay(DisclosureControl(expanded: expanded, label: label, action: action).frame(width: 18, height: 22))
    }
}

// A real button, so the keyboard and VoiceOver can open an org; Return presses it too instead of the window's default button.
private struct DisclosureControl: NSViewRepresentable {
    let expanded: Bool
    let label: String
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = ReturnPressingButton(title: "", target: context.coordinator, action: #selector(Coordinator.clicked))
        button.isTransparent = true
        button.setButtonType(.pushOnPushOff)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.state = expanded ? .on : .off
        button.setAccessibilityLabel(label)
    }

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func clicked() {
            action()
        }
    }
}

private final class ReturnPressingButton: NSButton {
    private static let returnKeys: Set<UInt16> = [36, 76]

    override func keyDown(with event: NSEvent) {
        if Self.returnKeys.contains(event.keyCode) { performClick(nil) } else { super.keyDown(with: event) }
    }
}
