import AppKit
@testable import SailControls
import SailLook
@testable import SailShell
import Testing

/// A chat's row whose step line opens what it folds (a tool call cut short, a run, a turn's work)
/// answers the pointer as a line that opens does: its chevron one step brighter under the pointer,
/// one more while a press is held on the line; a press let go over the line toggles it, one dragged
/// off does not. Laid out offscreen, in a window never ordered in.
@MainActor @Suite struct FoldingRowTests {
    final class Counted: FoldingRow {
        var toggled = 0

        override func toggle() {
            toggled += 1
        }
    }

    @Test func aFoldingRowsLineShowsThePointerAndThePress() throws {
        let row = Counted(ink: try ChatPaneTests.ink)
        row.line.show(icon: nil, words: "Ran 3 commands", target: "", meta: "", failed: false)
        row.line.chevron = false
        row.frame = NSRect(x: 0, y: 0, width: 400, height: row.fit(400))
        let window = NSWindow(contentRect: row.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = row
        #expect(row.line.lit == .rest)
        Hover.put(over: row, true)
        #expect(row.line.lit == .hovered, "the line under the pointer is not one step brighter")
        let middle = NSPoint(x: 200, y: ToolRow.height / 2), off = NSPoint(x: 200, y: ToolRow.height + 40)
        row.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: middle, in: row))
        #expect(row.line.lit == .pressed && row.toggled == 0)
        row.mouseDragged(with: try UserMenuTests.mouse(.leftMouseDragged, at: off, in: row))
        row.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: off, in: row))
        #expect(row.line.lit == .hovered && row.toggled == 0, "a press let go off the line toggled it")
        row.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: middle, in: row))
        row.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: middle, in: row))
        #expect(row.toggled == 1)
    }
}
