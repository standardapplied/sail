/// The main surface's header row (DESIGN-SYSTEM.md section 4, item 6): 44 tall over a hairline, its place's words from the main
/// surface's content inset (20, where its lists' rows start their content), its controls ending 8 in from its trailing edge, 4
/// apart (IconButton: "the 28 size in a 44 bar, 4 apart"), a group's 16 between the place and its controls. The place reads: a
/// state's glyph, 4 to the channel's quiet button, `›` 4 after it and 8 before the title, the quiet secondary line 8 after the
/// title, a mark (a restricted thread's lock) 4 after that. A sub-thread's parent, a second quiet button after the channel's, is
/// at most 200 wide.
public enum HeaderMeasure {
    public static let height = Look.Size.bar, leading = Look.Space.xl, trailing = Look.Space.s
    public static let gap = Look.Space.l, controlGap = Look.Space.xs
    /// Extra room before a header's last control when it is a different kind of action from those before it (a terminal's Close after Files).
    public static let endGap = Look.Space.s
    public static let glyphGap = Look.Space.xs, beforeBetween = Look.Space.xs, afterBetween = Look.Space.s, detailGap = Look.Space.s, markGap = Look.Space.xs
    public static let parentMost = 200.0
    /// Back and Forward in a page's head, their icons' ink standing where a page's words would: pulled out by a button's own room
    /// round its icon and by the page's inset less a bar's.
    public static let arrowsLead = -Look.Space.m
}

/// Where the rail's Inbox badge stands on its icon's tile (DESIGN-SYSTEM.md section 5, Badge, as the approved gallery draws it): its
/// leading edge 10 in from the tile's trailing edge, so a one-digit badge reaches 6 past it, and 3 over the tile's top.
public enum BadgePlace {
    public static let fromTrailing = 10.0, over = 3.0
}

/// The rail's column (DESIGN-SYSTEM.md section 3.5 and the approved gallery): its tiles 8 apart, 6 under the band, 12 over the
/// window's foot.
public enum RailMeasure {
    public static let gap = Look.Space.s, top = 6.0, bottom = Look.Space.m
}

/// A quiet line in a side panel (DESIGN-SYSTEM.md section 6): a list's `Show N more`, its loading or its failure, at the title column
/// of the rows it stands among, a row's height; the panel's own line under its title row (Home's `Name this company ›`), pulled 8 up
/// under the title and 4 over what follows.
public enum PanelLineMeasure {
    public static let underTitle = -Look.Space.s, below = Look.Space.xs
}

/// The band's middle (DESIGN-SYSTEM.md section 4, item 3): Back and Forward stand 4 apart and 8 before the search field, which is
/// centred on the window, so as much room is kept after it as they take before it.
public enum BandMeasure {
    public static let arrowGap = Look.Space.xs, beforeField = Look.Space.s
    public static let arrows = 2 * ButtonSize.iconBar.side + arrowGap + beforeField
}
