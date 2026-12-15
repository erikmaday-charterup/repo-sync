import SwiftUI

// What the Cloning step says about its progress.
struct CloningStepCopy: Equatable {
    static let keepsGoing = "You can close this window. Cloning keeps going, and the menu bar shows progress."

    let body: String
    let status: String

    // `stopped` is true once a clone step that Stop ended has returned with repos left to clone.
    init(isSyncing: Bool, isCloning: Bool, activity: CloneActivity, stopped: Bool) {
        let ended = stopped && !isCloning
        body = ended ? StoppedCloningCopy.result(cloned: activity.clonedCount) : Self.keepsGoing
        status = Self.status(isSyncing: isSyncing, isCloning: isCloning, activity: activity, stopped: ended)
    }

    private static func status(isSyncing: Bool, isCloning: Bool, activity: CloneActivity, stopped: Bool) -> String {
        if isSyncing && isCloning {
            if activity.stopped { return StoppedCloningCopy.stopping }
            return activity.total == 0 ? "Cloning" : "Cloning \(activity.finishedCount) of \(activity.total)"
        }
        if isSyncing { return activity.total == 0 ? "Getting ready" : "Finishing up" }
        if activity.total == 0 { return "Nothing new to clone" }
        let cloned = activity.clonedCount
        let summary = stopped ? StoppedCloningCopy.stopped : cloned == 1 ? "Cloned 1 repo" : "Cloned \(cloned) repos"
        return activity.failedCount == 0 ? summary : "\(summary). \(activity.failedCount) failed. See History."
    }
}

struct CloningStep: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let activity = model.cloneActivity
        if let problem = stopProblem(activity) {
            let fix = CloningStopCopy(problem: problem, guidance: model.accessGuidance, nextStep: model.cloneNextStep)
            StepPage("Cloning your repos", lead: fix.body) {
                StepRow {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if fix.showsMark { KeySquare(color: Palette.amber) }
                            Text(LineBreaks.keepingNamesWhole(fix.headline)).text(.body, .medium).fixedSize(horizontal: false, vertical: true)
                        }
                        if let command = fix.command { CopyableCommand(command: command) }
                    }
                    .padding(.vertical, 10)
                } trailing: {
                    TextButton(title: CloningStopCopy.tryAgain) { model.syncNow() }
                }
            }
        } else {
            let copy = model.cloningStepCopy
            StepPage(copy.status, lead: copy.body) {
                HStack(spacing: 14) {
                    RepoBar(parts: bar(activity))
                    if model.canStopCloning {
                        TextButton(title: StoppedCloningCopy.stop) { model.stopCloning() }.help(StoppedCloningCopy.stopHelp)
                    }
                }
                .frame(height: Metric.textAction)
                .padding(.top, -4)
                .padding(.bottom, 6)
                ForEach(activity.items.suffix(OnboardingLayout.visibleCloneRows)) { CloneRow(item: $0) }
            }
            .monospacedDigit()
        }
    }

    // Shown instead of "Nothing new to clone" when the sync stopped or couldn't list repos.
    private func stopProblem(_ activity: CloneActivity) -> String? {
        guard !model.isSyncing, activity.total == 0 else { return nil }
        return model.cloneProblem
    }

    private func bar(_ activity: CloneActivity) -> [StatusLine.Part] {
        let isCounted = activity.total > 0 && (model.isSyncing && model.isCloning || model.cloneStopped)
        if isCounted { return StatusLine.progress(done: activity.finishedCount, total: activity.total) }
        return StatusLine.progress(done: 0, total: model.isSyncing ? 0 : nil)
    }
}

private struct CloneRow: View {
    let item: CloneActivity.Item

    var body: some View {
        StepRow(height: OnboardingLayout.cloneRow) {
            Text(item.name).text(.body).lineLimit(1).truncationMode(.middle)
        } trailing: {
            HStack(spacing: 7) {
                switch item.state {
                case .cloning: EmptyView()
                case .cloned: GlyphIcon(.check).foregroundStyle(Palette.success)
                case .failed: KeySquare(color: Palette.failure)
                }
                Text(label).text(.small, .regular, item.state == .failed ? Palette.failure : Palette.ink3)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var label: String {
        switch item.state {
        case .cloning: return "Cloning"
        case .cloned: return "Done"
        case .failed: return "Failed"
        }
    }
}

enum DoneResult {
    static let showInFinder = "Show in Finder"
    static func foldersToOpen(_ folders: [String]) -> [URL] {
        folders.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static let lookForIcon = "Look for this in your menu bar"

    static func lead(repoCount: Int, folders: [String], intervalMinutes: Int) -> String {
        let interval = IntervalTitle.text(intervalMinutes)
        return "\(line(repoCount: repoCount, folders: folders)). Repo Sync pulls them every \(interval.prefix(1).lowercased() + interval.dropFirst()) from your menu bar."
    }

    // `folders` are the folders repos sync into; one is named, several are counted.
    static func line(repoCount: Int, folders: [String]) -> String {
        let repos = repoCount == 1 ? "1 repo" : "\(repoCount) repos"
        guard let first = folders.first else { return repoCount == 0 ? "No repos yet" : repos }
        let place = folders.count == 1 ? first.abbreviatingHome : "\(folders.count) folders"
        return repoCount == 0 ? "No repos in \(place) yet" : "\(repos) in \(place)"
    }
}

struct DoneStep: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var onboarding: OnboardingModel

    var body: some View {
        StepPage("You're set", lead: DoneResult.lead(repoCount: model.repoCount, folders: model.sources.folders, intervalMinutes: model.intervalMinutes)) {
            ForEach(notes, id: \.self) { WarningText(text: $0).padding(.bottom, 8) }
            StepRow {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LoginItemCopy.title).text(.body)
                    Text(LoginItemCopy.reason).text(.small, .regular, Palette.ink2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 7)
            } trailing: {
                Toggle(LoginItemCopy.title, isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) })).labelsHidden().smallSwitch()
            }
            if !model.sources.folders.isEmpty {
                StepRow {
                    Text("Your repos").text(.body)
                } trailing: {
                    TextButton(title: DoneResult.showInFinder) {
                        for url in DoneResult.foldersToOpen(model.sources.folders) { NSWorkspace.shared.open(url) }
                    }
                }
            }
            StepRow {
                Text(DoneResult.lookForIcon).text(.body)
            } trailing: {
                Image(nsImage: MenuBarIcon.image(for: .idle)).foregroundStyle(Palette.ink)
            }
        }
    }

    private var notes: [String] {
        [ChooseRepos.notCloningNote(onboarding.notCloning), ChooseRepos.stillHeldNote(onboarding.stillHeld)].compactMap { $0 }
    }
}
