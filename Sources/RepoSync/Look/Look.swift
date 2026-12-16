import AppKit
import SwiftUI

// The whole type scale. Repo Sync is a utility, so the largest text in daily use is 14 points.
enum TextSize: CGFloat {
    case tiny = 10.5
    case mono = 11
    case small = 11.5
    case body = 12.5
    case title = 14
    case hero = 17

    func width(of text: String, weight: NSFont.Weight = .regular) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: rawValue, weight: weight)]).width
    }
}

extension Font {
    static func ui(_ size: TextSize, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size.rawValue, weight: weight)
    }

    static let uiMono = Font.system(size: TextSize.mono.rawValue, design: .monospaced)
}

extension View {
    func text(_ size: TextSize, _ weight: Font.Weight = .regular, _ color: Color = Palette.ink) -> some View {
        font(.ui(size, weight)).foregroundStyle(color)
    }
}

// The accent is the app icon's blue; green, amber and red only ever mean status.
enum Palette {
    static let accent = dynamic(light: 0x2D6AE3, dark: 0x6C9BFF)
    static let success = dynamic(light: 0x1A9B5A, dark: 0x3CCB7F)
    static let failure = dynamic(light: 0xD92D20, dark: 0xF97066)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        })
    }
}

// Fills and lines are see-through, so one set of colours reads right on Liquid Glass and on a solid surface.
extension Palette {
    static let solid = dynamic(light: 0xFFFFFF, dark: 0x1C1E23)
    static let ink = dynamic(light: 0x14171F, dark: 0xF1F2F4)
    static let ink2 = dynamic(light: 0x444B58, dark: 0xC3C8D1)
    static let ink3 = dynamic(light: 0x525967, dark: 0xB0B6C1)
    static let link = dynamic(light: 0x235CCB, dark: 0x6C9BFF)
    static let filled = dynamic(light: 0x2D6AE3, dark: 0x356FE3)
    static let destructive = dynamic(light: 0xD92D20, dark: 0xD13B30)
    static let offDefault = dynamic(light: 0x8DB0F3, dark: 0x4A6DB8)
    static let selectedRow = dynamic(light: 0xE9F0FE, dark: 0x22304D)
    static let amber = dynamic(light: 0xD98A0B, dark: 0xF0B429)
    static let amberText = dynamic(light: 0x8A5503, dark: 0xF3C65B)
    static let band = veil(light: 0.035, dark: 0.05)
    static let raised = veil(light: 0.06, dark: 0.10)
    static let selected = veil(light: 0.08, dark: 0.12)
    static let hover = veil(light: 0.05, dark: 0.08)
    static let chip = veil(light: 0.06, dark: 0.08)
    static let line = veil(light: 0.08, dark: 0.10)
    static let edge = veil(light: 0.16, dark: 0.20)
    static let tickEdge = veil(light: 0.30, dark: 0.36)
    static let track = veil(light: 0.10, dark: 0.14)

    private static func veil(light: CGFloat, dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: dark) : NSColor(white: 0, alpha: light)
        })
    }
}

enum Radius {
    static let s: CGFloat = 5
    static let m: CGFloat = 6
}

enum Metric {
    static let menuWidth: CGFloat = 348
    static let menuInset: CGFloat = 16
    static let row: CGFloat = 28
    static let twoLineRow: CGFloat = 40
    static let rowInset: CGFloat = 8
    static let rowRadius: CGFloat = 7
    static let menuFooter: CGFloat = 38
    static let textAction: CGFloat = 22
    // The status line's height with or without a Resume beside it, so pausing never moves the header.
    static let detailLine: CGFloat = 14
    // Between the status and the Sync button, and between the paused line and Resume.
    static let statusSpacing: CGFloat = 10
    static let resumeSpacing: CGFloat = 9
    static let sheetWidth: CGFloat = 400
    static let sidebar: CGFloat = 184
    static let window = CGSize(width: 820, height: 464)
    static let narrowWindow = CGSize(width: 580, height: 374)
    static let setup = CGSize(width: 528, height: 382)
    static let sheetInset: CGFloat = 7
    static let sheetRadius: CGFloat = 11
}

// macOS 26 draws surfaces in Liquid Glass and buttons as capsules; earlier versions get the same layout drawn flat.
enum Glass {
    static var isAvailable: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }

    static var controlHeight: CGFloat { isAvailable ? 26 : 24 }
    static var controlPadding: CGFloat { isAvailable ? 12 : 10 }
    static var controlRadius: CGFloat { isAvailable ? controlHeight / 2 : 6 }
    static var menuRadius: CGFloat { isAvailable ? 18 : 10 }

    // How much of the surface colour covers the glass, which is what keeps small text readable over any wallpaper.
    static let menuTint = 0.62
    static let windowTint = 0.40
    // A sheet this much larger than its window hides the glass's square corners and bright rim.
    static let windowOverscan: CGFloat = 24

    static func tint(_ amount: Double, reduceTransparency: Bool) -> Double {
        isAvailable && !reduceTransparency ? amount : 1
    }
}

// The menu's window draws the glass, so the panel only tints it.
struct MenuSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.background(Palette.solid.opacity(Glass.tint(Glass.menuTint, reduceTransparency: reduceTransparency)))
    }
}

// A window's own surface, under everything in it. The window must be see-through: use `NSWindow.makeGlassReady()`.
struct WindowSurface: ViewModifier {
    var tint = Glass.windowTint
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .background(Palette.solid.opacity(Glass.tint(tint, reduceTransparency: reduceTransparency)).ignoresSafeArea())
            .background { if !reduceTransparency { GlassSheet(shape: Rectangle()).padding(-Glass.windowOverscan).ignoresSafeArea() } }
    }
}

struct GlassSheet<S: Shape>: View {
    let shape: S

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { Color.clear.glassEffect(.regular, in: shape) }
        #else
        EmptyView()
        #endif
    }
}

extension View {
    func menuSurface() -> some View { modifier(MenuSurface()) }
    func windowSurface(tint: Double = Glass.windowTint) -> some View { modifier(WindowSurface(tint: tint)) }
}

extension NSWindow {
    // The content fills the window up to its top edge and shows the glass behind it.
    func makeGlassReady() {
        styleMask.insert(.fullSizeContentView)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        guard Glass.isAvailable else { return }
        isOpaque = false
        backgroundColor = .clear
    }
}
