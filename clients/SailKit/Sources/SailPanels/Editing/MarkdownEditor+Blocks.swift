import Foundation

/// The rich editor's acts on whole lines: a text style, a list, a task's box, Return, every edit the text view makes (each answered
/// so no part of a mark is ever touched), and the marks the bar inserts in Markdown text.
public extension MarkdownEditor {
    // MARK: Text style

    /// The lines the selection touches as a level 1, 2 or 3 heading, or as words. An ATX heading's hashes are changed (its closing
    /// hashes kept, or taken away with them for words); a setext heading keeps its underline's style where the level has one (`=`
    /// for 1, `-` for 2); a list item's marker or a paragraph's start takes the hashes. A heading lowered to words keeps the line
    /// after it apart where that line would go on with it or underline it. A setext heading of more than one line is not made a
    /// subheading (one ATX line cannot hold it): nil.
    func style(_ style: MarkdownStyle, _ selection: NSRange) -> MarkdownChange? {
        acted(styling(style, whole(selection)))
    }

    private func styling(_ style: MarkdownStyle, _ selection: NSRange) -> MarkdownChange? {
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
                    guard let made = setext(block.lines, to: style) else { return nil }
                    edits += made
                } else if style == .body {
                    var lowered = [MarkdownEdit(range: marks.lead, text: "")]
                    if marks.tail.length > 0 { lowered.append(MarkdownEdit(range: marks.tail, text: "")) }
                    edits += lowered
                    if let apart = keptApart(index, lowered) { edits.append(apart) }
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

    private func setext(_ lines: Range<Int>, to style: MarkdownStyle) -> [MarkdownEdit]? {
        let underline = outline.lines[lines.upperBound - 1]
        let scan = MarkdownLineScan(text, underline)
        switch style {
        case .title, .heading:
            let count = scan.run(of: scan[scan.lead], from: scan.lead)
            let range = NSRange(location: underline.start + scan.lead, length: count)
            return [MarkdownEdit(range: range, text: String(repeating: style == .title ? "=" : "-", count: count))]
        case .subheading:
            guard lines.count == 2 else { return nil }
            let first = outline.lines[lines.lowerBound]
            let removed = NSRange(location: first.end, length: underline.end - first.end)
            let heading = MarkdownEdit(range: NSRange(location: first.start + MarkdownLineScan(text, first).lead, length: 0), text: "### ")
            return [MarkdownEdit(range: removed, text: ""), heading]
        case .body:
            let previous = outline.lines[lines.upperBound - 2]
            let removed = NSRange(location: previous.end, length: underline.end - previous.end)
            let joins = merges(string(NSRange(location: previous.start, length: previous.end - previous.start)), after: lines.upperBound)
            return [MarkdownEdit(range: removed, text: joins ? lineBreak : "")]
        }
    }

    /// The blank line a heading lowered to words at line `index` (by `edits` within it) needs, where the line after it would go on
    /// with it or underline it; nil where it stands apart already.
    private func keptApart(_ index: Int, _ edits: [MarkdownEdit]) -> MarkdownEdit? {
        let line = outline.lines[index]
        let words = NSMutableString(string: string(NSRange(location: line.start, length: line.end - line.start)))
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) where edit.range.location >= line.start && NSMaxRange(edit.range) <= line.end {
            words.replaceCharacters(in: NSRange(location: edit.range.location - line.start, length: edit.range.length), with: edit.text)
        }
        guard merges(words as String, after: index + 1) else { return nil }
        return MarkdownEdit(range: NSRange(location: line.end, length: 0), text: lineBreak)
    }

    /// Whether a paragraph line of `words` would go on with the lines from `next` on (be read as one block with them).
    private func merges(_ words: String, after next: Int) -> Bool {
        guard next < outline.lines.count else { return false }
        let following = (next ..< min(outline.lines.count, next + 2)).map { (index: Int) -> String in
            let line = outline.lines[index]
            return string(NSRange(location: line.start, length: line.end - line.start))
        }
        let snippet = ([words] + following).joined(separator: "\n") as NSString
        return (MarkdownOutline(snippet).blocks.first?.lines.count ?? 1) > 1
    }

