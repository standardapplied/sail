/// The design's own line icons, as its SVGs draw them: strokes in a 24-unit box, y down, 1.75 wide
/// with round caps and joins (the ⋯ is three filled dots, Stop a filled square). Drawn by the app, so every icon a control
/// shows is the design's, not a system symbol.
public enum LineIcon: String, CaseIterable, Sendable {
    case refresh, hammer, plus, more, info, warning, error, box, layers, cloudOff, close
    /// The welcome's: the control plane's chip, a passkey's Touch ID, a passkey made; New session's chosen row.
    case cloud, fingerprint, check
    /// The account's Sign Out.
    case out
    /// A folder's disclosure: shut (pointing along the line, mirrored right to left) and open.
    case right, down
    /// Back to where one came from, a thread's conversation from the pane that took its place: the
    /// shut disclosure turned to point against the line, mirrored right to left.
    case back
    /// A terminal: the rail's Terminals, a thread's Terminal.
    case terminal
    /// The bar's Files button: a window with its panel at the trailing side (SF's `sidebar.right`,
    /// the design's `i-side`), mirrored right to left.
    case panel
    /// A folder.
    case folder
    /// The files panel's Up One Level and the composer's Send.
    case up
    /// The composer's Stop: the design's `i-stop`, filled.
    case stop
    /// A banner's Copy after its command: a sheet over another, as Lucide's `copy` draws it.
    case copy
    /// A chat's tab, where a terminal's tab shows ``terminal``.
    case chat
    /// A file that is no image, on its chip: a sheet with its corner folded, as Lucide's `file`
    /// draws it.
    case file
    /// A channel's members, on its header's button: two people, one before the other and one
    /// behind, up and to its side, each head whole and only the right shoulder of the one behind
    /// showing; every straight line where a button's 14 pt mark draws it crisp.
    case people
    /// A restricted thread, after its title: a padlock shut, a round-cornered body under an arched
    /// shackle over its middle; every straight line on an odd number of sevenths of six units, so a
    /// 14 pt mark draws each crisp, on a pixel's middle at one pixel a point and on whole pixels at two.
    case lock
    /// The inbox, the rail's Inbox: a tray, its sides sloping out from its top to its
    /// walls, its foot's corners round, and the shelf across it at the walls' tops dipping to a notch
    /// in its middle; every line across or up an odd number of 0.8 units into the box, so the
    /// sidebar's 15 pt mark draws each crisp, on a pixel's middle at one pixel a point and on whole
    /// pixels at two.
    case inbox
    /// The window band's sidebar toggle: a window with its panel at the leading side (SF's
    /// `sidebar.left`), mirrored right to left.
    case sidebar
    /// The band's place line, which ⌘K turns into the jump field: a lens and its handle.
    case search
    /// A channel, where the jump field lists one: the hash its name follows.
    case channel
    /// A thread's Terminal drawer taking the whole canvas, and given back its place: two corners drawn out along the diagonal, as
    /// Lucide's `maximize-2`, and drawn in, as its `minimize-2`.
    case expand, collapse
    /// The Company Rail's Configure: three rules, each with its knob, as a mixer's sliders.
    case sliders
    /// The rail's Home: a house, its roof a peak over its walls and a door in its middle.
    case home
    /// The phone's menu button: two rules, the upper the longer, both from the leading edge, as a staircase.
    case menu
    /// The side panel's New Thread: a sheet and the pen writing on it.
    case compose
    /// What runs in a terminal, its row's glyph (``ProgramMark``): the terminal's own frame holding the program's sign, so every
    /// mark weighs as the terminal does. Neutral signs in the one ink, never a vendor's logo: the coding agents by two letters of
    /// their names, as the periodic table names an element (Claude Code `Cl`, Codex `Cx`, Antigravity `Ag`); an editor by lines
    /// of text; a multiplexer (tmux) by its panes; a remote shell (ssh) by the arrow out of the box; a language's
    /// runtime by braces; git by a commit on its line.
    case claudeCode, codex, antigravity, editor, multiplexer, remote, runtime, commit
    /// The composer's formatting row, as Lucide draws each: a B, a slanted I and an S struck through for strong, stressed and
    /// struck words; two links of a chain; three rules after their numbers, and after their dots, for the two lists; a bar
    /// beside rules for a quote; two angle brackets for code, and the same in a box for a block of it.
    case bold, italic, strikethrough, link, numberedList, bulletedList, quote, code, codeBlock

