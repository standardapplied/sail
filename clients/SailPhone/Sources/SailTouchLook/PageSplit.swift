/// How a page that is a list with its work beside it (Inbox, Terminals) divides its width, said once for every such page. A phone
/// opened out (the iPhone Duo) has its fold at the middle of the window, so the list takes the left half and the work the right:
/// nothing important straddles the fold.
public enum PageSplit {
    /// The narrowest page that holds a list beside its work.
    public static let narrowest = 640.0

    /// Whether a page `width` points wide shows its list and its work side by side; narrower, the work is pushed over the list.
    public static func splits(width: Double) -> Bool {
        width >= narrowest
    }

    /// The list's width in a page `width` points wide: its left half, the hairline the page draws being the fold.
    public static func listWidth(page width: Double) -> Double {
        (width / 2).rounded(.down)
    }
}