    // MARK: Lists

    /// The lines the selection touches as bullets or a checklist, or back to words where they all are already: a paragraph's line
    /// takes the file's bullet (and a box), an item keeps its marker and gains or loses its box, a number becomes the bullet (a
    /// numbered task keeps its box, ticked or not, as a checklist).
    func list(_ style: MarkdownListStyle, _ selection: NSRange) -> MarkdownChange? {
        acted(listing(style, whole(selection)))
    }

    private func listing(_ style: MarkdownListStyle, _ selection: NSRange) -> MarkdownChange? {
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
                } else if item.number != nil, style == .checklist, item.box != nil {
                    edits.append(MarkdownEdit(range: item.marker, text: bullet))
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
        acted(ticking(index))
    }

    private func ticking(_ index: Int) -> MarkdownChange? {
        guard let box = marks(index).item?.box, let item = marks(index).item else { return nil }
        let inside = NSRange(location: box.location + 1, length: 1)
        return MarkdownChange(edits: [MarkdownEdit(range: inside, text: item.ticked ? " " : "x")], selection: NSRange(location: NSMaxRange(marks(index).words), length: 0))
    }

    // MARK: Return

    /// Return in the rich editor: in a list item, a new item in the list's own lead (its indent, the next number or the same bullet,
    /// its own spacing, an open box), the words after the caret with it; in a quote, the line's own quote marks (and its item's,
    /// where it holds one); on an empty item or quote line, the list or quote ended; in a paragraph or heading, a new block after a
    /// blank line. Nil (a plain line break) in code, opaque blocks, blank lines, and for a selection.
    func returnKey(_ selection: NSRange) -> MarkdownChange? {
        acted(returning(whole(selection)))
    }

    private func returning(_ selection: NSRange) -> MarkdownChange? {
        guard selection.length == 0 else { return nil }
        let caret = selection.location
        let index = outline.line(at: caret)
        let marks = marks(index)
        let breaks = lineBreak
        let split = splitting(marks, at: caret)
        switch marks.role {
        case .item:
            guard let item = marks.item else { return nil }
            if MarkdownLineScan(text, marks.line).blank(from: NSMaxRange(marks.lead) - marks.line.start), isLastLine(index) {
                return MarkdownChange(edits: [MarkdownEdit(range: NSRange(location: marks.line.start, length: marks.line.end - marks.line.start), text: "")], selection: NSRange(location: marks.line.start, length: 0))
            }
            guard caret >= NSMaxRange(marks.lead) else { return nil }
            return split.change(breaks + nextLead(item, lead: marks.lead, line: marks.line))
        case .more:
            let head = self.marks(outline.blocks[outline.block(atLine: index)].lines.lowerBound)
            guard let item = head.item else { return nil }
            return split.change(breaks + nextLead(item, lead: head.lead, line: head.line))
        case .quote:
            if split.close.isEmpty, split.open.isEmpty { return quoteReturn(marks, at: selection) }
            return split.change(breaks + string(marks.lead))
        case .paragraph, .heading:
            let block = outline.blocks[outline.block(atLine: index)]
            if case .heading(_, true) = block.kind, caret == marks.line.end, index == block.lines.upperBound - 2 {
                return inserted(breaks + breaks, at: NSRange(location: outline.lines[block.lines.upperBound - 1].end, length: 0))
            } else if marks.tail.length > 0, caret >= marks.tail.location {
                return inserted(breaks + breaks, at: NSRange(location: marks.line.end, length: 0))
            }
            return split.change(breaks + breaks)
        default:
            return nil
        }
    }

    /// Where Return breaks a line, and the marks it closes before the break and opens again after it.
    private struct Split {
        /// Where the closing marks go (before any spaces the caret stands after), where the break goes, and where the reopening marks go
        /// (after any spaces the caret stands before).
        let closeAt: Int
        let at: Int
        let openAt: Int
        let close: String
        let open: String

