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
            return activity.current.map { "Cloning \($0)" } ?? "Cloning"
        }
        if isSyncing { return activity.total == 0 ? "Getting ready" : "Finishing up" }
        if activity.total == 0 { return "Nothing new to clone" }
        let cloned = activity.clonedCount
        let summary = stopped ? StoppedCloningCopy.stopped : cloned == 1 ? "Cloned 1 repo" : "Cloned \(cloned) repos"
        return activity.failedCount == 0 ? summary : "\(summary). \(activity.failedCount) failed. See Sync history."
    }
}

struct CloningStep: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let activity = model.cloneActivity
        VStack(alignment: .leading, spacing: 12) {
            StepTitle("Cloning your repos")
            if let problem = stopProblem(activity) {
                let fix = CloningStopCopy(problem: problem, guidance: model.accessGuidance, nextStep: model.cloneNextStep)
                StepBody(fix.body)
                StepBox {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        if fix.showsMark { FailureMark(size: 15) }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(LineBreaks.keepingNamesWhole(fix.headline)).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                            if let command = fix.command { CopyableCommand(command: command) }
                        }
                        Spacer(minLength: 8)
                        Button(CloningStopCopy.tryAgain) { model.syncNow() }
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
        let copy = model.cloningStepCopy
        StepBody(copy.body)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(copy.status).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(count(activity)).monospacedDigit()
                if model.canStopCloning {
                    TextButton(title: StoppedCloningCopy.stop) { model.stopCloning() }
                        .help(StoppedCloningCopy.stopHelp)
                        .padding(.trailing, -6)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            progressBar(activity)
        }
        .padding(.top, 4)
        if !activity.items.isEmpty {
            StepBox(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(activity.items.suffix(OnboardingLayout.visibleCloneRows)) { item in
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
        } else if model.cloneStopped && activity.total > 0 {
            ProgressView(value: Double(activity.finishedCount), total: Double(activity.total))
        } else if model.isSyncing && activity.total == 0 {
            ProgressView().progressViewStyle(.linear)
        } else {
            ProgressView(value: 1, total: 1)
        }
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
                if item.state == .cloning {
                    ProgressView().controlSize(.mini).statusCrossfade()
                } else {
                    Image(systemName: item.state == .cloned ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .statusSymbolRendering(problem: item.state != .cloned)
                        .foregroundStyle(item.state == .cloned ? Color.green : Color.red)
                        .symbolReplace()
                        .statusCrossfade()
                }
            }
            .animatingStatus(on: item.state)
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

enum DoneResult {
    static let showInFinder = "Show in Finder"
    static func foldersToOpen(_ folders: [String]) -> [URL] {
        folders.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static let lookForIcon = "Look for this icon in your menu bar"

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
        VStack(alignment: .leading, spacing: 12) {
            StepTitle("You're set")
            HStack(spacing: 12) {
                Text(DoneResult.line(repoCount: model.repoCount, folders: model.sources.folders))
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if !model.sources.folders.isEmpty {
                    Button(DoneResult.showInFinder) {
                        for url in DoneResult.foldersToOpen(model.sources.folders) { NSWorkspace.shared.open(url) }
                    }
                }
            }
            ForEach([ChooseRepos.notCloningNote(onboarding.notCloning), ChooseRepos.stillHeldNote(onboarding.stillHeld)].compactMap { $0 }, id: \.self) { note in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(Color.orange).frame(width: 6, height: 6).alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                    Text(note).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Text(DoneResult.lookForIcon).font(.system(size: 13)).foregroundStyle(.secondary)
                Image(nsImage: MenuBarIcon.image(for: .idle))
            }
            StepBox(padding: 0) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Open at login").font(.system(size: 13))
                        Text(LoginItemCopy.reason).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .frame(minHeight: 40)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
            .padding(.top, 6)
        }
    }
}
