import Foundation

/// A run of inline Markdown in a line: its opening marks, its closing marks and the words between; a link's address with it. The
/// rich editor hides the marks and styles the words; the text keeps them as written.
public struct MarkdownSpan: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case strong, emphasis, strike, code
        /// An inline link, `[words](address "title")`: its address in ``MarkdownSpan/address``.
        case link
        /// A reference link, `[words][label]`, whose address stands in its definition.
        case reference
        /// A backslash before a punctuation mark: the backslash is the opening mark, nothing closes it.
        case escape
    }

    public let kind: Kind
    public let open: NSRange
    public let close: NSRange
    public let words: NSRange
    /// An inline link's address, inside the angle brackets it may be written in.
    public let address: NSRange?
    /// An inline link's whole destination as written, its angle brackets with it: what a new address replaces.
    public let target: NSRange?

    init(kind: Kind, open: NSRange, close: NSRange, words: NSRange, address: NSRange?, target: NSRange? = nil) {
        self.kind = kind
        self.open = open
        self.close = close
        self.words = words
        self.address = address
        self.target = target
    }

    /// From its first mark to its last.
    public var whole: NSRange {
        NSRange(location: open.location, length: NSMaxRange(close.length > 0 ? close : words) - open.location)
    }
}

/// A list item's marker as the rich editor draws it: a bullet (drawn as a dot) or a number (kept in the words, quiet), how far it
/// is indented, and its task box, ticked or not.
public struct MarkdownItemMark: Equatable, Sendable {
    public let bullet: Character?
    public let number: Int?
    public let delimiter: Character?
    /// The leading whitespace's width in columns.
    public let indent: Int
    /// The marker itself (`-`, `12.`).
    public let marker: NSRange
    /// The box's three characters, `[ ]` or `[x]`.
    public let box: NSRange?
    public let ticked: Bool
}

/// What one line is in the rich editor: its role, the marks before its words that the editor hides or keeps quiet and no caret stands
/// in (``lead``), the closing marks of an ATX heading (``tail``), its inline runs, and every range the editor hides.
public struct MarkdownLineMarks: Equatable, Sendable {
    public enum Role: Equatable, Sendable {
        case blank
        case paragraph
        case heading(level: Int)
        /// A setext heading's underline: hidden.
        case underline
        case item
        /// A line going on with a list item, indented by `indent` columns.
        case more(indent: Int)
        case quote(depth: Int)
        /// A code fence's own line: kept, quiet.
        case fence
        case code
        case rule
        case opaque
    }

    public let role: Role
    public let line: MarkdownOutline.Line
    public let lead: NSRange
    public let tail: NSRange
    public let words: NSRange
    public let item: MarkdownItemMark?
    public let spans: [MarkdownSpan]
    public let hidden: [NSRange]

    /// Whether the line's words take inline marks.
    public var styled: Bool {
        switch role {
        case .paragraph, .heading, .item, .more, .quote: true
        case .blank, .underline, .fence, .code, .rule, .opaque: false
        }
    }
}

