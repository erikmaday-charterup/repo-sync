import AppKit
import SwiftUI

@MainActor
enum OnboardingWindow {
    private static var window: NSWindow?
    private static var onboarding: OnboardingModel?
    private static var appModel: AppModel?
    private static let delegate = OnboardingWindowDelegate()

    // `choosing` limits the Choose repos step to those orgs, which start cloning when it finishes.
    static func show(model: AppModel, start: OnboardingStep, choosing: [String]? = nil) {
        if let window, window.isVisible, onboarding != nil {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let onboarding = OnboardingModel.live(
            settings: model,
            start: OnboardingModel.resolvedStart(start, setupReady: model.setup?.isReady == true, folderConfigured: model.hasSources),
            choosing: choosing
        )
        let hosting = NSHostingController(rootView: OnboardingView().environmentObject(onboarding).environmentObject(model))
        // Letting the window follow SwiftUI's preferred size loops inside AppKit's constraint pass and crashes
        // builds linked against some SDKs, so measure once and keep the window fixed.
        hosting.sizingOptions = []
        let window = self.window ?? makeWindow()
        window.contentViewController = hosting
        window.setContentSize(hosting.view.fittingSize)
        window.center()
        self.window = window
        self.onboarding = onboarding
        appModel = model
        model.setOnboardingOpen(true)
        onboarding.begin()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    static func close() {
        window?.close()
    }

    static func openSetup(model: AppModel) {
        PanelControl.close()
        show(model: model, start: .checklist)
    }

    fileprivate static func windowWillClose() {
        onboarding?.windowClosed()
        onboarding = nil
        appModel?.setOnboardingOpen(false)
    }

    private static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: OnboardingLayout.width, height: 400),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Repo Sync"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = delegate
        return window
    }
}

@MainActor
private final class OnboardingWindowDelegate: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        OnboardingWindow.windowWillClose()
    }
}
