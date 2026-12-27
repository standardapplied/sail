import Foundation

/// The rich editor's acts on whole lines: a text style, a list, a task's box, Return, Backspace at a block's start, typing that needs
/// a blank line to stand apart, a block taken away, and the marks the bar inserts in Markdown text.
public extension MarkdownEditor {
    // MARK: Text style

    /// The lines the selection touches as a level 1, 2 or 3 heading, or as words. An ATX heading's hashes are changed (its closing
    /// hashes kept, or taken away with them for words); a setext heading keeps its underline's style where the level has one (`=`
    /// for 1, `-` for 2); a list item's marker or a paragraph's start takes the hashes.
    func style(_ style: MarkdownStyle, _ selection: NSRange) -> MarkdownChange? {
        var edits: [MarkdownEdit] = []
        var underlined = Set<Int>()
        let hashes = String(repeating: "#", count: style.level) + " "
        for index in lines(selection) {
            let marks = marks(index)
            switch marks.role {
            case let .heading(level):
                guard level != style.level else { continue }
                let block = outline.blocks[outline.block(atLine: index)]
                if case .heading(_, true) = block.kind {
                    guard !underlined.contains(block.lines.lowerBound) else { continue }
                    underlined.insert(block.lines.lowerBound)
                    edits += setext(block.lines, to: style)
                } else if style == .body {
                    edits.append(MarkdownEdit(range: marks.lead, text: ""))
                    if marks.tail.length > 0 { edits.append(MarkdownEdit(range: marks.tail, text: "")) }
                } else {
                    let scan = MarkdownLineScan(text, marks.line)
                    let hashed = NSRange(location: marks.line.start + scan.lead, length: scan.run(of: MarkdownLineScan.hash, from: scan.lead))
                    edits.append(MarkdownEdit(range: hashed, text: String(repeating: "#", count: style.level)))
                }
            case .paragraph, .more:
                guard style != .body else { continue }
                let start = marks.role == .paragraph ? marks.line.start + MarkdownLineScan(text, marks.line).lead : marks.line.start
                let lead = marks.role == .paragraph ? NSRange(location: start, length: 0) : marks.lead
                edits.append(MarkdownEdit(range: lead, text: hashes))
            case .item:
                guard style != .body else { continue }
                edits.append(MarkdownEdit(range: marks.lead, text: hashes))
            default:
                continue
            }
        }
        guard !edits.isEmpty else { return nil }
        return MarkdownChange(edits: edits, selection: NSRange(location: shifted(selection.location, by: edits), length: 0))
    }

    private func setext(_ lines: Range<Int>, to style: MarkdownStyle) -> [MarkdownEdit] {
        let underline = outline.lines[lines.upperBound - 1]
        let scan = MarkdownLineScan(text, underline)
        switch style {
        case .title, .heading:
            let count = scan.run(of: scan.units[scan.lead], from: scan.lead)
            let range = NSRange(location: underline.start + scan.lead, length: count)
            return [MarkdownEdit(range: range, text: String(repeating: style == .title ? "=" : "-", count: count))]
        case .subheading, .body:
            let previous = outline.lines[lines.upperBound - 2]
            let removed = NSRange(location: previous.end, length: underline.end - previous.end)
            var edits = [MarkdownEdit(range: removed, text: "")]
            if style == .subheading {
                let first = outline.lines[lines.lowerBound]
                edits.append(MarkdownEdit(range: NSRange(location: first.start + MarkdownLineScan(text, first).lead, length: 0), text: "### "))
            }
            return edits
        }
    }

    // MARK: Lists