public extension MarkdownOutline {
    /// What line `index` of `text` is in the rich editor.
    func marks(line index: Int, in text: NSString) -> MarkdownLineMarks {
        let line = lines[index]
        let block = blocks[self.block(atLine: index)]
        let scan = MarkdownLineScan(text, line)
        let all = NSRange(location: line.start, length: line.end - line.start)
        let none = NSRange(location: line.start, length: 0)
        func at(_ offset: Int) -> Int {
            line.start + offset
        }
        func range(_ from: Int, _ to: Int) -> NSRange {
            NSRange(location: at(from), length: to - from)
        }
        var role = MarkdownLineMarks.Role.paragraph
        var lead = none, tail = NSRange(location: line.end, length: 0), words = all
        var item: MarkdownItemMark?
        var hidden: [NSRange] = []
        switch block.kind {
        case .blank:
            role = .blank
        case .opaque:
            role = .opaque
        case .rule:
            role = .rule
            lead = all
            hidden = [all]
        case .code:
            let fenceLine = index == block.lines.lowerBound || (index == block.lines.upperBound - 1 && Self.closesFence(scan, opener: MarkdownLineScan(text, lines[block.lines.lowerBound])))
            role = fenceLine ? .fence : .code
        case let .heading(level, setext):
            if setext, index == block.lines.upperBound - 1 {
                role = .underline
                lead = all
                hidden = [all]
            } else if let heading = scan.heading(), !setext {
                role = .heading(level: level)
                lead = range(0, heading.words)
                tail = range(heading.closing, scan.count)
                words = range(heading.words, heading.closing)
                hidden = [lead, tail].filter { $0.length > 0 }
            } else {
                role = .heading(level: level)
            }
        case .item:
            if index == block.lines.lowerBound, let found = scan.item(anyIndent: true) {
                role = .item
                lead = range(0, found.words)
                words = range(found.words, scan.count)
                let box = found.box.map { range($0, $0 + 3) }
                let bullet = found.bullet.map { Character(Unicode.Scalar($0) ?? "-") }
                let delimiter = found.delimiter.map { Character(Unicode.Scalar($0) ?? ".") }
                item = MarkdownItemMark(
                    bullet: bullet, number: found.number, delimiter: delimiter, indent: scan.columns, marker: range(found.marker.lowerBound, found.marker.upperBound),
                    box: box, ticked: found.ticked
                )
                hidden = found.number == nil ? [lead] : [range(0, found.marker.lowerBound)].filter { $0.length > 0 }
            } else {
                role = .more(indent: scan.columns)
                lead = range(0, scan.lead)
                words = range(scan.lead, scan.count)
                hidden = lead.length > 0 ? [lead] : []
            }
        case .quote:
            let quote = scan.quote() ?? (1, scan.lead)
            role = .quote(depth: quote.depth)
            lead = range(0, quote.words)
            words = range(quote.words, scan.count)
            hidden = [lead]
        case .paragraph:
            break
        }
        let probe = MarkdownLineMarks(role: role, line: line, lead: lead, tail: tail, words: words, item: item, spans: [], hidden: [])
        guard probe.styled, words.length > 0, scan.count <= MarkdownInline.longest else {
            return MarkdownLineMarks(role: role, line: line, lead: lead, tail: tail, words: words, item: item, spans: [], hidden: hidden)
        }
        let spans = MarkdownInline.spans(scan.units, from: words.location - line.start, to: NSMaxRange(words) - line.start, base: line.start)
        for span in spans {
            if span.open.length > 0 { hidden.append(span.open) }
            if span.close.length > 0 { hidden.append(span.close) }
        }
        hidden.sort { $0.location < $1.location }
        return MarkdownLineMarks(role: role, line: line, lead: lead, tail: tail, words: words, item: item, spans: spans, hidden: hidden)
    }

    private static func closesFence(_ line: MarkdownLineScan, opener: MarkdownLineScan) -> Bool {
        guard let fence = opener.fence(anyIndent: true) else { return false }
        return line.closes(fence)
    }
}

/// Inline Markdown read from one line: code spans, backslash escapes, inline and reference links, and emphasis by CommonMark's
/// delimiter runs (strong, emphasis, GFM strikethrough with two tildes). Images, autolinks and raw HTML are words. Linear in the line
/// but for emphasis, whose search back is bounded per mark as CommonMark's is.
enum MarkdownInline {
    /// The longest line whose inline runs are read: a longer one (a minified file's) is drawn as its words, so no keystroke reads it
    /// whole.
    static let longest = 20000

    private struct Run {
        let unit: UInt16
        let start: Int
        let length: Int
        var left: Int
        var right: Int
        var opens: Bool
        let closes: Bool
    }

