import AppKit
import SwiftUI

enum OnboardingLayout {
    static let width: CGFloat = 540
    static let contentHeight: CGFloat = 300
    static let horizontalPadding: CGFloat = 40
    static let boxCornerRadius: CGFloat = 10
    static let visibleCloneRows = 5
    static let orgListHeight: CGFloat = 180
    // Leaves room for the notes under the list.
    static let moveListHeight: CGFloat = 150
    // A note under a row makes the list taller, so it gives back some room to keep the line below clear of the divider.
    static let noteListHeight: CGFloat = 160

    static func orgListHeight(hasNote: Bool) -> CGFloat {
        hasNote ? noteListHeight : orgListHeight
    }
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
                .padding(.horizontal, OnboardingLayout.horizontalPadding)
                .padding(.bottom, 20)
                .frame(height: OnboardingLayout.contentHeight, alignment: .top)
            HairlineRule(opacity: 0.1)
            ActionBar()
        }
        .frame(width: OnboardingLayout.width)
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let steps {
            let index = steps.firstIndex(of: current) ?? 0
            HStack(spacing: 7) {
                ForEach(Array(steps.enumerated()), id: \.offset) { offset, _ in
                    Circle()
                        .fill(OnboardingDots.fillOpacity(position: offset, current: index, dark: colorScheme == .dark).map { Color.accentColor.opacity($0) } ?? Color.primary.opacity(0.15))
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

struct StepTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 20, weight: .semibold)).padding(.bottom, 2)
    }
}

struct StepBody: View {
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

struct Placeholder<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 10) { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: OnboardingLayout.boxCornerRadius).fill(Color.primary.opacity(0.045)))
            .padding(.top, 6)
    }
}

struct StepBox<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: OnboardingLayout.boxCornerRadius).fill(Color.primary.opacity(0.045)))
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
            PrimaryButton(ChooseRepos.buttonTitle(cloneCount: onboarding.cloneCount, startsUnticked: onboarding.startsUnticked), enabled: onboarding.canFinishRepos) {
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
