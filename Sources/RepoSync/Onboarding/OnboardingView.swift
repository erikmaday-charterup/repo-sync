import AppKit
import SwiftUI

private enum Layout {
    static let width: CGFloat = 540
    static let contentHeight: CGFloat = 300
    static let horizontalPadding: CGFloat = 40
    static let boxCornerRadius: CGFloat = 10
    static let visibleCloneRows = 5
    static let orgListHeight: CGFloat = 180
    // Leaves room for the notes under the list.
    static let moveListHeight: CGFloat = 150
}

struct OnboardingView: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            StepDots(steps: onboarding.dotSteps, current: onboarding.step)
                .padding(.top, 4)
                .padding(.bottom, 22)
            stepContent
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, Layout.horizontalPadding)
                .padding(.bottom, 20)
                .frame(height: Layout.contentHeight, alignment: .top)
            Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5)
            ActionBar()
        }
        .frame(width: Layout.width)
    }

    @ViewBuilder private var stepContent: some View {
        switch onboarding.step {
        case .welcome: WelcomeStep()
        case .checklist: ChecklistStep()
        case .folder: FolderStep()
        case .whatsNew: WhatsNewStep()
        case .move: MoveStep()
        case .repos: ReposStep()
        case .cloning: CloningStep()
        case .done: DoneStep()
        }
    }
}

// MARK: Shared pieces

// Hidden dots keep their height, so the step below doesn't jump when they come and go.
private struct StepDots: View {
    let steps: [OnboardingStep]?
    let current: OnboardingStep

    var body: some View {
        if let steps {
            let index = steps.firstIndex(of: current) ?? 0
            HStack(spacing: 7) {
                ForEach(Array(steps.enumerated()), id: \.offset) { offset, _ in
                    Circle()
                        .fill(offset <= index ? Color.accentColor : Color.primary.opacity(0.15))
                        .frame(width: 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(index + 1) of \(steps.count)")
        } else {
            Color.clear.frame(height: 6).accessibilityHidden(true)
        }
    }
}

private struct StepTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 20, weight: .semibold)).padding(.bottom, 2)
    }
}

private struct StepBody: View {
    let text: Text
    var size: CGFloat = 13

    init(_ text: String, size: CGFloat = 13) {
        self.text = Text(text)
        self.size = size
    }

    init(text: Text) {
        self.text = text
    }

    var body: some View {
        text
            .font(.system(size: size))
            .foregroundStyle(.secondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct Box<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Layout.boxCornerRadius).fill(Color.primary.opacity(0.045)))
    }
}

private struct StatusLine<Accessory: View>: View {
    let headline: String
    let detail: String
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            accessory
        }
    }
}

private struct StatusIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(color).frame(width: 24)
    }
}

// MARK: Steps

private struct WelcomeStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "square.stack.3d.down.right")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            StepTitle("Every repo, always current")
            StepBody("Repo Sync clones your team's GitHub repos and keeps their main branch up to date every hour. It never touches your branches or uncommitted work.")
            StepBody("Setup takes about two minutes, plus however long the first clone takes.")
        }
    }
}

private struct ChecklistStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepTitle("Checking your Mac")
            StepBody("Repo Sync needs git and GitHub's gh tool, and borrows gh's login. It never changes their setup. It shows you what to run instead.")
            Box(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(SetupItem.allCases) { item in
                        if item != SetupItem.allCases.first {
                            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5).padding(.horizontal, 14)
                        }
                        ChecklistRow(item: item)
                    }
                }
                .padding(.vertical, 2)
            }
            .padding(.top, 4)
        }
    }
}

private struct ChecklistRow: View {
    private static let ghSite = URL(string: "https://cli.github.com")!

