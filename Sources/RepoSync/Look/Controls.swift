import SwiftUI

// Top-level actions: Sync, Stop, Open log, a page's bulk action and the buttons that end a flow. Everything else is a TextButton.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case plain, primary, destructive }

    var kind = Kind.plain

    func makeBody(configuration: Configuration) -> some View {
        Pill(kind: kind, configuration: configuration)
    }

    private struct Pill: View {
        let kind: Kind
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Glass.controlRadius)
            configuration.label
                .font(.ui(.small, .medium))
                .foregroundStyle(ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Glass.controlPadding)
                .frame(height: Glass.controlHeight)
                .background(shape.fill(fill))
                .overlay(shape.fill(Palette.hover.opacity(isEnabled && (hovering || configuration.isPressed) ? 1 : 0)))
                .overlay { if hasOutline { shape.strokeBorder(Palette.edge, lineWidth: 1) } }
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .onHover { hovering = $0 }
        }

        private var ink: Color {
            guard isEnabled else { return Palette.ink3 }
            return kind == .plain ? Palette.ink : .white
        }

        private var fill: Color {
            guard isEnabled else { return Palette.chip }
            switch kind {
            case .plain: return Glass.isAvailable ? Palette.raised : Palette.solid
            case .primary: return Palette.filled
            case .destructive: return Palette.destructive
            }
        }

        private var hasOutline: Bool { !Glass.isAvailable && kind == .plain && isEnabled }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
    static func pill(_ kind: PillButtonStyle.Kind) -> PillButtonStyle { PillButtonStyle(kind: kind) }
}

// An inline action: plain blue text that fills with a light tint of its own colour when pointed at, pressed or focused.
struct TextButton: View {
    let title: String
    var truncates = false
    var destructive = false
    let action: () -> Void
    @FocusState private var isFocused: Bool

    init(title: String, truncates: Bool = false, destructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.truncates = truncates
        self.destructive = destructive
        self.action = action
    }

    static func color(enabled: Bool, destructive: Bool) -> Color {
        guard enabled else { return Palette.ink3 }
        return destructive ? Palette.failure : Palette.link
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                // A title built from repo and branch names truncates instead of widening the panel past its edges.
                .fixedSize(horizontal: !truncates, vertical: false)
        }
        .buttonStyle(TextButtonStyle(destructive: destructive, isFocused: isFocused))
        .layoutPriority(truncates ? 1 : 0)
        .focused($isFocused)
    }
}

private struct TextButtonStyle: ButtonStyle {
    let destructive: Bool
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        Fill(destructive: destructive, isFocused: isFocused, configuration: configuration)
    }

    private struct Fill: View {
        // Buttons side by side are 12 apart, so two fills never touch.
        private static let overhang: CGFloat = 5
        private static let pointedOpacity = 0.12
        private static let pressedOpacity = 0.20

        let destructive: Bool
        let isFocused: Bool
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Radius.s)
            let color = TextButton.color(enabled: isEnabled, destructive: destructive)
            configuration.label
                .font(.ui(.small, .medium))
                .foregroundStyle(color)
                .padding(.horizontal, Self.overhang)
                .frame(height: Metric.textAction)
                .background(shape.fill(color.opacity(fillOpacity)))
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .onHover { hovering = $0 }
                // The fill reaches past the text, which stays lined up with what's around it.
                .padding(.horizontal, -Self.overhang)
        }

        private var fillOpacity: Double {
            guard isEnabled else { return 0 }
            if configuration.isPressed { return Self.pressedOpacity }
            return hovering || isFocused ? Self.pointedOpacity : 0
        }
    }
}

struct GlyphButton: View {
    let glyph: Glyph
    let help: String
    var width: CGFloat = 22
    var height: CGFloat = 22
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            GlyphIcon(glyph)
                .foregroundStyle(hovering && isEnabled ? Palette.ink : Palette.ink2)
                .frame(width: width, height: height)
                .background(RoundedRectangle(cornerRadius: Radius.s).fill(hovering && isEnabled ? Palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hovering = $0 }
    }
}

