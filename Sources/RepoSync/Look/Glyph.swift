import SwiftUI

// Repo Sync's own icons. Straight lines are 1 point wide and centred on half points, so each fills whole pixels on a 1x display too.
enum Glyph: CaseIterable {
    case repos, notPulled, branch, pullRequest, folder, localWork, branches, archived, history, settings
    case sync, search, terminal, editor, open, more, check, close, warning, trash, menuBar
    case up, down, right, back, upDown

    var box: CGFloat {
        switch self {
        case .up, .down, .right, .upDown: return 10
        case .branch, .pullRequest, .close, .back: return 12
        default: return 16
        }
    }
}

extension Glyph {
    var lines: Path {
        switch self {
        case .repos: return join(box(2.5, 6.5, 13.5, 13.5), segments([[(3.5, 4.5), (12.5, 4.5)], [(5.5, 2.5), (10.5, 2.5)]]))
        case .notPulled: return join(circle(7.5, 7.5, 6), segments([[(7.5, 4.5), (7.5, 8)]]))
        case .branch: return branchLines
        case .pullRequest: return pullRequestLines
        case .folder: return folderLines
        case .localWork: return join(box(2.5, 2.5, 12.5, 10.5), segments([[(0.5, 12.5), (14.5, 12.5)]]))
        case .branches: return segments([[(8.5, 4.5), (13.5, 4.5)], [(8.5, 10.5), (13.5, 10.5)]])
        case .archived:
            return join(box(1.5, 2.5, 13.5, 5.5, 1), segments([[(2.5, 5.5), (2.5, 12.5), (12.5, 12.5), (12.5, 5.5)], [(5.5, 8.5), (9.5, 8.5)]]))
        case .history: return join(circle(7.5, 7.5, 6), segments([[(7.5, 4.5), (7.5, 7.5), (10.5, 7.5)]]))
        case .settings:
            return join(
                segments([[(1.5, 4.5), (7.5, 4.5)], [(11.5, 4.5), (13.5, 4.5)], [(1.5, 10.5), (3.5, 10.5)], [(7.5, 10.5), (13.5, 10.5)]]),
                circle(9.5, 4.5, 2), circle(5.5, 10.5, 2)
            )
        case .sync: return syncLines
        case .search: return circle(6.5, 6.5, 4)
        case .terminal: return join(box(1.5, 2.5, 13.5, 12.5), segments([[(7.5, 9.5), (10.5, 9.5)]]))
        case .open: return segments([[(5.5, 3.5), (11.5, 3.5), (11.5, 9.5)]])
        case .trash:
            return segments([
                [(2.5, 3.5), (12.5, 3.5)], [(5.5, 1.5), (9.5, 1.5)], [(3.5, 3.5), (3.5, 13.5), (11.5, 13.5), (11.5, 3.5)],
                [(6.5, 6.5), (6.5, 10.5)], [(8.5, 6.5), (8.5, 10.5)]
            ])
        case .menuBar: return segments([[(0.5, 9), (0.5, 0.5), (9, 0.5)], [(3.5, 12), (3.5, 3.5), (12, 3.5)]])
        case .editor, .more, .check, .close, .warning, .up, .down, .right, .back, .upDown: return Path()
        }
    }

    // Slanted lines never fill whole pixels, so they carry a little more weight.
    var slanted: Path {
        switch self {
        case .branches: return segments([[(1.5, 4), (3, 5.5), (5.5, 2.5)], [(1.5, 10), (3, 11.5), (5.5, 8.5)]])
        case .pullRequest: return segments([[(7.5, 1), (6, 2.5), (7.5, 4)]])
        case .search: return segments([[(9.5, 9.5), (13, 13)]])
        case .terminal: return segments([[(4, 5.5), (6, 7.5), (4, 9.5)]])
        case .editor: return segments([[(4.5, 4.5), (1.5, 7.5), (4.5, 10.5)], [(10.5, 4.5), (13.5, 7.5), (10.5, 10.5)], [(8.5, 3.5), (6.5, 11.5)]])
        case .open: return segments([[(3.5, 11.5), (11, 4)]])
        case .check: return segments([[(3, 8), (6, 11), (12, 4.5)]])
        case .close: return segments([[(2.5, 2.5), (8.5, 8.5)], [(8.5, 2.5), (2.5, 8.5)]])
        case .up: return segments([[(1.5, 6), (4.5, 3), (7.5, 6)]])
        case .down: return segments([[(1.5, 3), (4.5, 6), (7.5, 3)]])
        case .right: return segments([[(3, 1.5), (6, 4.5), (3, 7.5)]])
        case .back: return segments([[(7.5, 1.5), (3.5, 5.5), (7.5, 9.5)]])
        case .upDown: return segments([[(2.5, 3), (4.5, 1), (6.5, 3)], [(2.5, 6), (4.5, 8), (6.5, 6)]])
        default: return Path()
        }
    }