        func change(_ breaks: String) -> MarkdownChange {
            var edits: [MarkdownEdit] = []
            if !close.isEmpty { edits.append(MarkdownEdit(range: NSRange(location: closeAt, length: 0), text: close)) }
            edits.append(MarkdownEdit(range: NSRange(location: at, length: 0), text: breaks))
            if !open.isEmpty { edits.append(MarkdownEdit(range: NSRange(location: openAt, length: 0), text: open)) }
            let grown = (close as NSString).length + (breaks as NSString).length + (open as NSString).length
            return MarkdownChange(edits: edits, selection: NSRange(location: openAt + grown, length: 0))
        }
    }

    /// Where Return breaks a line at `caret`, and the marks it closes before the break and opens again after it: a bold, italic or
    /// struck run the caret stands inside is closed and reopened, so each half reads as the run did; inside code or a link's words
    /// the break goes after the run (a code span or a link cannot be split without changing what it is); at a run's first or last
    /// word, the break goes before or after the run, marks and all.
    private func splitting(_ marks: MarkdownLineMarks, at caret: Int) -> Split {
        var at = caret
        let whole = marks.spans.filter { $0.kind == .code || $0.kind == .link || $0.kind == .reference }
        for span in whole where span.words.location < at && at <= NSMaxRange(span.words) {
            at = NSMaxRange(span.whole)
        }
        let styled = marks.spans.filter { MarkdownEditor.styled($0) && $0.close.length > 0 }
        for span in styled where at == NSMaxRange(span.words) {
            at = NSMaxRange(span.close)
        }
        for span in styled where at == span.words.location {
            at = span.open.location
        }
        let inside = styled.filter { $0.words.location < at && at < NSMaxRange($0.words) }.sorted { $0.open.location < $1.open.location }
        guard let innermost = inside.last else { return Split(closeAt: at, at: at, openAt: at, close: "", open: "") }
        var closeAt = at, openAt = at
        while closeAt > innermost.words.location, MarkdownInline.isSpace(text.character(at: closeAt - 1)) { closeAt -= 1 }
        while openAt < NSMaxRange(innermost.words), MarkdownInline.isSpace(text.character(at: openAt)) { openAt += 1 }
        let close = inside.reversed().map { string($0.close) }.joined()
        let open = inside.map { string($0.open) }.joined()
        return Split(closeAt: closeAt, at: at, openAt: openAt, close: close, open: open)
    }

    private func inserted(_ words: String, at selection: NSRange) -> MarkdownChange {
        MarkdownChange(edits: [MarkdownEdit(range: selection, text: words)], selection: NSRange(location: selection.location + (words as NSString).length, length: 0))
    }

    /// The lead of the item after `item` (on `line`, its lead `lead`): its indent, the next number or the same bullet, the spacing it
    /// was written with, an open box where it has one.
    private func nextLead(_ item: MarkdownItemMark, lead: NSRange, line: MarkdownOutline.Line) -> String {
        let indent = string(NSRange(location: line.start, length: item.marker.location - line.start))
        let marker = item.number.map { String($0 + 1) + String(item.delimiter ?? ".") } ?? String(item.bullet ?? "-")
        let spacingEnd = item.box?.location ?? NSMaxRange(lead)
        let spacing = string(NSRange(location: NSMaxRange(item.marker), length: max(0, spacingEnd - NSMaxRange(item.marker))))
        return indent + marker + (spacing.isEmpty ? " " : spacing) + (item.box == nil ? "" : "[ ] ")
    }