struct LineRule: View {
    var inset: CGFloat = 0

    var body: some View {
        Palette.line.frame(height: 1).padding(.horizontal, inset)
    }
}

// The small square that ties a section or a row to its part of the repo bar.
struct KeySquare: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
    }
}

struct BranchLabel: View {
    let name: String
    // The default branch is the usual case, so it shows without the mark.
    var isDefault = false
    // False in a column too narrow for the mark and a name both.
    var showsMark = true

    var body: some View {
        HStack(spacing: 5) {
            if !isDefault, showsMark { GlyphIcon(.branch).foregroundStyle(Palette.ink3) }
            Text(name).font(.uiMono).foregroundStyle(isDefault ? Palette.ink3 : Palette.ink2).lineLimit(1).truncationMode(.middle)
        }
        .help(name)
    }
}

// What a menu that picks a value shows when closed.
struct PopUpLabel: View {
    let title: String
    var mono = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(mono ? .uiMono : .ui(.small)).foregroundStyle(Palette.ink2).lineLimit(1).truncationMode(.middle)
            GlyphIcon(.upDown).foregroundStyle(Palette.ink3)
        }
        .frame(height: Metric.textAction)
        .contentShape(Rectangle())
    }
}

extension View {
    func smallSwitch() -> some View {
        toggleStyle(.switch).controlSize(.mini).tint(Palette.filled)
    }
}

// How far a run of several is. The text keeps the room its longest count needs, so the bar doesn't shorten on the way.
struct CountedProgress: View {
    let done: Int
    let total: Int
    let text: (_ done: Int, _ total: Int) -> String

    var body: some View {
        HStack(spacing: 10) {
            RepoBar(parts: StatusLine.parts(StatusLine.State(isSyncing: true, done: done, total: total)))
            label(total).hidden().overlay(alignment: .trailing) { label(done) }
        }
        .frame(height: Glass.controlHeight)
    }

    private func label(_ done: Int) -> some View {
        Text(text(done, total)).text(.small, .regular, Palette.ink2).monospacedDigit().lineLimit(1).fixedSize()
    }
}

// One bar for every repo, split by state: up to date, off the default branch, not pulled and failed.
struct RepoBar: View {
    static let height: CGFloat = 4
    static let gap: CGFloat = 2
    static let smallestPart: CGFloat = 8

    let parts: [StatusLine.Part]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Every part keeps a visible sliver, so one failed repo among hundreds still shows.
    static func widths(_ parts: [StatusLine.Part], in available: CGFloat) -> [CGFloat] {
        let total = parts.reduce(0) { $0 + $1.count }
        guard total > 0 else { return parts.map { _ in 0 } }
        let floor = parts.count > 1 ? smallestPart : 0
        let room = max(0, available - CGFloat(parts.count - 1) * gap - floor * CGFloat(parts.count))
        return parts.map { floor + room * CGFloat($0.count) / CGFloat(total) }
    }

    var body: some View {
        GeometryReader { geometry in
            let widths = Self.widths(parts, in: geometry.size.width)
            HStack(spacing: Self.gap) {
                ForEach(Array(parts.enumerated()), id: \.element.kind) { index, part in
                    RoundedRectangle(cornerRadius: 1.5).fill(Self.color(part.kind)).frame(width: widths[index])
                }
            }
        }
        .frame(height: Self.height)
        .clipShape(Capsule())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: parts)
        .accessibilityHidden(true)
    }

    static func color(_ kind: StatusLine.Part.Kind) -> Color {
        switch kind {
        case .upToDate: return Palette.accent
        case .offDefault: return Palette.offDefault
        case .notPulled: return Palette.amber
        case .failed: return Palette.failure
        case .waiting: return Palette.track
        case .unknown: return Palette.edge
        }
    }
}
