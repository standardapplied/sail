#if canImport(AppKit)
import AppKit

/// A move of a table's list made inside AppKit's own calls, on any macOS, as AppKit was measured to
/// make it. After rows go or come, macOS 15's table lays its rows out again from an estimate of their
/// heights (their average) and scrolls its list by it, on some runs, inside its own layout pass
/// (`NSTableView layout` → `NSTableRowData _updateVisibleRowEntries` → `NSClipView scrollToPoint:`,
/// 36.61 pt on CI). On macOS 26 and 27 the table, preparing the rows a scroll brings into view
/// (`prepareContentInRect:`, which the clip view's move calls after it moved), measures rows it had
/// placed by the estimate and scrolls its list by what it misjudged (a list sent from 300 pt to its
/// top after a row came above, or one above was made taller, was left 0.61 or 37.61 pt down: the
/// MacBook Pro on 26 and the Air on 27). While `body` runs, the first such call of `table` (its
/// ``Pass``) moves its list down by `points` there, inside AppKit's own call; the answer says
/// whether one came, so a check that saw none fails rather than passes.
@MainActor public enum EstimateMove {
    public static let seen = 36.61

    /// The table's call the move is made in.
    public enum Pass {
        case layout, prepareContent

        var selectors: (own: Selector, moving: Selector) {
            switch self {
            case .layout: (#selector(NSView.layout), #selector(NSTableView.estimateMoveLayout))
            case .prepareContent: (#selector(NSView.prepareContent(in:)), #selector(NSTableView.estimateMovePrepareContent(in:)))
            }
        }
    }

    fileprivate static weak var table: NSTableView?
    fileprivate static var points = 0.0
    fileprivate static var moved = false

    public static func around(_ table: NSTableView, by points: Double = seen, in pass: Pass = .layout, _ body: () throws -> Void) rethrows -> Bool {
        let (name, moving) = pass.selectors
        guard let own = class_getInstanceMethod(NSTableView.self, name), let view = class_getInstanceMethod(NSView.self, name),
              method_getImplementation(own) != method_getImplementation(view), let moving = class_getInstanceMethod(NSTableView.self, moving)
        else { preconditionFailure("EstimateMove: NSTableView has no \(name) of its own to move the list inside") }
        self.table = table
        self.points = points
        moved = false
        method_exchangeImplementations(own, moving)
        defer {
            method_exchangeImplementations(own, moving)
            self.table = nil
        }
        try body()
        return moved
    }

    fileprivate static func move(_ table: NSTableView) {
        guard table === self.table, !moved, let scroll = table.enclosingScrollView else { return }
        moved = true
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: scroll.contentView.bounds.minY + points))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// While ``EstimateMove`` holds them, these are `NSTableView`'s `layout` and `prepareContent(in:)`
/// (the exchanged implementations: calling their own names calls AppKit's), and AppKit's are these.
extension NSTableView {
    @objc func estimateMoveLayout() {
        estimateMoveLayout()
        EstimateMove.move(self)
    }

    @objc func estimateMovePrepareContent(in rect: NSRect) {
        estimateMovePrepareContent(in: rect)
        EstimateMove.move(self)
    }
}
#endif
