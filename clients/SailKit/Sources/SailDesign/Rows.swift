import SailVT

/// The two kinds of list row the app draws: the sidebar's, which is the left panel's project row
/// (30 pt, 6 pt in from both sides, rounded, no gap between rows, its content after a 12 pt
/// disclosure slot with 7 pt gaps), and the main list's (52 pt, edge to edge, a hairline between
/// rows). A group head is the mono eyebrow
/// alone: 34 pt in the main list, under a hairline, and 30 pt in the sidebar. A workspace's files
/// tree is the sidebar's, denser: 24 pt, its content 4 pt in and ``indent`` further each level,
/// and 9 pt from its trailing end, so a row's 20 pt ⋯ stands on one vertical line with the 26 pt
/// ⋯ of the bar heading the tree, 12 pt in.
public struct RowStyle: Equatable, Sendable {
    public let height: Double
    public let head: Double
    public let margin: Double
    public let leading: Double
    public let trailing: Double
    public let radius: Double
    public let hairline: Bool

    public static let sidebar = RowStyle(height: 30, head: 30, margin: 6, leading: 6, trailing: 6, radius: Look.Corner.control, hairline: false)
    public static let list = RowStyle(height: 52, head: 34, margin: 0, leading: 20, trailing: 12, radius: 0, hairline: true)
    public static let tree = RowStyle(height: 24, head: 24, margin: 6, leading: 4, trailing: 9, radius: Look.Corner.control, hairline: false)
    /// A row under a finger: the main list's two lines, 16 pt in from both sides of its list's frame;
    /// with one line it is as tall as the least a finger needs, and so is a group's head.
    public static let touch = RowStyle(height: 52, head: Look.touchTarget, margin: 0, leading: Look.Space.l, trailing: Look.Space.l, radius: 0, hairline: true)
    /// How much further in a tree's row is for each folder it is in: the disclosure's own slot.
    public static let indent = 12.0
    public static let disclosure = 12.0, gap = 7.0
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

    /// A row that answers neither the pointer nor a choice: a create row open for a name, the field
    /// alone saying where you are (its keys) and what is wrong (its edge, mark and sentence), as the
    /// files panel's name row; or a row that may not be opened.
    public static let still = Self(chosen: false, strong: false, actions: false, progress: false)

    /// A row being created: its actions (how long, a spinner) shown, the progress line along its foot.
    public static let creating = Self(chosen: false, strong: false, actions: true, progress: true)
}

/// The one state mark where a chat needs the person (clients/DESIGN.md): the 8 pt square in a
/// state mark's corners, filled with the accent, a soft ring of the selection's tint round it.
public enum NeedsYouPaint {
    public static let side = 8.0, ring = 3.0, radius = Look.Corner.stateMark

    public static func fill(_ look: Look) -> Tint {
        Tint(look.accent)
    }

    public static func ring(_ look: Look) -> Tint {
        look.textSelection
    }
}

/// A project's tile, 20 pt square in a control's corners: the look's `well` for every project, an outline
/// and a quiet letter, and `wellChosen` for the chosen project's. No project has a hue of its own
/// (the owner, 19 Nov 2026).
public struct TilePaint: Equatable, Sendable {
    public static let side = 20.0, icon = 12.0, radius = Look.Corner.control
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
