import AppKit
import SwiftUI

struct ListColumn<Row: Identifiable> {
    let title: String
    // This column's part of the table's width, next to the other columns' shares.
    let share: CGFloat
    let isTrailing: Bool
    let sort: KeyPathComparator<Row>?
    let cell: (Row, Bool) -> AnyView

    // `cell` is also told whether the pointer is over the row.
    init<Cell: View>(
        _ title: String, share: CGFloat, isTrailing: Bool = false, sort: KeyPathComparator<Row>? = nil,
        @ViewBuilder cell: @escaping (Row, Bool) -> Cell
    ) {
        self.title = title
        self.share = share
        self.isTrailing = isTrailing
        self.sort = sort
        self.cell = { AnyView(cell($0, $1)) }
    }
}

enum ListTableRules {
    // A second click on the sorted column turns it around; another column starts in its own direction.
    static func sort<Row>(_ current: [KeyPathComparator<Row>], clicking clicked: KeyPathComparator<Row>) -> [KeyPathComparator<Row>] {
        guard let first = current.first, first.keyPath == clicked.keyPath else { return [clicked] }
        var turned = first
        turned.order = first.order == .forward ? .reverse : .forward
        return [turned]
    }

    static func widths(shares: [CGFloat], in available: CGFloat) -> [CGFloat] {
        let total = shares.reduce(0, +)
        guard total > 0 else { return shares.map { _ in 0 } }
        return shares.map { (max(available, 0) * $0 / total).rounded(.down) }
    }
}

// A List underneath, which brings the keyboard, multiple selection and VoiceOver, with its own heads, rows and selection on top.
struct ListTable<Row: Identifiable, MenuItems: View>: View {
    let rows: [Row]
    let columns: [ListColumn<Row>]
    @Binding var selection: Set<Row.ID>
    @Binding var sortOrder: [KeyPathComparator<Row>]
    @ViewBuilder let menu: (Set<Row.ID>) -> MenuItems
    let open: ((Set<Row.ID>) -> Void)?
    let dragURL: ((Row) -> URL?)?
    @FocusState private var isFocused: Bool
    @State private var pointed = PointedRow()

    init(
        _ rows: [Row], columns: [ListColumn<Row>], selection: Binding<Set<Row.ID>>,
        sortOrder: Binding<[KeyPathComparator<Row>]> = .constant([]), dragURL: ((Row) -> URL?)? = nil,
        @ViewBuilder menu: @escaping (Set<Row.ID>) -> MenuItems, open: ((Set<Row.ID>) -> Void)? = nil
    ) {
        self.rows = rows
        self.columns = columns
        _selection = selection
        _sortOrder = sortOrder
        self.menu = menu
        self.open = open
        self.dragURL = dragURL
    }

    var body: some View {
        GeometryReader { geometry in
            let widths = ListTableRules.widths(shares: columns.map(\.share), in: geometry.size.width - Metric.menuInset * 2)
            VStack(spacing: 0) {
                heads(widths)
                List(selection: $selection) {
                    ForEach(rows) { row in
                        ListTableRow(
                            row: row, columns: columns, widths: widths, isSelected: selection.contains(row.id), isFocused: isFocused, pointed: pointed
                        )
                        .itemProvider(dragURL.map { url in { provider(for: url(row)) } })
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, Metric.row)
                .focused($isFocused)
                .contextMenu(forSelectionType: Row.ID.self, menu: menu) { open?($0) }
                .padding(.top, 3)
            }
        }
    }

    // The list never says its drag ended, so the row goes dark as it starts. A plain click asks for this too, and changes nothing.
    private func provider(for folder: URL?) -> NSItemProvider? {
        if NSApp.currentEvent?.type == .leftMouseDragged { pointed.clear() }
        return folder.map { NSItemProvider(object: $0 as NSURL) }
    }

    private func heads(_ widths: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            ForEach(columns.indices, id: \.self) { index in
                head(columns[index]).modifier(ColumnFrame(width: widths[index], isTrailing: columns[index].isTrailing))
            }
        }
        .frame(height: 24)
        .overlay(alignment: .bottom) { LineRule() }
        .padding(.horizontal, Metric.menuInset)
    }

