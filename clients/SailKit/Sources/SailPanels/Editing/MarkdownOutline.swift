import Foundation

/// A Markdown file as the rich editor holds it: its lines, each with its own line break, and its blocks, each a run of whole lines,
/// together covering the file byte for byte. The editor never prints a tree back: the file's text is what it edits, and this outline
/// only says what each line is, so a block the person does not touch is never rewritten, and one they do keeps its own marks.
///
/// Read: front matter, fenced code (closed only by a fence of its character at least as long), ATX and setext headings, paragraphs,
/// list items (bullets, numbers, task boxes), quotes, thematic breaks, and blank runs. What the editor does not draw faithfully is an
/// opaque block, shown and edited as its raw text: tables, HTML, link reference definitions, footnotes, and indented code.
///
/// Offsets are UTF-16, as the text view counts them. An edit is read again only around where it fell (``edited(_:replaced:length:)``),
/// so typing costs work in proportion to the block typed in, not the file.
public struct MarkdownOutline: Sendable {
    /// One line: where it starts, where its words end, and where the next starts (after its line break, `\n`, `\r\n` or `\r`).
    public struct Line: Equatable, Sendable {
        public var start: Int
        public var end: Int
        public var next: Int
    }

    /// What an opaque block holds.
    public enum Opaque: Equatable, Sendable {
        case frontMatter, table, html, definition, footnote, indentedCode
    }

    public enum Kind: Equatable, Sendable {
        case blank
        case paragraph
        case heading(level: Int, setext: Bool)
        /// A list item: its marker's line and the lines that go on with it.
        case item
        case quote
        /// Fenced code, its fences with it.
        case code
        case rule
        case opaque(Opaque)
    }

    public struct Block: Equatable, Sendable {
        public var kind: Kind
        public var lines: Range<Int>
        /// The block follows a list item (indented lines go on with the list rather than being code): the one thing a block's reading
        /// takes from what stands before it.
        var afterItem: Bool
    }

    public private(set) var lines: MarkdownShifted<Line>
    public private(set) var blocks: MarkdownShifted<Block>
    /// How many lines the last read went through: the whole file at first, the lines around an edit after.
    public private(set) var lastRead = 0
    /// The lines the last edit changed how they are drawn: the lines it split where the blocks around it kept their kinds and
    /// lengths (a keystroke in a long table repaints its line, not the table), else every block read again.
    public private(set) var repaint: Range<Int> = 0 ..< 0

    public init(_ text: NSString) {
        lines = MarkdownShifted(Self.split(text, from: 0, to: text.length))
        var reader = MarkdownBlockReader(text: text, lines: lines)
        blocks = MarkdownShifted(reader.read(from: 0, afterItem: false) { _, _ in nil })
        lastRead = reader.read
    }

    // MARK: Finding