    @EnvironmentObject private var onboarding: OnboardingModel
    let item: SetupItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.system(size: 13, weight: state == .failed ? .medium : .regular))
                        .foregroundStyle(state == .passed || state == .failed ? .primary : .secondary)
                    Spacer(minLength: 8)
                    if state == .passed, item == .git, let version = onboarding.setup?.gitVersion {
                        Text("Version \(version)").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                if state == .failed {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    action.padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var state: SetupItemState? {
        onboarding.setup?.state(of: item)
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case nil: ProgressView().controlSize(.mini)
        case .passed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }

    private var installingGit: Bool { item == .git && onboarding.isInstallingGit }

    private var title: String {
        switch state {
        case .passed: return item.passedTitle
        case .failed: return installingGit ? "Waiting for git to install" : item.failedTitle
        case .waiting, nil: return item.waitingTitle
        }
    }

    private var detail: String {
        installingGit ? "Follow the macOS prompt. This step continues when git works." : item.failedDetail
    }

    @ViewBuilder private var action: some View {
        switch item {
        case .git:
            Button("Install git") { onboarding.installGit() }.controlSize(.small)
        case .gh:
            HStack(spacing: 10) {
                if let command = item.command { CopyableCommand(command: command) }
                Link("cli.github.com", destination: Self.ghSite).font(.system(size: 12))
            }
        case .ghLogin, .gitLogin:
            if let command = item.command { CopyableCommand(command: command) }
        }
    }
}

private struct FolderStep: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepTitle(NewInstall.title)
            StepBody(NewInstall.body)
            OrgsContent {
                OrgCard {
                    ForEach(onboarding.draft.orgs) { org in
                        OrgChoiceRow(
                            label: org.owner, folder: org.folderPath, enabled: org.enabled, subtitle: nil,
                            ssoHidden: onboarding.memberships?.hides(org.owner) == true,
                            toggle: { onboarding.setTicked(org.owner, $0) }, choose: { onboarding.setFolder($0, for: org.owner) }
                        )
                        RowDivider()
                    }
                    otherRow
                }
            }
            if let error = onboarding.folderError {
                Text(error).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var otherRow: some View {
        let other = onboarding.draft.other
        let folder = other?.folderPath ?? onboarding.draft.orgs.first?.folderPath ?? ""
        OrgChoiceRow(
            label: OrganizationRows.otherReposLabel, folder: folder, enabled: other?.enabled == true,
            subtitle: OrganizationRows.otherSubtitle(other), ssoHidden: false,
            toggle: { onboarding.setOtherRepos(enabled: $0, folder: folder) },
            choose: { onboarding.setOtherRepos(enabled: other?.enabled == true, folder: $0) }
        )
    }
}

private struct WhatsNewStep: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepTitle(WhatsNew.title)
            StepBody(WhatsNew.body(organizations: onboarding.memberships?.all.count ?? 0))
            OrgsContent {
                OrgCard {
                    ForEach(Array(onboarding.whatsNewRows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { RowDivider() }
                        OrgChoiceRow(
                            label: row.owner, folder: row.folderPath, enabled: row.enabled, subtitle: row.subtitle, ssoHidden: row.ssoHidden,
                            toggle: { onboarding.setTicked(row.owner, $0) }, choose: { onboarding.setFolder($0, for: row.owner) }
                        )
                    }
                }
                // Once Continue is pressed it's no longer true, and the space is kept so nothing jumps.
                Text(WhatsNew.smallPrint).font(.system(size: 12)).foregroundStyle(.secondary)
                    .opacity(onboarding.isPlanningMoves ? 0 : 1)
                    .accessibilityHidden(onboarding.isPlanningMoves)
            }
        }
    }
}

private struct OrgsContent<Content: View>: View {
    @EnvironmentObject private var onboarding: OnboardingModel
    @ViewBuilder let content: Content

    var body: some View {
        switch onboarding.orgsState {
        case .loaded:
            content
        case .loading:
            Placeholder {
                ProgressView().controlSize(.small)
                Text(ChooseRepos.loading).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case .failed(let message):
            Placeholder {
                Text(message).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(ChooseRepos.tryAgain) { onboarding.reloadOrgs() }.controlSize(.small)
            }
        case .ssoRequired:
            EmptyView()
        }
    }
}

private struct Placeholder<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 10) { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: Layout.boxCornerRadius).fill(Color.primary.opacity(0.045)))
            .padding(.top, 6)
    }
}

private struct OrgCard<Content: View>: View {
    var maxHeight = Layout.orgListHeight
    @ViewBuilder let content: Content

    var body: some View {
        FittedScroll(maxHeight: maxHeight) {
            VStack(spacing: 0) { content }.padding(.vertical, 4)
        }
        .background(RoundedRectangle(cornerRadius: Layout.boxCornerRadius).fill(Color.primary.opacity(0.045)))
        .clipShape(RoundedRectangle(cornerRadius: Layout.boxCornerRadius))
        .padding(.top, 2)
    }
}

private struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5).padding(.horizontal, 12)
    }
}

