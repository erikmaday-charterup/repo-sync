import AppKit
import SwiftUI

enum ScrollBarRules {
    private static let preference = "AppleShowScrollBars"
    private static let always = "Always"

    // With a mouse attached macOS gives scroll bars their own strip; only someone who asked for that keeps it.
    static func style(preference: String?) -> NSScroller.Style { preference == always ? .legacy : .overlay }

    static var current: NSScroller.Style { style(preference: UserDefaults.standard.string(forKey: preference)) }
}

// Put behind a scroll view's content: its scroll bar then floats over the content instead of narrowing it.
struct SlimScrollBars: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.apply() }

    final class Finder: NSView {
        private var styleChanges: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // A List goes back to the system's style when its selection changes, and any scroll view does when a mouse is attached.
            styleChanges = window == nil ? nil : enclosingScrollView?.observe(\.scrollerStyle) { [weak self] _, _ in self?.apply() }
            apply()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply() {
            guard let scroll = enclosingScrollView, scroll.scrollerStyle != ScrollBarRules.current else { return }
            scroll.scrollerStyle = ScrollBarRules.current
        }
    }
}
