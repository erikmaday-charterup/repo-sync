import SwiftUI

// The row the pointer is on, kept once for a whole list. A row isn't always told the pointer left it, so one that kept its own flag could stay lit.
@MainActor
final class PointedRow: ObservableObject {
    @Published private(set) var id: AnyHashable?

    func hover(_ row: AnyHashable, _ phase: HoverPhase) {
        switch phase {
        case .active: if id != row { id = row }
        case .ended: if id == row { id = nil }
        }
    }

    func clear() {
        if id != nil { id = nil }
    }
}
