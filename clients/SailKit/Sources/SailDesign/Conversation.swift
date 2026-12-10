/// The one column a chat is read and written in, from its pane's width alone: the pane less its
/// side margins, at most a reading measure, centred. The conversation, the chat box and a new
/// chat's words stand in it, so their edges meet. 760 pt is about 115 characters of 14 pt prose.
public struct ChatColumn: Equatable, Sendable {
    public static let most = 760.0, margin = Look.Space.xxl, narrowMargin = Look.Space.l
    /// At most this narrow, the pane keeps the narrow margins (4o).
    public static let narrow = 480.0

    public let start: Double, width: Double

    public init(pane: Double) {
        let margin = pane <= Self.narrow ? Self.narrowMargin : Self.margin
        width = max(0, min(Self.most, pane - 2 * margin))
        start = (pane - width) / 2
    }
}

/// The conversation's own measures, from the approved chat (4a), the same on every device: how far
/// its blocks and rows stand apart, and the shape of a person's message. Its lines are as tall as
/// their `TextStyle` says.
public enum ConversationMeasure {
    /// Between the blocks of what the agent says, between a list's items, and how far they stand in.
    public static let blockGap = 8.0, itemGap = 4.0, listIndent = 20.0
    /// Between rows, and between rows that read as one list.
    public static let gap = 12.0, listedGap = 1.0
    /// How tall a row that lists is: a tool call, a request folded.
    public static let listedRow = 26.0
    /// A step's icon at the start of its line: the micro words' symbol in a slot a point wider.
    public static let stepIcon = 13.0
    /// How tall a chip is: a harness's over an empty chat.
    public static let chip = 22.0
    /// A table's rows: its head, and each row under it.
    public static let tableRow = (head: 24.0, body: 30.0)
    /// A code block's head: its title starts 10 pt in, with the code under it, and Copy ends 6 pt
    /// inside the block's edge, as a button stands in a card's corner; the block stands a cluster's
    /// gap further from what follows than words do.
    public static let codeHead = (title: 10.0, copyEnd: 6.0), codeAfter = Look.Space.xs
    /// A list: its marker ends 6 pt before its item, as a mark before its label, and its items
    /// stand 2 pt apart, their own line height doing the rest.
    public static let markerGap = 6.0, itemLead = 2.0
    /// A quote's blocks start 14 pt in: its bar and the room after it.
    public static let quoteIndent = 14.0
    /// A rule between blocks: a hairline 4 pt down a 9 pt row.
    public static let rule = (height: 9.0, drop: Look.Space.xs)
    /// The line a tool is working on: three 5 pt dots 8 pt apart, 8 pt down their 22 pt row, a point
    /// before the words; the target 6 pt after the words, as a mark before its label, and the
    /// time 9 pt after that, a hairline more than a row's inner gap; the words 2 pt and the mono
    /// after them 3 pt down, on one baseline.
    public static let working = (height: 22.0, dot: 5.0, pitch: Look.Space.s, drop: Look.Space.s, lead: 1.0, targetGap: 6.0, timeGap: 9.0, words: 2.0, mono: 3.0)
    /// A card's eyebrow stands 10 pt under the card's top and 6 pt over its parts, the design's
    /// card head; a choice's mark is dropped 2.5 pt to the middle of its name's first line, the
    /// chosen one's dot 4.5 pt inside it; a folded line's words start 14 pt in, after its 10 pt
    /// chevron and a cluster's gap.
    public static let cardHead = (top: 10.0, gap: 6.0), choice = (drop: 2.5, dot: 4.5, lead: 1.0), fold = (chevron: 10.0, indent: 14.0)
    /// The chat box, from the approved chat: 3 pt of room round its box, where its shadow starts;
    /// a closed chat's line 14 pt over the pane's foot; queued messages 6 pt apart, each 10 pt
    /// inside its chip; Send and Stop 6 pt apart, nearer than two controls stand.
    public static let composer = (room: 3.0, foot: 14.0, chipGap: 6.0, chipPad: 10.0, buttonGap: 6.0)
    /// An empty chat: the harness's chip 14 pt over the title, its letters 3 pt inside it.
    public static let harness = (gap: 14.0, pad: 3.0)
    /// A person's message: the room round its words, and its share of the column at most.
    public static let saidPadding = (x: 12.0, y: 9.0), saidShare = 0.8
}
