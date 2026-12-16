import AppKit
import SwiftUI

// Where the menu hangs: centered under its menu bar button and kept on the button's screen.
enum MenuPlacement {
    static let gap: CGFloat = 5
    static let screenEdge: CGFloat = 8

    static func frame(size: CGSize, button: CGRect, visible: CGRect) -> CGRect {
        let rightmost = visible.maxX - screenEdge - size.width
        let x = max(visible.minX + screenEdge, min(button.midX - size.width / 2, rightmost))
        return CGRect(x: x.rounded(), y: (button.minY - gap - size.height).rounded(), width: size.width, height: size.height)
    }
}

// The menu's own window. A popover puts a nearly solid backing behind its content, so no glass would show through.
@MainActor
final class MenuWindow: NSObject, NSWindowDelegate {
    // A click on the button that closed the menu would otherwise open it again.
    private static let reopenDelay: TimeInterval = 0.25

    private let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private var outsideClicks: Any?
    private var spaceChanges: NSObjectProtocol?
    private var dismissedAt: TimeInterval = 0
    private weak var button: NSView?
    private var contentSize: () -> CGSize = { .zero }
    private let onClose: () -> Void

    var isShown: Bool { panel.isVisible }
    var onKey: (MenuKey) -> Bool {
        get { panel.onKey }
        set { panel.onKey = newValue }
    }
    var wasJustDismissed: Bool { ProcessInfo.processInfo.systemUptime - dismissedAt < Self.reopenDelay }

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init()
        panel.title = ReposWindow.title
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
    }

    func setContent(_ content: some View) {
        let hosting = NSHostingController(rootView: content.modifier(MenuShape { [weak self] in self?.fit($0) }))
        // The window is sized from outside layout; following SwiftUI's preferred size can loop (see OnboardingWindow).
        hosting.sizingOptions = []
        // The glass casts a soft shadow of its own, which would fill the window's square corners.
        hosting.view.wantsLayer = true
        hosting.view.layer?.cornerRadius = Glass.menuRadius
        hosting.view.layer?.cornerCurve = .continuous
        hosting.view.layer?.masksToBounds = true
        contentSize = { [weak hosting] in hosting?.sizeThatFits(in: .zero) ?? .zero }
        panel.contentViewController = hosting
    }

    func show(below button: NSView) {
        self.button = button
        fit(contentSize())
        panel.makeKeyAndOrderFront(nil)
        outsideClicks = outsideClicks ?? NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        spaceChanges = spaceChanges ?? NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        guard panel.isVisible else { return }
        outsideClicks.map(NSEvent.removeMonitor)
        outsideClicks = nil
        spaceChanges.map(NSWorkspace.shared.notificationCenter.removeObserver)
        spaceChanges = nil
        panel.orderOut(nil)
        onClose()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard panel.isVisible, panel.attachedSheet == nil else { return }
        dismiss()
    }

    private func dismiss() {
        dismissedAt = ProcessInfo.processInfo.systemUptime
        close()
    }

    private func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0, let button, let window = button.window,
              let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        // The button's window is as tall as the menu bar; the button inside it is shorter.
        let frame = MenuPlacement.frame(size: size, button: window.frame, visible: visible)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }
}

final class KeyPanel: NSPanel {
    var onCancel: () -> Void = {}
    var onKey: (MenuKey) -> Bool = { _ in false }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }

    // A Return held on a stash would go on to press Restore in the pane it opened.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.isARepeat, menuKey(event) == .open { return }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if let key = menuKey(event), onKey(key) { return }
        super.keyDown(with: event)
    }

    private func menuKey(_ event: NSEvent) -> MenuKey? {
        MenuKey(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }
}

private struct MenuSizeKey: PreferenceKey {
    static var defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct MenuShape: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let onResize: (CGSize) -> Void

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Glass.menuRadius, style: .continuous)
        content
            .fixedSize()
            .clipShape(shape)
            .background { if !reduceTransparency { GlassSheet(shape: shape) } }
            .overlay { if reduceTransparency || !Glass.isAvailable { shape.strokeBorder(Palette.line, lineWidth: 1) } }
            .background(GeometryReader { Color.clear.preference(key: MenuSizeKey.self, value: $0.size) })
            .onPreferenceChange(MenuSizeKey.self) { size in DispatchQueue.main.async { onResize(size) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
