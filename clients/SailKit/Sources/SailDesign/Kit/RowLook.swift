/// What a list row is doing (DESIGN-SYSTEM.md section 6, ListRow): chosen, under the pointer, pressed, chosen in a window in the
/// back, saying something by its data (unread, needs you), off or pending, dragged.
public struct ListRowState: Equatable, Sendable {
    public var selected = false
    public var hovered = false
    public var pressed = false
    public var windowActive = true
    public var emphasised = false
    public var off = false
    public var dragged = false

    public init(
        selected: Bool = false, hovered: Bool = false, pressed: Bool = false, windowActive: Bool = true, emphasised: Bool = false, off: Bool = false, dragged: Bool = false
    ) {
        self.selected = selected
        self.hovered = hovered
        self.pressed = pressed
        self.windowActive = windowActive
        self.emphasised = emphasised
        self.off = off
        self.dragged = dragged
    }
}

/// How a list row is drawn in a state, the table of DESIGN-SYSTEM.md section 6, ListRow: its tile's fill, its title's ink and
/// weight (600 only by its data, never by hover or choice), its glyph's and its tertiary words' inks (a chosen row's step up to
/// `ink-2`), its strength, and whether its hover actions show in place of its accessory.
public struct RowLook: Equatable, Sendable {
    public let fill: Tint?
    public let title: Tint
    public let weight: TextWeight
    public let glyph: Tint
    public let detail: Tint
    public let opacity: Double
    public let actions: Bool

    public init(_ state: ListRowState, look: Look) {
        let live = !state.off
        if state.pressed, live {
            fill = look.fillPressed
        } else if state.selected {
            fill = state.windowActive ? look.fillChosen : look.fillHover
        } else {
            fill = state.hovered && live ? look.fillHover : nil
        }
        title = state.emphasised || state.selected || live && (state.hovered || state.pressed) ? look.text : look.textSecondary
        weight = state.emphasised ? .semibold : .medium
        glyph = look.textSecondary
        detail = state.selected ? look.textSecondary : look.textTertiary
        opacity = state.off || state.dragged ? Look.dim : 1
        actions = live && state.hovered
    }
}

/// Where a row stands in a block of rows chosen together: the first rounds its top, the last its bottom, those between none.
public enum RowBlock: Equatable, Sendable {
    case alone, first, middle, last

    /// The block of the row at `index` among rows whose choice is `selected`.
    public static func of(_ index: Int, in selected: [Bool]) -> RowBlock {
        let above = index > 0 && selected[index - 1], below = index + 1 < selected.count && selected[index + 1]
        guard selected[index] else { return .alone }
        switch (above, below) {
        case (false, false): return .alone
        case (false, true): return .first
        case (true, true): return .middle
        case (true, false): return .last
        }
    }
}

/// A side panel's list row's measures (DESIGN-SYSTEM.md section 6): the tile 6 in from the panel's sides, the content 6 inside it
/// (12 from the panel's edge), the glyph column 16 and 8 after it, a level 24 further in, three at most (Home's: a channel, its
/// thread, a sub-thread, and a sub-thread of that); one line 28, two lines 52
/// (8 over the title's 20, the detail's 18, 6 under); hover actions 2 apart; the dot 6. The main surface's rows are 32 and 52 with
/// a 20 content inset and no tile inset.
public enum ListRowMeasure {
    public static let tileInset = 6.0, contentInset = 6.0, glyph = 16.0, glyphGap = Look.Space.s, level = Look.Space.xxl, levels = 3
    public static let oneLine = Look.Size.rowSide, twoLine = Look.Size.rowTwoLine, twoLineTop = Look.Space.s
    public static let actionGap = 2.0, dot = 6.0
    public static let mainOneLine = Look.Size.rowLine, mainInset = Look.Space.xl
}

/// A side panel's section head and its title row (DESIGN-SYSTEM.md section 6): the head 28 tall, its words at the content inset
/// (12), the chevron 10 and 4 after them, the action's 20 slot at its end, 8 over every head but the first; 4 over every sub-head
/// but its section's first; the title row 44, its title at 12 and its action 6 in from its end.
public enum SectionMeasure {
    public static let head = Look.Size.head, inset = Look.Space.m, chevron = 10.0, chevronGap = Look.Space.xs, slot = Look.Size.controlRow, above = Look.Space.s
    public static let subHeadAbove = Look.Space.xs
    public static let titleRow = Look.Size.bar, titleAction = 6.0
}

/// A row's folder at its end, as it gives way to the row's title (DESIGN-SYSTEM.md section 6, ListRow): whole, else cut from its
/// head a part at a time (`…/sail-split/deep`, then `…/deep`), the first of these that fits shown; where even its last part does
/// not fit, it is dropped whole, never cut to an ellipsis. Words with no `/` in them are only themselves.
public enum PathCut {
    public static let ellipsis = "…"

    public static func ways(_ path: String) -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count > 1 else { return [path] }
        return [path] + (1 ..< parts.count).map { ellipsis + "/" + parts[$0...].joined(separator: "/") }
    }
}
