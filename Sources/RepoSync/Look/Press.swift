import AppKit
import SwiftUI

// What pressed a button. Only a mouse has clicks to count, and the later ones of a double or triple click were meant for whatever was there before.
enum Press: Equatable {
    case click(count: Int)
    // A key or VoiceOver, which is always one press.
    case key

    // Nil for an event that starts no press, and for a click no one saw begin.
    init?(_ type: NSEvent.EventType?, began clicks: Int?) {
        switch type {
        case .leftMouseDown, .leftMouseUp:
            guard let clicks, clicks > 0 else { return nil }
            self = .click(count: clicks)
        case .keyDown, .keyUp: self = .key
        default: return nil
        }
    }

    init?(_ event: NSEvent?) {
        self.init(event?.type, began: PressWatch.Watcher.clicks)
    }

    var isLaterClick: Bool {
        if case .click(let count) = self { return count > 1 }
        return false
    }
}

// Remembers the clicks of the last mouse down while its page is in a window, since a mouse up after a long hold counts 0. Every event goes on as it came.
struct PressWatch: NSViewRepresentable {
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) {}

    final class Watcher: NSView {
        // Nil until the mouse goes down on a page that watches.
        private(set) static var clicks: Int?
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
                Self.clicks = event.clickCount
                return event
            }
        }

        @objc private func stop() {
            guard let watching = monitor else { return }
            NSEvent.removeMonitor(watching)
            monitor = nil
            Self.clicks = nil
        }
    }
}
