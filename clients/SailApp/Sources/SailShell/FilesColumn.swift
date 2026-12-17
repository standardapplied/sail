import SailLook

/// How the Files stand beside what holds them (a terminal of this Mac, a Cloud terminal in Terminals, a thread's conversation),
/// decided once for every place: a file opened from the tree stands as a column of its own between that surface and the tree
/// (`main | file | tree`), its width the person's own, where the surface keeps its least beside it; else the file covers the tree,
/// its title offering Show files.
enum FilesColumn {
    /// A file standing beside the tree: dragged between these, 560 pt until the person drags it.
    static let file = PaneWidth(least: 320, standard: 560, most: 1200)
    /// Where the file's width is remembered on this Mac, one width for every place.
    static let fileKey = "files.file.width"

    /// How wide a file stands beside the tree, from the `room` the surface beside the Files has now (what the tree leaves it) and
    /// that surface's `least`: the width the person `chosen`, within the file's own and never taking the surface under its least;
    /// nil where the room holds less than the surface's least and the file's least, the file then covering the tree.
    static func fileWidth(room: Double, least: Double, chosen: Double) -> Double? {
        guard room >= least + file.least else { return nil }
        return min(file.clamped(chosen), room - least)
    }

    /// What a drag of files or of the tree's rows is over in the Files' column.
    enum Over: Equatable {
        /// A folder's row, by its id.
        case folder(String)
        /// A file's row (or any row that is not a folder's and not a note).
        case file
        /// A note under a folder (its refusal, or that it holds more than is shown).
        case note
        /// Anywhere else in the column: its head, its line, past the rows, over the open file.
        case elsewhere
    }

    /// Where a drop over `over` goes: into a folder row's folder (that row lit); anywhere else in the column, a file's row in a
    /// full list included, into the folder the tree shows ("", the whole list lit); nowhere over a note or while something stands
    /// in the way (a name being typed, a question up), so nothing lands where the person cannot see it go.
    static func dropInto(over: Over, blocked: Bool) -> String? {
        guard !blocked else { return nil }
        switch over {
        case let .folder(id): return id
        case .file, .elsewhere: return ""
        case .note: return nil
        }
    }
}
