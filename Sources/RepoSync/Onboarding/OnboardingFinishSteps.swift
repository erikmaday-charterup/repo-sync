import SwiftUI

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

struct CloningStep: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let activity = model.cloneActivity
        VStack(alignment: .leading, spacing: 12) {
            StepTitle("Cloning your repos")
            if let problem = stopProblem(activity) {
                let fix = CloningStopCopy(problem: problem, guidance: model.accessGuidance)
                StepBody(fix.body)
                StepBox {
                    HStack(alignment: .top, spacing: 12) {
                        StatusIcon(symbol: "exclamationmark.circle.fill", color: .orange)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(fix.headline).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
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

struct DoneStep: View {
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
            StepBox(padding: 0) {
                VStack(spacing: 0) {
                    row("Open at login") {
                        Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    RowDivider(inset: 14)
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
