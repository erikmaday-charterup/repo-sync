import AppKit
import SwiftUI

// What pressed a button. Only a mouse has clicks to count, and the later ones of a double or triple click were meant for whatever was there before.
enum Press: Equatable {
    // `began` is when the mouse went down, which can be long before it came up and pressed the button.
    case click(count: Int, began: Date)
    // A key or VoiceOver, which is always one press.
    case key

    // Nil for an event that starts no press, and for a click no one saw begin.
    init?(_ type: NSEvent.EventType?, began down: MouseDown?) {
        switch type {
        case .leftMouseDown, .leftMouseUp:
            guard let down, down.clicks > 0 else { return nil }
            self = .click(count: down.clicks, began: down.at)
        case .keyDown, .keyUp: self = .key
        default: return nil
        }
    }

    init?(_ event: NSEvent?) {
        self.init(event?.type, began: PressWatch.Watcher.down)
    }

    var isFirstClick: Bool { clicks == 1 }
    var isLaterClick: Bool { clicks > 1 }

    private var clicks: Int {
        if case .click(let count, _) = self { return count }
        return 0
    }
}

struct MouseDown: Equatable {
    let clicks: Int
    let at: Date

    init(clicks: Int, at: Date) {
        self.clicks = clicks
        self.at = at
    }

    // An event's time counts from when the Mac started, and it can wait in the queue before the app sees it.
    init(_ event: NSEvent, now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.init(clicks: event.clickCount, at: now.addingTimeInterval(min(event.timestamp - uptime, 0)))
    }
}

// Remembers the last mouse down while its page is in a window, since a mouse up after a long hold counts 0. Every event goes on as it came.
struct PressWatch: NSViewRepresentable {
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) {}

    final class Watcher: NSView {
        // Nil until the mouse goes down on a page that watches.
        private(set) static var down: MouseDown?
        private(set) var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            if window != nil { start() }
            // The window is kept once it's closed, and opens again with the same page in it.
            let changes = [(NSWindow.willCloseNotification, #selector(stop)), (NSWindow.didBecomeKeyNotification, #selector(start))]
            for (name, action) in changes {
                NotificationCenter.default.removeObserver(self, name: name, object: nil)
                if let window { NotificationCenter.default.addObserver(self, selector: action, name: name, object: window) }
            }
        }

        @objc private func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                Self.down = MouseDown(event)
                return event
            }
        }

        @objc private func stop() {
            guard let watching = monitor else { return }
            NSEvent.removeMonitor(watching)
            monitor = nil
            Self.down = nil
        }
    }
}
