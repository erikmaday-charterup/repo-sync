import AppKit
import SwiftUI
import UniformTypeIdentifiers

// A repo drags as its folder. Only a copy is ever offered, so no drop can move the repo.
enum FolderDrag {
    static let threshold: CGFloat = 4

    static func operations(_ context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    // Asks about the folder itself and never looks inside, which macOS could ask the person to allow.
    static func url(for path: String) -> URL? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

// Goes in a row's background, before its fill and its contentShape, or SwiftUI keeps the mouse to itself.
struct FolderDragSource: NSViewRepresentable {
    @EnvironmentObject private var pointed: PointedRow
    let path: String
    // For text in front that leaves the mouse to this view, since SwiftUI's own tooltip would take it.
    var toolTip: String?

    func makeNSView(context: Context) -> Source { Source() }

    func updateNSView(_ view: Source, context: Context) {
        view.path = path
        view.toolTip = toolTip
        view.onEnd = { [pointed] in pointed.clear() }
    }

    final class Source: NSView, NSDraggingSource {
        private static let iconSize: CGFloat = 32
        // The row can leave the menu mid-drag, and the drop still asks its source what's allowed.
        private static var dragging: Source?

        var path = ""
        var onEnd: () -> Void = {}
        var start: (NSDraggingItem, NSEvent, Source) -> Void = { item, event, source in
            source.beginDraggingSession(with: [item], event: event, source: source)
        }
        private var press: NSEvent?

        override func mouseDown(with event: NSEvent) {
            // A Control-click opens the row's menu.
            guard !event.modifierFlags.contains(.control) else { return super.mouseDown(with: event) }
            press = event
        }

        override func mouseUp(with event: NSEvent) { press = nil }

        override func mouseDragged(with event: NSEvent) {
            guard let press else { return }
            let from = press.locationInWindow, to = event.locationInWindow
            guard hypot(to.x - from.x, to.y - from.y) >= FolderDrag.threshold else { return }
            self.press = nil
            guard let url = FolderDrag.url(for: path) else { return }
            Self.dragging = self
            start(item(for: url, at: convert(from, from: nil)), press, self)
        }

        // The plain folder icon, since a folder's own one is kept inside it.
        private func item(for url: URL, at point: NSPoint) -> NSDraggingItem {
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let frame = NSRect(x: point.x - Self.iconSize / 2, y: point.y - Self.iconSize / 2, width: Self.iconSize, height: Self.iconSize)
            item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(for: .folder))
            return item
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            FolderDrag.operations(context)
        }

        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            Self.dragging = nil
            onEnd()
        }
    }
}
