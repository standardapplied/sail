/// Where a list's rows stand, for its motion (DESIGN-SYSTEM.md section 3.7, snappiness: an animation is scoped to the value that
/// changed, never a whole list): its rows in order, by id, and which of its folds are open. A list eases on this and on nothing
/// else, so a row's words, its time or a count changing moves nothing.
///
/// Two are the same, and nothing moves, where the folds are as they were and the rows are too, or one list only has rows the other
/// has not at its foot: a first read arriving (it takes its loader's place by the loader's fade) and a page read as the foot shows
/// are not moves. A row that comes in over others, leaves, or changes place is one, as is a fold opening or closing.
public struct ListPlaces: Equatable, Sendable {
    let folds: [Bool]
    let rows: [String]

    public init(folds: [Bool] = [], rows: [String]) {
        self.folds = folds
        self.rows = rows
    }

    public static func == (lhs: ListPlaces, rhs: ListPlaces) -> Bool {
        lhs.folds == rhs.folds && (lhs.rows.starts(with: rhs.rows) || rhs.rows.starts(with: lhs.rows))
    }
}
