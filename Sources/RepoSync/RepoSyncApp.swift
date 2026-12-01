import AppKit
import Combine
import SwiftUI

@main
struct RepoSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        Headless.runIfRequested()
        Headless.renderPreviewIfRequested()
    }

    var body: some Scene {
        Settings { EmptyView() }
    }
}

// A popover rather than MenuBarExtra: MenuBarExtra's window doesn't resize when the panel switches panes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let panelScreen = PanelScreen()
    private var iconUpdates: AnyCancellable?
    private var tooltipTimer: Timer?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.clonesNeedEndingBeforeQuit else { return .terminateNow }
        Task {
            await model.endCloningForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let mode = RunMode.from(arguments: CommandLine.arguments) else {
            FileHandle.standardError.write(Data("\(RunMode.sandboxFlag) needs a folder, like \(RunMode.sandboxFlag) ~/RepoSyncSandbox\n".utf8))
            exit(2)
        }
        model = AppModel(mode: mode)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        if case .sandbox(let root) = mode { statusItem.button?.toolTip = "Repo Sync sandbox: \(root.path)" }

        let hosting = NSHostingController(rootView: MenuPanelHost(screen: panelScreen, model: model))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.animates = true

        NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: popover, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.panelScreen.closings += 1 }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.popover.isShown, let button = self.statusItem.button else { return }
                self.fitPanel(to: button)
            }
        }

        PanelControl.close = { [weak self] in self?.popover.performClose(nil) }
        PanelControl.show = { [weak self] in self?.showPanel() }

        updateIcon()
        iconUpdates = model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() }
        // The "synced 4 min ago" wording drifts with no state change, so refresh it each minute.
        tooltipTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateIcon() }
        }

        showOnboardingIfNeeded()
    }

    // Nothing set up opens onboarding; otherwise a failing checklist shows once, then What's new once gh lists two or more orgs.
    private func showOnboardingIfNeeded() {
        guard model.hasSources else {
            OnboardingWindow.show(model: model, start: .welcome)
            return
        }
        Task {
            let report = await model.checkSetup()
            if !model.onboardingDismissed, let step = OnboardingModel.initialStep(folderConfigured: true, setupReady: report.isReady) {
                model.onboardingDismissed = true
                OnboardingWindow.show(model: model, start: step)
                return
            }
            guard report.isReady, !model.whatsNewShown else { return }
            await model.loadMemberships()
            guard WhatsNew.shouldShow(shown: model.whatsNewShown, hasSources: model.hasSources, memberships: model.memberships?.all) else { return }
            OnboardingWindow.show(model: model, start: .whatsNew)
        }
    }

    private func showPanel() {
        guard let button = statusItem.button, !popover.isShown else { return }
        fitPanel(to: button)
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    @objc private func togglePanel() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        model.pane = .main
        model.menuOpened()
        model.refreshLive()
        fitPanel(to: button)
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    // The screen whose menu bar was clicked limits how tall the panel can grow; a button hidden off any screen falls back to the main one.
    private func fitPanel(to button: NSStatusBarButton) {
        guard let screen = button.window?.screen ?? NSScreen.main else {
            panelScreen.heightLimit = nil
            return
        }
        let buttonBottom = button.window.map { $0.frame.minY } ?? screen.visibleFrame.maxY
        panelScreen.heightLimit = PanelHeight.limit(buttonBottom: min(buttonBottom, screen.frame.maxY), screenBottom: screen.visibleFrame.minY)
    }

    private func updateIcon() {
        let badge: NSColor?
        switch model.menuBadge {
        case .failure: badge = .systemRed
        case .attention: badge = .systemOrange
        case nil: badge = nil
        }
        statusItem.button?.image = MenuBarIcon.image(badge: badge)
        let tooltip = MenuBarTooltip.text(
            isSyncing: model.isSyncing, isCloning: model.clonesInProgress, progress: model.progress, attentionCount: model.needsAttention.count,
            needsFix: model.menuBadge != nil, lastSync: model.lastSync, now: Date()
        )
        if let button = statusItem.button, let changed = MenuBarTooltip.change(current: button.toolTip, new: tooltip) {
            button.toolTip = changed
        }
    }
}

@MainActor
final class PanelScreen: ObservableObject {
    @Published var heightLimit: CGFloat?
    @Published var closings = 0
}

struct MenuPanelHost: View {
    @ObservedObject var screen: PanelScreen
    let model: AppModel

    var body: some View {
        MenuPanel().environmentObject(model)
            .environment(\.panelHeightLimit, screen.heightLimit)
            .environment(\.panelClosings, screen.closings)
    }
}

@MainActor
enum PanelControl {
    static var close: () -> Void = {}
    // Opens the panel on the pane it was showing.
    static var show: () -> Void = {}
}

enum MenuBarIcon {
    static func image(badge: NSColor?) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        guard let symbol = NSImage(systemSymbolName: "square.stack.3d.down.right", accessibilityDescription: "Repo Sync")?
            .withSymbolConfiguration(config) else {
            return NSImage()
        }
        guard let badge else {
            symbol.isTemplate = true
            return symbol
        }

        let size = NSSize(width: symbol.size.width + 3, height: max(symbol.size.height, 16))
        let image = NSImage(size: size, flipped: false) { rect in
            let symbolRect = NSRect(
                x: 0, y: (rect.height - symbol.size.height) / 2,
                width: symbol.size.width, height: symbol.size.height
            )
            symbol.draw(in: symbolRect)
            NSColor.labelColor.set()
            symbolRect.fill(using: .sourceAtop)

            let dot = NSRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6)
            badge.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Repo Sync, needs attention"
        return image
    }
}
