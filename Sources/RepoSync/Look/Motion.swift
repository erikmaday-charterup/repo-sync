import SwiftUI

enum Motion {
    private static let short = 0.15

    // Opening, closing and swapping in place.
    static func ease(reduceMotion: Bool, _ change: () -> Void) {
        if reduceMotion { change() } else { withAnimation(.easeOut(duration: short), change) }
    }
}