    /// The lines the selection touches as bullets or a checklist, or back to words where they all are already: a paragraph's line
    /// takes the file's bullet (and a box), an item keeps its marker and gains or loses its box, a number becomes the bullet.
    func list(_ style: MarkdownListStyle, _ selection: NSRange) -> MarkdownChange? {
        let all = lines(selection).map { marks($0) }.filter { $0.role != .blank }
        guard !all.isEmpty else { return nil }
        let isOn = all.allSatisfy { (marks: MarkdownLineMarks) -> Bool in
            guard marks.role == .item, let item = marks.item, item.number == nil else { return false }
            return (item.box != nil) == (style == .checklist)
        }
        let bullet = String(fileBullet)
        var edits: [MarkdownEdit] = []
        for marks in all {
            switch marks.role {
            case .item:
                guard let item = marks.item else { continue }
                if isOn {
                    edits.append(MarkdownEdit(range: marks.lead, text: ""))
                } else if item.number != nil {
                    let box = style == .checklist ? "[ ] " : ""
                    let replaced = NSRange(location: item.marker.location, length: NSMaxRange(marks.lead) - item.marker.location)
                    edits.append(MarkdownEdit(range: replaced, text: bullet + " " + box))
                } else if style == .checklist, item.box == nil {
                    edits.append(MarkdownEdit(range: NSRange(location: NSMaxRange(marks.lead), length: 0), text: "[ ] "))
                } else if style == .bullets, let box = item.box {
                    edits.append(MarkdownEdit(range: NSRange(location: box.location, length: NSMaxRange(marks.lead) - box.location), text: ""))
                }
            case .paragraph, .heading, .more:
                guard !isOn else { continue }
                let box = style == .checklist ? "[ ] " : ""
                let lead = marks.role == .paragraph ? NSRange(location: marks.line.start, length: MarkdownLineScan(text, marks.line).lead) : marks.lead
                var indent = ""
                if case .more = marks.role { indent = string(marks.lead) }
                if case .heading = marks.role, marks.tail.length > 0 { edits.append(MarkdownEdit(range: marks.tail, text: "")) }
                if case .heading = marks.role, marks.lead.length == 0 { continue }
                edits.append(MarkdownEdit(range: lead, text: indent + bullet + " " + box))
            default:
                continue
            }
        }
        guard !edits.isEmpty else { return nil }
        let caret = shifted(selection.location, by: edits)
        return MarkdownChange(edits: edits, selection: NSRange(location: caret, length: selection.length == 0 ? 0 : max(0, shifted(NSMaxRange(selection), by: edits) - caret)))
    }

    /// Where `offset` stands after `edits`: moved by every edit before it, and to the end of an edit it stood in.
    internal func shifted(_ offset: Int, by edits: [MarkdownEdit]) -> Int {
        var shift = 0
        for edit in edits.sorted(by: { $0.range.location < $1.range.location }) {
            let written = (edit.text as NSString).length
            if NSMaxRange(edit.range) < offset {
                shift += written - edit.range.length
            } else if edit.range.location <= offset {
                return edit.range.location + written + shift
            } else {
                break
            }
        }
        return offset + shift
    }

    /// The bullet the file's lists use: its first bullet item's, else `-`.
    internal var fileBullet: Character {
        for block in outline.blocks where block.kind == .item {
            if let bullet = marks(block.lines.lowerBound).item?.bullet { return bullet }
        }
        return "-"
    }

    /// A task's box ticked, or unticked: its one character inside the brackets.
    func tick(line index: Int) -> MarkdownChange? {
        guard let box = marks(index).item?.box, let item = marks(index).item else { return nil }
        let inside = NSRange(location: box.location + 1, length: 1)
        return MarkdownChange(edits: [MarkdownEdit(range: inside, text: item.ticked ? " " : "x")], selection: NSRange(location: NSMaxRange(marks(index).words), length: 0))
    }

    // MARK: Keys

