import SwiftUI

struct WelcomeStep: View {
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

struct ChecklistStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepTitle("Checking your Mac")
            StepBody("Repo Sync needs git and GitHub's gh tool, and borrows gh's login. It never changes their setup. It shows you what to run instead.")
            StepBox(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(SetupItem.allCases) { item in
                        if item != SetupItem.allCases.first {
                            RowDivider(inset: 14)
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
        iconMark.animatingStatus(on: state)
    }

    @ViewBuilder private var iconMark: some View {
        if let state {
            Image(systemName: Self.symbol(for: state))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Self.color(for: state))
                .symbolReplace()
                .statusCrossfade()
        } else {
            ProgressView().controlSize(.mini).statusCrossfade()
        }
    }

    private static func symbol(for state: SetupItemState) -> String {
        switch state {
        case .passed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .waiting: return "circle"
        }
    }

    private static func color(for state: SetupItemState) -> Color {
        switch state {
        case .passed: return .green
        case .failed: return .orange
        case .waiting: return Color(nsColor: .tertiaryLabelColor)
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