    /// The index of the line `offset` stands on (an offset at a line's break is that line's; the text's end is the last line's).
    public func line(at offset: Int) -> Int {
        var low = 0, high = lines.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lines[middle].start <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The index of the block that holds line `line`.
    public func block(atLine line: Int) -> Int {
        var low = 0, high = blocks.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if blocks[middle].lines.lowerBound <= line { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The text of block `index`, its last line's break with it.
    public func range(of index: Int) -> NSRange {
        let block = blocks[index]
        let start = lines[block.lines.lowerBound].start
        return NSRange(location: start, length: lines[block.lines.upperBound - 1].next - start)
    }

    /// The text of lines `lines`, the last one's break with it.
    public func range(ofLines range: Range<Int>) -> NSRange {
        let start = lines[range.lowerBound].start
        return NSRange(location: start, length: lines[range.upperBound - 1].next - start)
    }

    // MARK: Editing

    /// The text is now `text`, where `replaced` (in the text before) was replaced by `length` units. The lines around the edit are
    /// split again and the blocks read again from the block before the edit until a block starts where one started before, in the
    /// same state; the rest are moved. Answers the indices of the blocks read again, which are the ones to draw again.
    @discardableResult
    public mutating func edited(_ text: NSString, replaced: NSRange, length: Int) -> Range<Int> {
        let delta = length - replaced.length
        let first = max(0, line(at: replaced.location) - 1)
        let last = line(at: NSMaxRange(replaced))
        let from = lines[first].start
        let oldEnd = lines[last].next
        let isEnd = last == lines.count - 1
        let newEnd = isEnd ? text.length : oldEnd + delta
        let split = Self.split(text, from: from, to: newEnd, last: isEnd)
        let lineDelta = split.count - (last - first + 1)
        lines.replace(first ..< (last + 1), with: split, movingRestBy: delta)
        var restart = block(atLine: first)
        if restart > 0, blocks[restart - 1].kind != .blank { restart -= 1 }
        if blocks[0].kind != .opaque(.frontMatter), let fence = MarkdownLineScan(text, lines[0]).frontMatterFence,
           (first ..< (first + split.count)).contains(where: { MarkdownLineScan(text, lines[$0]).closesFrontMatter(fence) && $0 > 0 }) {
            restart = 0
        }
        let editedTo = last + 1 + lineDelta
        var reader = MarkdownBlockReader(text: text, lines: lines)
        let read = Self.reread(&reader, blocks: blocks, from: restart, editedTo: editedTo, lineDelta: lineDelta)
        lastRead = reader.read
        let end = reader.rejoined ?? blocks.count
        let same = end - restart == read.count && zip(restart ..< end, read).allSatisfy { (index: Int, block: Block) -> Bool in
            let was = blocks[index]
            return was.kind == block.kind && was.lines.count == block.lines.count && was.afterItem == block.afterItem
        }
        let readLines = (read.first?.lines.lowerBound ?? first) ..< (read.last?.lines.upperBound ?? first)
        repaint = same ? max(0, first) ..< min(lines.count, max(first + 1, editedTo)) : readLines
        blocks.replace(restart ..< end, with: read, movingRestBy: lineDelta)
        return restart ..< (restart + read.count)
    }

    /// The blocks read again from block `restart` of `old`, until a block starts at a line past the edit (`editedTo` and on, in the
    /// edited text) where one of `old` started (`lineDelta` lines before), in the same state.
    private static func reread(_ reader: inout MarkdownBlockReader, blocks old: MarkdownShifted<Block>, from restart: Int, editedTo: Int, lineDelta: Int) -> [Block] {
        let resync = { (line: Int, afterItem: Bool) -> Int? in
            guard line >= editedTo else { return nil }
            let was = line - lineDelta
            var low = restart, high = old.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if old[middle].lines.lowerBound <= was { low = middle } else { high = middle - 1 }
            }
            guard old[low].lines.lowerBound == was, old[low].afterItem == afterItem else { return nil }
            return low
        }
        return reader.read(from: old[restart].lines.lowerBound, afterItem: old[restart].afterItem, until: resync)
    }

    // MARK: Lines

    /// The lines of `text` from `from` (a line's start) to `to` (a line's start, or the text's end); where `last`, the region is the
    /// text's end and a break that ends it opens an empty last line.
    static func split(_ text: NSString, from: Int, to: Int, last: Bool = true) -> [Line] {
        var found: [Line] = []
        var start = from, at = from
        while at < to {
            let unit = text.character(at: at)
            if unit == 10 || unit == 13 {
                var next = at + 1
                if unit == 13, next < text.length, text.character(at: next) == 10 { next += 1 }
                found.append(Line(start: start, end: at, next: next))
                start = next
                at = next
            } else {
                at += 1
            }
        }
        if last || start < to { found.append(Line(start: start, end: to, next: to)) }
        return found
    }
}

extension MarkdownOutline: Equatable {
    /// Two outlines are equal where their lines and blocks are; how much was read to make them is no part of what they are.
    public static func == (one: MarkdownOutline, other: MarkdownOutline) -> Bool {
        one.lines == other.lines && one.blocks == other.blocks
    }
}
