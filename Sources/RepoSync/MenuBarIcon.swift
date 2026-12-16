import AppKit

struct MenuBarIconState: Equatable {
    var badge: MenuBadge?
    var isSyncing: Bool
    // Only the person's own pause; a hold the Mac puts on syncing doesn't change the icon.
    var isPaused = false

    static let idle = MenuBarIconState(badge: nil, isSyncing: false)

    init(badge: MenuBadge?, isSyncing: Bool, isPaused: Bool = false) {
        self.badge = badge
        self.isSyncing = isSyncing
        self.isPaused = isPaused
    }

    // Cloning runs inside a sync, but a clone that outlives a stopped sync still counts as working.
    init(badge: MenuBadge?, isSyncing: Bool, isCloning: Bool, isPaused: Bool = false) {
        self.init(badge: badge, isSyncing: isSyncing || isCloning, isPaused: isPaused)
    }
}

// Cards stacked behind a solid front one, drawn on whole points so they're sharp on every display. A sync disc sits at the lower right while syncing or cloning. At the upper right, a small orange dot means attention, a red disc with an exclamation mark a failure, and an uncolored arrow disc an update.
enum MenuBarIcon {
    // Every variant shares one size, so items beside it in the menu bar never shift when a sync starts or a dot appears.
    static let size = NSSize(width: 20, height: 21)
    private static let dotSize: CGFloat = 6
    private static let discSize: CGFloat = 10
    private static let frontCard = NSRect(x: 7, y: 3, width: 10, height: 10)
    private static let cardRadius: CGFloat = 2
    // The stacked cards' strength while paused; the badges and the sync disc keep full strength.
    static let pausedStackOpacity: CGFloat = 0.4
    // Where each card behind starts its left edge; half points put a 1pt line on whole pixels.
    private static let cardEdges = [NSPoint(x: 1.5, y: 9.5), NSPoint(x: 4.5, y: 6.5)]

    // Nil for the update mark, which takes the menu bar's own color.
    static func color(of badge: MenuBadge) -> NSColor? {
        switch badge {
        case .failure: return .systemRed
        case .attention: return .systemOrange
        case .update: return nil
        }
    }

    // VoiceOver hears the difference sighted people see in the dot's shape.
    static func description(of state: MenuBarIconState) -> String {
        let parts = [MenuBarTooltip.name, state.isSyncing ? "syncing" : nil, state.isPaused ? "paused" : nil, state.badge.map(badgeDescription)]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    static func badgeDescription(_ badge: MenuBadge) -> String {
        switch badge {
        case .failure: return "has a problem"
        case .attention: return "needs attention"
        case .update: return "has an update"
        }
    }

    // `discOpacity` is the sync disc's strength, from MenuBarIconPulse; it changes nothing when not syncing.
    static func image(for state: MenuBarIconState, discOpacity: CGFloat = 1) -> NSImage {
        let badgeColor = state.badge.flatMap(color(of:))
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // A template takes its color from the menu bar; an image with a colored dot can't be one, so it draws in the label color.
            let ink = badgeColor == nil ? NSColor.black : NSColor.labelColor.withAlphaComponent(1)
            // The gaps around the discs erase the stack only, inside a layer of its own, and never what's behind the icon.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            ink.withAlphaComponent(ink.alphaComponent * (state.isPaused && !state.isSyncing ? pausedStackOpacity : 1)).set()
            drawStack()
            if state.isSyncing {
                clear(ring(around: discRect(in: rect)))
                ink.withAlphaComponent(ink.alphaComponent * discOpacity).setFill()
                NSBezierPath(ovalIn: discRect(in: rect)).fill()
                clearSyncArrow(in: discRect(in: rect))
            }
            if let badge = state.badge {
                let mark = badgeRect(badge, in: rect)
                clear(ring(around: mark))
                (badgeColor ?? ink).setFill()
                NSBezierPath(ovalIn: mark).fill()
                if badge == .update { updateArrowRects(in: mark).forEach { clear(NSBezierPath(rect: $0)) } }
                if badge == .failure {
                    NSColor.white.setFill()
                    exclamationRects(in: mark).forEach { $0.fill() }
                }
            }
            context.endTransparencyLayer()
            return true
        }
        image.isTemplate = badgeColor == nil
        image.accessibilityDescription = description(of: state)
        return image
    }

    static func badgeRect(_ badge: MenuBadge, in rect: NSRect) -> NSRect {
        let side = badge == .attention ? dotSize : discSize
        return NSRect(x: rect.maxX - side, y: rect.maxY - side, width: side, height: side)
    }

    static func discRect(in rect: NSRect) -> NSRect {
        NSRect(x: rect.maxX - discSize, y: 1, width: discSize, height: discSize)
    }

