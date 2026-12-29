import SailDesign

/// The measures the phone's components share that no step of `Look.Space` or `Look.Size` names: each is a component's own, kept
/// here so a screen writes no number of its own (DESIGN-SYSTEM.md section 9, `sizes` and `spacing`).
public enum TouchMeasure {
    /// Rows that are places (the drawer's, the side column's) stand this far apart, so two pressed grounds never touch.
    public static let rowGap = 2.0
    /// A box as tall as a label's first line: a row's mark or a tile's glyph, centred on its title.
    public static let firstLine = 22.0
    /// A small mark to the small words it leads.
    public static let markGap = 6.0
    /// In a card of a conversation: a row's lead to its words, and the head over what it asks.
    public static let cardGap = 10.0
    /// A row of a card of a conversation that opens a thread.
    public static let cardRow = 46.0
    /// Between the tiles of a grid.
    public static let tileGap = 14.0
    /// The box of a key over the terminal's keyboard, inside a row as tall as a finger needs.
    public static let key = Look.Size.controlLarge + 4
    /// What a paragraph of a conversation or a document adds between its lines.
    public static let lineLead = ConversationMeasure.itemLead + 1
    /// A line of the composer over its type's size.
    public static let lineRatio = 1.4
}
