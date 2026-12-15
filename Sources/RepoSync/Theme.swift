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
    static let attention = Color.orange
    static let failure = Color.red
    static let success = Color.green
    static let accent = Color.accentColor
}

enum Radius {
    static let xs: CGFloat = 4
    static let s: CGFloat = 5
    static let m: CGFloat = 6
    static let l: CGFloat = 8
    static let xl: CGFloat = 10
}