    static func exclamationRects(in disc: NSRect) -> [NSRect] {
        [NSRect(x: disc.midX - 1, y: disc.minY + 4, width: 2, height: 4), NSRect(x: disc.midX - 1, y: disc.minY + 2, width: 2, height: 1)]
    }

    // A down arrow in whole-point steps: the shaft, then each row of its head.
    private static func updateArrowRects(in disc: NSRect) -> [NSRect] {
        [(-1, 5, 2, 3), (-3, 4, 6, 1), (-2, 3, 4, 1), (-1, 2, 2, 1)].map { (x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) in
            NSRect(x: disc.midX + x, y: disc.minY + y, width: width, height: height)
        }
    }

    private static func ring(around rect: NSRect) -> NSBezierPath {
        NSBezierPath(ovalIn: rect.insetBy(dx: -1, dy: -1))
    }

    private static func drawStack() {
        for edge in cardEdges {
            let path = NSBezierPath()
            path.lineWidth = 1
            path.move(to: NSPoint(x: edge.x, y: edge.y - 0.5))
            path.line(to: NSPoint(x: edge.x, y: edge.y + 7))
            path.appendArc(withCenter: NSPoint(x: edge.x + cardRadius, y: edge.y + 7), radius: cardRadius, startAngle: 180, endAngle: 90, clockwise: true)
            path.line(to: NSPoint(x: edge.x + 9.5, y: edge.y + 9))
            path.stroke()
        }
        NSBezierPath(roundedRect: frontCard, xRadius: cardRadius, yRadius: cardRadius).fill()
    }

    private static func clearSyncArrow(in disc: NSRect) {
        erasing {
            let arc = NSBezierPath()
            arc.lineWidth = 1
            arc.appendArc(withCenter: NSPoint(x: disc.midX, y: disc.midY), radius: 2.5, startAngle: 60, endAngle: 0, clockwise: false)
            arc.stroke()
        }
        clear(NSBezierPath(rect: NSRect(x: disc.midX + 1, y: disc.midY + 1, width: 2, height: 1)))
        clear(NSBezierPath(rect: NSRect(x: disc.midX + 2, y: disc.midY + 1, width: 1, height: 2)))
    }

    private static func clear(_ path: NSBezierPath) {
        erasing { path.fill() }
    }

    private static func erasing(_ draw: () -> Void) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        context.compositingOperation = .destinationOut
        NSColor.black.set()
        draw()
        context.restoreGraphicsState()
    }
}

// The sync disc breathes slowly between full and faint strength, so a long sync reads as still working rather than stuck.
enum MenuBarIconPulse {
    static let period: TimeInterval = 2.4
    static let frameInterval: TimeInterval = 0.1
    static let faintest: CGFloat = 0.45

    static func discOpacity(elapsed: TimeInterval) -> CGFloat {
        let wave = (1 + cos(2 * .pi * elapsed / period)) / 2
        return faintest + (1 - faintest) * CGFloat(wave)
    }
}

// Draws the icon for each state and runs the pulse while syncing; nothing runs while idle or when Reduce Motion is on.
@MainActor
final class MenuBarIconAnimator {
    typealias MakeTimer = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Timer

    private let show: (NSImage) -> Void
    private let reduceMotion: () -> Bool
    private let now: () -> Date
    private let makeTimer: MakeTimer
    private var timer: Timer?
    private var started = Date()
    private var shown: (state: MenuBarIconState, animating: Bool)?

    init(
        reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
        now: @escaping () -> Date = Date.init,
        makeTimer: @escaping MakeTimer = MenuBarIconAnimator.scheduledTimer,
        show: @escaping (NSImage) -> Void
    ) {
        self.reduceMotion = reduceMotion
        self.now = now
        self.makeTimer = makeTimer
        self.show = show
    }

    var isAnimating: Bool { timer != nil }

    // Safe to call on every model change: it redraws only when the state or Reduce Motion changes.
    func update(_ state: MenuBarIconState) {
        let animates = state.isSyncing && !reduceMotion()
        if let shown, shown.state == state, shown.animating == animates { return }
        shown = (state, animates)
        stop()
        guard animates else {
            show(MenuBarIcon.image(for: state))
            return
        }
        started = now()
        show(MenuBarIcon.image(for: state, discOpacity: MenuBarIconPulse.discOpacity(elapsed: 0)))
        timer = makeTimer(MenuBarIconPulse.frameInterval) { [weak self] in self?.tick() }
    }

    // Reduce Motion changed: draw the current state again under the new setting.
    func refresh() {
        guard let state = shown?.state else { return }
        shown = nil
        update(state)
    }

    func tick() {
        guard let state = shown?.state, isAnimating else { return }
        show(MenuBarIcon.image(for: state, discOpacity: MenuBarIconPulse.discOpacity(elapsed: now().timeIntervalSince(started))))
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    static func scheduledTimer(interval: TimeInterval, action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { action() } }
        timer.tolerance = interval / 2
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