    /// Return in the rich editor: in a list item, a new item in the list's own marker (the next number, an open box), the words after
    /// the caret with it; on an empty item or quote line, the list or quote ended; in a paragraph or heading, a new block after a blank
    /// line. Nil (a plain line break, the text view's own) in code, opaque blocks, blank lines, and for a selection.
    func returnKey(_ selection: NSRange) -> MarkdownChange? {
        guard selection.length == 0 else { return nil }
        let caret = selection.location
        let index = outline.line(at: caret)
        let marks = marks(index)
        let breaks = lineBreak
        switch marks.role {
        case .item:
            guard let item = marks.item else { return nil }
            if MarkdownLineScan(text, marks.line).blank(from: NSMaxRange(marks.lead) - marks.line.start), isLastLine(index) {
                return MarkdownChange(edits: [MarkdownEdit(range: NSRange(location: marks.line.start, length: marks.line.end - marks.line.start), text: "")], selection: NSRange(location: marks.line.start, length: 0))
            }
            guard caret >= NSMaxRange(marks.lead) else { return nil }
            return nextItem(after: item, at: selection, line: marks.line)
        case .more:
            let first = outline.blocks[outline.block(atLine: index)].lines.lowerBound
            let head = self.marks(first)
            guard let item = head.item else { return nil }
            return nextItem(after: item, at: selection, line: head.line)
        case .quote:
            if marks.words.length == 0 || MarkdownLineScan(text, marks.line).blank(from: marks.words.location - marks.line.start) {
                return MarkdownChange(edits: [MarkdownEdit(range: marks.lead, text: "")], selection: NSRange(location: marks.line.start, length: 0))
            }
            let next = breaks + "> "
            return MarkdownChange(edits: [MarkdownEdit(range: selection, text: next)], selection: NSRange(location: caret + (next as NSString).length, length: 0))
        case .paragraph, .heading:
            let block = outline.blocks[outline.block(atLine: index)]
            var at = caret
            if case .heading(_, true) = block.kind, caret == marks.line.end, index == block.lines.upperBound - 2 {
                at = outline.lines[block.lines.upperBound - 1].end
            } else if marks.tail.length > 0, caret >= marks.tail.location {
                at = marks.line.end
            }
            let blank = breaks + breaks
            return MarkdownChange(edits: [MarkdownEdit(range: NSRange(location: at, length: 0), text: blank)], selection: NSRange(location: at + (blank as NSString).length, length: 0))
        default:
            return nil
        }
    }

    /// A new item after `item` (whose marker's line is `line`) at the caret: its indent, the next number or the same bullet, an open
    /// box where it has one.
    private func nextItem(after item: MarkdownItemMark, at selection: NSRange, line: MarkdownOutline.Line) -> MarkdownChange {
        let indent = string(NSRange(location: line.start, length: item.marker.location - line.start))
        let marker = item.number.map { String($0 + 1) + String(item.delimiter ?? ".") } ?? String(item.bullet ?? "-")
        let next = lineBreak + indent + marker + " " + (item.box == nil ? "" : "[ ] ")
        return MarkdownChange(edits: [MarkdownEdit(range: selection, text: next)], selection: NSRange(location: selection.location + (next as NSString).length, length: 0))
    }

    private func isLastLine(_ index: Int) -> Bool {
        outline.blocks[outline.block(atLine: index)].lines.upperBound - 1 == index
    }

    /// Backspace in the rich editor: at a heading's, item's or quote's first words, the block lowered to words (its marks taken
    /// away); right after a hidden mark, the word's last letter before it taken (and a run left with no words taken whole). Nil for
    /// the text view's own.
    func backspace(_ selection: NSRange) -> MarkdownChange? {
        guard selection.length == 0, selection.location > 0 else { return nil }
        let caret = selection.location
        let marks = marks(outline.line(at: caret))
        let runs = MarkdownEditor.merged(marks.hidden)
        let leadRun = marks.lead.length > 0 ? runs.first { $0.location == marks.lead.location } ?? marks.lead : marks.lead
        if marks.lead.length > 0, caret == NSMaxRange(marks.lead) || caret == NSMaxRange(leadRun) {
            switch marks.role {
            case .heading:
                var edits = [MarkdownEdit(range: marks.lead, text: "")]
                if marks.tail.length > 0 { edits.append(MarkdownEdit(range: marks.tail, text: "")) }
                return MarkdownChange(edits: edits, selection: NSRange(location: caret - marks.lead.length, length: 0))
            case .item, .quote:
                return MarkdownChange(edits: [MarkdownEdit(range: marks.lead, text: "")], selection: NSRange(location: caret - marks.lead.length, length: 0))
            default:
                return nil
            }
        }
        guard let run = runs.first(where: { NSMaxRange($0) == caret }), run.location > marks.line.start, run.location > NSMaxRange(marks.lead) || marks.lead.length == 0 else {
            return nil
        }
        let taken = composed(endingAt: run.location)
        var removed = taken
        while let span = marks.spans.first(where: { $0.words == removed && $0.close.length > 0 }) {
            removed = span.whole
        }
        return MarkdownChange(edits: [MarkdownEdit(range: removed, text: "")], selection: NSRange(location: removed.location, length: 0))
    }

