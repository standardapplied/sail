import SailWorkbench
import Testing

/// The strip's arithmetic at the window's least width (480 pt) and its usual one (1180 pt), with 3,
/// 8, 12 and 30 tabs: equal widths from 240 to 124 pt, then tabs at 124 pt run from the first one
/// asked, a step a tab; the selected tab shown once revealed; `+`, an empty stretch and, while
/// scrolling, the count always left; an edge fades only with tabs past it, the next tab under it.
@Suite(.timeLimit(.minutes(1))) struct TabRowTests {
    /// The strip in a window `window` wide: after the rail and the window's buttons (78 pt) to 8 pt
    /// short of the edge.
    static func strip(_ window: Double) -> Double {
        window - 78 - 8
    }

    static func row(_ tabs: Int, first: Int = 0, window: Double) -> TabRow {
        TabRow(tabs: tabs, width: strip(window), first: first)
    }

    /// What the strip leaves after `+`, less the count's room while it scrolls.
    static func leftOver(_ row: TabRow, window: Double) -> Double {
        strip(window) - row.add - TabRow.addSide - (row.scrolls ? row.countRoom : 0)
    }

    @Test(arguments: [480.0, 1180.0])
    func everySelectedTabIsShownOnceRevealedAndTheEndStaysFree(_ window: Double) {
        for tabs in [3, 8, 12, 30] {
            for first in [0, tabs / 2, tabs] {
                for selected in 0 ..< tabs {
                    let row = Self.row(tabs, first: first, window: window).revealing(selected)
                    #expect(row.shows(selected), "\(tabs) tabs in \(window) pt from \(first): tab \(selected) not shown")
                    #expect(row.width >= TabRow.narrowest && row.width <= TabRow.widest)
                    #expect(row.first >= 0 && row.first + row.shown <= tabs && row.shown >= 1)
                    #expect(Self.leftOver(row, window: window) >= TabRow.stretch - 1e-9, "\(tabs) tabs in \(window) pt leave no stretch")
                    #expect(row.start(of: row.first) == row.inset && row.inset >= 0)
                    #expect((row.start(of: row.first + row.shown - 1) ?? .infinity) + row.width <= row.room + 1e-9, "the last tab shown runs past the room")
                }
            }
        }
    }

    @Test func whatFitsAtEachWidth() {
        let three = Self.row(3, window: 1180), eight = Self.row(8, window: 1180), twelve = Self.row(12, window: 1180)
        #expect(three.shown == 3 && three.width == 240 && !three.scrolls)
        #expect(eight.shown == 8 && eight.width >= TabRow.narrowest && !eight.scrolls)
        #expect(twelve.width == 124 && twelve.shown == 7 && twelve.scrolls, "twelve tabs in 1180 pt: \(twelve.shown) of \(twelve.width) pt")
        #expect(Self.row(4, window: 480).shown == 1 && Self.row(4, window: 480).scrolls)
        #expect(Self.row(2, window: 480).shown == 2 && !Self.row(2, window: 480).scrolls)
        #expect(Self.row(30, window: 480).revealing(29).first == 29)
        #expect(Self.row(0, window: 480).shown == 0 && Self.row(0, window: 480).add == 0)
        #expect(three.add == three.room + TabRow.gap && twelve.add == twelve.room + TabRow.gap)
        #expect(three.margins.before == 0 && three.margins.after == 0 && Self.row(0, window: 480).margins.after == 0)
    }

    /// A step a tab: from the first tab to the second and third, the tabs keep their width and the
    /// selection is the row's caller's; past the end the row stays at the end, before the start at it.
    @Test func eachStepMovesTheShownTabsByOne() {
        let firsts = (0 ... 8).map { Self.row(12, first: $0, window: 1180).first }
        #expect(firsts == [0, 1, 2, 3, 4, 5, 5, 5, 5], "\(firsts)")
        #expect((0 ... 8).allSatisfy { Self.row(12, first: $0, window: 1180).width == TabRow.narrowest })
        #expect(Self.row(12, first: -3, window: 1180).first == 0)
        #expect(Self.row(12, first: 2, window: 1180).shows(2) && !Self.row(12, first: 2, window: 1180).shows(1))
    }

    @Test func anEdgeFadesOnlyWithTabsPastIt() {
        let start = Self.row(12, window: 1180), middle = Self.row(12, first: 2, window: 1180), end = Self.row(12, first: 99, window: 1180)
        #expect(!start.fadesBefore && start.fadesAfter)
        #expect(middle.fadesBefore && middle.fadesAfter)
        #expect(end.fadesBefore && !end.fadesAfter)
        #expect(!Self.row(3, window: 1180).fadesBefore && !Self.row(3, window: 1180).fadesAfter)
        #expect(Self.row(4, first: 2, window: 480).fadesAfter && Self.row(4, first: 2, window: 480).start(of: 3) != nil)
    }

    /// A step moves each edge of the tabs shown whole by one tab at most and one of them by one, a
    /// step back undoes it, from the start to the end and back, at every width.
    @Test(arguments: [480.0, 1180.0, 1600.0])
    func aStepMovesEachEdgeOneTabAndAStepBackUndoesIt(_ window: Double) {
        for tabs in [3, 8, 12, 30] {
            var row = Self.row(tabs, window: window)
            for _ in 0 ..< tabs {
                let next = row.stepped(1)
                guard next != row else { break }
                let leading = next.first - row.first, trailing = next.first + next.shown - row.first - row.shown
                #expect((0 ... 1).contains(leading) && (0 ... 1).contains(trailing) && leading + trailing > 0,
                        "\(tabs) tabs in \(window) pt: a step from \(row.first)+\(row.shown) to \(next.first)+\(next.shown)")
                #expect(next.stepped(-1) == row, "\(tabs) tabs in \(window) pt: a step back from \(next.first)+\(next.shown) lands on \(next.stepped(-1).first)")
                row = next
            }
            #expect(!row.fadesAfter, "\(tabs) tabs in \(window) pt: the steps stop before the end, at \(row.first)")
        }
    }

    /// Past a fading edge the next tab shows in the room the edge keeps, under the fade, and the tabs
    /// further on not at all.
    @Test func theNextTabShowsUnderTheFade() throws {
        for row in [Self.row(12, window: 1180), Self.row(12, first: 2, window: 1180), Self.row(12, first: 99, window: 1180)] {
            let last = row.first + row.shown - 1
            let shownEnd = try #require(row.start(of: last)) + row.width
            if row.fadesBefore {
                let before = try #require(row.start(of: row.first - 1), "from \(row.first) the tab before shows nothing")
                #expect(before < 0 && before + row.width <= row.inset - TabRow.gap + 1e-9 && row.inset >= TabRow.fade && row.margins.before == row.inset)
                #expect(row.start(of: row.first - 2) == nil)
            }
            if row.fadesAfter {
                let after = try #require(row.start(of: last + 1), "from \(row.first) the tab after shows nothing")
                #expect(after == shownEnd + TabRow.gap && row.room - shownEnd >= TabRow.fade && row.margins.after == row.room - shownEnd)
                #expect(row.start(of: last + 2) == nil)
            }
        }
    }

    /// T7: the count's room is 48 pt with no mark and 64 pt only while a tab that needs you is out of
    /// sight. The row is laid out at 48, and again at 64 only when that row hides the tab; the wider
    /// count only hides more, so the tab stays out of sight; the row laid out again from its own
    /// position is itself, so it settles; revealing any tab shows it whole and settles too, the tab
    /// that needs you anywhere, from every position, at the least window, CI's 1024 pt, 1100 pt
    /// (where the dot's 15 pt cost a tab between two fades) and 1180 pt.
    @Test(arguments: [480.0, 1024, 1100, 1180])
    func theCountWidensForItsDotOnlyWhileATabThatNeedsYouIsOutOfSight(_ window: Double) {
        let free = Self.strip(window) - TabRow.addSide - TabRow.stretch - 2 * TabRow.gap
        for tabs in [4, 12, 30] {
            for needing in 0 ..< tabs {
                for first in 0 ... tabs {
                    let plain = Self.row(tabs, first: first, window: window)
                    let row = TabRow(tabs: tabs, width: Self.strip(window), first: first, needing: [needing])
                    let name = "\(tabs) tabs in \(window) pt from \(first), tab \(needing) needing you"
                    #expect(!plain.scrolls || plain.room == free - 48, "\(name): with no dot the tabs' room is \(plain.room) pt, not the strip less a 48 pt count")
                    #expect(row.needsYouHidden == !plain.shows(needing), "\(name): the dot is \(row.needsYouHidden), the tab shown \(plain.shows(needing)) with no dot")
                    if row.needsYouHidden {
                        #expect(row.room == free - 64 && !row.shows(needing), "\(name): the dotted row's room is \(row.room) pt, the tab shown \(row.shows(needing))")
                    } else {
                        #expect((row.room, row.first, row.shown, row.inset) == (plain.room, plain.first, plain.shown, plain.inset), "\(name): with no dot the row is not the plain one")
                    }
                    #expect(TabRow(tabs: tabs, width: Self.strip(window), first: row.position, needing: [needing]) == row, "\(name): laid out again from \(row.position) the row moves")
                    for selected in 0 ..< tabs {
                        let revealed = row.revealing(selected)
                        #expect(revealed.shows(selected), "\(name): tab \(selected) revealed is not shown, \(revealed.first) + \(revealed.shown)")
                        #expect(TabRow(tabs: tabs, width: Self.strip(window), first: revealed.position, needing: [needing]) == revealed, "\(name): tab \(selected) revealed, the row moves again")
                    }
                }
            }
        }
    }

    /// The strip's rule for a mark: a tab starting or ceasing to need you leaves the row where it
    /// stood, and only a change of the count's room, as of the width, brings the selected tab back.
    /// From where any selection left the row, either end, a mark on any tab or one taken away that
    /// keeps the count's room keeps the selected tab shown, and one that changes it is followed by
    /// a reveal that shows it: at every strip width from 300 to 1999 pt, with 8, 12 and 30 tabs.
    @Test func aMarkThatMovesTheCountIsFollowedByARevealAndOneThatDoesNotHidesNothing() {
        for strip in stride(from: 300.0, through: 1999, by: 1) {
            for tabs in [8, 12, 30] {
                for start in [0, tabs] {
                    for selected in 0 ..< tabs {
                        let plain = TabRow(tabs: tabs, width: strip, first: start).revealing(selected)
                        for needing in 0 ..< tabs where !plain.shows(needing) {
                            let marked = TabRow(tabs: tabs, width: strip, first: plain.position, needing: [needing])
                            let named = "\(tabs) tabs in \(strip) pt from \(start), tab \(selected) selected, tab \(needing)"
                            Self.settles(marked, after: plain, selected: selected, named + " needing you")
                            Self.settles(TabRow(tabs: tabs, width: strip, first: marked.revealing(selected).position), after: marked.revealing(selected), selected: selected, named + " no longer needing you")
                        }
                    }
                }
            }
        }
    }

    /// `row`, laid out where `before` stood once a mark changed, shows `selected` as it is when the
    /// count's room is unchanged, and once revealed when the room changed.
    static func settles(_ row: TabRow, after before: TabRow, selected: Int, _ name: String) {
        let shown = row.countRoom == before.countRoom ? row : row.revealing(selected)
        #expect(shown.shows(selected), "\(name): the count's room \(before.countRoom) to \(row.countRoom) pt, tab \(selected) not shown, \(shown.first) + \(shown.shown)")
    }

    /// Revealing moves the row the least: a tab past the trailing edge comes in last, one past the
    /// leading edge first, one shown leaves the row as it is.
    @Test func revealingMovesTheRowTheLeast() {
        let start = Self.row(12, window: 1180)
        let nine = start.revealing(9)
        #expect(nine.shows(9) && nine.first + nine.shown - 1 == 9, "tab 9 revealed from the start: \(nine.first) + \(nine.shown)")
        #expect(start.revealing(11).first == 5 && start.revealing(3) == start && start.revealing(nil) == start)
        let end = Self.row(12, first: 99, window: 1180)
        #expect(end.revealing(2).first == 2 && end.revealing(0).first == 0)
    }
}
