import SwiftUI

// Says what Delete would take, then asks in its own place when that can't all be undone.
struct CleanUpBar: View {
    let content: CleanUpBarContent
    // Nil while nothing is being asked.
    let asking: CleanUpBarContent?
    let isBusy: Bool
    let delete: () -> Void
    let confirm: () -> Void
    let cancel: () -> Void
    @FocusState private var isCancelFocused: Bool
    @AccessibilityFocusState private var isCancelSpoken: Bool

    var body: some View {
        Group {
            if let asking, let question = asking.question {
                ask(question, warning: asking.warning, delete: asking.button ?? "").transition(.opacity)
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
                HStack(spacing: 14) { notes }
                VStack(alignment: .leading, spacing: 3) { notes }
            }
            Spacer(minLength: 0)
            if let button = content.button {
                Button(button, action: delete).buttonStyle(.pill).disabled(isBusy || content.isReading)
            }
        }
        .frame(minHeight: Glass.controlHeight)
    }

    @ViewBuilder private var notes: some View {
        if let warning = content.warning { MarkedText(text: warning, mark: .attention) }
        if let hidden = content.hiddenNote { Text(hidden).text(.small, .regular, Palette.ink3).monospacedDigit().lineLimit(1) }
    }

    private func ask(_ question: CleanUpBarContent.Question, warning: String?, delete: String) -> some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text(question.title).text(.body, .medium).accessibilityAddTraits(.isHeader)
                if let warning { MarkedText(text: warning, mark: .attention) }
                Text(question.details.joined(separator: " ")).text(.small, .regular, Palette.ink2).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button(CleanUpCopy.cancel, action: cancel)
                    .buttonStyle(.pill)
                    .keyboardShortcut(.cancelAction)
                    .focused($isCancelFocused)
                    .accessibilityFocused($isCancelSpoken)
                Button(CleanUpCopy.delete, action: confirm).buttonStyle(.pill(.destructive)).disabled(isBusy).accessibilityLabel(delete)
            }
        }
        .onAppear {
            isCancelFocused = true
            isCancelSpoken = true
        }
    }
}
