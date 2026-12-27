import Foundation

/// Reads a Markdown file's lines into blocks (``MarkdownOutline``), from any block's first line, given only whether the block before
/// it was a list item. Each block is decided by its first line and extended by the lines after it, so a read that starts at a block's
/// start ends as a read of the whole file would there; ``read(from:afterItem:until:)`` stops where it can join the blocks read before.
struct MarkdownBlockReader {
    typealias Block = MarkdownOutline.Block
    typealias Kind = MarkdownOutline.Kind

    let text: NSString
    let lines: MarkdownShifted<MarkdownOutline.Line>
    /// How many lines the read went through, the ones it looked ahead to with them.
    private(set) var read = 0
    /// The index of the earlier read's block the read joined, where it stopped at one.
    private(set) var rejoined: Int?
    private var start = 0
    private var furthest = 0

    init(text: NSString, lines: MarkdownShifted<MarkdownOutline.Line>) {
        self.text = text
        self.lines = lines
    }

    private mutating func scan(_ index: Int) -> MarkdownLineScan {
        furthest = max(furthest, index)
        return MarkdownLineScan(text, lines[index])
    }

    /// The blocks from line `from`, the block before it a list item where `afterItem`, to the end; or, where `until` names an earlier
    /// read's block for the line a block would start at (and the state there), to that line, the block named in ``rejoined``.
    mutating func read(from: Int, afterItem: Bool, until: (Int, Bool) -> Int?) -> [Block] {
        start = from
        furthest = from
        var blocks: [Block] = []
        var index = from
        var after = afterItem
        while index < lines.count {
            if index > from, let rejoin = until(index, after) {
                rejoined = rejoin
                break
            }
            let first = scan(index)
            let (kind, end) = block(at: index, first: first, afterItem: after)
            blocks.append(Block(kind: kind, lines: index ..< end, afterItem: after))
            if kind != .blank { after = kind == .item || (after && first.columns >= 2) }
            index = end
        }
        read = furthest - start + 1
        return blocks
    }

    private mutating func block(at index: Int, first: MarkdownLineScan, afterItem: Bool) -> (Kind, Int) {
        if first.isBlank { return (.blank, extent(from: index) { $0.isBlank }) }
        if index == 0, let fence = first.frontMatterFence, let close = find(after: index, { $0.closesFrontMatter(fence) }) {
            return (.opaque(.frontMatter), close + 1)
        }
        if let fence = first.fence(anyIndent: afterItem) {
            let close = find(after: index) { $0.closes(fence) }
            return (.code, close.map { $0 + 1 } ?? lines.count)
        }
        if first.heading() != nil { return (.heading(level: first.heading()?.level ?? 1, setext: false), index + 1) }
        if first.isRule() { return (.rule, index + 1) }
        let html = first.html()
        if html.starts {
            if html.comment, !first.closesComment {
                return (.opaque(.html), (find(after: index) { $0.closesComment }).map { $0 + 1 } ?? lines.count)
            }
            return (.opaque(.html), extent(from: index) { !$0.isBlank })
        }
        if tableStarts(at: index, first) { return (.opaque(.table), extent(from: index) { !$0.isBlank }) }
        let definition = first.definition()
        if definition.starts {
            return definition.footnote ? (.opaque(.footnote), extent(from: index) { !$0.isBlank }) : (.opaque(.definition), index + 1)
        }
        if first.quote() != nil { return (.quote, extent(from: index) { $0.quote() != nil }) }
        if first.item(anyIndent: afterItem) != nil {
            var end = index + 1
            while end < lines.count {
                let next = scan(end)
                if next.isBlank || interrupts(next, at: end, inItem: true) { break }
                end += 1
            }
            return (.item, end)
        }
        if first.columns >= 4, !afterItem {
            var end = extent(from: index) { $0.isBlank || $0.columns >= 4 }
            while end > index + 1, scan(end - 1).isBlank { end -= 1 }
            return (.opaque(.indentedCode), end)
        }
        var end = index + 1
        while end < lines.count {
            let next = scan(end)
            if next.isBlank { break }
            if let level = next.underline() { return (.heading(level: level, setext: true), end + 1) }
            if interrupts(next, at: end, inItem: false) { break }
            end += 1
        }
        return (.paragraph, end)
    }

    /// Whether `line` (at `index`) starts a block of its own rather than going on with the paragraph, or the list item, before it.
    private mutating func interrupts(_ line: MarkdownLineScan, at index: Int, inItem: Bool) -> Bool {
        if line.fence() != nil || line.heading() != nil || line.isRule() || line.quote() != nil { return true }
        if let item = line.item(anyIndent: inItem) {
            if inItem { return true }
            if !item.empty(line), item.number == nil || item.number == 1 { return true }
        }
        let html = line.html()
        if html.starts, html.breaks { return true }
        return tableStarts(at: index, line)
    }

    /// A pipe table's header: a line with a pipe over a delimiter row.
    private mutating func tableStarts(at index: Int, _ line: MarkdownLineScan) -> Bool {
        guard line.hasPipe, index + 1 < lines.count else { return false }
        return scan(index + 1).isTableDelimiter()
    }

    /// The end of the run of lines from `index` that hold `holds` (the first always does).
    private mutating func extent(from index: Int, _ holds: (MarkdownLineScan) -> Bool) -> Int {
        var end = index + 1
        while end < lines.count, holds(scan(end)) { end += 1 }
        return end
    }

    /// The first line after `index` that holds `holds`.
    private mutating func find(after index: Int, _ holds: (MarkdownLineScan) -> Bool) -> Int? {
        var at = index + 1
        while at < lines.count {
            if holds(scan(at)) { return at }
            at += 1
        }
        return nil
    }
}
