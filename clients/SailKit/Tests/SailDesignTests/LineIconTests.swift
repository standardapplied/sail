import Foundation
import SailDesign
import Testing

/// The icons are the design's SVGs, point for point, inside their 24-unit box.
@Suite struct LineIconTests {
    @Test func everyIconStaysInItsBox() {
        for icon in LineIcon.allCases {
            #expect(!icon.strokes.isEmpty, "\(icon) draws nothing")
            for stroke in icon.strokes {
                let points: [LineIcon.Point] = switch stroke {
                case let .lines(points, _): points
                case let .circle(centre, radius), let .arc(centre, radius, _, _), let .dot(centre, radius):
                    [LineIcon.Point(centre.x - radius, centre.y - radius), LineIcon.Point(centre.x + radius, centre.y + radius)]
                case let .block(origin, side, _): [origin, LineIcon.Point(origin.x + side, origin.y + side)]
                }
                #expect(points.allSatisfy { (0 ... LineIcon.side).contains($0.x) && (0 ... LineIcon.side).contains($0.y) }, "\(icon) leaves its box")
            }
        }
    }

    /// The SVG paths, as `workspaces-mockup.html` writes them.
    @Test func theIconsAreTheMockups() {
        #expect(LineIcon.hammer.strokes == [
            .lines([.init(14.5, 4.5), .init(19.5, 9.5), .init(17, 12), .init(12, 7)], closed: true),
            .lines([.init(12, 7), .init(4, 15), .init(7, 18), .init(15, 10)], closed: false),
        ])
        #expect(LineIcon.refresh.strokes.first == .arc(.init(12, 12), radius: 8.5, from: 0, to: 314.04))
        #expect(LineIcon.refresh.strokes.last == .lines([.init(20.5, 4), .init(20.5, 8.5), .init(16, 8.5)], closed: false))
        #expect(LineIcon.more.strokes == [.dot(.init(5.5, 12), radius: 1.2), .dot(.init(12, 12), radius: 1.2), .dot(.init(18.5, 12), radius: 1.2)])
        #expect(LineIcon.width == 1.75 && LineIcon.side == 24)
    }

    /// This Mac's `i-house` as its three paths, and `i-folder`
    /// (`M3.5 6.5a1.5 1.5 0 0 1 1.5-1.5h4l2 2h8a1.5 1.5 0 0 1 1.5 1.5v9A1.5 1.5 0 0 1 19 19H5a1.5 1.5 0 0 1-1.5-1.5z`) as one
    /// outline: each stroke starts where the one before it ends, the last where the first starts.
    @Test func thisMacsHouseAndFolderAreTheDesigns() {
        #expect(LineIcon.house.strokes == [
            Self.line((4, 11.2), (12, 4.5), (20, 11.2)), Self.line((6.2, 9.5), (6.2, 19.5), (17.8, 19.5), (17.8, 9.5)),
            Self.line((10.2, 19.5), (10.2, 14.3), (13.8, 14.3), (13.8, 19.5)),
        ])
        let ends = LineIcon.folder.strokes.map { stroke -> (LineIcon.Point, LineIcon.Point) in
            switch stroke {
            case let .arc(centre, radius, from, to):
                let at = { (angle: Double) in LineIcon.Point(centre.x + radius * cos(angle * .pi / 180), centre.y + radius * sin(angle * .pi / 180)) }
                return (at(from), at(to))
            case let .lines(points, _): return (points[0], points[points.count - 1])
            default: return (LineIcon.Point(-1, -1), LineIcon.Point(-1, -1))
            }
        }
        #expect(ends.count == 8 && ends.first.map { abs($0.0.x - 3.5) < 0.01 && abs($0.0.y - 6.5) < 0.01 } == true, "\(ends)")
        for (index, end) in ends.enumerated() {
            let next = ends[(index + 1) % ends.count].0
            #expect(abs(end.1.x - next.x) < 0.01 && abs(end.1.y - next.y) < 0.01, "stroke \(index) ends at \(end.1), the next starts at \(next)")
        }
    }

    /// Up One Level is Mast's arrow (Lucide's `arrow-up`: `m5 12 7-7 7 7` and `M12 19V5`), the same
    /// either way round.
    @Test func upOneLevelIsMastsArrow() {
        #expect(LineIcon.up.strokes == [Self.line((5, 12), (12, 5), (19, 12)), Self.line((12, 5), (12, 19))] && !LineIcon.up.mirrors)
    }

    /// Files' `i-side`: the window, its panel's edge and three ticks; the band's sidebar toggle, the
    /// same window with its panel's edge at the leading side; both drawn mirrored right to left, as
    /// the shut disclosure and Back are, and no other icon.
    @Test func filesIsTheDesignsSideAndMirrors() {
        #expect(LineIcon.panel.strokes.suffix(4) == [
            Self.line((14.5, 4.5), (14.5, 19.5)), Self.line((16.6, 8), (18.2, 8)), Self.line((16.6, 10.6), (18.2, 10.6)), Self.line((16.6, 13.2), (18.2, 13.2)),
        ])
        #expect(LineIcon.sidebar.strokes.prefix(8) == LineIcon.panel.strokes.prefix(8) && LineIcon.sidebar.strokes.last == Self.line((9.5, 4.5), (9.5, 19.5)))
        #expect(LineIcon.allCases.filter(\.mirrors) == [.right, .back, .panel, .sidebar])
    }

    /// Back is the shut disclosure turned to point against the line: the same chevron, its point at the other side of the box's
    /// middle.
    @Test func backIsTheDisclosureTurnedBack() {
        #expect(LineIcon.back.strokes == [Self.line((15, 6), (9, 12), (15, 18))])
        guard case let .lines(back, _)? = LineIcon.back.strokes.first, case let .lines(right, _)? = LineIcon.right.strokes.first else {
            Issue.record("a chevron is not one line")
            return
        }
        #expect(zip(back, right).allSatisfy { $0.x == 24 - $1.x && $0.y == $1.y })
    }

    /// The cloud's outline (`M7 18.5h10.2a4.3 4.3 0 0 0 .7-8.5 6 6 0 0 0-11.5 1.3A3.6 3.6 0 0 0 7 18.5z`)
    /// drawn as its arcs, clockwise from the bottom left, each meeting the next where the path does.
    @Test func theCloudIsOneOutline() {
        var ends: [(LineIcon.Point, LineIcon.Point)] = []
        for stroke in LineIcon.cloudOff.strokes {
            switch stroke {
            case let .arc(centre, radius, from, to):
                let at = { (angle: Double) in LineIcon.Point(centre.x + radius * cos(angle * .pi / 180), centre.y + radius * sin(angle * .pi / 180)) }
                ends.append((at(from), at(to)))
            case let .lines(points, _): ends.append((points[0], points[points.count - 1]))
            default: Issue.record("the cloud draws \(stroke)")
            }
        }
        let path = [(7.0, 18.5), (6.4, 11.3), (17.9, 10.0), (17.2, 18.5), (7.0, 18.5)]
        for (index, (start, end)) in ends.prefix(4).enumerated() {
            #expect(abs(start.x - path[index].0) < 0.05 && abs(start.y - path[index].1) < 0.05, "stroke \(index) starts at \(start)")
            #expect(abs(end.x - path[index + 1].0) < 0.05 && abs(end.y - path[index + 1].1) < 0.05, "stroke \(index) ends at \(end)")
        }
        #expect(LineIcon.cloudOff.strokes.last == .lines([.init(4, 4), .init(20, 20)], closed: false))
    }

    /// A chat's glyph is one bubble closed on itself, its tail at the foot of its side; a terminal's
    /// tab keeps the terminal already drawn, a box and its prompt.
    @Test func aChatsGlyphIsOneBubbleWithItsTail() {
        let chat = LineIcon.chat.strokes
        #expect(Self.isOneLine(chat[...], closed: true), "\(Self.ends(chat))")
        #expect(chat.contains(Self.line((18, 16.5), (8, 16.5), (3.5, 20), (3.5, 7))) && !LineIcon.chat.mirrors)
        #expect(LineIcon.terminal.strokes.suffix(2) == [Self.line((7.5, 9.5), (10.5, 12), (7.5, 14.5)), Self.line((12.5, 15), (16.5, 15))])
    }

    /// The rail's Sessions icon, a chat before a terminal: the bubble whole, the terminal's
    /// prompt beside it. The terminal behind is one open line that ends clear of the bubble, by
    /// more than the line is wide, so the two never run into each other.
    @Test func theRailsSessionsIsAChatBeforeATerminal() {
        let both = LineIcon.chatOverTerminal.strokes, terminal = both.prefix(7), chat = both.dropFirst(7).prefix(6)
        #expect(Self.isOneLine(terminal, closed: false) && Self.isOneLine(chat, closed: true), "\(Self.ends(both))")
        #expect(both.last == Self.line((5.5, 7), (8, 9.5), (5.5, 12)))
        let open = Self.ends(Array(terminal))
        #expect(open.first.map { 10.5 - $0.0.x > LineIcon.width } == true && open.last.map { 10 - $0.1.y > LineIcon.width } == true, "\(open)")
    }

    /// Where each stroke of an outline starts and where it ends.
    static func ends(_ strokes: [LineIcon.Stroke]) -> [(LineIcon.Point, LineIcon.Point)] {
        strokes.map { stroke in
            switch stroke {
            case let .arc(centre, radius, from, to):
                let at = { (angle: Double) in LineIcon.Point(centre.x + radius * cos(angle * .pi / 180), centre.y + radius * sin(angle * .pi / 180)) }
                return (at(from), at(to))
            case let .lines(points, _): return (points[0], points[points.count - 1])
            case let .circle(centre, _), let .dot(centre, _): return (centre, centre)
            case let .block(origin, _, _): return (origin, origin)
            }
        }
    }

    /// Whether `strokes` are one line: each starts where the one before it ends and, `closed`, the
    /// last ends where the first starts.
    static func isOneLine(_ strokes: ArraySlice<LineIcon.Stroke>, closed: Bool) -> Bool {
        let ends = ends(Array(strokes))
        func meet(_ a: LineIcon.Point, _ b: LineIcon.Point) -> Bool {
            abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01
        }
        guard let first = ends.first, let last = ends.last else { return false }
        return zip(ends, ends.dropFirst()).allSatisfy { meet($0.0.1, $0.1.0) } && (!closed || meet(last.1, first.0))
    }

    static func line(_ points: (Double, Double)..., closed: Bool = false) -> LineIcon.Stroke {
        .lines(points.map { LineIcon.Point($0.0, $0.1) }, closed: closed)
    }

    /// The rest of the mockup's `IC` table, path for path.
    @Test func theOtherIconsAreTheMockupsToo() {
        let ring = LineIcon.Stroke.circle(.init(12, 12), radius: 9)
        #expect(LineIcon.plus.strokes == [Self.line((12, 5), (12, 19)), Self.line((5, 12), (19, 12))])
        #expect(LineIcon.box.strokes == [
            Self.line((12, 2.8), (20.2, 7.4), (20.2, 16.6), (12, 21.2), (3.8, 16.6), (3.8, 7.4), closed: true),
            Self.line((3.8, 7.4), (12, 12), (20.2, 7.4)), Self.line((12, 12), (12, 21.2)),
        ])
        #expect(LineIcon.layers.strokes == [
            Self.line((12, 3.5), (20.5, 8.1), (12, 12.7), (3.5, 8.1), closed: true), Self.line((3.5, 12), (12, 16.6), (20.5, 12)),
            Self.line((3.5, 15.9), (12, 20.5), (20.5, 15.9)),
        ])
        #expect(LineIcon.info.strokes == [ring, Self.line((12, 11), (12, 16.5)), Self.line((12, 7.6), (12, 7.7))])
        #expect(LineIcon.warning.strokes == [Self.line((12, 3.8), (21, 19.5), (3, 19.5), closed: true), Self.line((12, 10), (12, 14.2)), Self.line((12, 17), (12, 17.1))])
        #expect(LineIcon.error.strokes == [ring, Self.line((12, 7.5), (12, 13)), Self.line((12, 16.2), (12, 16.3))])
    }

    /// New session's Shell tile, as `first-impressions-mockup.html`'s `term` draws it: the terminal's
    /// rounded box (2.5 corners), clockwise from its top edge, each stroke meeting the next, then its
    /// prompt and cursor.
    @Test func theTerminalIsTheFirstImpressionsMockups() {
        #expect(LineIcon.terminal.strokes == [
            Self.line((5.5, 4.5), (18.5, 4.5)), .arc(.init(18.5, 7), radius: 2.5, from: -90, to: 0),
            Self.line((21, 7), (21, 17)), .arc(.init(18.5, 17), radius: 2.5, from: 0, to: 90),
            Self.line((18.5, 19.5), (5.5, 19.5)), .arc(.init(5.5, 17), radius: 2.5, from: 90, to: 180),
            Self.line((3, 17), (3, 7)), .arc(.init(5.5, 7), radius: 2.5, from: 180, to: 270),
            Self.line((7.5, 9.5), (10.5, 12), (7.5, 14.5)), Self.line((12.5, 15), (16.5, 15)),
        ])
    }

    /// The welcome's icons, as `first-impressions-mockup.html`'s `IC` writes them: the cloud's
    /// outline (`M7 18.5h10.5a4 4 0 0 0 .6-7.95A6 6 0 0 0 6.6 9.6 4.5 4.5 0 0 0 7 18.5z`) as its
    /// arcs, clockwise from the bottom left, each meeting the next where the path does; the check.
    @Test func theWelcomesIconsAreTheFirstImpressionsPages() {
        var ends: [(LineIcon.Point, LineIcon.Point)] = []
        for stroke in LineIcon.cloud.strokes {
            switch stroke {
            case let .arc(centre, radius, from, to):
                let at = { (angle: Double) in LineIcon.Point(centre.x + radius * cos(angle * .pi / 180), centre.y + radius * sin(angle * .pi / 180)) }
                ends.append((at(from), at(to)))
            case let .lines(points, _): ends.append((points[0], points[points.count - 1]))
            default: Issue.record("the cloud draws \(stroke)")
            }
        }
        let path = [(7.0, 18.5), (17.5, 18.5), (7.0, 18.5), (6.6, 9.6), (18.1, 10.55), (17.5, 18.5)]
        let wanted = [(path[0], path[1]), (path[2], path[3]), (path[3], path[4]), (path[4], path[5])]
        #expect(ends.count == wanted.count)
        for (index, ((start, end), (from, to))) in zip(ends, wanted).enumerated() {
            #expect(abs(start.x - from.0) < 0.05 && abs(start.y - from.1) < 0.05, "stroke \(index) starts at \(start)")
            #expect(abs(end.x - to.0) < 0.05 && abs(end.y - to.1) < 0.05, "stroke \(index) ends at \(end)")
        }
        #expect(LineIcon.check.strokes == [Self.line((5, 12.5), (9.5, 17), (19, 7.5))])
        #expect(LineIcon.fingerprint.strokes.first == Self.line((12, 11.5), (12, 15.5)) && LineIcon.fingerprint.strokes.count == 8)
    }

    /// The account's Sign Out, as the first impressions page's `out` (`M14 4.5h4.5v15H14M10 8l-4 4
    /// 4 4M6 12h9.5`): the door's frame, the arrow's head, its shaft.
    @Test func signOutIsTheFirstImpressionsPages() {
        #expect(LineIcon.out.strokes == [Self.line((14, 4.5), (18.5, 4.5), (18.5, 19.5), (14, 19.5)), Self.line((10, 8), (6, 12), (10, 16)), Self.line((6, 12), (15.5, 12))])
    }

    /// A file's mark on its chip: one sheet, its outline closed stroke to stroke from the top left
    /// corner round, the top right corner cut by the fold, which is drawn inside it. It is not
    /// ``LineIcon/copy``, which says an action.
    @Test func aFileIsOneSheetWithItsCornerFolded() {
        #expect(LineIcon.file.strokes == [
            .arc(.init(7, 5.5), radius: 2, from: 180, to: 270), Self.line((7, 3.5), (13.5, 3.5), (19, 9), (19, 18.5)), .arc(.init(17, 18.5), radius: 2, from: 0, to: 90),
            Self.line((17, 20.5), (7, 20.5)), .arc(.init(7, 18.5), radius: 2, from: 90, to: 180), Self.line((5, 18.5), (5, 5.5)), Self.line((13.5, 3.5), (13.5, 9), (19, 9)),
        ])
        #expect(LineIcon.file.strokes != LineIcon.copy.strokes && !LineIcon.file.mirrors)
    }

    /// A folder's disclosure, as the files mockup's `right` and `down` draw it: shut, then open.
    @Test func theDisclosureIsTheFilesMockups() {
        #expect(LineIcon.right.strokes == [Self.line((9, 6), (15, 12), (9, 18))])
        #expect(LineIcon.down.strokes == [Self.line((6, 9), (12, 15), (18, 9))])
    }

    /// A channel's members: two people, each head a whole circle, the one behind up and to the
    /// side with only its right shoulder showing, each shoulder one line. At least the line's width
    /// of air between the heads, between each head and its shoulders, and between the head in
    /// front and the shoulder behind it; each straight line where a button's 14 pt mark draws it
    /// crisp, within a quarter pixel of a pixel's middle at one pixel a point and of a pixel's
    /// edge at two.
    @Test func thePeopleIconIsTwoPeopleOneBehind() throws {
        let strokes = LineIcon.people.strokes
        let front = LineIcon.Point(7.75, 10), behind = LineIcon.Point(17.25, 8), head = 3.0
        #expect(strokes == [
            .circle(front, radius: head), .circle(behind, radius: head),
            Self.line((2.5, 20.5), (2.5, 20)), .arc(.init(6, 20), radius: 3.5, from: 180, to: 270), Self.line((6, 16.5), (9.5, 16.5)),
            .arc(.init(9.5, 20), radius: 3.5, from: -90, to: 0), Self.line((13, 20), (13, 20.5)),
            Self.line((14.5, 14.5), (18, 14.5)), .arc(.init(18, 18), radius: 3.5, from: -90, to: 0), Self.line((21.5, 18), (21.5, 20.5)),
        ])
        #expect(Self.isOneLine(strokes[2 ..< 7], closed: false) && Self.isOneLine(strokes[7...], closed: false) && !LineIcon.people.mirrors, "\(Self.ends(strokes))")
        let width = LineIcon.width
        func apart(_ a: LineIcon.Point, _ b: LineIcon.Point) -> Double {
            ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
        }
        #expect(apart(front, behind) - 2 * head - width >= width, "the heads are \(apart(front, behind) - 2 * head - width) apart")
        #expect(16.5 - (front.y + head) - width >= width && 14.5 - (behind.y + head) - width >= width, "a head is too near its shoulders")
        #expect(apart(LineIcon.Point(14.5, 14.5), front) - head - width >= width, "the shoulder behind runs into the head in front")
        let lines = strokes.compactMap { stroke -> [LineIcon.Point]? in if case let .lines(points, _) = stroke { points } else { nil } }
        let mark = 14.0 / LineIcon.side
        for line in lines {
            let along = line[0].x == line[1].x ? line[0].x : line[0].y
            for (scale, offset) in [(1.0, 0.5), (2.0, 0.0)] {
                let pixels = along * mark * scale - offset
                #expect(abs(pixels - pixels.rounded()) <= 0.25 + 1e-9, "\(line) at \(scale)x is \(pixels + offset) px")
            }
        }
    }

    /// The inbox: a tray, its outline one line closed on itself from the foot of its left wall round,
    /// and the shelf across it from wall to wall, dipping to a notch in its middle and clear of the
    /// foot by more than the line's width; every line across or up on a pixel's middle in the
    /// sidebar's 15 pt mark at one pixel a point, and on whole pixels at two. Not the cardboard
    /// ``LineIcon/box``, and the same either way round.
    @Test func theInboxIsATrayWithItsNotchedShelf() throws {
        let strokes = LineIcon.inbox.strokes
        try #require(strokes.count == 5, "\(Self.ends(strokes))")
        #expect(Self.isOneLine(strokes[0 ..< 4], closed: true), "\(Self.ends(strokes))")
        guard case let .lines(shelf, _) = strokes[4] else {
            Issue.record("the shelf is \(strokes[4])")
            return
        }
        #expect(shelf.first == LineIcon.Point(4, 12) && shelf.last == LineIcon.Point(20, 12) && shelf.map(\.x) == shelf.map(\.x).sorted())
        let notch = shelf.map(\.y).max() ?? 0
        #expect(notch > 12 && 20 - notch - LineIcon.width >= LineIcon.width, "the notch is \(20 - notch - LineIcon.width) clear of the foot")
        let mark = 15.0 / LineIcon.side
        let lines = strokes.compactMap { stroke -> [LineIcon.Point]? in if case let .lines(points, _) = stroke { points } else { nil } }
        for line in lines {
            for (a, b) in zip(line, line.dropFirst()) where a.x == b.x || a.y == b.y {
                let along = a.x == b.x ? a.x : a.y
                for (scale, offset) in [(1.0, 0.5), (2.0, 0.0)] {
                    let pixels = along * mark * scale - offset
                    #expect(abs(pixels - pixels.rounded()) < 1e-6, "\(a) to \(b) at \(scale)x is \(pixels + offset) px")
                }
            }
        }
        #expect(strokes != LineIcon.box.strokes && !LineIcon.inbox.mirrors)
    }

    /// Stop is the design's `i-stop` (`rect x=7 y=7 width=10 height=10 rx=1.5`), filled; the same
    /// either way round.
    @Test func stopIsTheDesignsSquareFilled() {
        #expect(LineIcon.stop.strokes == [.block(.init(7, 7), side: 10, corner: 1.5)] && !LineIcon.stop.mirrors)
    }
}