    /// Return on a quote's line: its marks again (and its item's lead, where the quote holds an item); on a line with no words, the
    /// quote ended; on an item in it with no words, the item ended inside the quote.
    private func quoteReturn(_ marks: MarkdownLineMarks, at selection: NSRange) -> MarkdownChange {
        let content = MarkdownOutline.Line(start: marks.words.location, end: marks.line.end, next: marks.line.end)
        let scan = MarkdownLineScan(text, content)
        if scan.isBlank {
            return MarkdownChange(edits: [MarkdownEdit(range: marks.lead, text: "")], selection: NSRange(location: marks.line.start, length: 0))
        }
        let quote = string(marks.lead)
        guard let inner = scan.item(anyIndent: true) else { return inserted(lineBreak + quote, at: selection) }
        if inner.empty(scan) {
            let marker = NSRange(location: content.start, length: content.end - content.start)
            return MarkdownChange(edits: [MarkdownEdit(range: marker, text: "")], selection: NSRange(location: content.start, length: 0))
        }
        let indent = string(NSRange(location: content.start, length: inner.marker.lowerBound))
        let marker = inner.number.map { String($0 + 1) + String(Character(Unicode.Scalar(inner.delimiter ?? 46) ?? ".")) } ?? String(Character(Unicode.Scalar(inner.bullet ?? 45) ?? "-"))
        let spacingEnd = inner.box ?? inner.words
        let spacing = string(NSRange(location: content.start + inner.marker.upperBound, length: max(0, spacingEnd - inner.marker.upperBound)))
        return inserted(lineBreak + quote + indent + marker + (spacing.isEmpty ? " " : spacing) + (inner.box == nil ? "" : "[ ] "), at: selection)
    }

    private func isLastLine(_ index: Int) -> Bool {
        outline.blocks[outline.block(atLine: index)].lines.upperBound - 1 == index
    }

    /// An act's change as it may be answered (``kept(_:typed:)``), nil where the act's change cannot be made without breaking a mark.
    /// An `inline` act (bold, italic, code, a link) makes no line's lead, so no visible mark character of before may become hidden by
    /// it either; a line's act (a style, a list) may hide the marker it makes.
    internal func acted(_ change: MarkdownChange?, inline: Bool = false) -> MarkdownChange? {
        guard let change else { return nil }
        let answer = kept(change, typed: !inline, act: true)
        return answer.edits.isEmpty && !change.edits.isEmpty ? nil : answer
    }

    // MARK: Every edit the text view makes

    /// The answer to an edit the text view would make, `words` in place of `range` with `selection` the selection it was made from:
    /// never an edit that touches part of a mark. A deletion that reaches one mark of a pair leaves that mark where its partner
    /// stays, takes both where both are reached, and takes a run whose words all go whole; one that starts in a line's hidden marks
    /// and ends on its line leaves them. A single step back or forward over hidden marks alone takes the letter beyond them (back,
    /// as ``backspace(_:)``). An insertion never lands inside a mark (nor between an escape's backslash and its character). Words
    /// typed on a blank line between blocks stand apart from them; `[ ] ` at a line's start becomes a task; line breaks are the
    /// file's own; the keyboard's double space is two spaces, never a full stop that would eat a hard break. Where nothing more is
    /// needed the answer is the edit itself (``MarkdownChange/isPlain(_:_:)``).
    func replace(_ range: NSRange, with words: String, selection: NSRange) -> MarkdownChange {
        let typed = words.contains { "*_`[]()\\>-~#+=!<|".contains($0) }
        let shorthand = words == " " && box(whole(range), typed: " ") != nil
        return kept(replacing(range, with: words, selection: selection), typed: typed || shorthand, asked: MarkdownEdit(range: whole(range), text: words))
    }