private struct OrgChoiceRow: View {
    @EnvironmentObject private var onboarding: OnboardingModel
    let label: String
    let folder: String
    let enabled: Bool
    let subtitle: String?
    let ssoHidden: Bool
    let toggle: (Bool) -> Void
    let choose: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Toggle(label, isOn: Binding(get: { enabled }, set: toggle))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                Text(label).font(.system(size: 13)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                FolderMenu(
                    current: folder, choices: OrganizationRows.folderChoices(in: onboarding.draft, current: folder), dimmed: false, owner: label,
                    reopensPanel: false, select: choose
                )
            }
            // Continue saved these choices, so they can't change while it checks for repos to move.
            .disabled(onboarding.isPlanningMoves)
            if subtitle != nil || ssoHidden {
                VStack(alignment: .leading, spacing: 2) {
                    if let subtitle {
                        Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if ssoHidden { SingleSignOnHelp(url: nil) }
                }
                .padding(.leading, 24)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

private struct SingleSignOnHelp: View {
    let url: URL?
    @State private var showsSteps = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(OrganizationRows.ssoNote).font(.system(size: 11.5)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            TextButton(title: OrganizationRows.howToFix) {
                if let url { NSWorkspace.shared.open(url) } else { showsSteps.toggle() }
            }
            .padding(.leading, -6)
            if showsSteps {
                ForEach(OrganizationRows.ssoSteps, id: \.self) { step in
                    Text(step).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if step == OrganizationRows.ssoSteps[2] { CopyableCommand(command: OrganizationRows.ssoCommand).padding(.vertical, 2) }
                }
            }
        }
    }
}

private struct MoveStep: View {
    @EnvironmentObject private var onboarding: OnboardingModel
    @EnvironmentObject private var model: AppModel
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepTitle(MovePaneCopy.title)
            if let plan = onboarding.currentMove {
                StepBody(text: PhraseText(phrase: MovePaneCopy.lead(plan)).text)
                list(plan)
                if onboarding.isMoving {
                    Text(ActionPaneCopy.moving(done: model.actionProgress.done, total: model.actionProgress.total))
                        .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    let editors = plan.moving.isEmpty ? Text("") : Text(MovePaneCopy.hint(isSyncing: model.isSyncing) + " ")
                    (editors + PhraseText(phrase: MovePaneCopy.leaveNote(plan)).text)
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: onboarding.currentMove?.org) { _ in showsAll = false }
    }

    private func list(_ plan: MovePlan) -> some View {
        let shown = MovePaneCopy.shownCount(total: plan.moving.count, expanded: showsAll)
        return OrgCard(maxHeight: Layout.moveListHeight) {
            if !plan.moving.isEmpty {
                MoveSection(title: MovePaneCopy.movingTitle(plan)) {
                    if shown < plan.moving.count { TextButton(title: MovePaneCopy.showAll) { showsAll = true } }
                }
                ForEach(plan.moving.prefix(shown)) { item in
                    MoveStepRow(name: item.repo.name, detail: MovePaneCopy.worktrees(item.worktreesInside))
                }
                if shown < plan.moving.count {
                    MoveStepRow(name: MovePaneCopy.more(plan.moving.count - shown), detail: nil, quiet: true)
                }
            }
            if !plan.staying.isEmpty {
                MoveSection(title: MovePaneCopy.stayingTitle(plan)) { EmptyView() }
                ForEach(Array(plan.staying.enumerated()), id: \.offset) { _, entry in
                    MoveStepRow(name: entry.name, detail: entry.reason)
                }
            }
        }
    }
}

private struct MoveSection<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

private struct MoveStepRow: View {
    let name: String
    let detail: String?
    var quiet = false

    var body: some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 13)).foregroundStyle(quiet ? .secondary : .primary).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Spacer(minLength: 8)
            if let detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(detail)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }
}

private struct ReposStep: View {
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
                StepBody(onboarding.flow == .newInstall ? ChooseRepos.intro : ChooseRepos.introFromSettings)
                HStack(spacing: 14) {
                    Text(ChooseRepos.summary(onboarding.orgRepos) ?? "").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    if ChooseRepos.offersBulkTicking(onboarding.orgRepos) {
                        Button(ChooseRepos.tickAll) { onboarding.selectAll() }.buttonStyle(LinkButtonStyle())
                        Button(ChooseRepos.untickAll) { onboarding.selectNone() }.buttonStyle(LinkButtonStyle())
                    }
                }
                .padding(.top, 2)
                OrgReposList()
            }
        }
    }
}

private struct OrgReposList: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(onboarding.orgRepos.enumerated()), id: \.element.id) { index, org in
                    if index > 0 { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5) }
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
        .background(RoundedRectangle(cornerRadius: Layout.boxCornerRadius).fill(Color.primary.opacity(0.045)))
        .clipShape(RoundedRectangle(cornerRadius: Layout.boxCornerRadius))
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
                Text(ChooseRepos.failed).font(.system(size: 11.5)).foregroundStyle(.orange)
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

