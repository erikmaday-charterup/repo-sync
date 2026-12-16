import AppKit

// Never put on screen, but says it's visible and key, since views hold clicks and scrolling back until their window is.
final class OffScreenWindow: NSPanel {
    override var isVisible: Bool { true }
    override var isKeyWindow: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { .visible }

    init(content: NSView) {
        super.init(contentRect: content.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        contentView = content
    }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint, modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
            context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1
        )
    }

    // The view a click at this point goes to. Off screen the window passes no mouse events on, so tests hand them over.
    func target(at point: NSPoint) -> NSView? {
        guard let contentView, let frame = contentView.superview else { return nil }
        return contentView.hitTest(frame.convert(point, from: nil))
    }

    // Tells the view at this point that the pointer came in and moved, and no other view that it left.
    func hover(at point: NSPoint) {
        guard let (view, entered) = crossing(.mouseEntered, at: point), let moved = mouse(.mouseMoved, at: point) else { return }
        view.mouseEntered(with: entered)
        view.mouseMoved(with: moved)
    }

    func leave(from point: NSPoint) {
        guard let (view, exited) = crossing(.mouseExited, at: point) else { return }
        view.mouseExited(with: exited)
    }

    private func crossing(_ type: NSEvent.EventType, at point: NSPoint) -> (NSView, NSEvent)? {
        var view = target(at: point)
        while let current = view, current.trackingAreas.isEmpty { view = current.superview }
        guard let view, let area = view.trackingAreas.first, let event = NSEvent.enterExitEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
            eventNumber: 0, trackingNumber: Int(bitPattern: ObjectIdentifier(area)), userData: nil
        ) else { return nil }
        return (view, event)
    }

    // MARK: What VoiceOver sees

    struct Element {
        let role: String?
        let label: String?
        let value: String?
        fileprivate let node: NSObject

        // Runs the action as VoiceOver does. No mouse button works off screen.
        @discardableResult
        func press() -> Bool { unsafeBitCast(node, to: (any Pressable).self).accessibilityPerformPress() }
    }

    // SwiftUI makes its elements only once something has asked this process for them.
    static func startAccessibility() {
        NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: "AXEnhancedUserInterface" as NSString
        )
    }

    var elements: [Element] { contentView.map { Self.elements(under: $0) } ?? [] }

    private static func elements(under node: NSObject) -> [Element] {
        func read(_ key: String) -> Any? { node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil }
        let children = read("accessibilityChildren") as? [NSObject] ?? []
        let own = Element(
            role: read("accessibilityRole") as? String, label: read("accessibilityLabel") as? String, value: read("accessibilityValue") as? String, node: node
        )
        return [own] + children.flatMap { Self.elements(under: $0) }
    }
}

@objc private protocol Pressable {
    func accessibilityPerformPress() -> Bool
}
