import AppKit

// What pressed a button. Only a mouse has clicks to count, and the later ones of a double or triple click were meant for whatever was there before.
enum Press: Equatable {
    case click(count: Int)
    // A key or VoiceOver, which is always one press.
    case key

    // AppKit raises when the clicks of any other event are read. An event that's neither can only follow a click.
    init(_ type: NSEvent.EventType?, clickCount: @autoclosure () -> Int) {
        switch type {
        case .leftMouseDown, .leftMouseUp: self = .click(count: clickCount())
        case .keyDown, .keyUp, nil: self = .key
        default: self = .click(count: 1)
        }
    }

    init(_ event: NSEvent?) {
        self.init(event?.type, clickCount: event?.clickCount ?? 1)
    }

    var isLaterClick: Bool {
        if case .click(let count) = self { return count > 1 }
        return false
    }
}
