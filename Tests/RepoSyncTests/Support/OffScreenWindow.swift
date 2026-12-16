import AppKit
import XCTest

// Never seen on screen, but says it's visible and key, since views hold clicks and scrolling back until their window is.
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

    // MARK: Real clicks

    static func skipWithoutADisplay() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty || CGDisplayIsAsleep(CGMainDisplayID()) != 0, "No display is awake, and no click reaches a window then")
    }

    // SwiftUI runs a button only in a window that's ordered in, so this puts it beyond every display, where no one sees it. It never becomes key.
    func orderInOffScreen() {
        let displays = NSScreen.screens.map(\.frame).reduce(NSRect.null) { $0.union($1) }
        alphaValue = 0.01
        collectionBehavior = [.transient, .ignoresCycle]
        setFrameOrigin(NSPoint(x: displays.minX - frame.width - 2000, y: displays.minY - frame.height - 2000))
        orderFrontRegardless()
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(frame) }, "it's on a display")
        XCTAssertFalse(NSApp.isActive, "it took the focus")
        XCTAssertNil(NSApp.keyWindow, "it took the keys")
    }

    // Through the app's own queue, as a mouse's are. AppKit counts 0 clicks on a mouse up that comes long after its mouse down.
    func click(at point: NSPoint, count: Int = 1, isHeld: Bool = false, for seconds: TimeInterval = 0.05, whileDown: @escaping () -> Void = {}) throws {
        let up = try XCTUnwrap(mouse(.leftMouseUp, at: point, clickCount: isHeld ? 0 : count))
        let moved = try XCTUnwrap(mouse(.mouseMoved, at: point, clickCount: 0))
        NSApp.postEvent(try XCTUnwrap(mouse(.leftMouseDown, at: point, clickCount: count)), atStart: false)
        // Posted from the run loop, since a table waits for the mouse up inside its own mouse down. The pointer moves on at once.
        let change = Timer(timeInterval: 0.02, repeats: false) { _ in whileDown() }
        let release = Timer(timeInterval: seconds, repeats: false) { _ in [up, moved].forEach { NSApp.postEvent($0, atStart: false) } }
        [change, release].forEach { RunLoop.main.add($0, forMode: .common) }
        let end = Date().addingTimeInterval(seconds + 0.1)
        while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
    }

    // MARK: What VoiceOver sees

    struct Element {
        let role: String?
        let label: String?
        let value: String?
        // In screen coordinates.
        let frame: NSRect
        fileprivate let node: NSObject

        // Runs the action as VoiceOver does.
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
            role: read("accessibilityRole") as? String, label: read("accessibilityLabel") as? String, value: read("accessibilityValue") as? String,
            frame: (read("accessibilityFrame") as? NSValue)?.rectValue ?? .zero, node: node
        )
        return [own] + children.flatMap { Self.elements(under: $0) }
    }
}

@objc private protocol Pressable {
    func accessibilityPerformPress() -> Bool
}