    static func spans(_ units: [UInt16], from: Int, to: Int, base: Int) -> [MarkdownSpan] {
        var spans: [MarkdownSpan] = []
        var runs: [Run] = []
        var brackets: [Int] = []
        var index = from
        func range(_ start: Int, _ end: Int) -> NSRange {
            NSRange(location: base + start, length: end - start)
        }
        while index < to {
            let unit = units[index]
            switch unit {
            case MarkdownLineScan.backslash:
                if index + 1 < to, isASCIIPunctuation(units[index + 1]) {
                    spans.append(MarkdownSpan(kind: .escape, open: range(index, index + 1), close: range(index + 2, index + 2), words: range(index + 1, index + 2), address: nil))
                    index += 2
                } else {
                    index += 1
                }
            case MarkdownLineScan.tick:
                let count = runLength(units, index, to)
                if let close = closingTicks(units, after: index + count, to: to, count: count) {
                    spans.append(MarkdownSpan(kind: .code, open: range(index, index + count), close: range(close, close + count), words: range(index + count, close), address: nil))
                    index = close + count
                } else {
                    index += count
                }
            case MarkdownLineScan.star, MarkdownLineScan.under, MarkdownLineScan.tilde:
                let count = runLength(units, index, to)
                let before = index > from ? units[index - 1] : MarkdownLineScan.space
                let after = index + count < to ? units[index + count] : MarkdownLineScan.space
                let left = !isSpace(after) && (!isPunctuation(after) || isSpace(before) || isPunctuation(before))
                let right = !isSpace(before) && (!isPunctuation(before) || isSpace(after) || isPunctuation(after))
                var opens = left, closes = right
                if unit == MarkdownLineScan.under {
                    opens = left && (!right || isPunctuation(before))
                    closes = right && (!left || isPunctuation(after))
                }
                if unit != MarkdownLineScan.tilde || count == 2 {
                    runs.append(Run(unit: unit, start: index, length: count, left: count, right: count, opens: opens, closes: closes))
                }
                index += count
            case MarkdownLineScan.less:
                index = angled(units, at: index, to: to) ?? index + 1
            case MarkdownLineScan.bang where index + 1 < to && units[index + 1] == MarkdownLineScan.open:
                index = image(units, at: index, to: to) ?? index + 2
            case MarkdownLineScan.open:
                brackets.append(index)
                index += 1
            case MarkdownLineScan.close:
                guard let opener = brackets.popLast() else {
                    index += 1
                    continue
                }
                if let link = inlineLink(units, after: index, to: to) {
                    let address = range(link.address.lowerBound, link.address.upperBound)
                    let target = range(link.target.lowerBound, link.target.upperBound)
                    spans.append(MarkdownSpan(kind: .link, open: range(opener, opener + 1), close: range(index, link.end), words: range(opener + 1, index), address: address, target: target))
                    brackets.removeAll()
                    index = link.end
                } else if index + 1 < to, units[index + 1] == MarkdownLineScan.open, let end = labelEnd(units, from: index + 2, to: to) {
                    spans.append(MarkdownSpan(kind: .reference, open: range(opener, opener + 1), close: range(index, end + 1), words: range(opener + 1, index), address: nil))
                    brackets.removeAll()
                    index = end + 1
                } else {
                    index += 1
                }
            default:
                index += 1
            }
        }
        spans += emphasis(&runs, range: range)
        let closes = spans.filter { $0.kind == .link || $0.kind == .reference }.map(\.close)
        let kept = spans.filter { (span: MarkdownSpan) -> Bool in
            guard span.kind == .strong || span.kind == .emphasis || span.kind == .strike else { return true }
            return !closes.contains { NSIntersectionRange($0, span.open).length > 0 || NSIntersectionRange($0, span.close).length > 0 }
        }
        return kept.sorted { $0.open.location < $1.open.location }
    }

    /// CommonMark's emphasis: each closing run, in order, matched to the nearest opening run of its character before it (two each
    /// where both have two, else one), the runs between left as words.
    private static func emphasis(_ runs: inout [Run], range: (Int, Int) -> NSRange) -> [MarkdownSpan] {
        var spans: [MarkdownSpan] = []
        var floor: [UInt16: Int] = [:]
        for closer in runs.indices where runs[closer].closes {
            while runs[closer].right > 0 {
                let unit = runs[closer].unit
                var found: Int?
                var candidate = closer - 1
                let bottom = floor[unit] ?? -1
                while candidate > bottom {
                    let opener = runs[candidate]
                    if opener.unit == unit, opener.opens, opener.left > 0, fits(opener, runs[closer]) {
                        found = candidate
                        break
                    }
                    candidate -= 1
                }
                guard let opener = found else {
                    if !runs[closer].opens { floor[unit] = closer - 1 }
                    break
                }
                let count = unit == MarkdownLineScan.tilde ? 2 : runs[opener].left >= 2 && runs[closer].right >= 2 ? 2 : 1
                let openEnd = runs[opener].start + runs[opener].left
                let closeStart = runs[closer].start + runs[closer].length - runs[closer].right
                let kind: MarkdownSpan.Kind = unit == MarkdownLineScan.tilde ? .strike : count == 2 ? .strong : .emphasis
                spans.append(MarkdownSpan(kind: kind, open: range(openEnd - count, openEnd), close: range(closeStart, closeStart + count), words: range(openEnd, closeStart), address: nil))
                runs[opener].left -= count
                runs[closer].right -= count
                for between in (opener + 1) ..< closer {
                    runs[between].opens = false
                }
            }
            if runs[closer].right < runs[closer].length { runs[closer].opens = false }
        }
        return spans
    }

    /// CommonMark's rule of three: a run that can both open and close matches only where the two lengths' sum is no multiple of
    /// three, unless both are. Two tildes match only two.
    private static func fits(_ opener: Run, _ closer: Run) -> Bool {
        if opener.unit == MarkdownLineScan.tilde { return opener.length == 2 && closer.length == 2 && opener.left == 2 && closer.right == 2 }
        guard opener.closes || closer.opens else { return true }
        let sum = opener.length + closer.length
        return sum % 3 != 0 || (opener.length % 3 == 0 && closer.length % 3 == 0)
    }

    private static func runLength(_ units: [UInt16], _ index: Int, _ to: Int) -> Int {
        var end = index
        while end < to, units[end] == units[index] { end += 1 }
        return end - index
    }