    var solid: Path {
        switch self {
        case .notPulled: return Path(CGRect(x: 7, y: 10, width: 1, height: 1))
        case .more: return join(box(2, 7, 4, 9, 1), box(7, 7, 9, 9, 1), box(12, 7, 14, 9, 1))
        case .branch: return join(circle(3.5, 2.5, 1.5), circle(3.5, 9.5, 1.5), circle(8.5, 2.5, 1.5))
        case .pullRequest: return join(circle(3.5, 2.5, 1.5), circle(3.5, 9.5, 1.5), circle(8.5, 9.5, 1.5))
        case .warning:
            return Path { path in
                path.addLines([CGPoint(x: 7.5, y: 2), CGPoint(x: 14, y: 13), CGPoint(x: 1, y: 13)])
                path.closeSubpath()
            }
        case .menuBar: return box(6, 6, 16, 16, 2)
        default: return Path()
        }
    }

    // Drawn over the solid part in the surface colour.
    var cutout: Path {
        guard self == .warning else { return Path() }
        return join(Path(CGRect(x: 7, y: 6, width: 1, height: 4)), Path(CGRect(x: 7, y: 11, width: 1, height: 1)))
    }

    private var branchLines: Path {
        Path { path in
            path.move(to: CGPoint(x: 3.5, y: 2.5))
            path.addLine(to: CGPoint(x: 3.5, y: 9.5))
            path.move(to: CGPoint(x: 8.5, y: 2.5))
            path.addLine(to: CGPoint(x: 8.5, y: 4))
            path.addQuadCurve(to: CGPoint(x: 6, y: 6.5), control: CGPoint(x: 8.5, y: 6.5))
            path.addLine(to: CGPoint(x: 3.5, y: 6.5))
        }
    }

    private var pullRequestLines: Path {
        Path { path in
            path.move(to: CGPoint(x: 3.5, y: 2.5))
            path.addLine(to: CGPoint(x: 3.5, y: 9.5))
            path.move(to: CGPoint(x: 8.5, y: 9.5))
            path.addLine(to: CGPoint(x: 8.5, y: 4.5))
            path.addQuadCurve(to: CGPoint(x: 6.5, y: 2.5), control: CGPoint(x: 8.5, y: 2.5))
            path.addLine(to: CGPoint(x: 6, y: 2.5))
        }
    }

    private var folderLines: Path {
        Path { path in
            path.move(to: CGPoint(x: 1.5, y: 4))
            path.addQuadCurve(to: CGPoint(x: 3, y: 2.5), control: CGPoint(x: 1.5, y: 2.5))
            path.addLine(to: CGPoint(x: 6, y: 2.5))
            path.addLine(to: CGPoint(x: 7.5, y: 4.5))
            path.addLine(to: CGPoint(x: 12, y: 4.5))
            path.addQuadCurve(to: CGPoint(x: 13.5, y: 6), control: CGPoint(x: 13.5, y: 4.5))
            path.addLine(to: CGPoint(x: 13.5, y: 11))
            path.addQuadCurve(to: CGPoint(x: 12, y: 12.5), control: CGPoint(x: 13.5, y: 12.5))
            path.addLine(to: CGPoint(x: 3, y: 12.5))
            path.addQuadCurve(to: CGPoint(x: 1.5, y: 11), control: CGPoint(x: 1.5, y: 12.5))
            path.closeSubpath()
        }
    }

    private var syncLines: Path {
        let ring = Path { path in
            path.addArc(center: CGPoint(x: 7.5, y: 7.5), radius: 5, startAngle: .degrees(20), endAngle: .degrees(323), clockwise: false)
        }
        return join(ring, segments([[(11.5, 1.5), (11.5, 4.5), (8.5, 4.5)]]))
    }

    private func segments(_ runs: [[(CGFloat, CGFloat)]]) -> Path {
        Path { path in runs.forEach { run in path.addLines(run.map { CGPoint(x: $0.0, y: $0.1) }) } }
    }

    private func box(_ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat, _ radius: CGFloat = 1.5) -> Path {
        Path(roundedRect: CGRect(x: left, y: top, width: right - left, height: bottom - top), cornerRadius: radius)
    }

    private func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }

    private func join(_ parts: Path...) -> Path {
        Path { path in parts.forEach { path.addPath($0) } }
    }
}

// Takes the foreground colour around it. Hidden from VoiceOver, so a glyph that stands alone needs its button's label.
struct GlyphIcon: View {
    private static let straight = StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)
    private static let slanted = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)

    let glyph: Glyph

    init(_ glyph: Glyph) {
        self.glyph = glyph
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            glyph.lines.stroke(style: Self.straight)
            glyph.slanted.stroke(style: Self.slanted)
            glyph.solid.fill()
            glyph.cutout.fill(Palette.solid)
        }
        .frame(width: glyph.box, height: glyph.box, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}
