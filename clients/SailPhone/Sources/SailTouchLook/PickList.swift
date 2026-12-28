import SailDesign
import SailVT
import SwiftUI

/// A sheet's list to choose from (a channel, a sandbox, a person to add), drawn as the app's own lists are: no rules between its
/// rows (owner, 23 Dec: the system's dividers read as clutter; the rows' own height sets them apart), the sheet's ground under
/// them, and the rows inset as a page's are.
public extension View {
    /// Dresses a `List` as a pick list on `ground`.
    func pickList(on ground: RGB) -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(ground))
    }

    /// Dresses one row of a pick list on `ground`: words alone, inset as a page's are.
    func pickRow(on ground: RGB) -> some View {
        listRowSeparator(.hidden)
            .listRowBackground(Color(ground))
            .listRowInsets(EdgeInsets(top: 0, leading: PickList.inset, bottom: 0, trailing: PickList.inset))
    }

    /// Dresses one row of a pick list that is pressed to choose it: edge to edge of the list, so its press (``RowPress``) stands in
    /// from the sheet's edges as a page's rows' does; its label keeps ``PickList/inset`` at its sides itself. `id` names its press for a
    /// frame.
    func pickButton(on ground: RGB, id: String? = nil) -> some View {
        buttonStyle(.row(id: id))
            .listRowSeparator(.hidden)
            .listRowBackground(Color(ground))
            .listRowInsets(EdgeInsets())
    }
}

/// A pick list's measure: the inset of its rows' words from the sheet's edges.
public enum PickList {
    public static let inset = Look.Space.l
}
