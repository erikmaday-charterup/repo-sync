import AppKit
import XCTest
@testable import RepoSync

@MainActor
final class MenuBarIconTests: XCTestCase {
    private let syncing = MenuBarIconState(badge: nil, isSyncing: true)

    func testCloningCountsAsSyncing() {
        XCTAssertEqual(MenuBarIconState(badge: nil, isSyncing: false, isCloning: false), .idle)
        XCTAssertEqual(MenuBarIconState(badge: nil, isSyncing: false, isCloning: true), syncing)
        XCTAssertEqual(MenuBarIconState(badge: .failure, isSyncing: true, isCloning: false), MenuBarIconState(badge: .failure, isSyncing: true))
    }

    func testIdleIsThePlainTemplateStack() {
        let image = MenuBarIcon.image(for: .idle)
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.accessibilityDescription, "Repo Sync")
        XCTAssertEqual(image.size, MenuBarIcon.size)
        XCTAssertEqual(alpha(Pixels(image).disc), 0, accuracy: 0.01)
    }

    func testSyncingAddsTheDiscAndStaysATemplate() {
        let image = MenuBarIcon.image(for: syncing)
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.accessibilityDescription, "Repo Sync, syncing")
        XCTAssertEqual(image.size, MenuBarIcon.size)
        XCTAssertGreaterThan(alpha(Pixels(image).disc), 0.9)
    }

    func testNeedsAttentionShowsTheColoredDotWithoutTheDisc() {
        let image = MenuBarIcon.image(for: MenuBarIconState(badge: .attention, isSyncing: false))
        XCTAssertFalse(image.isTemplate)
        XCTAssertEqual(image.accessibilityDescription, "Repo Sync, needs attention")
        XCTAssertEqual(image.size, MenuBarIcon.size)
        let pixels = Pixels(image)
        XCTAssertTrue(pixels.isDot(.systemOrange))
        XCTAssertEqual(alpha(pixels.disc), 0, accuracy: 0.01)
    }

    func testSyncingWithAProblemKeepsTheDotAndAddsTheDisc() {
        let image = MenuBarIcon.image(for: MenuBarIconState(badge: .failure, isSyncing: true))
        XCTAssertFalse(image.isTemplate)
        XCTAssertEqual(image.accessibilityDescription, "Repo Sync, syncing, has a problem")
        let pixels = Pixels(image)
        XCTAssertTrue(pixels.isFailureDot)
        XCTAssertGreaterThan(alpha(pixels.disc), 0.9)
    }

    func testFailureIsALargerDotWithAWhiteExclamationMark() {
        let bounds = NSRect(origin: .zero, size: MenuBarIcon.size)
        let attention = MenuBarIcon.badgeRect(.attention, in: bounds)
        let failure = MenuBarIcon.badgeRect(.failure, in: bounds)
        XCTAssertGreaterThan(failure.width, attention.width)
        XCTAssertEqual(failure.maxX, bounds.maxX)
        XCTAssertEqual(failure.maxY, bounds.maxY)
        XCTAssertTrue(bounds.contains(failure))

        let pixels = Pixels(MenuBarIcon.image(for: MenuBarIconState(badge: .failure, isSyncing: false)))
        XCTAssertTrue(pixels.isFailureDot)
        for mark in MenuBarIcon.exclamationRects(in: failure) {
            XCTAssertTrue(pixels.matches(.white, at: NSPoint(x: mark.midX, y: mark.midY)))
        }
    }

    func testAnUpdateWaitingAddsAMarkAndStaysATemplate() {
        let image = MenuBarIcon.image(for: MenuBarIconState(badge: .update, isSyncing: false))
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.accessibilityDescription, "Repo Sync, has an update")
        XCTAssertEqual(image.size, MenuBarIcon.size)
        XCTAssertGreaterThan(alpha(Pixels(image).updateMark), 0.9)
        XCTAssertEqual(alpha(Pixels(MenuBarIcon.image(for: .idle)).updateMark), 0, accuracy: 0.01)
    }

    func testTheUpdateMarkSitsAtTheUpperRightClearOfTheSyncDisc() {
        let bounds = NSRect(origin: .zero, size: MenuBarIcon.size)
        let mark = MenuBarIcon.badgeRect(.update, in: bounds)
        XCTAssertEqual(mark.maxX, bounds.maxX)
        XCTAssertEqual(mark.maxY, bounds.maxY)
        let image = MenuBarIcon.image(for: MenuBarIconState(badge: .update, isSyncing: true))
        XCTAssertEqual(image.accessibilityDescription, "Repo Sync, syncing, has an update")
        XCTAssertGreaterThan(alpha(Pixels(image).disc), 0.9)
        XCTAssertGreaterThan(alpha(Pixels(image).updateMark), 0.9)
    }

    // Half-covered pixels along a straight edge are what makes an icon look soft on a 1x display.
    func testTheStacksStraightEdgesFillWholePixelsAtOneX() throws {
        let pixels = Pixels(MenuBarIcon.image(for: .idle), scale: 1)
        for point in [NSPoint(x: 1, y: 12), NSPoint(x: 4, y: 9), NSPoint(x: 7, y: 7), NSPoint(x: 16, y: 7), NSPoint(x: 11, y: 3), NSPoint(x: 7, y: 18)] {
            XCTAssertEqual(alpha(pixels.color(at: point)), 1, accuracy: 0.02, "\(point)")
        }
        for point in [NSPoint(x: 2, y: 12), NSPoint(x: 0, y: 12), NSPoint(x: 5, y: 9), NSPoint(x: 17, y: 7), NSPoint(x: 6, y: 7), NSPoint(x: 11, y: 2)] {
            XCTAssertEqual(alpha(pixels.color(at: point)), 0, accuracy: 0.02, "\(point)")
        }
    }

    func testVoiceOverTellsAFailureFromAttention() {
        let descriptions: [String] = [MenuBadge.failure, .attention].flatMap { badge -> [String] in
            [false, true].map { MenuBarIcon.description(of: MenuBarIconState(badge: badge, isSyncing: $0)) }
        }
        XCTAssertEqual(descriptions, [
            "Repo Sync, has a problem", "Repo Sync, syncing, has a problem",
            "Repo Sync, needs attention", "Repo Sync, syncing, needs attention",
        ])
        XCTAssertEqual(MenuBarIcon.description(of: .idle), "Repo Sync")
        XCTAssertEqual(Set(descriptions).count, descriptions.count)
    }

    func testAttentionDotHasNoMarkInIt() {
        let bounds = NSRect(origin: .zero, size: MenuBarIcon.size)
        let pixels = Pixels(MenuBarIcon.image(for: MenuBarIconState(badge: .attention, isSyncing: false)))
        let dot = MenuBarIcon.badgeRect(.attention, in: bounds)
        XCTAssertGreaterThan(alpha(pixels.color(at: NSPoint(x: dot.midX, y: dot.midY))), 0.95)
    }

    func testThePulseStaysBetweenFaintAndFull() {
        XCTAssertEqual(MenuBarIconPulse.discOpacity(elapsed: 0), 1, accuracy: 0.001)
        XCTAssertEqual(MenuBarIconPulse.discOpacity(elapsed: MenuBarIconPulse.period / 2), MenuBarIconPulse.faintest, accuracy: 0.001)
        for step in 0..<48 {
            let opacity = MenuBarIconPulse.discOpacity(elapsed: Double(step) * MenuBarIconPulse.frameInterval)
            XCTAssertTrue((MenuBarIconPulse.faintest - 0.001...1.001).contains(opacity))
        }
    }

    func testSyncingPulsesTheDisc() {
        let harness = Harness(reduceMotion: false)
        harness.animator.update(syncing)
        XCTAssertTrue(harness.animator.isAnimating)
        XCTAssertEqual(harness.timers.count, 1)
        harness.clock += MenuBarIconPulse.period / 2
        harness.animator.tick()
        XCTAssertEqual(harness.shown.count, 2)
        XCTAssertLessThan(alpha(Pixels(harness.shown[1]).disc), alpha(Pixels(harness.shown[0]).disc) - 0.3)
    }

    func testRepeatedChangesWhileSyncingKeepOneTimer() {
        let harness = Harness(reduceMotion: false)
        for _ in 0..<5 { harness.animator.update(syncing) }
        XCTAssertEqual(harness.timers.count, 1)
        XCTAssertEqual(harness.shown.count, 1)
    }

    func testReduceMotionShowsTheStaticDisc() {
        let harness = Harness(reduceMotion: true)
        harness.animator.update(syncing)
        XCTAssertFalse(harness.animator.isAnimating)
        XCTAssertTrue(harness.timers.isEmpty)
        XCTAssertEqual(harness.shown.count, 1)
        XCTAssertEqual(harness.shown[0].accessibilityDescription, "Repo Sync, syncing")
        XCTAssertGreaterThan(alpha(Pixels(harness.shown[0]).disc), 0.9)
    }

    func testTurningOnReduceMotionMidSyncStopsThePulse() {
        let harness = Harness(reduceMotion: false)
        harness.animator.update(syncing)
        harness.reduceMotion = true
        harness.animator.refresh()
        XCTAssertFalse(harness.animator.isAnimating)
        XCTAssertFalse(harness.timers[0].isValid)
        XCTAssertEqual(harness.shown.last?.accessibilityDescription, "Repo Sync, syncing")
    }

    func testThePulseStopsWhenTheSyncEnds() {
        for end in [MenuBarIconState.idle, MenuBarIconState(badge: .failure, isSyncing: false), MenuBarIconState(badge: .attention, isSyncing: false)] {
            let harness = Harness(reduceMotion: false)
            harness.animator.update(syncing)
            harness.animator.update(end)
            XCTAssertFalse(harness.animator.isAnimating)
            XCTAssertFalse(harness.timers[0].isValid)
            let last = try? XCTUnwrap(harness.shown.last)
            XCTAssertEqual(last?.accessibilityDescription, MenuBarIcon.description(of: end))
            harness.animator.tick()
            XCTAssertEqual(harness.shown.last, last, "A tick after the sync ended redrew the icon")
        }
    }

    func testIdleNeverStartsATimer() {
        let harness = Harness(reduceMotion: false)
        harness.animator.update(.idle)
        harness.animator.update(MenuBarIconState(badge: .attention, isSyncing: false))
        XCTAssertTrue(harness.timers.isEmpty)
    }

    @MainActor
    private final class Harness {
        var reduceMotion: Bool
        var clock: TimeInterval = 0
        var timers: [Timer] = []
        var shown: [NSImage] = []
        lazy var animator = MenuBarIconAnimator(
            reduceMotion: { [unowned self] in self.reduceMotion },
            now: { [unowned self] in Date(timeIntervalSince1970: self.clock) },
            makeTimer: { [unowned self] interval, _ in
                // Never scheduled: the tests call tick() themselves.
                let timer = Timer(timeInterval: interval, repeats: true) { _ in }
                self.timers.append(timer)
                return timer
            },
            show: { [unowned self] in self.shown.append($0) }
        )

        init(reduceMotion: Bool) {
            self.reduceMotion = reduceMotion
        }
    }

    func testPausedFadesOnlyTheStackedCards() {
        let paused = Pixels(MenuBarIcon.image(for: MenuBarIconState(badge: nil, isSyncing: false, isPaused: true)))
        let idle = Pixels(MenuBarIcon.image(for: .idle))
        XCTAssertLessThan(alpha(paused.frontCard), alpha(idle.frontCard) - 0.3)
        XCTAssertGreaterThan(alpha(paused.frontCard), 0.2)
    }

    func testPausedKeepsTheBadgeAtFullStrength() {
        let failing = Pixels(MenuBarIcon.image(for: MenuBarIconState(badge: .failure, isSyncing: false, isPaused: true)))
        XCTAssertTrue(failing.isFailureDot)
        XCTAssertTrue(Pixels(MenuBarIcon.image(for: MenuBarIconState(badge: .attention, isSyncing: false, isPaused: true))).isDot(.systemOrange))
        let plain = Pixels(MenuBarIcon.image(for: MenuBarIconState(badge: .failure, isSyncing: false)))
        let mark = MenuBarIcon.badgeRect(.failure, in: NSRect(origin: .zero, size: MenuBarIcon.size))
        for dx in stride(from: -4.0, through: 4.0, by: 1.0) {
            let point = NSPoint(x: mark.midX + dx, y: mark.midY)
            XCTAssertEqual(alpha(failing.color(at: point)), alpha(plain.color(at: point)), accuracy: 0.01)
        }
    }

    func testPausedWhileSyncingLooksLikeSyncing() {
        let paused = Pixels(MenuBarIcon.image(for: MenuBarIconState(badge: nil, isSyncing: true, isPaused: true)))
        let plain = Pixels(MenuBarIcon.image(for: syncing))
        XCTAssertEqual(alpha(paused.frontCard), alpha(plain.frontCard), accuracy: 0.01)
        XCTAssertEqual(alpha(paused.disc), alpha(plain.disc), accuracy: 0.01)
    }

    func testPausedStaysATemplateWithoutABadge() {
        XCTAssertTrue(MenuBarIcon.image(for: MenuBarIconState(badge: nil, isSyncing: false, isPaused: true)).isTemplate)
    }

    func testPausedIsDescribed() {
        XCTAssertEqual(MenuBarIcon.image(for: MenuBarIconState(badge: nil, isSyncing: false, isPaused: true)).accessibilityDescription, "Repo Sync, paused")
        XCTAssertEqual(
            MenuBarIcon.image(for: MenuBarIconState(badge: .failure, isSyncing: false, isPaused: true)).accessibilityDescription,
            "Repo Sync, paused, has a problem"
        )
    }

    // The icon drawn at 2x unless told otherwise, on a clear background, read at points in its own coordinates (origin at the lower left).
    private struct Pixels {
        let rep: NSBitmapImageRep
        let scale: CGFloat

        init(_ image: NSImage, scale: CGFloat = 2) {
            self.scale = scale
            let size = MenuBarIcon.size
            rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
        }

        func color(at point: NSPoint) -> NSColor {
            rep.colorAt(x: Int(point.x * scale), y: rep.pixelsHigh - 1 - Int(point.y * scale)) ?? .clear
        }

        // Inside the front card, clear of the sync disc and the badge.
        var frontCard: NSColor { color(at: NSPoint(x: 10, y: 6)) }

        // A point on the disc's solid rim, right of anything the stack draws.
        var disc: NSColor { color(at: NSPoint(x: MenuBarIcon.size.width - 1.5, y: 5)) }

        // Solid disc beside the arrow's knocked-out shaft.
        var updateMark: NSColor {
            let mark = MenuBarIcon.badgeRect(.update, in: NSRect(origin: .zero, size: MenuBarIcon.size))
            return color(at: NSPoint(x: mark.midX - 3.5, y: mark.midY + 1))
        }

        // Red beside the white mark, in the dot's left and right.
        var isFailureDot: Bool {
            let dot = MenuBarIcon.badgeRect(.failure, in: NSRect(origin: .zero, size: MenuBarIcon.size))
            return [dot.midX - 2.5, dot.midX + 2.5].allSatisfy { matches(.systemRed, at: NSPoint(x: $0, y: dot.midY)) }
        }

        func matches(_ expected: NSColor, at point: NSPoint) -> Bool {
            guard let found = color(at: point).usingColorSpace(.deviceRGB),
                  let wanted = expected.usingColorSpace(.deviceRGB) else { return false }
            return abs(found.redComponent - wanted.redComponent) < 0.05 && abs(found.greenComponent - wanted.greenComponent) < 0.05
                && abs(found.blueComponent - wanted.blueComponent) < 0.05 && found.alphaComponent > 0.95
        }

        func isDot(_ expected: NSColor) -> Bool {
            let dot = MenuBarIcon.badgeRect(.attention, in: NSRect(origin: .zero, size: MenuBarIcon.size))
            guard let found = color(at: NSPoint(x: dot.midX, y: dot.midY)).usingColorSpace(.deviceRGB),
                  let wanted = expected.usingColorSpace(.deviceRGB) else { return false }
            return abs(found.redComponent - wanted.redComponent) < 0.05 && abs(found.greenComponent - wanted.greenComponent) < 0.05
                && abs(found.blueComponent - wanted.blueComponent) < 0.05 && found.alphaComponent > 0.95
        }
    }

    private func alpha(_ color: NSColor) -> CGFloat { color.alphaComponent }
}
