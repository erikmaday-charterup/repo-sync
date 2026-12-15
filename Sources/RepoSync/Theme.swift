import AppKit
import SwiftUI

// The one place that decides type sizes, status colours and corner radii.

enum TextRole {
    case micro, caption2, caption, footnote, body, bodyLarge, callout, title, headline, display

    var size: CGFloat {
        switch self {
        case .micro: return 9
        case .caption2: return 10
        case .caption: return 11
        case .footnote: return 11.5
        case .body: return 12
        case .bodyLarge: return 12.5
        case .callout: return 13
        case .title: return 15
        case .headline: return 20
        case .display: return 34
        }
    }
}

extension Font {
    static func rs(_ role: TextRole, weight: Font.Weight = .regular) -> Font {
        rs(size: role.size, weight: weight)
    }

    static func rs(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        weight == .regular ? .system(size: size) : .system(size: size, weight: weight)
    }

    static func rsMono(_ role: TextRole, weight: Font.Weight = .regular) -> Font {
        weight == .regular
            ? .system(size: role.size, design: .monospaced)
            : .system(size: role.size, weight: weight, design: .monospaced)
    }
}

enum Palette {
    // The accent is the app icon's blue; the rest only ever mean status.
    static let accent = dynamic(light: 0x2D6AE3, dark: 0x6C9BFF)
    static let success = dynamic(light: 0x1A9B5A, dark: 0x3CCB7F)
    static let attention = dynamic(light: 0xC27803, dark: 0xF0B429)
    static let failure = dynamic(light: 0xD92D20, dark: 0xF97066)
    static let quiet = Color.primary.opacity(0.28)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        })
    }
}

enum Surface {
    static let hover = Color.primary.opacity(0.05)
    static let selected = Color.primary.opacity(0.08)
    static let hairline = Color.primary.opacity(0.08)
    static let card = Color.primary.opacity(0.03)
    static let cardBorder = Color.primary.opacity(0.09)
    static let control = Color.primary.opacity(0.05)
    static let controlBorder = Color.primary.opacity(0.10)
    static let borderWidth: CGFloat = 0.5
}

enum Motion {
    static let hover: Double = 0.12
    static let state: Double = 0.18
}

enum Radius {
    static let xs: CGFloat = 4
    static let s: CGFloat = 5
    static let m: CGFloat = 6
    static let l: CGFloat = 8
    static let xl: CGFloat = 10
}

extension Surface {
    static let controlHover = Color.primary.opacity(0.07)
    static let track = Color.primary.opacity(0.08)
    static let halo = 0.18
    static let problemCard = 0.05
    static let problemCardBorder = 0.22
}

extension Radius {
    static let control: CGFloat = 7
}

enum Size {
    static let statusDot: CGFloat = 7
    static let statusHalo: CGFloat = 16
    static let control: CGFloat = 26
    static let keycapHeight: CGFloat = 18
    static let keycapMinWidth: CGFloat = 22
    static let keycapInset: CGFloat = 5
    static let progressBar: CGFloat = 3
}

enum Tracking {
    static let keycap: CGFloat = 1
}

extension Surface {
    static let subtle = Color.primary.opacity(0.04)
}

enum Toolbar {
    static let height: CGFloat = 24
    static let spacing: CGFloat = 12
    static let horizontalInset: CGFloat = 14
    static let verticalInset: CGFloat = 10
    static let tabPadding: CGFloat = 8
    static let tabSpacing: CGFloat = 2
    static let tabCountSpacing: CGFloat = 4
    static let filterPadding: CGFloat = 7
    static let filterIconSpacing: CGFloat = 5
    static let filterMinWidth: CGFloat = 120
    static let filterIdealWidth: CGFloat = 220
}
