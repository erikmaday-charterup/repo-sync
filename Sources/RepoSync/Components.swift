import SwiftUI

// Views both the menu and the onboarding window use.

// One device pixel tall, so it shows on a 1x display as well as a Retina one.
struct HairlineRule: View {
    let opacity: Double
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle().fill(Color.primary.opacity(opacity)).frame(height: 1 / max(displayScale, 1))
    }
}

// Between rows in a card, inset to line up with the card's rows.
struct RowDivider: View {
    var inset: CGFloat = 10

    var body: some View {
        HairlineRule(opacity: 0.07).padding(.horizontal, inset)
    }
}

extension View {
    // Replace-style symbol change on macOS 14; macOS 13 and Reduce Motion swap without animating.
    @ViewBuilder func symbolReplace() -> some View {
        if #available(macOS 14, *) {
            contentTransition(.symbolEffect(.replace))
        } else {
            self
        }
    }

    // A short cross-fade when a row's mark changes between a spinner and a symbol, and a plain swap with Reduce Motion on.
    func statusCrossfade() -> some View {
        transition(.opacity)
    }

    func animatingStatus<Value: Equatable>(on value: Value) -> some View {
        modifier(StatusAnimation(value: value))
    }

    // Hierarchical draws a filled symbol at its secondary layer's opacity, which pales red, so problem marks keep the default rendering.
    func statusSymbolRendering(problem: Bool) -> some View {
        symbolRenderingMode(problem ? .monochrome : .hierarchical)
    }

    @ViewBuilder func pulsing(_ active: Bool) -> some View {
        if #available(macOS 14, *) {
            symbolEffect(.pulse, isActive: active)
        } else {
            self
        }
    }
}

struct StatusAnimation<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func animates(reduceMotion: Bool) -> Bool {
        guard #available(macOS 14, *) else { return false }
        return !reduceMotion
    }

    func body(content: Content) -> some View {
        content.animation(Self.animates(reduceMotion: reduceMotion) ? .easeInOut(duration: 0.15) : nil, value: value)
    }
}

enum MarkTone: Equatable {
    case attention, failure

    var color: Color {
        switch self {
        case .attention: return Palette.attention
        case .failure: return Palette.failure
        }
    }

    var isProblem: Bool { self == .failure }
}

struct FailureMark: View {
    var tone = MarkTone.attention
    var size: CGFloat = 11

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .statusSymbolRendering(problem: tone.isProblem)
            .font(.rs(size: size))
            .foregroundStyle(tone.color)
            .accessibilityLabel("Warning")
    }
}

// A warning reads in the normal text color; the mark beside it carries the color, so color is never the only sign.
struct WarningText: View {
    let text: String
    var tone = MarkTone.attention
    var size: CGFloat = 12

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            FailureMark(tone: tone, size: size - 1)
            Text(text).font(.rs(size: size)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// The menu's move pane lines rows up at 16 with a fixed height; the onboarding window's move list sits in a card.
struct MoveRow: View {
    enum Style {
        case pane, card
    }

    let name: String
    let detail: String?
    var quiet = false
    var style = Style.pane

    var body: some View {
        switch style {
        case .pane: row.frame(minHeight: 18).padding(.horizontal, 16).padding(.vertical, 3)
        case .card: row.padding(.horizontal, 12).padding(.vertical, 3)
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            Text(name)
                .font(.rs(.callout))
                .foregroundStyle(quiet ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.rs(.body))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(detail)
            }
        }
    }
}

// Previews draw the single sign-on steps open; in the app they open with a click.
private struct SingleSignOnStepsOpenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var singleSignOnStepsOpen: Bool {
        get { self[SingleSignOnStepsOpenKey.self] }
        set { self[SingleSignOnStepsOpenKey.self] = newValue }
    }
}

// GitHub's steps for approving gh's login for an organization, with the command under the step that runs it.
struct SingleSignOnSteps: View {
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(OrganizationRows.ssoSteps, id: \.self) { step in
                Text(step).font(.rs(size: size)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if step == OrganizationRows.ssoSteps[2] { CopyableCommand(command: OrganizationRows.ssoCommand).padding(.vertical, 2) }
            }
        }
    }
}

// A dot in a soft halo of its own colour.
struct StatusDot: View {
    let color: Color

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(Surface.halo)).frame(width: Size.statusHalo, height: Size.statusHalo)
            Circle().fill(color).frame(width: Size.statusDot, height: Size.statusDot)
        }
        .accessibilityHidden(true)
    }
}

// A shortcut drawn as one small key.
struct Keycap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.rs(.caption, weight: .medium))
            .tracking(Tracking.keycap)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: Size.keycapMinWidth)
            .padding(.horizontal, Size.keycapInset)
            .frame(height: Size.keycapHeight)
            .background(RoundedRectangle(cornerRadius: Radius.xs).fill(Surface.control))
            .overlay(RoundedRectangle(cornerRadius: Radius.xs).strokeBorder(Surface.controlBorder, lineWidth: Surface.borderWidth))
    }
}

// A thin accent bar; without a fraction it shows a short segment while the total is still unknown.
struct ProgressBar: View {
    static let indeterminateFraction = 0.15

    let fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func width(fraction: Double?, in available: CGFloat) -> CGFloat {
        available * CGFloat(min(max(fraction ?? indeterminateFraction, 0), 1))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Surface.track)
                Capsule().fill(Palette.accent).frame(width: Self.width(fraction: fraction, in: geometry.size.width))
            }
        }
        .frame(height: Size.progressBar)
        .animation(reduceMotion ? nil : .easeOut(duration: Motion.state), value: fraction)
        .accessibilityHidden(true)
    }
}
