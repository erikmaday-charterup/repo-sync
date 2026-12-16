import SwiftUI

// Says what Delete would take, then asks in its own place when that can't all be undone.
struct CleanUpBar: View {
    // Nil while nothing is being deleted or put back.
    let run: CountedRun?
    let progress: (done: Int, total: Int)
    let content: CleanUpBarContent
    // Nil while nothing is being asked.
    let asking: CleanUpBarContent?
    let isBusy: Bool
    let delete: (Press) -> Void
    let confirm: (Press) -> Void
    let cancel: () -> Void
    @FocusState private var isCancelFocused: Bool
    @AccessibilityFocusState private var isCancelSpoken: Bool

    var body: some View {
        Group {
            if let run {
                CleanUpProgress(run: run, done: progress.done, total: progress.total).id(run.started)
            } else if let asking, let question = asking.question {
                ask(question, of: asking).transition(.opacity)
            } else {
                summary.transition(.opacity)
            }
        }
        .padding(.horizontal, Metric.menuInset)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { LineRule() }
    }

    private var summary: some View {
        HStack(spacing: 12) {
            if let hint = content.hint { Text(hint).text(.small, .regular, Palette.ink3) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { notes(content) }
                VStack(alignment: .leading, spacing: 3) { notes(content) }
            }
            Spacer(minLength: 0)
            if let button = content.button {
                deleteButton(button, delete).buttonStyle(.pill).disabled(isBusy || content.isReading)
            }
        }
        .frame(minHeight: Glass.controlHeight)
    }

    // VoiceOver's press has its own action, since the app's current event is still whatever the mouse did last.
    private func deleteButton(_ title: String, _ action: @escaping (Press) -> Void) -> some View {
        Button(title) { Press(NSApp.currentEvent).map(action) }.accessibilityAction { action(.key) }
    }

    @ViewBuilder private func notes(_ content: CleanUpBarContent) -> some View {
        if let warning = content.warning { MarkedText(text: warning, mark: .attention) }
        if let hidden = content.hiddenNote { Text(hidden).text(.small, .regular, Palette.ink3).monospacedDigit().lineLimit(1) }
    }

    private func ask(_ question: CleanUpBarContent.Question, of content: CleanUpBarContent) -> some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text(LineBreaks.keepingNamesWhole(question.title)).text(.body, .medium).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                notes(content)
                Text(question.details.joined(separator: " ")).text(.small, .regular, Palette.ink2).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button(CleanUpCopy.cancel, action: cancel)
                    .buttonStyle(.pill)
                    .keyboardShortcut(.cancelAction)
                    .focused($isCancelFocused)
                    .accessibilityFocused($isCancelSpoken)
                deleteButton(CleanUpCopy.delete, confirm).buttonStyle(.pill(.destructive)).disabled(isBusy).accessibilityLabel(content.button ?? CleanUpCopy.delete)
            }
        }
        .onAppear {
            isCancelFocused = true
            isCancelSpoken = true
        }
    }
}

// A run that's over in a moment leaves the bar empty until its result, since a count that only flashed by would say nothing.
private struct CleanUpProgress: View {
    private static let quietFor: TimeInterval = 0.5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let run: CountedRun
    let done: Int
    let total: Int
    @State private var isShown: Bool

    init(run: CountedRun, done: Int, total: Int) {
        self.run = run
        self.done = done
        self.total = total
        _isShown = State(initialValue: Self.quietTimeLeft(run, now: Date()) <= 0)
    }

    var body: some View {
        CountedProgress(done: done, total: total) { CleanUpCopy.running(run.kind, done: $0, total: $1) }
            .opacity(isShown ? 1 : 0)
            .accessibilityHidden(!isShown)
            .task {
                guard !isShown, (try? await Task.sleep(for: .seconds(Self.quietTimeLeft(run, now: Date())))) != nil else { return }
                Motion.ease(reduceMotion: reduceMotion) { isShown = true }
            }
    }

    private static func quietTimeLeft(_ run: CountedRun, now: Date) -> TimeInterval {
        quietFor - now.timeIntervalSince(run.started)
    }
}
