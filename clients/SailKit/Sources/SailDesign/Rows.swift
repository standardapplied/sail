import SailVT

/// The kinds of list row the app draws, each at the height the design gives it (`Look.Size`): the
/// sidebar's, which is the left panel's project row (6 pt in from both sides, rounded, no gap
/// between rows, its content after a 12 pt disclosure slot and a row's inner gap), and the main
/// list's (two lines, edge to edge, a hairline between rows). A group head is the mono eyebrow
/// alone: 34 pt in the main list, under a hairline, and a row's height in the sidebar. A
/// workspace's files tree is the sidebar's, denser: its content 4 pt in and ``indent`` further each
/// level, and so far from its trailing end that a row's ⋯ stands on one vertical line with the ⋯ of
/// the bar heading the tree, 12 pt in.
public struct RowStyle: Equatable, Sendable {
    public let height: Double
    public let head: Double
    public let margin: Double
    public let leading: Double
    public let trailing: Double
    public let radius: Double
    public let hairline: Bool

    public static let sidebar = RowStyle(height: Look.Size.rowSide, head: Look.Size.rowSide, margin: 6, leading: 6, trailing: 6, radius: Look.Corner.control, hairline: false)
    public static let list = RowStyle(height: Look.Size.rowTwoLine, head: 34, margin: 0, leading: Look.Space.xl, trailing: Look.Space.m, radius: 0, hairline: true)
    /// The main list's one line (SHELL-LOOK-3), its inbox's: a control's height, no hairline between rows, its tile a row's inner
    /// gap in from the list's sides and rounded as a control is, its content on the two-line list's line; its group heads as the
    /// two-line list's.
    public static let line = RowStyle(
        height: Look.Size.controlRegular, head: list.head, margin: Look.Space.s, leading: list.leading - Look.Space.s, trailing: list.trailing - Look.Space.s,
        radius: Look.Corner.control, hairline: false
    )
    public static let tree = RowStyle(height: Look.Size.rowTree, head: Look.Size.rowTree, margin: 6, leading: Look.Space.xs, trailing: Look.Space.m + (ButtonSize.small.height - ButtonSize.row.height) / 2 - 6, radius: Look.Corner.control, hairline: false)
    /// A row under a finger: the main list's two lines, 16 pt in from both sides of its list's frame;
    /// with one line it is as tall as the least a finger needs, and so is a group's head.
    public static let touch = RowStyle(height: Look.Size.rowTwoLine, head: Look.touchTarget, margin: 0, leading: Look.Space.l, trailing: Look.Space.l, radius: 0, hairline: true)
    /// How much further in a tree's row is for each folder it is in: the disclosure's own slot.
    public static let indent = 12.0
    public static let disclosure = 12.0, gap = Look.Space.s
    /// How far inside a row's content its disclosure's chevron is inked: the chevron's own bearing
    /// in its slot.
    public static let disclosureInk = 2.0
    /// Where a sidebar's group head starts, and the heading of the bar over it: on its rows'
    /// chevrons, so the panel has one leading line.
    public static let sidebarHead = sidebar.margin + sidebar.leading + disclosureInk
    /// A file's gutter: a line's number ends a row's inner gap before the gutter's edge, where a
    /// changed line's 2 pt bar stands.
    public static let gutter = (numberEnd: Look.Space.s, bar: 2.0)
    /// A file's name in its bar keeps 14 pt clear of what ends the bar, and its unsaved mark stands
    /// 6 pt after it, as a mark before its label.
    public static let fileName = (clear: 14.0, markGap: 6.0)
    /// A header bar's line: the state's glyph stands 10 pt after the place's words, a hairline
    /// more than a row's inner gap, and a files panel's root starts 15 pt past the panel's
    /// separator, on its rows' names.
    public static let bar = (stateGap: 10.0, rootStart: 15.0)
    /// Between a row's actions at its end: one cluster.
    public static let actionGap = Look.Space.xs
}

/// What a row is doing: chosen, under the pointer. The keys move the choice itself, so no row is
/// marked apart from it.
public struct RowState: Equatable, Sendable {
    public var chosen = false
    public var hovered = false

    public init(chosen: Bool = false, hovered: Bool = false) {
        self.chosen = chosen
        self.hovered = hovered
    }
}