enum RepoSize {
    private static let unit = 1000.0

    // Whole megabytes and one decimal for gigabytes, like "98 MB" and "2.1 GB".
    static func text(kilobytes: Int) -> String {
        let bytes = Double(kilobytes) * 1024
        let megabytes = bytes / unit / unit
        if megabytes < 1 { return "\(Int((bytes / unit).rounded())) KB" }
        if megabytes < unit { return "\(Int(megabytes.rounded())) MB" }
        return String(format: "%.1f GB", megabytes / unit)
    }
}

private struct CloningStep: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let activity = model.cloneActivity
        VStack(alignment: .leading, spacing: 12) {
            StepTitle("Cloning your repos")
            if let problem = stopProblem(activity) {
                StepBody("Repo Sync couldn't clone anything this time. It tries again on the next sync.")
                Box {
                    HStack(spacing: 12) {
                        StatusIcon(symbol: "exclamationmark.circle.fill", color: .orange)
                        StatusLine(headline: problem, detail: "Open Sync history from the menu bar to see what happened.") { EmptyView() }
                    }
                }
                .padding(.top, 6)
            } else {
                progressContent(activity)
            }
        }
    }

    // Shown instead of "Nothing new to clone" when the sync stopped or couldn't list repos.
    private func stopProblem(_ activity: CloneActivity) -> String? {
        guard !model.isSyncing, activity.total == 0 else { return nil }
        return model.cloneProblem
    }

    @ViewBuilder private func progressContent(_ activity: CloneActivity) -> some View {
        StepBody("You can close this window. Cloning keeps going, and the menu bar shows progress.")
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(status(activity)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(count(activity)).monospacedDigit()
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            progressBar(activity)
        }
        .padding(.top, 4)
        if !activity.items.isEmpty {
            Box(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(activity.items.suffix(Layout.visibleCloneRows)) { item in
                        CloneRow(item: item)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder private func progressBar(_ activity: CloneActivity) -> some View {
        if model.isSyncing && model.isCloning && model.progress.total > 0 {
            ProgressView(value: Double(model.progress.done), total: Double(model.progress.total))
        } else if model.isSyncing && activity.total == 0 {
            ProgressView().progressViewStyle(.linear)
        } else {
            ProgressView(value: 1, total: 1)
        }
    }

    private func status(_ activity: CloneActivity) -> String {
        if model.isSyncing && model.isCloning { return activity.current.map { "Cloning \($0)" } ?? "Cloning" }
        if model.isSyncing { return activity.total == 0 ? "Getting ready" : "Finishing up" }
        if activity.total == 0 { return "Nothing new to clone" }
        let cloned = activity.finishedCount - activity.failedCount
        let summary = cloned == 1 ? "Cloned 1 repo" : "Cloned \(cloned) repos"
        return activity.failedCount == 0 ? summary : "\(summary). \(activity.failedCount) failed. See Sync history."
    }

    private func count(_ activity: CloneActivity) -> String {
        if model.isSyncing && model.isCloning && model.progress.total > 0 { return "\(model.progress.done) of \(model.progress.total)" }
        guard activity.total > 0 else { return "" }
        return "\(activity.finishedCount) of \(activity.total)"
    }
}

private struct CloneRow: View {
    let item: CloneActivity.Item

    var body: some View {
        HStack(spacing: 10) {
            Group {
                switch item.state {
                case .cloning: ProgressView().controlSize(.mini)
                case .cloned: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .font(.system(size: 13))
            .frame(width: 16)
            Text(item.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private var label: String {
        switch item.state {
        case .cloning: return "Cloning"
        case .cloned: return "Done"
        case .failed: return "Failed"
        }
    }
}

private struct DoneStep: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepTitle("You're set")
            StepBody("Repo Sync lives in your menu bar now. Click the stack icon any time to see what's current, what was skipped and what changed.")
            if let note = ChooseRepos.notCloningNote(onboarding.notCloning) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(Color.orange).frame(width: 6, height: 6).alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                    Text(note).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Box(padding: 0) {
                VStack(spacing: 0) {
                    row("Open at login") {
                        Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5).padding(.horizontal, 14)
                    row("Sync every") {
                        Picker("Sync every", selection: $model.intervalMinutes) {
                            ForEach(AppModel.intervalChoices, id: \.self) { Text(IntervalTitle.text($0)).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                    }
                }
            }
            .padding(.top, 6)
        }
    }

    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(label).font(.system(size: 13))
            Spacer()
            control()
        }
        .frame(minHeight: 40)
        .padding(.horizontal, 14)
    }
}

// MARK: Action bar

private struct ActionBar: View {
    @EnvironmentObject private var onboarding: OnboardingModel
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            leading
            Spacer()
            if let folder = onboarding.planningFolder {
                Text(OrganizationRows.checking(folder))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            primary
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder private var leading: some View {
        switch onboarding.step {
        case .whatsNew:
            QuietButton(WhatsNew.notNow) {
                onboarding.notNow()
                OnboardingWindow.close()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(onboarding.isPlanningMoves)
        case .move:
            if onboarding.currentMove?.moving.isEmpty == false {
                QuietButton(MovePaneCopy.leave) { onboarding.leaveMove() }.disabled(onboarding.isMoving)
            }
        default:
            if onboarding.canGoBack {
                QuietButton("Back") { onboarding.back() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    @ViewBuilder private var primary: some View {
        switch onboarding.step {
        case .welcome:
            if needsMove {
                PrimaryButton("Move to Applications and continue") { moveToApplications() }
            } else {
                PrimaryButton("Get started") { onboarding.next() }
            }
        case .checklist:
            PrimaryButton("Continue", enabled: onboarding.isSetupReady) { onboarding.next() }
        case .folder:
            PrimaryButton("Continue", enabled: onboarding.canContinueFolder) { onboarding.confirmFolder() }
        case .whatsNew:
            PrimaryButton("Continue", enabled: onboarding.orgsState == .loaded && !onboarding.isPlanningMoves) { onboarding.continueWhatsNew() }
        case .move:
            if let plan = onboarding.currentMove, !plan.moving.isEmpty {
                PrimaryButton(MovePaneCopy.moveButton(count: plan.moving.count), enabled: !moveBusy) { onboarding.confirmMove() }
            } else {
                PrimaryButton(MovePaneCopy.leave) { onboarding.leaveMove() }
            }
        case .repos:
            PrimaryButton(ChooseRepos.buttonTitle(cloneCount: onboarding.cloneCount), enabled: onboarding.canFinishRepos) {
                onboarding.finishRepos()
            }
        case .cloning:
            PrimaryButton("Continue", enabled: !model.isSyncing) { onboarding.next() }
        case .done:
            PrimaryButton("Finish") { OnboardingWindow.close() }
        }
    }

    // Moving waits for a running sync, as it does in Settings.
    private var moveBusy: Bool {
        onboarding.isMoving || model.isSyncing || model.isActing
    }

    // A sandbox build lives outside Applications on purpose and must never replace the installed app.
    private var needsMove: Bool {
        model.mode.isLive && AppLocation.needsMove(bundleURL: Bundle.main.bundleURL, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    private func moveToApplications() {
        do {
            try AppLocation.moveAndRelaunch()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't move Repo Sync to Applications"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            onboarding.next()
        }
    }
}

private struct QuietButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .font(.system(size: 13))
    }
}

private struct PrimaryButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    init(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!enabled)
    }
}

// MARK: Window

@MainActor
enum OnboardingWindow {
    private static var window: NSWindow?
    private static var onboarding: OnboardingModel?
    private static let delegate = OnboardingWindowDelegate()

    // `choosing` limits the Choose repos step to those orgs, which start cloning when it finishes.
    static func show(model: AppModel, start: OnboardingStep, choosing: [String]? = nil) {
        if let window, window.isVisible, onboarding != nil {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let onboarding = OnboardingModel.live(
            settings: model,
            start: OnboardingModel.resolvedStart(start, setupReady: model.setup?.isReady == true, folderConfigured: model.hasSources),
            choosing: choosing
        )
        let hosting = NSHostingController(rootView: OnboardingView().environmentObject(onboarding).environmentObject(model))
        // Letting the window follow SwiftUI's preferred size loops inside AppKit's constraint pass and crashes
        // builds linked against some SDKs, so measure once and keep the window fixed.
        hosting.sizingOptions = []
        let window = self.window ?? makeWindow()
        window.contentViewController = hosting
        window.setContentSize(hosting.view.fittingSize)
        window.center()
        self.window = window
        self.onboarding = onboarding
        onboarding.begin()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    static func close() {
        window?.close()
    }

    static func openSetup(model: AppModel) {
        PanelControl.close()
        show(model: model, start: .checklist)
    }

    fileprivate static func windowWillClose() {
        onboarding?.windowClosed()
        onboarding = nil
    }

    private static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Layout.width, height: 400),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Repo Sync"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = delegate
        return window
    }
}

@MainActor
private final class OnboardingWindowDelegate: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        OnboardingWindow.windowWillClose()
    }
}
