import SailDesign

/// A conversation's rows as heights, one under another: each measured once it was in sight and
/// estimated before, so a view is made only for the rows near what the person reads and ten
/// thousand rows cost what a screen of them costs. It says where each row stands, which rows lie
/// between two heights, and which row is first in sight, so what the person reads stays put while
/// the rows above it are measured. The same on every device.
public struct ConversationHeights: Equatable, Sendable {
    /// Where the first row in sight stands: the row, and how far its top is above what is shown.
    public struct Anchor: Equatable, Sendable {
        public let row: Int, offset: Double
    }

    private var heights: [Double] = []
    private var measured: [Bool] = []
    private var listed: [Bool] = []
    private var folded: [Bool] = []
    /// Each row's top as last summed, the first at zero.
    public private(set) var tops: [Double] = []
    /// The rows' height as last summed, the gaps between them in it.
    public private(set) var height = 0.0
    /// The row that takes no room: the open call the working line speaks for.
    public var held: Int?

    public init() {}

    public var count: Int { heights.count }

    /// A row's height: measured, or its estimate still.
    public subscript(row: Int) -> Double { heights[row] }

    /// A row come: `estimate` tall until it is measured; `listed` when it reads as one list with
    /// its like.
    public mutating func append(_ estimate: Double, listed: Bool) {
        heights.append(estimate)
        measured.append(false)
        self.listed.append(listed)
        folded.append(false)
    }

    /// `row` takes no room while `folded`: a step of a run shut, or a permission its call's row says.
    public mutating func fold(_ row: Int, _ folded: Bool) {
        self.folded[row] = folded
    }

    /// Whether `row` takes room: neither held nor folded.
    public func takesRoom(_ row: Int) -> Bool {
        row != held && !folded[row]
    }

    /// Whether `row` is to be measured: never yet, or changed since.
    public func unmeasured(_ row: Int) -> Bool {
        !measured[row]
    }

    public mutating func measure(_ row: Int, as height: Double) {
        heights[row] = height
        measured[row] = true
    }

    /// `row` changed: what it measured is its estimate until it is measured again; whether it is
    /// `listed` is as it is now.
    public mutating func forget(_ row: Int, listed: Bool) {
        measured[row] = false
        self.listed[row] = listed
    }

    /// The column's width or the text's size changed: every height is an estimate again.
    public mutating func forgetAll() {
        measured = measured.map { _ in false }
    }

    /// Tool rows and folded requests one after another read as one list, at the tool rows' pitch:
    /// the gap after `row` before the next row that takes room.
    public func gap(after row: Int) -> Double {
        let next = heights.indices.dropFirst(row + 1).first(where: takesRoom)
        return next.map { gap(between: row, and: $0) } ?? ConversationMeasure.gap
    }

    private func gap(between row: Int, and next: Int) -> Double {
        listed[row] && listed[next] ? ConversationMeasure.listedGap : ConversationMeasure.gap
    }

    /// Each row's top from the heights as they are now, the gap between each row that takes room
    /// and the next; a row that takes none stands where the one before it ends.
    public mutating func sum() {
        tops = []
        tops.reserveCapacity(count)
        var y = 0.0, last: Int?
        for row in heights.indices {
            guard takesRoom(row) else {
                tops.append(y)
                continue
            }
            if let last { y += gap(between: last, and: row) }
            tops.append(y)
            y += heights[row]
            last = row
        }
        height = y
    }

    /// The rows any part of which lies between `from` and `to`, as last summed.
    public func rows(from: Double, to: Double) -> Range<Int> {
        guard !tops.isEmpty else { return 0 ..< 0 }
        let first = max(0, firstTop { $0 + 1 > from } - 1)
        var last = first
        while last < tops.count, tops[last] < to {
            last += 1
        }
        return first ..< max(first, last)
    }

    /// The last rows that fill `height`, as measured or estimated.
    public func rowsFromTheEnd(covering height: Double) -> Range<Int> {
        var first = count, covered = 0.0
        while first > 0, covered < height {
            first -= 1
            covered += takesRoom(first) ? heights[first] + ConversationMeasure.gap : 0
        }
        return first ..< count
    }

    /// The row standing at `y`, as last summed, and how far its top is above it.
    public func anchor(at y: Double) -> Anchor? {
        guard !tops.isEmpty else { return nil }
        let row = max(0, firstTop { $0 > y } - 1)
        return Anchor(row: row, offset: y - tops[row])
    }

    /// Where `anchor`'s row stands now, the same part of it at the top of what is shown; nil once
    /// the row is gone.
    public func place(of anchor: Anchor) -> Double? {
        tops.indices.contains(anchor.row) ? tops[anchor.row] + anchor.offset : nil
    }

    /// The first row whose top is `past`, or the count where none is: tops only ever rise.
    private func firstTop(_ past: (Double) -> Bool) -> Int {
        var low = 0, high = tops.count
        while low < high {
            let middle = (low + high) / 2
            if past(tops[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

public extension ChatModel.Row {
    /// How tall the row is taken to be before it is measured, in a column `width` wide, the text
    /// `scale` times its usual size: its words at about 7.5 pt a character of the body, a code
    /// block's lines, a tool's one line.
    func estimate(width: Double, scale: Double = 1) -> Double {
        let perLine = max(1, width > 0 ? width / (Estimate.character * scale) : Estimate.line)
        switch kind {
        case let .said(words, attachments):
            let line = TextStyle.body.lineHeight * scale
            return ((Double(words.count) / (perLine * ConversationMeasure.saidShare)).rounded(.up) + Double(attachments.count)) * line + 2 * ConversationMeasure.saidPadding.y
        case let .text(text): return text.blocks.blocks.reduce(0.0) { $0 + Estimate.block($1, perLine: perLine, scale: scale) + ConversationMeasure.blockGap }
        case .tool: return ConversationMeasure.listedRow * scale
        case let .request(request) where request.asksOnACard: return Estimate.card
        case .failed: return Estimate.failed
        case .request, .note: return TextStyle.small.lineHeight * scale
        case .signedOut: return ButtonSize.small.height * scale
        }
    }
}

/// What a row is taken to be before it is measured.
private enum Estimate {
    /// A character of the body at its usual size, and a line's characters where no width is known.
    static let character = 7.5, line = 70.0
    /// A card that asks, and the turn's failure.
    static let card = 160.0, failed = 80.0
    /// A code block over its lines: its head, its hairline and the room round its code.
    static let codeHead = 47.0

    static func block(_ block: MessageBlocks.Block, perLine: Double, scale: Double) -> Double {
        let line = TextStyle.body.lineHeight * scale
        func lines(_ text: String) -> Double {
            max(1, (Double(text.count) / perLine).rounded(.up)) * line
        }
        switch block {
        case let .paragraph(text), let .heading(_, text): return lines(text)
        case let .code(_, code):
            let line = TextStyle.code.lineHeight * scale
            return Double(code.split(separator: "\n", omittingEmptySubsequences: false).count) * line + codeHead
        case let .list(_, items): return items.joined().reduce(0) { $0 + Estimate.block($1, perLine: perLine, scale: scale) }
        case let .quote(blocks): return blocks.reduce(0) { $0 + Estimate.block($1, perLine: perLine, scale: scale) }
        case .rule: return Look.hairline + ConversationMeasure.blockGap
        case let .table(table): return (ConversationMeasure.tableRow.head + Double(table.rows.count) * ConversationMeasure.tableRow.body) * scale
        }
    }
}
