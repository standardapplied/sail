/// Where the side column stands in a regular width, from the place and the window's width alone. A page that is a list with its work
/// beside it takes the whole width (its fold at the window's middle, `PageSplit`) unless the window holds the column, the list and
/// the work side by side; every other page has the column permanent beside it.
enum RegularLayout {
    /// The narrowest window that holds the side column, a list and its work side by side.
    static let threeAcross = 1000.0

    /// Whether the side column is permanent beside the page.
    static func pinsSideColumn(for destination: PhoneDestination, width: Double) -> Bool {
        !destination.holdsItsOwnList || width >= threeAcross
    }

    /// The side column's width: the sidebar's usual, never more than a little under half of a narrow window.
    static func sideWidth(window width: Double) -> Double {
        min(320, max(280, (width * 0.4).rounded(.down)))
    }
}
