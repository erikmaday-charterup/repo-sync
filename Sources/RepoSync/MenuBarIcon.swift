import AppKit

struct MenuBarIconState: Equatable {
    var badge: MenuBadge?
    var isSyncing: Bool

    static let idle = MenuBarIconState(badge: nil, isSyncing: false)

    init(badge: MenuBadge?, isSyncing: Bool) {
        self.badge = badge
        self.isSyncing = isSyncing
    }

    // Cloning runs inside a sync, but a clone that outlives a stopped sync still counts as working.
    init(badge: MenuBadge?, isSyncing: Bool, isCloning: Bool) {
        self.init(badge: badge, isSyncing: isSyncing || isCloning)
    }
}

// The stack, a sync disc at its lower right while syncing or cloning, and a colored dot at its upper right when something needs a look.
enum MenuBarIcon {
    static let stackSymbol = "square.stack.3d.down.right"
    static let syncSymbol = "arrow.triangle.2.circlepath.circle.fill"
    // Every variant shares one size, so items beside it in the menu bar never shift when a sync starts or a dot appears.
    static let size = NSSize(width: 20, height: 21)
    private static let dotSize: CGFloat = 6

    static func color(of badge: MenuBadge) -> NSColor {
        switch badge {
        case .failure: return .systemRed
        case .attention: return .systemOrange
        }
    }

    static func description(of state: MenuBarIconState) -> String {
        switch (state.isSyncing, state.badge != nil) {
        case (false, false): return MenuBarTooltip.name
        case (true, false): return "\(MenuBarTooltip.name), syncing"
        case (false, true): return "\(MenuBarTooltip.name), needs attention"
        case (true, true): return "\(MenuBarTooltip.name), syncing, needs attention"
        }
    }

    // `discOpacity` is the sync disc's strength, from MenuBarIconPulse; it changes nothing when not syncing.
    static func image(for state: MenuBarIconState, discOpacity: CGFloat = 1) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        guard let stack = NSImage(systemSymbolName: stackSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
            return NSImage()
        }
        let disc = state.isSyncing
            ? NSImage(systemSymbolName: syncSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 8.5, weight: .regular))
            : nil
        let badgeColor = state.badge.map(color(of:))

        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // The gap around the disc erases the stack only, inside a layer of its own, and never what's behind the icon.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            stack.draw(in: NSRect(x: 0, y: (rect.height - stack.size.height) / 2, width: stack.size.width, height: stack.size.height))
            if let disc {
                let discRect = NSRect(x: rect.maxX - disc.size.width, y: 2, width: disc.size.width, height: disc.size.height)
                clear(NSBezierPath(ovalIn: discRect.insetBy(dx: -1, dy: -1)))
                disc.draw(in: discRect, from: .zero, operation: .sourceOver, fraction: discOpacity)
            }
            // A template takes its color from the menu bar; an image with a colored dot can't be one, so it draws in the label color.
            if badgeColor != nil {
                NSColor.labelColor.set()
                rect.fill(using: .sourceAtop)
            }
            context.endTransparencyLayer()
            if let badgeColor {
                badgeColor.setFill()
                NSBezierPath(ovalIn: dotRect(in: rect)).fill()
            }
            return true
        }
        image.isTemplate = badgeColor == nil
        image.accessibilityDescription = description(of: state)
        return image
    }

    static func dotRect(in rect: NSRect) -> NSRect {
        NSRect(x: rect.maxX - dotSize, y: rect.maxY - dotSize, width: dotSize, height: dotSize)
    }

    private static func clear(_ path: NSBezierPath) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        context.compositingOperation = .destinationOut
        NSColor.black.setFill()
        path.fill()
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
