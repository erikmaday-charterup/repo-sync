import SwiftUI

enum DayLabel {
    static func title(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "MMMM d" : "MMMM d, yyyy"
        return formatter.string(from: date)
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

enum HistoryCopy {
    static func empty(syncsSomething: Bool, isSyncing: Bool, next: Date?, now: Date, reachability: Reachability, hold: SyncHold? = nil) -> String {
        guard syncsSomething else { return "The first sync runs once an organization is turned on." }
        if isSyncing { return "The first sync is running now." }
        if hold != nil, reachability != .offline || hold?.pause != nil { return SyncHoldCopy.historyPaused }
        if reachability == .offline { return "The next sync runs when you're back online." }
        guard let next else { return "No sync is scheduled yet." }
        if next.timeIntervalSince(now) < 60 { return "The next sync runs in a moment." }
        return "The next sync runs \(RelativeTime.until(next, now: now))."
    }

    static let emptyTitle = "Nothing synced yet"
    static let openLog = "Open log"
    static let nothingNew = "Nothing new"
    static let putBranchBack = "Put branch back"
    static let repoNotFound = "Its repo isn't at this path any more"
    private static let namesShown = 2
    private static let minute = 60

    // What the run amounts to, most pressing first.
    static func title(_ run: SyncRun) -> String {
        if run.stopped != nil { return "Didn't sync" }
        if !run.failed.isEmpty { return "\(RepoCount.text(run.failed.count)) failed" }
        if run.stoppedCloning { return "Stopped cloning" }
        if !run.cloned.isEmpty { return "Cloned \(RepoCount.text(run.cloned.count))" }
        if !run.pulled.isEmpty { return "Pulled \(RepoCount.text(run.pulled.count))" }
        if !run.skipped.isEmpty { return "Skipped \(RepoCount.text(run.skipped.count))" }
        return run.notes.isEmpty ? nothingNew : "Changed on GitHub"
    }

    static func detail(_ run: SyncRun) -> String {
        if let stopped = run.stopped { return stopped }
        var parts: [String] = []
        var isCounting = false
        func add(_ count: Int, _ verb: String, names: () -> String) {
            guard count > 0 else { return }
            parts.append(isCounting ? "\(count) \(verb)" : names())
            isCounting = true
        }
        add(run.failed.count, "failed") { reasons(run.failed.map { ($0.name, $0.reason) }) }
        if let clones = run.clonesStopped {
            parts.append("\(clones.done) of \(clones.total) cloned")
            isCounting = true
        } else {
            add(run.cloned.count, "cloned") { listed(run.cloned) }
        }
        add(run.pulled.count, "pulled") { listed(run.pulled.map { "\($0.name) \(commits($0.count))" }) }
        add(run.skipped.count, "skipped") { reasons(run.skipped.map { ($0.name, $0.reason) }) }
        guard !parts.isEmpty else { return run.notes.joined(separator: " ") }
        if !run.notes.isEmpty { parts.append(run.notes.count == 1 ? "1 change on GitHub" : "\(run.notes.count) changes on GitHub") }
        return parts.joined(separator: ", ")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        return whole < minute ? "\(whole) sec" : "\(whole / minute) min"
    }

    static func checked(_ run: SyncRun) -> String {
        let started = run.trigger == .manual ? "Started with Sync." : "Ran on schedule."
        guard let stopped = run.stopped else { return "Checked \(RepoCount.text(run.repoCount)). \(started)" }
        return stopped.hasSuffix(".") ? "\(stopped) \(started)" : "\(stopped). \(started)"
    }

    static func quiet(_ count: Int) -> String {
        "\(count) \(count == 1 ? "run" : "runs") with nothing new"
    }

    static func commits(_ count: Int) -> String {
        count == 1 ? "1 commit" : "\(count) commits"
    }

    private static func reasons(_ repos: [(name: String, reason: String)]) -> String {
        repos.count == 1 ? "\(repos[0].name): \(repos[0].reason)" : listed(repos.map(\.name))
    }

    private static func listed(_ names: [String]) -> String {
        let shown = names.prefix(namesShown).joined(separator: ", ")
        return names.count > namesShown ? "\(shown) and \(names.count - namesShown) more" : shown
    }
}

enum HistoryMark {
    static func mark(for run: SyncRun) -> RowMark? {
        // Being offline is nothing to fix, so it stays unmarked.
        if let stopped = run.stopped { return stopped == AppModel.StopReason.unreachable ? nil : .failure }
        if !run.failed.isEmpty { return .failure }
        return run.skipped.isEmpty && !run.stoppedCloning ? nil : .attention
    }
}

struct HistoryPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Set<UUID>

    init(expanded: Set<UUID> = []) {
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: SidebarCopy.history) {
                Button(HistoryCopy.openLog) { model.openLog() }.buttonStyle(.pill)
            }
            if model.history.isEmpty && model.actionHistory.isEmpty {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    EmptyPage(title: HistoryCopy.emptyTitle, note: HistoryCopy.empty(
                        syncsSomething: !model.sources.folders.isEmpty, isSyncing: model.isSyncing, next: model.nextSync, now: context.date,
                        reachability: model.reachability, hold: model.hold(at: context.date)
                    ))
                }
            } else {
                ScrollView { days.padding(.bottom, 12).background(SlimScrollBars()) }
            }
        }
    }

    private var days: some View {
        let repoKeys = Set(model.repos.map { RepoPaths.key($0.url.path) })
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(HistoryDay.group(sync: model.history, actions: model.actionHistory, title: { DayLabel.title(for: $0) }), id: \.title) { day in
                Text(day.title)
                    .text(.small, .medium, Palette.ink2)
                    .padding(.horizontal, Metric.menuInset)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
                ForEach(day.notable) { entry in
                    switch entry {
                    case .sync(let run): RunRow(run: run, isExpanded: expanded.contains(run.id)) { toggle(run.id) }
                    case .action(let run): ActionRow(run: run, offer: run.putBackOffer(repoKeys: repoKeys))
                    }
                }
                if day.quiet > 0 {
                    Text(HistoryCopy.quiet(day.quiet))
                        .text(.small, .regular, Palette.ink3)
                        .padding(.leading, HistoryLayout.textInset)
                        .frame(height: Metric.row)
                }
            }
        }
    }

    private func toggle(_ id: UUID) {
        Motion.ease(reduceMotion: reduceMotion) { expanded = expanded.symmetricDifference([id]) }
    }
}

