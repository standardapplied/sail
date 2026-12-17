import Foundation
@testable import SailTerminal
import Testing

/// The split model's geometry, as its tests write it.
typealias Rect = SplitLayout.Rect
typealias Size = SplitLayout.Size

/// The split view's scenarios, as the workbench's were before the shell's rewrite: splitting, closing, focus by direction and in
/// reading order, dividers against the minimum, equal shares, zoom, fitting a smaller room, and what is kept between launches.
@Suite struct SplitsTests {
    static let room = Size(width: 1001, height: 601)
    static let least = Size(width: 110, height: 70)

    static func split(_ view: inout SplitView, _ axis: SplitLayout.Axis, _ session: String, size: Size = room) throws -> String {
        let made = view.split(axis, session: session, in: size, minimum: least, scale: 2)
        try #require(made)
        return session
    }

    static func frame(_ view: SplitView, _ session: String, size: Size = room) -> Rect? {
        view.frames(in: size, scale: 2).panes[session]
    }

    static func ratio(_ view: SplitView) throws -> Double {
        guard case let .split(_, ratio, _, _) = view.layout else { throw Unsplit() }
        return ratio
    }

    struct Unsplit: Error {}

    @Test func scenario1SplitRightThenDownInTheRightOne() throws {
        var view = SplitView("mac-left")
        let right = try Self.split(&view, .sideBySide, "mac-right")
        let bottom = try Self.split(&view, .stacked, "mac-bottom")
        #expect(Self.frame(view, "mac-left") == Rect(x: 0, y: 0, width: 500, height: 601))
        #expect(Self.frame(view, right) == Rect(x: 501, y: 0, width: 500, height: 300))
        #expect(Self.frame(view, bottom) == Rect(x: 501, y: 301, width: 500, height: 300))
        #expect(view.focused == bottom)
        #expect(view.history == ["mac-left", "mac-right", "mac-bottom"])
        #expect(view.frames(in: Self.room, scale: 2).dividers.map(\.line) == [
            Rect(x: 500, y: 0, width: 1, height: 601), Rect(x: 501, y: 300, width: 500, height: 1),
        ])
        #expect(view.frames(in: Self.room, scale: 2).dividers.map(\.hitArea) == [
            Rect(x: 497, y: 0, width: 7, height: 601), Rect(x: 501, y: 297, width: 500, height: 7),
        ])
    }

    @Test func scenario2TheSiblingTakesTheRoomAndFocusGoesToTheMostRecentlyFocused() throws {
        var view = SplitView("mac-left")
        let top = try Self.split(&view, .sideBySide, "mac-right")
        let bottom = try Self.split(&view, .stacked, "mac-bottom")
        view.focus(top)
        #expect(view.afterClosing(top) == bottom)
        let closed = view.close(top)
        #expect(closed)
        #expect(Self.frame(view, bottom) == Rect(x: 501, y: 0, width: 500, height: 601))
        #expect(Self.frame(view, "mac-left") == Rect(x: 0, y: 0, width: 500, height: 601))
        #expect(view.focused == bottom)
        #expect(!view.holds(top) && view.sessions == ["mac-left", bottom])
    }

    /// A pane not focused closes and the focus stays; the view's only pane, or a session not in it, is not the view's to close,
    /// and the caller chooses what comes next.
    @Test func scenario3TheLastPaneIsTheCallersToClose() throws {
        var view = SplitView("mac-a")
        let b = try Self.split(&view, .sideBySide, "mac-b")
        #expect(view.afterClosing("mac-a") == b)
        #expect(view.afterClosing("mac-gone") == nil)
        let unchanged = view
        let gone = view.close("mac-gone")
        #expect(!gone && view == unchanged)
        let closed = view.close("mac-a")
        #expect(closed && view.focused == b && view.history == [b])
        #expect(view.afterClosing(b) == nil)
        let alone = view
        let last = view.close(b)
        #expect(!last && view == alone)
    }

    /// A, C on the left (top, bottom), B, D on the right.
    static func grid() throws -> SplitView {
        var view = SplitView("a")
        _ = try split(&view, .sideBySide, "b")
        view.focus("a")
        _ = try split(&view, .stacked, "c")
        view.focus("b")
        _ = try split(&view, .stacked, "d")
        return view
    }

    @Test func scenario4EachDirectionFromEachPaneOfAGridAndNextWraps() throws {
        let start = try Self.grid()
        let expected: [String: [SplitLayout.Direction: String]] = [
            "a": [.right: "b", .down: "c"], "b": [.left: "a", .down: "d"], "c": [.up: "a", .right: "d"], "d": [.up: "b", .left: "c"],
        ]
        for (from, moves) in expected {
            for direction in SplitLayout.Direction.allCases {
                var view = start
                view.focus(from)
                let moved = view.moveFocus(direction, in: Self.room, scale: 2)
                #expect(moved == (moves[direction] != nil), "\(from) \(direction)")
                #expect(view.focused == moves[direction] ?? from, "\(from) \(direction)")
            }
        }
        var view = start
        #expect(view.layout.leaves == ["a", "c", "b", "d"])
        view.focus("d")
        view.focusNeighbour(next: true)
        #expect(view.focused == "a")
        view.focusNeighbour(next: false)
        #expect(view.focused == "d")
        var single = SplitView("alone")
        single.focusNeighbour(next: true)
        #expect(single.focused == "alone")
    }

    @Test func aTieGoesToTheMostRecentlyFocused() throws {
        var view = SplitView("mac-left")
        let top = try Self.split(&view, .sideBySide, "mac-top")
        let bottom = try Self.split(&view, .stacked, "mac-bottom")
        for recent in [top, bottom, top] {
            view.focus(recent)
            view.focus("mac-left")
            view.moveFocus(.right, in: Self.room, scale: 2)
            #expect(view.focused == recent)
        }
    }

    @Test func scenario5EqualizeGivesSharesByWeight() throws {
        var row = SplitView("a")
        _ = try Self.split(&row, .sideBySide, "b")
        _ = try Self.split(&row, .sideBySide, "c")
        let size = Size(width: 1502, height: 601), small = Size(width: 10, height: 10)
        let outer = row.drag([], to: 0.8 * 1501, in: size, minimum: small, scale: 2)
        #expect(outer)
        let inner = try #require(row.frames(in: size, scale: 2).dividers.first { $0.path == [.second] }?.split)
        let nested = row.drag([.second], to: Double(inner.minX + 0.3 * (inner.width - 1)), in: size, minimum: small, scale: 2)
        #expect(nested)
        #expect(["a", "b", "c"].compactMap { Self.frame(row, $0, size: size)?.width } == [1201, 89.5, 209.5])
        row.equalize(in: size, minimum: small, scale: 2)
        let widths = ["a", "b", "c"].compactMap { Self.frame(row, $0, size: size)?.width }
        #expect(widths.count == 3 && (widths.max() ?? 0) - (widths.min() ?? 0) <= 1, "\(widths)")

        var stack = SplitView("left")
        _ = try Self.split(&stack, .sideBySide, "top")
        _ = try Self.split(&stack, .stacked, "bottom")
        let dragged = stack.drag([], to: 800, in: Self.room, minimum: Self.least, scale: 2)
        #expect(dragged)
        stack.equalize(in: Self.room, minimum: Self.least, scale: 2)
        #expect(Self.frame(stack, "left")?.width == 500 && Self.frame(stack, "top")?.width == 500)
    }

    @Test func scenario6ADividerStopsAtTheMinimumAndASplitTooSmallIsRefused() throws {
        var view = SplitView("mac-left")
        let right = try Self.split(&view, .sideBySide, "mac-right")
        let toLeft = view.drag([], to: 10, in: Self.room, minimum: Self.least, scale: 2)
        #expect(toLeft)
        #expect(Self.frame(view, "mac-left")?.width == 110)
        let toRight = view.drag([], to: 990, in: Self.room, minimum: Self.least, scale: 2)
        #expect(toRight)
        #expect(Self.frame(view, right)?.width == 110)
        for _ in 0 ..< 3 { view.moveDivider(.right, by: 10, in: Self.room, minimum: Self.least, scale: 2) }
        #expect(Self.frame(view, right)?.width == 110)

        var narrow = SplitView("mac-n")
        let before = narrow
        let fifteenColumns = Size(width: 155, height: 601)
        let across = narrow.split(.sideBySide, session: "mac-x", in: fifteenColumns, minimum: Self.least, scale: 2)
        #expect(!across)
        #expect(narrow == before)
        let down = narrow.split(.stacked, session: "mac-x", in: fifteenColumns, minimum: Self.least, scale: 2)
        #expect(down)
        let again = narrow.split(.stacked, session: "mac-x", in: Self.room, minimum: Self.least, scale: 2)
        #expect(!again, "a session held already was split in twice")
    }

    @Test func scenario7AZoomEndsWhenToggledOrOnASplitACloseOrADirectionalMove() throws {
        var view = try Self.grid()
        view.focus("a")
        let unzoomed = view.frames(in: Self.room, scale: 2)
        view.toggleZoom()
        #expect(view.zoomed == "a")
        #expect(view.frames(in: Self.room, scale: 2) == SplitLayout.Frames(panes: ["a": Rect(Self.room)], dividers: []))
        view.focus("a")
        #expect(view.zoomed == "a", "focusing the zoomed pane again ended the zoom")
        view.toggleZoom()
        #expect(view.zoomed == nil)
        #expect(view.frames(in: Self.room, scale: 2) == unzoomed)

        view.toggleZoom()
        let moved = view.moveFocus(.right, in: Self.room, scale: 2)
        #expect(moved)
        #expect(view.zoomed == nil && view.focused == "b")
        #expect(view.frames(in: Self.room, scale: 2) == unzoomed)

        view.toggleZoom()
        _ = try Self.split(&view, .sideBySide, "e")
        #expect(view.zoomed == nil)

        view.toggleZoom()
        view.close(view.focused)
        #expect(view.zoomed == nil)
        #expect(view.frames(in: Self.room, scale: 2) == unzoomed)

        view.toggleZoom()
        view.focus("c")
        #expect(view.zoomed == nil, "focusing another pane kept the zoom")

        var single = SplitView("alone")
        single.toggleZoom()
        #expect(single.zoomed == nil)
    }

    @Test func nothingLiveRestoresNothingAndAnUnknownVersionIsNotTrusted() throws {
        let grid = try Self.grid()
        #expect(SplitView.restore([grid.kept], live: []).isEmpty)
        var future = grid.kept
        future.version = SplitView.Kept.currentVersion + 1
        #expect(SplitView.restore([future], live: grid.sessions).isEmpty)
        let twice = SplitView.restore([grid.kept, SplitView("b").kept, grid.kept, SplitView("e").kept], live: grid.sessions + ["e"])
        #expect(twice.map(\.sessions) == [["a", "c", "b", "d"], ["e"]], "a session held twice keeps its first holder")
    }

    /// A kept view keeps only its live sessions: a split losing a side collapses to the other, and a focus that is gone falls on the
    /// first pane left.
    @Test func onlyLiveSessionsComeBackAndAFocusGoneFallsOnTheFirst() throws {
        let kept = try Self.grid().kept
        #expect(kept.focused == "d")
        let restored = try #require(SplitView.restore([kept], live: ["c", "b", "stray"]).first)
        #expect(restored.layout == .split(.sideBySide, ratio: 0.5, .pane("c"), .pane("b")))
        #expect(restored.focused == "c" && restored.history == ["b", "c"] && restored.zoomed == nil)
    }

    @Test func aStoredRatioOutsideTheOpenIntervalIsHalved() throws {
        var view = SplitView("mac-1")
        _ = try Self.split(&view, .sideBySide, "mac-2")
        for ratio in [0, 1, -3, .nan, .infinity] as [Double] {
            var stored = view.kept
            guard case let .split(axis, _, first, second) = stored.layout else { Issue.record("no split"); return }
            stored.layout = .split(axis: axis, ratio: ratio, first: first, second: second)
            let restored = try #require(SplitView.restore([stored], live: ["mac-1", "mac-2"]).first)
            #expect(try Self.ratio(restored) == 0.5)
        }
    }

    @Test func theKeptViewReadsBackAsItselfAndRestoresAsItself() throws {
        var view = try Self.grid()
        view.drag([], to: 300, in: Self.room, minimum: Self.least, scale: 2)
        view.toggleZoom()
        let data = try JSONEncoder().encode(view.kept)
        let read = try JSONDecoder().decode(SplitView.Kept.self, from: data)
        #expect(read == view.kept)
        let restored = try #require(SplitView.restore([read], live: view.sessions).first)
        #expect(restored.kept == view.kept && restored.layout == view.layout && restored.focused == view.focused)
        #expect(restored.zoomed == nil, "a zoom was kept")
    }

    /// The minimum is the tree's: a drag of an outer divider stops where a nested pane on the same axis would go under it (the
    /// review's sequence), and a key's move does too.
    @Test func noDragOrKeyLeavesANestedPaneUnderTheMinimum() throws {
        var view = SplitView("mac-a")
        let size = Size(width: 1001, height: 601)
        _ = try Self.split(&view, .sideBySide, "mac-b", size: size)
        let c = try Self.split(&view, .sideBySide, "mac-c", size: size)
        view.drag([.second], to: 2000, in: size, minimum: Self.least, scale: 1)
        view.drag([], to: 2000, in: size, minimum: Self.least, scale: 1)
        let frames = view.frames(in: size, scale: 1).panes
        #expect(frames.values.allSatisfy { $0.width >= Self.least.width }, "\(frames.values.map(\.width))")
        #expect(frames[c]?.width == Self.least.width)
        view.focus(c)
        for _ in 0 ..< 40 { view.moveDivider(.right, by: 10, in: size, minimum: Self.least, scale: 1) }
        #expect(view.frames(in: size, scale: 1).panes.values.allSatisfy { $0.width >= Self.least.width })
    }

    /// A key moves the focused pane's nearest divider on its axis, not an outer one; with none on that axis nothing moves.
    @Test func aKeyMovesTheNearestDivider() throws {
        var view = SplitView("a")
        _ = try Self.split(&view, .sideBySide, "b")
        _ = try Self.split(&view, .sideBySide, "c")
        let before = view.frames(in: Self.room, scale: 2).panes
        let moved = view.moveDivider(.left, by: 10, in: Self.room, minimum: Self.least, scale: 2)
        #expect(moved)
        let after = view.frames(in: Self.room, scale: 2).panes
        #expect(after["a"] == before["a"], "the outer divider moved")
        #expect(after["b"].map { $0.width } == before["b"].map { $0.width - 10 })
        #expect(after["c"].map { $0.width } == before["c"].map { $0.width + 10 })
        let across = view.moveDivider(.up, by: 10, in: Self.room, minimum: Self.least, scale: 2)
        #expect(!across)
    }

    /// A ratio of zero is never stored, even with no minimum.
    @Test func aDragNeverStoresARatioOfZeroOrOne() throws {
        var view = SplitView("mac-a")
        let made = view.split(.sideBySide, session: "mac-b", in: Self.room, minimum: .zero, scale: 1)
        try #require(made)
        for position in [-50.0, 5000] {
            view.drag([], to: position, in: Self.room, minimum: .zero, scale: 1)
            let ratio = try Self.ratio(view)
            #expect(ratio > 0 && ratio < 1, "ratio \(ratio)")
        }
    }

    /// A view too small for its panes keeps its ratios (they clip) when nothing fits, and takes equal shares when those fit (a
    /// restored ratio made for a wider window); equalize never squeezes.
    @Test func aViewTooSmallKeepsItsRatiosOrTakesEqualShares() throws {
        var view = SplitView("mac-a")
        _ = try Self.split(&view, .sideBySide, "mac-b")
        view.drag([], to: 850, in: Self.room, minimum: Self.least, scale: 2)
        let wide = view.layout
        view.fit(in: Size(width: 200, height: 601), minimum: Self.least, scale: 2)
        #expect(view.layout == wide, "a view nothing fits changed its ratios")
        view.fit(in: Size(width: 400, height: 601), minimum: Self.least, scale: 2)
        #expect(try Self.ratio(view) == 0.5)
        var three = SplitView("mac-w")
        _ = try Self.split(&three, .sideBySide, "mac-x")
        _ = try Self.split(&three, .sideBySide, "mac-y")
        let small = Size(width: 300, height: 601)
        let before = three.layout
        three.equalize(in: small, minimum: Self.least, scale: 2)
        #expect(three.layout == before, "equalize made a pane under the minimum")
    }

    /// A view of more panes than its room has points for, restored: focus is moved off a pane laid out with no area. Thirty deep, not
    /// hundreds: a test thread's stack is 512 KB on macOS.
    @Test func focusLeavesAPaneWithNoArea() throws {
        var node = SplitLayout.Node.pane(session: "mac-0")
        for index in 1 ..< 30 {
            node = .split(axis: .sideBySide, ratio: 0.5, first: .pane(session: "mac-\(index)"), second: node)
        }
        let kept = SplitView.Kept(focused: "mac-0", layout: node)
        var view = try #require(SplitView.restore([kept], live: (0 ..< 30).map { "mac-\($0)" }).first)
        let size = Size(width: 40, height: 572)
        let deepest = try #require(view.layout.leaves.last)
        #expect(view.focused == deepest)
        #expect(view.frames(in: size, scale: 1).panes[deepest]?.width == 0)
        view.fit(in: size, minimum: Self.least, scale: 1)
        let width = view.frames(in: size, scale: 1).panes[view.focused]?.width ?? 0
        #expect(width >= 1, "focus rests on a pane \(width) pt wide")
    }

    /// A column of panes weighs as many as it holds along its own axis and one across it: what a view's least width is counted by.
    @Test func aLayoutWeighsItsPanesAlongAnAxis() throws {
        let grid = try Self.grid()
        #expect(grid.layout.weight(along: .sideBySide) == 2 && grid.layout.weight(along: .stacked) == 2)
        var row = SplitView("a")
        _ = try Self.split(&row, .sideBySide, "b")
        _ = try Self.split(&row, .stacked, "c")
        _ = try Self.split(&row, .sideBySide, "d")
        #expect(row.layout.weight(along: .sideBySide) == 3 && row.layout.weight(along: .stacked) == 2)
    }
}