    @ViewBuilder private func head(_ column: ListColumn<Row>) -> some View {
        if let sort = column.sort {
            let active = sortOrder.first.flatMap { $0.keyPath == sort.keyPath ? $0.order : nil }
            Button { sortOrder = ListTableRules.sort(sortOrder, clicking: sort) } label: {
                HStack(spacing: 4) {
                    Text(column.title).text(.tiny, .medium, active == nil ? Palette.ink3 : Palette.ink)
                    if let active { GlyphIcon(active == .forward ? .up : .down).foregroundStyle(Palette.ink2) }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(active.map { "\(column.title), sorted \($0 == .forward ? "ascending" : "descending")" } ?? "\(column.title), sort")
        } else {
            Text(column.title).text(.tiny, .medium, Palette.ink3)
        }
    }
}

private struct ColumnFrame: ViewModifier {
    let width: CGFloat
    let isTrailing: Bool

    func body(content: Content) -> some View {
        // An empty cell draws nothing on its own, so the stack is what keeps its column's width.
        HStack(spacing: 0) { content }
            .lineLimit(1)
            .padding(.trailing, isTrailing ? 0 : 14)
            .frame(width: width, alignment: isTrailing ? .trailing : .leading)
    }
}

private struct ListTableRow<Row: Identifiable>: View {
    let row: Row
    let columns: [ListColumn<Row>]
    let widths: [CGFloat]
    let isSelected: Bool
    let isFocused: Bool
    @ObservedObject var pointed: PointedRow

    private var hovering: Bool { pointed.id == AnyHashable(row.id) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(columns.indices, id: \.self) { index in
                columns[index].cell(row, hovering).modifier(ColumnFrame(width: widths[index], isTrailing: columns[index].isTrailing))
            }
        }
        .padding(.horizontal, Metric.rowInset)
        .frame(height: Metric.row)
        .background(RoundedRectangle(cornerRadius: Metric.rowRadius).fill(fill))
        .padding(.horizontal, Metric.rowInset)
        .contentShape(Rectangle())
        .background(FlatSelection())
        .background(SlimScrollBars())
        .onContinuousHover { pointed.hover(row.id, $0) }
        .accessibilityElement(children: .combine)
    }

    private var fill: Color {
        if isSelected { return isFocused ? Palette.selectedRow : Palette.selected }
        return hovering ? Palette.hover : .clear
    }
}

// The list's own selection is a solid accent block and its rows are inset, so both are turned off in the table it's built on. Its drags are held to a copy there too.
private struct FlatSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.flatten() }

    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            flatten()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func flatten() {
            var view = superview
            while let current = view {
                if let table = current as? NSTableView {
                    if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                    if table.intercellSpacing != .zero { table.intercellSpacing = .zero }
                    if table.style != .plain { table.style = .plain }
                    table.setDraggingSourceOperationMask(FolderDrag.operations(.outsideApplication), forLocal: false)
                    table.setDraggingSourceOperationMask(FolderDrag.operations(.withinApplication), forLocal: true)
                    return
                }
                view = current.superview
            }
        }
    }
}

// Cells the pages share.

enum RowMark: Equatable {
    case attention, failure

    var color: Color { self == .failure ? Palette.failure : Palette.amber }
    var textColor: Color { self == .failure ? Palette.failure : Palette.amberText }
}

struct MarkedText: View {
    let text: String
    let mark: RowMark?
    var isQuiet = true

    var body: some View {
        HStack(spacing: 7) {
            if let mark { KeySquare(color: mark.color) }
            Text(text).text(.small, .regular, mark?.textColor ?? (isQuiet ? Palette.ink3 : Palette.ink)).monospacedDigit().truncationMode(.tail)
        }
        .help(text)
    }
}

struct AgoText: View {
    let date: Date?
    var none = ""

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(date == nil ? none : RelativeTime.ago(date, now: context.date)).text(.small, .regular, Palette.ink3).monospacedDigit()
        }
    }
}

struct EmptyPage: View {
    let title: String
    var note: String?

    var body: some View {
        VStack(spacing: 4) {
            Text(title).text(.body, .medium)
            if let note { Text(note).text(.small, .regular, Palette.ink2).multilineTextAlignment(.center) }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
