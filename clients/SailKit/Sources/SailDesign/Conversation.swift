/// The one column a chat is read and written in, from its pane's width alone: the pane less its
/// side margins, at most a reading measure, centred. The conversation, the chat box and a new
/// chat's words stand in it, so their edges meet. 760 pt is about 115 characters of 14 pt prose.
public struct ChatColumn: Equatable, Sendable {
    public static let most = 760.0, margin = 24.0, narrowMargin = 16.0
    /// At most this narrow, the pane keeps the narrow margins (4o).
    public static let narrow = 480.0

    public let start: Double, width: Double

    public init(pane: Double) {
        let margin = pane <= Self.narrow ? Self.narrowMargin : Self.margin
        width = max(0, min(Self.most, pane - 2 * margin))
        start = (pane - width) / 2
    }
}

/// The conversation's own measures, from the approved chat (4a), the same on every device: how
/// tall its lines are for their size, how far its blocks and rows stand apart, and the shape of a
/// person's message.
public enum ConversationMeasure {
    /// A line's height as a multiple of its size: the agent's text, a person's message, code, and
    /// a quiet line.
    public static let bodyLine = 1.6, saidLine = 1.55, codeLine = 1.6, quietLine = 1.5
    /// Between the blocks of what the agent says, between a list's items, and how far they stand in.
    public static let blockGap = 8.0, itemGap = 4.0, listIndent = 20.0
    /// Between rows, and between rows that read as one list.
    public static let gap = 12.0, listedGap = 1.0
    /// How tall a row that lists is: a tool call, a request folded.
    public static let listedRow = 26.0
    /// A table's rows: its head, and each row under it.
    public static let tableRow = (head: 24.0, body: 30.0)
    /// A person's message: the room round its words, and its share of the column at most.
    public static let saidPadding = (x: 12.0, y: 9.0), saidShare = 0.8
}