    private func replacing(_ asked: NSRange, with words: String, selection: NSRange) -> MarkdownChange {
        let range = whole(asked)
        if Self.doubleSpace(words, range, selection, text) {
            return inserted(" ", at: NSRange(location: NSMaxRange(range), length: 0))
        }
        let typed = broken(words)
        let written = (typed as NSString).length
        var target = range
        if typed.isEmpty, selection.length == 0, range.length > 0, hiddenOnly(range) {
            if NSMaxRange(range) == selection.location { return backspacing(selection) }
            if range.location == selection.location { target = forward(from: selection.location) ?? NSRange(location: range.location, length: 0) }
        }
        if target.length == 0 {
            if typed.isEmpty { return MarkdownChange(edits: [], selection: selection) }
            if let change = ruled(target, typed: typed) { return change }
            if let change = blankLine(target, typed: typed) { return change }
            if let change = box(target, typed: typed) { return change }
            return inserted(typed, at: NSRange(location: insertion(target.location), length: 0))
        }
        let parts = protect(target, replacing: written > 0)
        let at = parts.first?.location ?? insertion(target.location)
        var edits = parts.map { MarkdownEdit(range: $0, text: "") }
        if written > 0 {
            if let first = parts.first, first.location == at { edits[0] = MarkdownEdit(range: first, text: typed) } else { edits.append(MarkdownEdit(range: NSRange(location: at, length: 0), text: typed)) }
        }
        return MarkdownChange(edits: edits, selection: NSRange(location: at + written, length: 0))
    }

