import AppKit
import SwiftUI

struct WelcomeStep: View {
    private static let iconSize: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSApp?.applicationIconImage ?? NSImage())
                .resizable()
                .frame(width: Self.iconSize, height: Self.iconSize)
                .padding(.leading, -3)
                .padding(.bottom, 12)
                .accessibilityHidden(true)
            Text("Every repo, always current").text(.hero, .semibold).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
            StepLead(Text("Repo Sync clones your team's GitHub repos and keeps their main branch up to date every hour. It never touches your branches or uncommitted work."))
                .padding(.bottom, 10)
            StepLead(Text("Setup takes about two minutes, plus the first clone."))
        }
        .frame(width: OnboardingLayout.welcomeWidth, alignment: .leading)
        .padding(.top, 18)
    }
}

struct ChecklistStep: View {
    var body: some View {
        StepPage("Checking your Mac", lead: "Repo Sync needs git and GitHub's gh tool, and borrows gh's login. It shows you what to run and never changes their setup.") {
            StepList { ForEach(SetupItem.allCases) { ChecklistRow(item: $0) } }
        }
    }
}

private struct ChecklistRow: View {
    private static let ghSite = URL(string: "https://cli.github.com")!

    @EnvironmentObject private var onboarding: OnboardingModel
    let item: SetupItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LineRule()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                mark.frame(width: 14)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).text(.body, state == .failed ? .medium : .regular, state == .passed || state == .failed ? Palette.ink : Palette.ink3)
                    if state == .failed {
                        Text(detail).text(.small, .regular, Palette.ink2).fixedSize(horizontal: false, vertical: true)
                        action.padding(.top, 4)
                    }
                }
                Spacer(minLength: 8)
                Text(note).text(.small, .regular, Palette.ink3).monospacedDigit()
            }
            .padding(.vertical, 9)
        }
        .accessibilityElement(children: .contain)
    }

    private var state: SetupItemState? { onboarding.setup?.state(of: item) }

    @ViewBuilder private var mark: some View {
        switch state {
        case .passed: GlyphIcon(.check).foregroundStyle(Palette.success).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
        case .failed: KeySquare(color: Palette.amber)
        case .waiting: Color.clear.frame(height: 1)
        case nil: ProgressView().controlSize(.mini)
        }
    }

    private var note: String {
        switch state {
        case .passed: return item == .git ? onboarding.setup?.gitVersion ?? "" : ""
        case .waiting: return "Waiting"
        case .failed, nil: return ""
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
            TextButton(title: "Install git") { onboarding.installGit() }
        case .gh:
            HStack(spacing: 12) {
                if let command = item.command { CopyableCommand(command: command) }
                TextButton(title: "cli.github.com") { NSWorkspace.shared.open(Self.ghSite) }
            }
        case .ghLogin, .gitLogin:
            if let command = item.command { CopyableCommand(command: command) }
        }
    }
}
