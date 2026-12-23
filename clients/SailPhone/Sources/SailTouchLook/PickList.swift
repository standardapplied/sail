import SailDesign
import SailVT
import SwiftUI

/// A sheet's list to choose from (a channel, a computer, a person to add), drawn as the app's own lists are: no rules between its
/// rows (owner, 23 Dec: the system's dividers read as clutter; the rows' own height sets them apart), the sheet's ground under
/// them, and the rows inset as a page's are.
public extension View {
    /// Dresses a `List` as a pick list on `ground`.
    func pickList(on ground: RGB) -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(ground))
    }

    /// Dresses one row of a pick list on `ground`.
    func pickRow(on ground: RGB) -> some View {
        listRowSeparator(.hidden)
            .listRowBackground(Color(ground))
            .listRowInsets(EdgeInsets(top: 0, leading: Look.Space.l, bottom: 0, trailing: Look.Space.l))
    }
}