    /// The whole character (a surrogate pair, an emoji's sequence) that ends at `end`.
    private func composed(endingAt end: Int) -> NSRange {
        let range = text.rangeOfComposedCharacterSequence(at: end - 1)
        return NSRange(location: range.location, length: end - range.location)
    }

    // MARK: Typing

    /// Typing in the rich editor, `words` in place of `range`, where it needs more than the text view's own edit: a deletion that
    /// would take one mark of a pair keeps that mark (and one starting in a line's hidden marks keeps them); words typed on a blank
    /// line between blocks stand apart from them with a blank line; `[ ] ` at a line's start becomes a task; line breaks in the
    /// file's own. Nil where the text view's own edit is right.
    func replace(_ range: NSRange, with words: String) -> MarkdownChange? {
        let typed = broken(words)
        let written = (typed as NSString).length
        var deletions = protected(range)
        let protectedHere = deletions != [range]
        if let change = blankLine(range, typed: typed), !protectedHere { return change }
        if let change = box(range, typed: typed), !protectedHere { return change }
        guard protectedHere || typed != words else { return nil }
        if deletions.isEmpty { deletions = [NSRange(location: range.location, length: 0)] }
        let at = deletions[0].location
        var edits = deletions.map { MarkdownEdit(range: $0, text: "") }
        if written > 0 {
            edits[0] = MarkdownEdit(range: deletions[0], text: typed)
        }
        return MarkdownChange(edits: edits, selection: NSRange(location: at + written, length: 0))
    }

    /// The parts of `range` a deletion takes: without a mark whose partner it does not take, and without a line's hidden marks where
    /// it starts in them and ends on that line.
    private func protected(_ range: NSRange) -> [NSRange] {
        guard range.length > 0 else { return [range] }
        var kept: [NSRange] = []
        let span = lines(range)
        for index in span {
            let marks = marks(index)
            if index == span.lowerBound, span.count == 1, marks.lead.length > 0, range.location < NSMaxRange(marks.lead), range.location >= marks.lead.location,
               NSMaxRange(range) > NSMaxRange(marks.lead) {
                kept.append(NSRange(location: range.location, length: NSMaxRange(marks.lead) - range.location))
            }
            for inline in marks.spans where inline.close.length > 0 {
                let open = NSIntersectionRange(inline.open, range).length == inline.open.length
                let close = NSIntersectionRange(inline.close, range).length == inline.close.length
                if open != close { kept.append(open ? inline.open : inline.close) }
            }
        }
        guard !kept.isEmpty else { return [range] }
        var parts: [NSRange] = []
        var start = range.location
        for hold in MarkdownEditor.merged(kept) {
            if hold.location > start { parts.append(NSRange(location: start, length: hold.location - start)) }
            start = max(start, NSMaxRange(hold))
        }
        if start < NSMaxRange(range) { parts.append(NSRange(location: start, length: NSMaxRange(range) - start)) }
        return parts
    }

    /// Words typed on a blank line with a block right before or after it: a blank line put between, so the words are a block of their
    /// own and do not go on with the paragraph or list beside them.
    private func blankLine(_ range: NSRange, typed: String) -> MarkdownChange? {
        guard range.length == 0, !typed.isEmpty, typed.first != "\n", typed.first != "\r" else { return nil }
        let index = outline.line(at: range.location)
        guard outline.blocks[outline.block(atLine: index)].kind == .blank else { return nil }
        let before = index > 0 && !isBlank(index - 1)
        let after = index + 1 < outline.lines.count && !isBlank(index + 1)
        guard before || after else { return nil }
        let breaks = lineBreak
        let words = (before ? breaks : "") + typed + (after ? breaks : "")
        let caret = range.location + (before ? (breaks as NSString).length : 0) + (typed as NSString).length
        return MarkdownChange(edits: [MarkdownEdit(range: range, text: words)], selection: NSRange(location: caret, length: 0))
    }

    private func isBlank(_ index: Int) -> Bool {
        let line = outline.lines[index]
        return MarkdownLineScan(text, line).isBlank
    }

