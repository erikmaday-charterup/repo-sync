import SwiftUI

// Every edge falls on a whole point, so it's sharp on a 1x display too.
struct TickBox: View {
    // Wider than the square, so it's easy to hit.
    static let width: CGFloat = 22
    private static let side: CGFloat = 14
    private static let radius: CGFloat = 3
    private static let markWeight: CGFloat = 1.5
    private static let dash = CGSize(width: 6, height: 2)

    let mark: CleanUpTicks.Mark
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            square
                .frame(width: Self.side, height: Self.side)
                .frame(width: Self.width, height: Metric.row, alignment: .leading)
                .contentShape(Rectangle())
                .contentShape(.focusEffect, RoundedRectangle(cornerRadius: Self.radius).size(width: Self.side, height: Self.side).offset(y: (Metric.row - Self.side) / 2))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var square: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius)
        return ZStack {
            if mark == .none {
                shape.fill(hovering ? Palette.hover : .clear)
                shape.strokeBorder(hovering ? Palette.ink3 : Palette.tickEdge, lineWidth: 1)
            } else {
                shape.fill(Palette.filled)
                switch mark {
                case .all: Check().stroke(.white, style: StrokeStyle(lineWidth: Self.markWeight, lineCap: .round, lineJoin: .round))
                case .some: Rectangle().fill(.white).frame(width: Self.dash.width, height: Self.dash.height)
                case .none: EmptyView()
                }
            }
        }
    }

    private struct Check: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.addLines([CGPoint(x: 3.5, y: 7), CGPoint(x: 6, y: 9.5), CGPoint(x: 10.5, y: 4.5)])
            }
        }
    }
}