    private static func closingTicks(_ units: [UInt16], after: Int, to: Int, count: Int) -> Int? {
        var index = after
        while index < to {
            if units[index] == MarkdownLineScan.tick {
                let length = runLength(units, index, to)
                if length == count { return index }
                index += length
            } else {
                index += 1
            }
        }
        return nil
    }

    /// An inline link's tail after its `]` at `close`: `(address "title")`, the address's bounds (inside `<>` where it is so written)
    /// and the end past `)`.
    private static func inlineLink(_ units: [UInt16], after close: Int, to: Int) -> (address: Range<Int>, target: Range<Int>, end: Int)? {
        var index = close + 1
        guard index < to, units[index] == 40 else { return nil }
        index += 1
        while index < to, isSpace(units[index]) { index += 1 }
        var address = index ..< index
        var target = index ..< index
        if index < to, units[index] == MarkdownLineScan.less {
            let start = index + 1
            index = start
            while index < to, units[index] != MarkdownLineScan.greater {
                if units[index] == MarkdownLineScan.less { return nil }
                index += 1
            }
            guard index < to else { return nil }
            address = start ..< index
            target = (start - 1) ..< (index + 1)
            index += 1
        } else {
            let start = index
            var depth = 0
            while index < to, !isSpace(units[index]) {
                if units[index] == MarkdownLineScan.backslash, index + 1 < to {
                    index += 2
                    continue
                }
                if units[index] == 40 { depth += 1 }
                if units[index] == MarkdownLineScan.paren {
                    if depth == 0 { break }
                    depth -= 1
                }
                index += 1
            }
            address = start ..< index
            target = address
        }
        while index < to, isSpace(units[index]) { index += 1 }
        if index < to, let closing = titleClose(units[index]) {
            index += 1
            while index < to, units[index] != closing {
                if units[index] == MarkdownLineScan.backslash { index += 1 }
                index += 1
            }
            guard index < to else { return nil }
            index += 1
            while index < to, isSpace(units[index]) { index += 1 }
        }
        guard index < to, units[index] == MarkdownLineScan.paren else { return nil }
        return (address, target, index + 1)
    }

    /// The end of an autolink (`<scheme:…>`, `<a@b.c>`) or a raw HTML tag or comment at `index`, read as words with nothing in
    /// it hidden; nil where `<` opens neither.
    static func angled(_ units: [UInt16], at index: Int, to: Int) -> Int? {
        guard index + 1 < to else { return nil }
        let next = units[index + 1]
        let letter = (65 ... 90).contains(next) || (97 ... 122).contains(next)
        guard letter || next == MarkdownLineScan.slash || next == MarkdownLineScan.bang || next == MarkdownLineScan.question else { return nil }
        var end = index + 1
        var quote: UInt16?
        while end < to {
            let unit = units[end]
            if let open = quote {
                if unit == open { quote = nil }
            } else if unit == 34 || unit == 39 {
                quote = unit
            } else if unit == MarkdownLineScan.greater {
                return end + 1
            } else if unit == MarkdownLineScan.less {
                return nil
            }
            end += 1
        }
        return nil
    }

    /// The end of an image (`![alt](src)` or `![alt][label]`) at `index`, read as words with nothing in it hidden; nil where it
    /// is not one.
    static func image(_ units: [UInt16], at index: Int, to: Int) -> Int? {
        guard let close = labelEnd(units, from: index + 2, to: to) else { return nil }
        if let link = inlineLink(units, after: close, to: to) { return link.end }
        if close + 1 < to, units[close + 1] == MarkdownLineScan.open, let end = labelEnd(units, from: close + 2, to: to) { return end + 1 }
        return nil
    }

    private static func titleClose(_ unit: UInt16) -> UInt16? {
        switch unit {
        case 34: 34
        case 39: 39
        case 40: MarkdownLineScan.paren
        default: nil
        }
    }

    /// The `]` closing a reference's label that starts at `from`.
    private static func labelEnd(_ units: [UInt16], from: Int, to: Int) -> Int? {
        var index = from
        while index < to {
            if units[index] == MarkdownLineScan.backslash {
                index += 2
                continue
            }
            if units[index] == MarkdownLineScan.open { return nil }
            if units[index] == MarkdownLineScan.close { return index }
            index += 1
        }
        return nil
    }

    static func isSpace(_ unit: UInt16) -> Bool {
        if unit < 128 { return unit == 32 || (9 ... 13).contains(unit) }
        return Unicode.Scalar(unit)?.properties.isWhitespace ?? false
    }

    static func isASCIIPunctuation(_ unit: UInt16) -> Bool {
        (33 ... 47).contains(unit) || (58 ... 64).contains(unit) || (91 ... 96).contains(unit) || (123 ... 126).contains(unit)
    }

    static func isPunctuation(_ unit: UInt16) -> Bool {
        if unit < 128 { return isASCIIPunctuation(unit) }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }
}
