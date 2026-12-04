/// A file's chip, in a chat's box and on the message that carried it (file-drop C1): a 40 pt tile
/// of a 32 pt thumbnail, the name over one quiet line, and its upload's progress along its foot.
public enum FileChipMeasure {
    public static let height = 40.0
    public static let thumb = 32.0
    /// The room before its thumbnail, which follows the chip's corner, and after its last control.
    public static let pad = (start: (height - thumb) / 2, end: Look.Space.s)
    public static let gap = Look.Space.s
    public static let progress = 2.0
    /// The widest a chip grows before its name is cut; one that says a refusal grows to its row.
    public static let widest = 240.0
    /// The rows of chips a chat's box shows before they scroll.
    public static let rows = 3
    /// The thumbnail's corner, inside the chip's.
    public static let thumbCorner = Look.Corner.inside(Look.Corner.control, inset: pad.start, own: Look.Corner.mark)
}