private enum HistoryLayout {
    static let time: CGFloat = 72
    static let title: CGFloat = 150
    static let textInset = Metric.menuInset + time
}

private struct TimeCell: View {
    let date: Date

    var body: some View {
        Text(DayLabel.time(date)).text(.small, .regular, Palette.ink2).monospacedDigit().lineLimit(1).frame(width: HistoryLayout.time, alignment: .leading)
    }
}

private struct ActionRow: View {
    @EnvironmentObject private var model: AppModel
    let run: ActionRun
    // Nil when there's no branch to put back.
    let offer: PutBackOffer?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            TimeCell(date: run.started)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if run.failed { KeySquare(color: Palette.amber) }
                Text(run.summary).text(.body).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metric.menuInset)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .contextMenu {
            if let offer {
                putBackButton(offer.branch).disabled(isBusy || !offer.isRepoFound)
                // Before the first scan no repo has been looked for yet.
                if !offer.isRepoFound, !model.scannedFolders.isEmpty { Text(HistoryCopy.repoNotFound) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if let offer, offer.isRepoFound, !isBusy { putBackButton(offer.branch) }
        }
    }

    private var isBusy: Bool { model.isSyncing || model.isActing }

    private func putBackButton(_ deleted: DeletedBranch) -> some View {
        Button(HistoryCopy.putBranchBack) { model.putBack([deleted]) }
    }
}

private struct RunRow: View {
    @EnvironmentObject private var model: AppModel
    let run: SyncRun
    let isExpanded: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 0) {
                    TimeCell(date: run.started)
                    HStack(spacing: 7) {
                        if let mark = HistoryMark.mark(for: run) { KeySquare(color: mark.color) }
                        Text(HistoryCopy.title(run)).text(.body, .medium)
                    }
                    .frame(width: HistoryLayout.title, alignment: .leading)
                    Text(HistoryCopy.detail(run)).text(.small, .regular, Palette.ink2).truncationMode(.tail)
                    Spacer(minLength: 12)
                    Text(HistoryCopy.duration(run.duration)).text(.small, .regular, Palette.ink3).monospacedDigit()
                    GlyphIcon(isExpanded ? .down : .right).foregroundStyle(Palette.ink3).padding(.leading, 8)
                }
                .lineLimit(1)
                .padding(.horizontal, Metric.rowInset)
                .frame(height: Metric.row)
                .background(RoundedRectangle(cornerRadius: Metric.rowRadius).fill(hovering ? Palette.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Metric.rowInset)
            .onHover { hovering = $0 }
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            if isExpanded {
                RunDetails(run: run, hints: FolderHints(paths: run.listedPaths + model.live.map(\.path)))
                    .padding(.leading, HistoryLayout.textInset)
                    .padding(.trailing, Metric.menuInset)
                    .padding(.top, 2)
                    .padding(.bottom, 12)
            }
        }
    }
}

private struct RunDetails: View {
    let run: SyncRun
    let hints: FolderHints

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(([HistoryCopy.checked(run)] + run.notes).joined(separator: " "))
                .text(.small, .regular, Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(run.failed) { repo in
                DetailLine(name: label(repo.name, repo.path), detail: repo.reason, mark: .failure)
            }
            ForEach(run.skipped, id: \.self) { repo in
                DetailLine(name: label(repo.name, repo.path), detail: repo.behind > 0 ? "\(repo.reason), \(repo.behind) behind" : repo.reason, mark: .attention)
            }
            ForEach(run.clonedRepos, id: \.self) { repo in
                DetailLine(name: label(repo.name, repo.path), detail: "Cloned")
            }
            ForEach(run.pulled, id: \.self) { repo in
                VStack(alignment: .leading, spacing: 3) {
                    DetailLine(name: label(repo.name, repo.path), detail: HistoryCopy.commits(repo.count))
                    ForEach(repo.commits, id: \.sha) { commit in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(commit.sha).font(.uiMono).foregroundStyle(Palette.ink3)
                            Text(commit.subject).text(.small, .regular, Palette.ink2).lineLimit(1)
                        }
                    }
                    if !repo.commits.isEmpty, repo.count > repo.commits.count {
                        Text("and \(repo.count - repo.commits.count) more").text(.small, .regular, Palette.ink3)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private func label(_ name: String, _ path: String?) -> Text {
        RepoLabel.text(name, hint: path.flatMap(hints.hint(for:)))
    }
}

private struct DetailLine: View {
    let name: Text
    let detail: String
    var mark: RowMark?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if let mark { KeySquare(color: mark.color) }
            name.text(.small, .medium).lineLimit(1).layoutPriority(1)
            Text(detail).text(.small, .regular, Palette.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}