    /// `[ ] ` (or `[x] `) typed at the start of a paragraph's line: the file's bullet put before it, a task.
    private func box(_ range: NSRange, typed: String) -> MarkdownChange? {
        guard range.length == 0, typed == " " else { return nil }
        let index = outline.line(at: range.location)
        let marks = marks(index)
        guard marks.role == .paragraph else { return nil }
        let start = marks.line.start + MarkdownLineScan(text, marks.line).lead
        guard range.location - start == 3 else { return nil }
        let before = string(NSRange(location: start, length: 3))
        guard before == "[ ]" || before == "[x]" || before == "[X]" else { return nil }
        let bullet = String(fileBullet) + " "
        let edits = [MarkdownEdit(range: NSRange(location: start, length: 0), text: bullet), MarkdownEdit(range: range, text: " ")]
        return MarkdownChange(edits: edits, selection: NSRange(location: range.location + 1 + (bullet as NSString).length, length: 0))
    }

    // MARK: Blocks

    /// Block `index` taken away, with the blank run after it (or before it, at the end), so the blocks either side keep one blank
    /// line between them.
    func delete(block index: Int) -> MarkdownChange? {
        guard outline.blocks.indices.contains(index), outline.blocks[index].kind != .blank else { return nil }
        var lines = outline.blocks[index].lines
        if index + 1 < outline.blocks.count, outline.blocks[index + 1].kind == .blank, index > 0, outline.blocks[index - 1].kind == .blank {
            lines = lines.lowerBound ..< outline.blocks[index + 1].lines.upperBound
        }
        var range = outline.range(ofLines: lines)
        if lines.upperBound == outline.lines.count, lines.lowerBound > 0 {
            let previous = outline.lines[lines.lowerBound - 1]
            range = NSRange(location: previous.end, length: NSMaxRange(range) - previous.end)
        }
        return MarkdownChange(edits: [MarkdownEdit(range: range, text: "")], selection: NSRange(location: range.location, length: 0))
    }

    // MARK: Markdown text

    /// The bar's marks in Markdown text: a heading's hash at the line's start (one more for a heading), strong marks or a backtick
    /// round the selection (or a pair to type between), a bullet or a task box at the line's start, and a link round the selection
    /// with the caret where its address goes.
    func mark(_ mark: MarkdownMark, _ selection: NSRange) -> MarkdownChange {
        let line = outline.lines[outline.line(at: selection.location)]
        let start = line.start + MarkdownLineScan(text, line).lead
        func wrap(_ open: String, _ close: String, caretInClose: Bool = false) -> MarkdownChange {
            let edits = [MarkdownEdit(range: NSRange(location: selection.location, length: 0), text: open), MarkdownEdit(range: NSRange(location: NSMaxRange(selection), length: 0), text: close)]
            let opened = (open as NSString).length
            if caretInClose { return MarkdownChange(edits: edits, selection: NSRange(location: NSMaxRange(selection) + opened + (close as NSString).length - 1, length: 0)) }
            let moved = selection.length == 0 ? NSRange(location: selection.location + opened, length: 0) : NSRange(location: selection.location + opened, length: selection.length)
            return MarkdownChange(edits: edits, selection: moved)
        }
        func prefix(_ words: String) -> MarkdownChange {
            let grown = (words as NSString).length
            return MarkdownChange(edits: [MarkdownEdit(range: NSRange(location: start, length: 0), text: words)], selection: NSRange(location: selection.location + grown, length: selection.length))
        }
        switch mark {
        case .heading:
            let isHeading = MarkdownLineScan(text, line).heading() != nil
            return prefix(isHeading ? "#" : "# ")
        case .bold: return wrap(marker(.bold), marker(.bold))
        case .code: return wrap("`", "`")
        case .bullets: return prefix(String(fileBullet) + " ")
        case .checklist:
            if let item = MarkdownLineScan(text, line).item(anyIndent: true), item.box == nil {
                return MarkdownChange(edits: [MarkdownEdit(range: NSRange(location: line.start + item.words, length: 0), text: "[ ] ")], selection: NSRange(location: selection.location + 4, length: selection.length))
            }
            return prefix(String(fileBullet) + " [ ] ")
        case .link:
            return selection.length == 0 ? wrap("[", "]()") : wrap("[", "]()", caretInClose: true)
        }
    }
}
