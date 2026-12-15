import AppKit
import SwiftUI

struct FolderStep: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        StepPage(NewInstall.title, lead: NewInstall.body) {
            OrgsContent {
                StepList {
                    ForEach(onboarding.draft.orgs) { org in
                        OrgChoiceRow(
                            label: org.owner, folder: org.folderPath, enabled: org.enabled, subtitle: nil,
                            ssoHidden: onboarding.memberships?.hides(org.owner) == true,
                            toggle: { onboarding.setTicked(org.owner, $0) }, choose: { onboarding.setFolder($0, for: org.owner) }
                        )
                    }
                    otherRow
                }
            }
            if let hint = onboarding.folderHint {
                Text(hint).text(.small, .regular, Palette.ink2).padding(.top, 10)
            } else if let error = onboarding.folderError {
                WarningText(text: error, mark: .failure).padding(.top, 10)
            }
        }
    }

    @ViewBuilder private var otherRow: some View {
        let other = onboarding.draft.other
        let folder = other?.folderPath ?? onboarding.draft.orgs.first?.folderPath ?? ""
        OrgChoiceRow(
            label: OrganizationRows.otherReposLabel, folder: folder, enabled: other?.enabled == true,
            subtitle: NewInstall.otherReposLine, ssoHidden: false,
            toggle: { onboarding.setOtherRepos(enabled: $0, folder: folder) },
            choose: { onboarding.setOtherRepos(enabled: other?.enabled == true, folder: $0) }
        )
    }
}

struct WhatsNewStep: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        StepPage(WhatsNew.title, lead: WhatsNew.body(organizations: onboarding.memberships?.all.count ?? 0)) {
            OrgsContent {
                StepList {
                    ForEach(onboarding.whatsNewRows) { row in
                        OrgChoiceRow(
                            label: row.owner, folder: row.folderPath, enabled: row.enabled, subtitle: row.subtitle, ssoHidden: row.ssoHidden,
                            toggle: { onboarding.setTicked(row.owner, $0) }, choose: { onboarding.setFolder($0, for: row.owner) }
                        )
                    }
                }
                // Once Continue is pressed it's no longer true, and the space is kept so nothing jumps.
                Text(WhatsNew.smallPrint).text(.small, .regular, Palette.ink2)
                    .padding(.top, 10)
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
            StepMessage {
                ProgressView().controlSize(.small)
                Text(ChooseRepos.loading).text(.small, .regular, Palette.ink2)
            }
        case .failed(let message):
            StepMessage {
                Text(message).text(.body, .regular, Palette.ink2).multilineTextAlignment(.center)
                TextButton(title: ChooseRepos.tryAgain) { onboarding.reloadOrgs() }
            }
        case .ssoRequired:
            EmptyView()
        }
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
        StepRow {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).text(.body).lineLimit(1).truncationMode(.middle)
                if let subtitle { Text(subtitle).text(.small, .regular, Palette.ink2).fixedSize(horizontal: false, vertical: true) }
                if ssoHidden { SingleSignOnHelp(url: nil) }
            }
            .padding(.vertical, 7)
        } trailing: {
            HStack(spacing: 14) {
                FolderMenu(current: folder, choices: OrganizationRows.folderChoices(in: onboarding.draft, current: folder), owner: label, select: choose)
                    .opacity(enabled ? 1 : 0.5)
                Toggle(label, isOn: Binding(get: { enabled }, set: toggle)).labelsHidden().smallSwitch()
            }
            // Continue saved these choices, so they can't change while it checks for repos to move.
            .disabled(onboarding.isPlanningMoves)
        }
    }
}

struct SingleSignOnHelp: View {
    let url: URL?
    @State private var showsSteps = false
    @Environment(\.singleSignOnStepsOpen) private var stepsOpen

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                WarningText(text: OrganizationRows.ssoNote)
                TextButton(title: OrganizationRows.howToFix) {
                    if let url { NSWorkspace.shared.open(url) } else { showsSteps.toggle() }
                }
                .frame(height: 14)
            }
            if showsSteps || stepsOpen { SingleSignOnSteps() }
        }
    }
}

struct MoveStep: View {
    @EnvironmentObject private var onboarding: OnboardingModel
    @EnvironmentObject private var model: AppModel
    @State private var showsAll = false

    var body: some View {
        Group {
            if let plan = onboarding.currentMove {
                StepPage(MovePaneCopy.title, lead: PhraseText(phrase: MovePaneCopy.lead(plan)).text) {
                    StepList { list(plan) }
                    note(plan).text(.small, .regular, Palette.ink2).monospacedDigit().fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                }
            }
        }
        .onChange(of: onboarding.currentMove?.org) { _ in showsAll = false }
    }

    private func note(_ plan: MovePlan) -> Text {
        if onboarding.isMoving { return Text(ActionPaneCopy.moving(done: model.actionProgress.done, total: model.actionProgress.total)) }
        let editors = plan.moving.isEmpty ? Text("") : Text(MovePaneCopy.hint(isSyncing: model.isSyncing) + " ")
        return editors + PhraseText(phrase: MovePaneCopy.leaveNote(plan)).text
    }

    @ViewBuilder private func list(_ plan: MovePlan) -> some View {
        let shown = MovePaneCopy.shownCount(total: plan.moving.count, expanded: showsAll)
        if !plan.moving.isEmpty {
            MoveSection(title: MovePaneCopy.movingTitle(plan)) {
                if shown < plan.moving.count { TextButton(title: MovePaneCopy.showAll) { showsAll = true } }
            }
            ForEach(plan.moving.prefix(shown)) { MoveRow(name: $0.repo.name, detail: MovePaneCopy.worktrees($0.worktreesInside)) }
            if shown < plan.moving.count { MoveRow(name: MovePaneCopy.more(plan.moving.count - shown), detail: nil, quiet: true) }
        }
        if !plan.staying.isEmpty {
            MoveSection(title: MovePaneCopy.stayingTitle(plan)) { EmptyView() }
            ForEach(Array(plan.staying.enumerated()), id: \.offset) { _, entry in MoveRow(name: entry.name, detail: entry.reason) }
        }
    }
}

private struct MoveSection<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        StepRow {
            Text(title).text(.small, .medium, Palette.ink2)
        } trailing: {
            trailing
        }
    }
}