    public static let side = 24.0, width = 1.75

    /// It points along the line or shows a side, so right to left it is drawn mirrored.
    public var mirrors: Bool {
        self == .right || self == .back || self == .panel || self == .sidebar
    }

    public struct Point: Equatable, Sendable {
        public let x: Double, y: Double

        public init(_ x: Double, _ y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// One stroke: a polyline (closed or not), a circle, an arc whose angle grows from `from` to `to`
    /// degrees (clockwise on screen, y down), a filled dot, or a square from its top left corner with
    /// round corners, filled and outlined by the line as the design's `rect` would be.
    public enum Stroke: Equatable, Sendable {
        case lines([Point], closed: Bool)
        case circle(Point, radius: Double)
        case arc(Point, radius: Double, from: Double, to: Double)
        case dot(Point, radius: Double)
        case block(Point, side: Double, corner: Double)
    }

    public var strokes: [Stroke] {
        func line(_ points: (Double, Double)..., closed: Bool = false) -> Stroke {
            .lines(points.map { Point($0.0, $0.1) }, closed: closed)
        }
        switch self {
        case .refresh: return [.arc(Point(12, 12), radius: 8.5, from: 0, to: 314.04), line((20.5, 4), (20.5, 8.5), (16, 8.5))]
        case .hammer: return [line((14.5, 4.5), (19.5, 9.5), (17, 12), (12, 7), closed: true), line((12, 7), (4, 15), (7, 18), (15, 10))]
        case .plus: return [line((12, 5), (12, 19)), line((5, 12), (19, 12))]
        case .up: return [line((5, 12), (12, 5), (19, 12)), line((12, 5), (12, 19))]
        case .close: return [line((7, 7), (17, 17)), line((17, 7), (7, 17))]
        case .box:
            return [
                line((12, 2.8), (20.2, 7.4), (20.2, 16.6), (12, 21.2), (3.8, 16.6), (3.8, 7.4), closed: true), line((3.8, 7.4), (12, 12), (20.2, 7.4)),
                line((12, 12), (12, 21.2)),
            ]
        case .layers:
            return [
                line((12, 3.5), (20.5, 8.1), (12, 12.7), (3.5, 8.1), closed: true), line((3.5, 12), (12, 16.6), (20.5, 12)),
                line((3.5, 15.9), (12, 20.5), (20.5, 15.9)),
            ]
        case .info: return [.circle(Point(12, 12), radius: 9), line((12, 11), (12, 16.5)), line((12, 7.6), (12, 7.7))]
        case .warning: return [line((12, 3.8), (21, 19.5), (3, 19.5), closed: true), line((12, 10), (12, 14.2)), line((12, 17), (12, 17.1))]
        case .error: return [.circle(Point(12, 12), radius: 9), line((12, 7.5), (12, 13)), line((12, 16.2), (12, 16.3))]
        case .cloudOff:
            return [
                .arc(Point(6.7, 14.9), radius: 3.61, from: 85.2, to: 265.2), .arc(Point(12.33, 12.23), radius: 6, from: -171.1, to: -21.8),
                .arc(Point(17, 14.2), radius: 4.3, from: -77.9, to: 87.3), line((17.2, 18.5), (7, 18.5)), line((4, 4), (20, 20)),
            ]
        case .cloud:
            return [
                line((7, 18.5), (17.5, 18.5)), .arc(Point(7.44, 14.02), radius: 4.5, from: 95.6, to: 259.3),
                .arc(Point(12.21, 11.72), radius: 6, from: -159.3, to: -11.2), .arc(Point(17.47, 14.5), radius: 4, from: -80.9, to: 89.6),
            ]
        case .fingerprint:
            return [
                line((12, 11.5), (12, 15.5)), .arc(Point(11.9, 11.44), radius: 3.6, from: -156.5, to: 1),
                line((15.5, 11.5), (15.5, 13.7), (15.44, 14.77), (15.23, 15.82), (14.88, 16.84), (14.4, 17.8)),
                line((8.4, 13.4), (8.29, 15.1), (7.97, 16.5), (7.47, 17.67), (6.8, 18.7)),
                .arc(Point(12, 12.21), radius: 7.4, from: -149.9, to: -1.6), line((19.4, 12), (19.4, 13.6)), line((4.6, 12.6), (4.6, 13.8)),
                line((17.2, 18.6), (17.61, 17.82), (17.95, 16.97), (18.21, 16.1), (18.4, 15.2)),
            ]
        case .out: return [line((14, 4.5), (18.5, 4.5), (18.5, 19.5), (14, 19.5)), line((10, 8), (6, 12), (10, 16)), line((6, 12), (15.5, 12))]
        case .check: return [line((5, 12.5), (9.5, 17), (19, 7.5))]
        case .right: return [line((9, 6), (15, 12), (9, 18))]
        case .down: return [line((6, 9), (12, 15), (18, 9))]
        case .back: return [line((15, 6), (9, 12), (15, 18))]
        case .more: return [.dot(Point(5.5, 12), radius: 1.2), .dot(Point(12, 12), radius: 1.2), .dot(Point(18.5, 12), radius: 1.2)]
        case .terminal: return Self.framed([line((7.5, 9.5), (10.5, 12), (7.5, 14.5)), line((12.5, 15), (16.5, 15))])
        case .panel: return Self.box(3.5, 4.5, 17, 15, corner: 2.5) + [line((14.5, 4.5), (14.5, 19.5)), line((16.6, 8), (18.2, 8)), line((16.6, 10.6), (18.2, 10.6)), line((16.6, 13.2), (18.2, 13.2))]
        case .stop: return [.block(Point(7, 7), side: 10, corner: 1.5)]
        case .copy:
            return Self.box(9, 9, 11.5, 11.5, corner: 2) + [
                .arc(Point(5.5, 13), radius: 2, from: 90, to: 180), line((3.5, 13), (3.5, 5.5)), .arc(Point(5.5, 5.5), radius: 2, from: 180, to: 270),
                line((5.5, 3.5), (13, 3.5)), .arc(Point(13, 5.5), radius: 2, from: -90, to: 0),
            ]
        case .chat:
            return [
                line((6, 4.5), (18, 4.5)), .arc(Point(18, 7), radius: 2.5, from: -90, to: 0), line((20.5, 7), (20.5, 14)), .arc(Point(18, 14), radius: 2.5, from: 0, to: 90),
                line((18, 16.5), (8, 16.5), (3.5, 20), (3.5, 7)), .arc(Point(6, 7), radius: 2.5, from: 180, to: 270),
            ]
        case .file:
            return [
                .arc(Point(7, 5.5), radius: 2, from: 180, to: 270), line((7, 3.5), (13.5, 3.5), (19, 9), (19, 18.5)), .arc(Point(17, 18.5), radius: 2, from: 0, to: 90),
                line((17, 20.5), (7, 20.5)), .arc(Point(7, 18.5), radius: 2, from: 90, to: 180), line((5, 18.5), (5, 5.5)), line((13.5, 3.5), (13.5, 9), (19, 9)),
            ]
        case .folder:
            return [
                .arc(Point(5, 6.5), radius: 1.5, from: 180, to: 270), line((5, 5), (9, 5), (11, 7), (19, 7)), .arc(Point(19, 8.5), radius: 1.5, from: -90, to: 0),
                line((20.5, 8.5), (20.5, 17.5)), .arc(Point(19, 17.5), radius: 1.5, from: 0, to: 90), line((19, 19), (5, 19)),
                .arc(Point(5, 17.5), radius: 1.5, from: 90, to: 180), line((3.5, 17.5), (3.5, 6.5)),
            ]
        case .lock:
            return Self.box(30.0 / 7, 78.0 / 7, 108.0 / 7, 60.0 / 7, corner: 2) + [
                line((54.0 / 7, 78.0 / 7), (54.0 / 7, 54.0 / 7)), .arc(Point(12, 54.0 / 7), radius: 30.0 / 7, from: 180, to: 360), line((114.0 / 7, 54.0 / 7), (114.0 / 7, 78.0 / 7)),
            ]
        case .inbox:
            return [
                line((4, 18), (4, 12), (7.2, 4), (16.8, 4), (20, 12), (20, 18)), .arc(Point(18, 18), radius: 2, from: 0, to: 90), line((18, 20), (6, 20)),
                .arc(Point(6, 18), radius: 2, from: 90, to: 180), line((4, 12), (8, 12), (9.6, 15.2), (14.4, 15.2), (16, 12), (20, 12)),
            ]
        case .sidebar: return Self.box(3.5, 4.5, 17, 15, corner: 2.5) + [line((9.5, 4.5), (9.5, 19.5))]
        case .search: return [.circle(Point(10.5, 10.5), radius: 6.5), line((15.25, 15.25), (20, 20))]
        case .channel: return [line((10, 4), (8, 20)), line((16, 4), (14, 20)), line((4.5, 9), (20, 9)), line((4, 15), (19.5, 15))]
        case .expand: return [line((15, 4), (20, 4), (20, 9)), line((9, 20), (4, 20), (4, 15)), line((20, 4), (14, 10)), line((4, 20), (10, 14))]
        case .collapse: return [line((5, 14), (10, 14), (10, 19)), line((19, 10), (14, 10), (14, 5)), line((14, 10), (20, 4)), line((4, 20), (10, 14))]
        case .sliders:
            return [
                line((4, 6), (7, 6)), .circle(Point(9, 6), radius: 2), line((11, 6), (20, 6)),
                line((4, 12), (13, 12)), .circle(Point(15, 12), radius: 2), line((17, 12), (20, 12)),
                line((4, 18), (5, 18)), .circle(Point(7, 18), radius: 2), line((9, 18), (20, 18)),
            ]
        case .menu: return [line((4, 9), (20, 9)), line((4, 15), (14, 15))]
        case .home: return [line((3.5, 11), (12, 4), (20.5, 11)), line((6, 9), (6, 20), (18, 20), (18, 9)), line((10, 20), (10, 14.5), (14, 14.5), (14, 20))]
        case .compose:
            return Self.box(4, 6, 13, 14, corner: 2.5).filter { $0 != .lines([Point(6.5, 6), Point(14.5, 6)], closed: false) }
                + [line((6.5, 6), (10, 6)), line((19, 4.5), (11.5, 12), (10.5, 14.5), (13, 13.5), (20.5, 6), closed: true)]
        case .claudeCode:
            return Self.framed([.arc(Point(10.75, 12), radius: 3.5, from: 50, to: 310), line((15.25, 7.5), (15.25, 14)), .arc(Point(16.75, 14), radius: 1.5, from: 90, to: 180)])
        case .codex: return Self.framed([.arc(Point(9.75, 12), radius: 3.5, from: 50, to: 310), line((14, 10.5), (17.5, 15.5)), line((17.5, 10.5), (14, 15.5))])
        case .antigravity:
            return Self.framed([
                line((6.5, 15), (9, 8), (11.5, 15)), line((7.4, 12.5), (10.6, 12.5)), .circle(Point(15.5, 12.25), radius: 2.25), line((17.75, 10), (17.75, 14.5)),
                .arc(Point(15.5, 14.5), radius: 2.25, from: 0, to: 135),
            ])
        case .editor: return Self.framed([line((7, 9), (15, 9)), line((7, 12), (17, 12)), line((7, 15), (12.5, 15))])
        case .multiplexer: return Self.framed([line((12, 4.5), (12, 19.5)), line((12, 12), (21, 12))])
        case .remote: return Self.framed([line((8.5, 15.5), (15.5, 8.5)), line((10.5, 8.5), (15.5, 8.5), (15.5, 13.5))])
        case .runtime:
            return Self.framed([
                line((10, 7.75), (9.25, 7.75), (8.5, 8.5), (8.5, 11), (7.25, 12), (8.5, 13), (8.5, 15.5), (9.25, 16.25), (10, 16.25)),
                line((14, 7.75), (14.75, 7.75), (15.5, 8.5), (15.5, 11), (16.75, 12), (15.5, 13), (15.5, 15.5), (14.75, 16.25), (14, 16.25)),
            ])
        case .commit: return Self.framed([line((6.5, 12), (9.5, 12)), .circle(Point(12, 12), radius: 2.5), line((14.5, 12), (17.5, 12))])
        case .bold:
            return [
                line((13.5, 12), (7, 12), (7, 5), (13.5, 5)), .arc(Point(13.5, 8.5), radius: 3.5, from: -90, to: 90),
                line((14.5, 19), (7, 19), (7, 12), (14.5, 12)), .arc(Point(14.5, 15.5), radius: 3.5, from: -90, to: 90),
            ]
        case .italic: return [line((10, 5), (18, 5)), line((6, 19), (14, 19)), line((14, 5), (10, 19))]
        case .strikethrough:
            return [
                .arc(Point(10, 8), radius: 3, from: 150, to: 270), line((10, 5), (16, 5)),
                .arc(Point(14, 16), radius: 3, from: -90, to: 90), line((14, 19), (7, 19)),
                line((4, 12), (20, 12)),
            ]
        case .link:
            return [
                line((9.5, 16.5), (7.5, 16.5)), .arc(Point(7.5, 12), radius: 4.5, from: 90, to: 270), line((7.5, 7.5), (9.5, 7.5)),
                line((14.5, 7.5), (16.5, 7.5)), .arc(Point(16.5, 12), radius: 4.5, from: -90, to: 90), line((16.5, 16.5), (14.5, 16.5)),
                line((8.5, 12), (15.5, 12)),
            ]
        case .numberedList:
            return [
                line((10, 6), (20.5, 6)), line((10, 12), (20.5, 12)), line((10, 18), (20.5, 18)),
                line((4, 5), (5.25, 4), (5.25, 8)), line((4, 8), (6.5, 8)),
                line((4, 14.75), (5.25, 14), (6.25, 14.75), (4, 18), (6.5, 18)),
            ]
        case .bulletedList:
            return [
                line((9.5, 6), (20.5, 6)), line((9.5, 12), (20.5, 12)), line((9.5, 18), (20.5, 18)),
                .dot(Point(4.75, 6), radius: 1.25), .dot(Point(4.75, 12), radius: 1.25), .dot(Point(4.75, 18), radius: 1.25),
            ]
        case .quote: return [line((4, 5.5), (4, 18.5)), line((8.5, 6), (20.5, 6)), line((8.5, 12), (20.5, 12)), line((8.5, 18), (16, 18))]
        case .code: return [line((8.5, 7), (3.5, 12), (8.5, 17)), line((15.5, 7), (20.5, 12), (15.5, 17))]
        case .codeBlock: return Self.box(3.5, 3.5, 17, 17, corner: 3) + [line((10, 9.5), (7.5, 12), (10, 14.5)), line((14, 9.5), (16.5, 12), (14, 14.5))]
        case .people:
            return [
                .circle(Point(7.75, 10), radius: 3), .circle(Point(17.25, 8), radius: 3),
                line((2.5, 20.5), (2.5, 20)), .arc(Point(6, 20), radius: 3.5, from: 180, to: 270), line((6, 16.5), (9.5, 16.5)),
                .arc(Point(9.5, 20), radius: 3.5, from: -90, to: 0), line((13, 20), (13, 20.5)),
                line((14.5, 14.5), (18, 14.5)), .arc(Point(18, 18), radius: 3.5, from: -90, to: 0), line((21.5, 18), (21.5, 20.5)),
            ]
        }
    }

    /// The terminal's frame, `sign` inside it.
    private static func framed(_ sign: [Stroke]) -> [Stroke] {
        box(3, 4.5, 18, 15, corner: 2.5) + sign
    }

    /// A rectangle with round corners, as the design's SVG `rect` with `rx` draws it: its sides and
    /// its corners' quarter arcs, clockwise from the top.
    private static func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double, corner r: Double) -> [Stroke] {
        let right = x + width, bottom = y + height
        return [
            .lines([Point(x + r, y), Point(right - r, y)], closed: false), .arc(Point(right - r, y + r), radius: r, from: -90, to: 0),
            .lines([Point(right, y + r), Point(right, bottom - r)], closed: false), .arc(Point(right - r, bottom - r), radius: r, from: 0, to: 90),
            .lines([Point(right - r, bottom), Point(x + r, bottom)], closed: false), .arc(Point(x + r, bottom - r), radius: r, from: 90, to: 180),
            .lines([Point(x, bottom - r), Point(x, y + r)], closed: false), .arc(Point(x + r, y + r), radius: r, from: 180, to: 270),
        ]
    }
}
