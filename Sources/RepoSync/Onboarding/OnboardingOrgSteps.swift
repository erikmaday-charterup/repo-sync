import AppKit
import SwiftUI

struct FolderStep: View {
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

struct WhatsNewStep: View {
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

private struct OrgCard<Content: View>: View {
    var maxHeight = OnboardingLayout.orgListHeight
    @ViewBuilder let content: Content

    var body: some View {
        FittedScroll(maxHeight: maxHeight) {
            VStack(spacing: 0) { content }.padding(.vertical, 4)
        }
        .background(RoundedRectangle(cornerRadius: OnboardingLayout.boxCornerRadius).fill(Color.primary.opacity(0.045)))
        .clipShape(RoundedRectangle(cornerRadius: OnboardingLayout.boxCornerRadius))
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

struct SingleSignOnHelp: View {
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

struct MoveStep: View {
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
        return OrgCard(maxHeight: OnboardingLayout.moveListHeight) {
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
