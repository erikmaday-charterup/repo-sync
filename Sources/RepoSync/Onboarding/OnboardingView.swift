import AppKit
import SwiftUI

enum OnboardingLayout {
    static let topHeight: CGFloat = 34
    static let barHeight: CGFloat = 42
    static let inset: CGFloat = 28
    static let row: CGFloat = 34
    static let cloneRow: CGFloat = 30
    static let leadWidth: CGFloat = 464
    static let welcomeWidth: CGFloat = 384
    static let visibleCloneRows = 5
}

struct OnboardingView: View {
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            StepProgress(steps: onboarding.dotSteps, current: onboarding.step).frame(height: OnboardingLayout.topHeight)
            stepContent
                .padding(.horizontal, OnboardingLayout.inset)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ActionBar()
        }
        .frame(width: Metric.setup.width, height: Metric.setup.height)
        .ignoresSafeArea()
        .windowSurface(tint: Glass.menuTint)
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

private struct StepProgress: View {
    let steps: [OnboardingStep]?
    let current: OnboardingStep

    var body: some View {
        if let steps {
            let index = steps.firstIndex(of: current) ?? 0
            HStack(spacing: 3) {
                ForEach(steps.indices, id: \.self) { position in
                    Capsule().fill(position <= index ? Palette.accent : Palette.track).frame(width: 15, height: 3)
                }
            }
            .frame(maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel("Step \(index + 1) of \(steps.count)")
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }
}

// A step's title and what it's about, above its rows.
struct StepPage<Content: View>: View {
    let title: String
    let lead: Text
    @ViewBuilder let content: Content

    init(_ title: String, lead: String, @ViewBuilder content: () -> Content) {
        self.init(title, lead: Text(lead), content: content)
    }

    init(_ title: String, lead: Text, @ViewBuilder content: () -> Content) {
        self.title = title
        self.lead = lead
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).text(.title, .semibold).lineLimit(1).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            StepLead(lead).frame(maxWidth: OnboardingLayout.leadWidth, alignment: .leading).padding(.bottom, 12)
            content
        }
    }
}

struct StepLead: View {
    let text: Text
    init(_ text: Text) { self.text = text }

    var body: some View {
        text.text(.body, .regular, Palette.ink2).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }
}

struct StepRow<Leading: View, Trailing: View>: View {
    var height = OnboardingLayout.row
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            LineRule()
            HStack(spacing: 10) {
                leading
                Spacer(minLength: 8)
                trailing
            }
            .frame(minHeight: height - 1)
        }
    }
}

// As tall as its rows, until the step runs out of room and it scrolls.
struct StepList<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { Color.clear.preference(key: ContentHeightKey.self, value: $0.size.height) })
                .background(SlimScrollBars())
        }
        .frame(minHeight: 0, maxHeight: max(height, 1))
        .onPreferenceChange(ContentHeightKey.self) { height = $0 }
    }
}

struct StepMessage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 8) { content }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 24)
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
                    .text(.small, .regular, Palette.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            primary
        }
        .padding(.horizontal, Metric.menuInset)
        .frame(height: OnboardingLayout.barHeight)
        .overlay(alignment: .top) { LineRule() }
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
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .text(.small, .medium, !isEnabled ? Palette.ink3 : hovering ? Palette.ink : Palette.ink2)
                .frame(height: Metric.textAction)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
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
            .buttonStyle(.pill(.primary))
            .keyboardShortcut(.defaultAction)
            .disabled(!enabled)
    }
}
