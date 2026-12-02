import AppKit
import SwiftUI

struct ReposStep: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepTitle(ChooseRepos.title)
            if onboarding.orgRepos.isEmpty {
                Placeholder {
                    Text(ChooseRepos.emptyText(
                        noOrganizations: onboarding.memberships?.all.isEmpty == true, leftOut: onboarding.leftOut,
                        inSettings: onboarding.flow != .newInstall
                    ))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            } else {
                StepBody(ChooseRepos.introText(newInstall: onboarding.flow == .newInstall, orgs: onboarding.orgRepos))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) {
                        Text(ChooseRepos.summary(onboarding.orgRepos) ?? "").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        if ChooseRepos.offersBulkTicking(onboarding.orgRepos) {
                            Button(ChooseRepos.tickAll) { onboarding.selectAll() }.buttonStyle(LinkButtonStyle())
                            Button(ChooseRepos.untickAll) { onboarding.selectNone() }.buttonStyle(LinkButtonStyle())
                        }
                    }
                    if let warning = onboarding.freeSpaceWarning { WarningText(text: warning) }
                }
                .padding(.top, 2)
                OrgReposList()
                if onboarding.startsUnticked {
                    Text(ChooseRepos.nothingTickedYet).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
        }
        .task { await onboarding.refreshFreeSpace() }
    }
}

private struct OrgReposList: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(onboarding.orgRepos.enumerated()), id: \.element.id) { index, org in
                    if index > 0 { RowDivider(inset: 0) }
                    OrgReposRow(org: org)
                    if org.expanded && org.state == .loaded {
                        ForEach(org.choices) { choice in
                            RepoChoiceRow(org: org.org, folder: org.folder, choice: choice)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: OnboardingLayout.boxCornerRadius).fill(Color.primary.opacity(0.045)))
        .clipShape(RoundedRectangle(cornerRadius: OnboardingLayout.boxCornerRadius))
    }
}

private struct OrgReposRow: View {
    @EnvironmentObject private var onboarding: OnboardingModel
    let org: OrgRepos

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                DisclosureButton(expanded: org.expanded, label: ChooseRepos.disclosureLabel(org: org.org, expanded: org.expanded)) {
                    onboarding.setExpanded(org.org, !org.expanded)
                }
                .fixedSize()
                TriStateCheckbox(selection: org.selection, enabled: canTick, label: org.org) { onboarding.toggleOrg(org.org) }
                    .fixedSize()
                    .disabled(!canTick)
                // Clicking the rest of the row opens it too; the two controls keep their own clicks.
                HStack(spacing: 8) {
                    Text(org.org).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    trailing
                }
                .contentShape(Rectangle())
                .onTapGesture { onboarding.setExpanded(org.org, !org.expanded) }
            }
            if case .ssoRequired(let url) = org.state {
                SingleSignOnHelp(url: url).padding(.leading, 48)
            }
            if org.state == .loaded && org.choices.contains(where: \.inDoubt) {
                Text(ChooseRepos.heldNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 48)
            }
            if showsNotCloning {
                Text(ChooseRepos.notCloningYet)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 48)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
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
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(ChooseRepos.loading).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        case .loaded:
            // With one org the line above already says this.
            if onboarding.orgRepos.count > 1 {
                Text(ChooseRepos.meta(org) ?? "").font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
            }
        case .failed:
            HStack(spacing: 0) {
                WarningText(text: ChooseRepos.failed, size: 11.5).fixedSize()
                TextButton(title: ChooseRepos.tryAgain) { onboarding.retry(org.org) }.padding(.trailing, -6)
            }
        case .ssoRequired:
            TextButton(title: ChooseRepos.tryAgain) { onboarding.retry(org.org) }.padding(.trailing, -6)
        }
    }
}

private struct RepoChoiceRow: View {
    @EnvironmentObject private var onboarding: OnboardingModel
    let org: String
    let folder: String
    let choice: RepoChoice

    var body: some View {
        HStack(spacing: 8) {
            Toggle(choice.repo.name, isOn: Binding(get: { choice.selected }, set: { onboarding.setSelected($0, repo: choice.repo.name, in: org) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!choice.isSelectable)
            Text(choice.repo.name)
                .font(.system(size: 12.5))
                .foregroundStyle(choice.isSelectable ? .primary : .tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(ChooseRepos.trailing(choice))
                .font(.system(size: 11.5))
                .foregroundStyle(choice.isSelectable && !choice.alreadyHere ? .secondary : .tertiary)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
                .help(ChooseRepos.clashHelp(choice, folder: folder) ?? "")
                .accessibilityLabel(ChooseRepos.trailingLabel(choice, folder: folder))
        }
        .padding(.leading, 40)
        .padding(.trailing, 12)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture { if choice.isSelectable { onboarding.setSelected(!choice.selected, repo: choice.repo.name, in: org) } }
    }
}

// A checkbox that can show a dash for some ticked, which SwiftUI's checkbox can't on macOS 13.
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

// A real button, so the keyboard and VoiceOver can open an org; Return presses it too instead of the window's default button.
private struct DisclosureButton: NSViewRepresentable {
    let expanded: Bool
    let label: String
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = ReturnPressingButton(title: "", target: context.coordinator, action: #selector(Coordinator.clicked))
        button.bezelStyle = .disclosure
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

private struct LinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12))
            .foregroundStyle(Color.accentColor)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}