/// How a row is drawn, on paper: no row is filled at rest. A chosen row is on the look's chosen
/// tile with its name at full weight, the accent kept for what acts; one under the pointer has its
/// name at full weight too, on the lighter hover fill, so it reads as one to click. Its actions
/// show while it is hovered or chosen.
public struct RowPaint: Equatable, Sendable {
    public let chosen: Bool
    /// Its name at full weight (semibold).
    public let strong: Bool
    public let actions: Bool
    /// A 2 pt line in the working ink runs along its foot: something under way, about as long as it
    /// takes.
    public let progress: Bool
    /// Under the pointer.
    public let hovered: Bool

    public init(_ state: RowState) {
        chosen = state.chosen
        strong = state.chosen || state.hovered
        actions = state.chosen || state.hovered
        progress = false
        hovered = state.hovered
    }

    private init(chosen: Bool, strong: Bool, actions: Bool, progress: Bool) {
        self.chosen = chosen
        self.strong = strong
        self.actions = actions
        self.progress = progress
        hovered = false
    }

    /// Its fill: the chosen tile while it is chosen, the hover fill under the pointer, else none.
    public func fill(_ look: Look) -> Tint? {
        chosen ? look.fillChosen : hovered ? look.fillHover : nil
    }

    /// Its fill laid on `ground` as one opaque colour, the colour the row shows there; the ground
    /// where it has none. What lies over the row and must hide what is under it (its actions over
    /// its end) is backed in it, so the row reads as one.
    public func solid(_ look: Look, on ground: RGB) -> RGB {
        fill(look).map { ground.blended(toward: $0.rgb, by: $0.alpha) } ?? ground
    }

    /// A row that answers neither the pointer nor a choice: a create row open for a name, the field
    /// alone saying where you are (its keys) and what is wrong (its edge, mark and sentence), as the
    /// files panel's name row; or a row that may not be opened.
    public static let still = Self(chosen: false, strong: false, actions: false, progress: false)

    /// A row being created: its actions (how long, a spinner) shown, the progress line along its foot.
    public static let creating = Self(chosen: false, strong: false, actions: true, progress: true)
}

/// The one state mark (clients/DESIGN.md, Marks): an 8 pt square in a state mark's corners, drawn
/// by each app's one view. Filled in its ink, or hollow: a hairline of the ink inside the same
/// box. Where it needs the person it is the accent, a soft ring of the selection's tint round it.
public struct StateMarkPaint: Equatable, Sendable {
    public static let side = 8.0, radius = Look.Corner.stateMark, line = Look.hairline, ringReach = 3.0

    public let ink: Tint
    public let hollow: Bool
    public let ring: Tint?

    public init(ink: Tint, hollow: Bool = false, ring: Tint? = nil) {
        self.ink = ink
        self.hollow = hollow
        self.ring = ring
    }

    /// A workspace's or a shell's state.
    public init(_ state: RunState, look: Look) {
        let paint = RunPaint(state, look: look)
        self.init(ink: paint.square, hollow: paint.hollow)
    }

    /// The room it is drawn in: its side, and its ring's reach on every side.
    public var room: Double {
        Self.side + (ring == nil ? 0 : 2 * Self.ringReach)
    }

    /// It waits for the person: the call to act.
    public static func needsYou(_ look: Look) -> Self {
        Self(ink: Tint(look.accent), ring: look.textSelection)
    }

    /// New, written by someone else while the person looks: `info`, hollow, so it reads apart from
    /// a state that is.
    public static func new(_ look: Look) -> Self {
        Self(ink: Tint(look.info), hollow: true)
    }

    public static func failed(_ look: Look) -> Self {
        Self(ink: Tint(look.error))
    }

    public static func ended(_ look: Look) -> Self {
        Self(ink: look.separatorStrong)
    }

    /// An open file holds text not yet saved.
    public static func unsaved(_ look: Look) -> Self {
        Self(ink: look.text)
    }
}

/// A project's tile, 20 pt square in a control's corners: the look's `well` for every project, an outline
/// and a quiet letter, and `wellChosen` for the chosen project's. No project has a hue of its own
/// (the owner, 19 Nov 2026).
public struct TilePaint: Equatable, Sendable {
    public static let side = Look.Size.tileS, large = Look.Size.tileM, icon = 12.0, radius = Look.Corner.control
    /// The tile's letter.
    public static let letter = TextStyle.code.weighted(.semibold)

    public let ink: Tint
    public let fill: Tint?
    public let ring: Tint?

    public init(look: Look, chosen: Bool = false) {
        let mark = chosen ? look.wellChosen : look.well
        ink = mark.ink
        fill = mark.fill
        ring = mark.edge
    }
}