    /// `range` grown to whole characters: never a part of a surrogate pair or of a character's sequence (an emoji's, an accent's).
    internal func whole(_ range: NSRange) -> NSRange {
        guard text.length > 0 else { return NSRange(location: 0, length: 0) }
        let start = min(range.location, text.length), end = min(NSMaxRange(range), text.length)
        let low = start < text.length ? text.rangeOfComposedCharacterSequence(at: start).location : start
        guard end > start else { return NSRange(location: low, length: 0) }
        let high = end > 0 && end < text.length ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: end - 1)) : end
        return NSRange(location: low, length: max(low, high) - low)
    }

    /// Whether an edit is the keyboard's double-space shortcut: the space just before the caret replaced by a full stop and a space.
    private static func doubleSpace(_ words: String, _ range: NSRange, _ selection: NSRange, _ text: NSString) -> Bool {
        words == ". " && range.length == 1 && selection.length == 0 && NSMaxRange(range) == selection.location
            && text.character(at: range.location) == MarkdownLineScan.space
    }

    /// Words typed on a rule or a setext underline (whose marks are hidden whole): on a line of their own after it, never into it.
    private func ruled(_ range: NSRange, typed: String) -> MarkdownChange? {
        let marks = marks(outline.line(at: range.location))
        guard marks.role == .rule || marks.role == .underline else { return nil }
        let words = lineBreak + typed
        return MarkdownChange(edits: [MarkdownEdit(range: NSRange(location: marks.line.end, length: 0), text: words)], selection: NSRange(location: marks.line.end + (words as NSString).length, length: 0))
    }

    /// An edit of the Markdown text, every mark shown: `words` in place of `range` in the file's line breaks, the keyboard's double
    /// space kept two spaces.
    func textEdit(_ range: NSRange, with words: String, selection: NSRange) -> MarkdownChange {
        if Self.doubleSpace(words, range, selection, text) {
            return inserted(" ", at: NSRange(location: NSMaxRange(range), length: 0))
        }
        return inserted(broken(words), at: range)
    }

    /// Backspace with a collapsed caret: at a heading's, item's or quote's first words, the block lowered to words (its marks taken
    /// away, the line after it kept apart); at any other line's visible start (past marks hidden there), the line joined to the one
    /// before, its marks left alone (a list item's next line joined to the item); right after hidden marks, the letter before them;
    /// else the character before the caret; each as ``protect(_:)`` keeps marks. At the text's start, nothing.
    func backspace(_ selection: NSRange) -> MarkdownChange {
        guard selection.length == 0 else { return replace(selection, with: "", selection: selection) }
        return kept(backspacing(selection), asked: MarkdownEdit(range: whole(selection), text: ""))
    }

    private func backspacing(_ asked: NSRange) -> MarkdownChange {
        guard asked.length == 0 else { return replacing(asked, with: "", selection: asked) }
        let selection = whole(asked)
        let caret = selection.location
        guard caret > 0 else { return MarkdownChange(edits: [], selection: selection) }
        let index = outline.line(at: caret)
        let marks = marks(index)
        let runs = MarkdownEditor.merged(marks.hidden)
        var visible = marks.line.start
        if marks.lead.length > 0 { visible = max(visible, NSMaxRange(marks.lead)) }
        while let run = runs.first(where: { $0.location <= visible && NSMaxRange($0) > visible }) {
            visible = NSMaxRange(run)
        }
        if caret <= visible {
            return lowered(marks, index: index, caret: caret) ?? joined(index, caret: caret)
        }
        let before = runs.first { NSMaxRange($0) == caret && $0.location > visible }
        let target = composed(endingAt: before?.location ?? caret)
        let parts = protect(target)
        guard let first = parts.first else { return MarkdownChange(edits: [], selection: selection) }
        return MarkdownChange(edits: parts.map { MarkdownEdit(range: $0, text: "") }, selection: NSRange(location: first.location, length: 0))
    }

    /// A heading, item or quote line lowered to words, the caret at its first words; nil for any other line.
    private func lowered(_ marks: MarkdownLineMarks, index: Int, caret: Int) -> MarkdownChange? {
        guard marks.lead.length > 0 else { return nil }
        let moved = NSRange(location: max(marks.lead.location, caret - marks.lead.length), length: 0)
        switch marks.role {
        case .heading:
            var edits = [MarkdownEdit(range: marks.lead, text: "")]
            if marks.tail.length > 0 { edits.append(MarkdownEdit(range: marks.tail, text: "")) }
            if let apart = keptApart(index, edits) { edits.append(apart) }
            return MarkdownChange(edits: edits, selection: moved)
        case .item, .quote:
            return MarkdownChange(edits: [MarkdownEdit(range: marks.lead, text: "")], selection: moved)
        default:
            return nil
        }
    }

    /// Line `index` joined to the line before it: the line break between them taken, with a list item's next line's indent.
    private func joined(_ index: Int, caret: Int) -> MarkdownChange {
        guard index > 0 else { return MarkdownChange(edits: [], selection: NSRange(location: caret, length: 0)) }
        let above = marks(index - 1).role
        if above == .rule || above == .underline { return MarkdownChange(edits: [], selection: NSRange(location: caret, length: 0)) }
        let previous = outline.lines[index - 1]
        let line = outline.lines[index]
        let marks = marks(index)
        var end = line.start
        if case .more = marks.role { end = NSMaxRange(marks.lead) }
        let taken = NSRange(location: previous.end, length: end - previous.end)
        return MarkdownChange(edits: [MarkdownEdit(range: taken, text: "")], selection: NSRange(location: caret - taken.length, length: 0))
    }

    /// The whole character (a surrogate pair, an emoji's sequence) that ends at `end`.
    private func composed(endingAt end: Int) -> NSRange {
        let range = text.rangeOfComposedCharacterSequence(at: end - 1)
        return NSRange(location: range.location, length: end - range.location)
    }

    /// Whether every unit of `range` is in a hidden mark of its line.
    private func hiddenOnly(_ range: NSRange) -> Bool {
        let marks = marks(outline.line(at: range.location))
        return MarkdownEditor.merged(marks.hidden).contains { $0.location <= range.location && NSMaxRange(range) <= NSMaxRange($0) }
    }

    /// The character a forward delete at `caret` takes, past the hidden marks it stands before: the next letter, or the line break
    /// at its line's end; nil at the text's end.
    private func forward(from caret: Int) -> NSRange? {
        let index = outline.line(at: caret)
        let marks = marks(index)
        var at = caret
        while let run = MarkdownEditor.merged(marks.hidden).first(where: { $0.location <= at && at < NSMaxRange($0) }) {
            at = NSMaxRange(run)
        }
        if at < marks.line.end { return text.rangeOfComposedCharacterSequence(at: at) }
        guard marks.line.next > marks.line.end, index + 1 < outline.lines.count else { return nil }
        let after = self.marks(index + 1).role
        if after == .rule || after == .underline { return nil }
        return NSRange(location: marks.line.end, length: marks.line.next - marks.line.end)
    }

    /// Where an insertion at `at` lands: out of a line's hidden lead to its words, out of a hidden mark to its end, and from between
    /// an escape's backslash and its character to before the backslash.
    private func insertion(_ at: Int) -> Int {
        let marks = marks(outline.line(at: at))
        if marks.lead.length > 0, at >= marks.lead.location, at <= NSMaxRange(marks.lead) { return NSMaxRange(marks.lead) }
        if let escape = marks.spans.first(where: { $0.kind == .escape && NSMaxRange($0.open) == at }) { return escape.open.location }
        if let run = MarkdownEditor.merged(marks.hidden).first(where: { $0.location < at && at < NSMaxRange($0) }) {
            let end = NSMaxRange(run)
            return marks.spans.first(where: { $0.kind == .escape && NSMaxRange($0.open) == end })?.open.location ?? end
        }
        return at
    }

    /// The parts of `range` a deletion takes so no part of a mark is touched: a run whose words all go, or whose two marks are both
    /// reached, goes whole (where words replace them, the marks stay round the new words: a link keeps its address); a mark whose
    /// partner stays is left; an escape goes with its character and stays without it; a line's
    /// hidden lead goes whole where the deletion reaches it across the line break before it (or it is a setext underline or a rule,
    /// hidden whole), and is left where the deletion starts in it on its own line; an ATX heading's closing marks go with its lead.
    func protect(_ range: NSRange, replacing: Bool = false) -> [NSRange] {
        guard range.length > 0 else { return [] }
        var gone = IndexSet(integersIn: range.location ..< NSMaxRange(range))
        let first = outline.line(at: range.location), last = outline.line(at: NSMaxRange(range) - 1)
        let lines = (first ... last).map { marks($0) }
        for _ in 0 ..< 8 {
            let before = gone
            for marks in lines {
                Self.keep(&gone, marks, replacing: replacing)
            }
            if gone == before { break }
        }
        return gone.rangeView.map { NSRange(location: $0.lowerBound, length: $0.count) }
    }

    private static func keep(_ gone: inout IndexSet, _ marks: MarkdownLineMarks, replacing: Bool) {
        func hits(_ range: NSRange) -> Bool {
            range.length > 0 && gone.intersects(integersIn: range.location ..< NSMaxRange(range))
        }
        func all(_ range: NSRange) -> Bool {
            range.length > 0 && gone.contains(integersIn: range.location ..< NSMaxRange(range))
        }
        func add(_ range: NSRange) {
            if range.length > 0 { gone.insert(integersIn: range.location ..< NSMaxRange(range)) }
        }
        func cut(_ range: NSRange) {
            if range.length > 0 { gone.remove(integersIn: range.location ..< NSMaxRange(range)) }
        }
        for span in marks.spans {
            if span.kind == .escape {
                if hits(span.words) { add(span.open) } else if hits(span.open) { cut(span.open) }
                continue
            }
            if all(span.words), replacing {
                cut(span.open)
                cut(span.close)
            } else if all(span.words) {
                add(span.open)
                add(span.close)
            } else if hits(span.open), hits(span.close) {
                add(span.open)
                add(span.close)
            } else {
                if hits(span.open) { cut(span.open) }
                if hits(span.close) { cut(span.close) }
            }
        }
        let lead = marks.lead
        let crossing = marks.line.start > 0 && gone.contains(marks.line.start - 1)
        let line = NSRange(location: marks.line.start, length: marks.line.end - marks.line.start)
        if hits(lead) {
            switch marks.role {
            case .underline, .rule: add(lead)
            default: if crossing || all(line) { add(lead) } else { cut(lead) }
            }
        }
        if all(lead) { add(marks.tail) } else if hits(marks.tail) { cut(marks.tail) }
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
