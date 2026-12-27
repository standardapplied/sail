import Foundation

/// One replacement in a text: `range` (UTF-16, in the text before any of its change's edits) becomes `text`.
public struct MarkdownEdit: Equatable, Sendable {
    public let range: NSRange
    public let text: String

    public init(range: NSRange, text: String) {
        self.range = range
        self.text = text
    }
}

/// What one act of the rich editor does to the text: replacements that do not overlap, each in the text as it was, and where the
/// selection stands after them all.
public struct MarkdownChange: Equatable, Sendable {
    public let edits: [MarkdownEdit]
    public let selection: NSRange

    public init(edits: [MarkdownEdit], selection: NSRange) {
        self.edits = edits.sorted { $0.range.location < $1.range.location }
        self.selection = selection
    }

    /// The edits from the last to the first, so each one's range still stands where it was: the order a text view applies them in.
    public var lastFirst: [MarkdownEdit] {
        edits.reversed()
    }

    /// `text` with the change made.
    public func applied(to text: String) -> String {
        let out = NSMutableString(string: text)
        for edit in lastFirst {
            out.replaceCharacters(in: edit.range, with: edit.text)
        }
        return out as String
    }
}

/// The text styles the editor's Aa menu offers: a level 1, 2 or 3 heading, or words.
public enum MarkdownStyle: Equatable, Sendable, CaseIterable {
    case title, heading, subheading, body

    var level: Int {
        switch self {
        case .title: 1
        case .heading: 2
        case .subheading: 3
        case .body: 0
        }
    }

    static func of(level: Int) -> Self {
        switch level {
        case 1: .title
        case 2: .heading
        case 0: .body
        default: .subheading
        }
    }
}

/// The inline styles the editor's bar toggles.
public enum MarkdownInlineStyle: Equatable, Sendable {
    case bold, italic, code
}

/// The lists the editor's bar toggles.
public enum MarkdownListStyle: Equatable, Sendable {
    case bullets, checklist
}

/// The marks the bar inserts in Markdown text.
public enum MarkdownMark: Equatable, Sendable {
    case heading, bold, bullets, checklist, code, link
}

/// What the selection has, for the bar to show each button on or off: its lines' text style (nil where they differ or have none),
/// and the inline styles and lists that hold all of it.
public struct MarkdownState: Equatable, Sendable {
    public var style: MarkdownStyle?
    public var bold = false
    public var italic = false
    public var code = false
    public var link = false
    public var bullets = false
    public var checklist = false

    public init(style: MarkdownStyle? = nil, bold: Bool = false, italic: Bool = false, code: Bool = false, link: Bool = false, bullets: Bool = false, checklist: Bool = false) {
        self.style = style
        self.bold = bold
        self.italic = italic
        self.code = code
        self.link = link
        self.bullets = bullets
        self.checklist = checklist
    }
}

/// The rich editor's acts on a Markdown file, each a ``MarkdownChange`` of the text it is given, never the text itself: the text view
/// makes the change (as one step of its undo) and tells its ``MarkdownOutline`` what changed. Every act edits only the lines of the
/// blocks it acts on, and only the marks it is for: a list keeps its marker, numbering and indent, a heading its style (ATX or
/// setext), emphasis the file's own marker, a line break the file's own (`\n` or `\r\n`). Acts that find nothing to do answer nil,
/// and typing they have nothing to add to is left to the text view.
public struct MarkdownEditor {
    public let text: NSString
    public let outline: MarkdownOutline

    public init(text: NSString, outline: MarkdownOutline? = nil) {
        self.text = text
        self.outline = outline ?? MarkdownOutline(text)
    }

    /// The file's line break, as its first line ends: `\r\n` or `\n`.
    public var lineBreak: String {
        guard let first = outline.lines.first, first.next > first.end else { return "\n" }
        return first.next - first.end == 2 ? "\r\n" : "\n"
    }

    func marks(_ line: Int) -> MarkdownLineMarks {
        outline.marks(line: line, in: text)
    }

    func string(_ range: NSRange) -> String {
        text.substring(with: range)
    }

    /// The lines `selection` touches; a selection that ends at a line's start leaves that line out.
    func lines(_ selection: NSRange) -> ClosedRange<Int> {
        let first = outline.line(at: selection.location)
        var last = outline.line(at: NSMaxRange(selection))
        if selection.length > 0, last > first, outline.lines[last].start == NSMaxRange(selection) { last -= 1 }
        return first ... last
    }

    /// `words` with the file's line break for each `\n` in it.
    public func broken(_ words: String) -> String {
        let breaks = lineBreak
        guard breaks != "\n", words.contains("\n") else { return words }
        return words.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: breaks)
    }

    // MARK: State

    public func state(_ selection: NSRange) -> MarkdownState {
        var state = MarkdownState()
        var styles = Set<Int>()
        var bullets = true, tasks = true, any = false
        for index in lines(selection) {
            let marks = marks(index)
            switch marks.role {
            case let .heading(level): styles.insert(level)
            case .paragraph, .item, .more, .quote: styles.insert(0)
            case .blank: continue
            default: styles.insert(-1)
            }
            any = true
            let isItem = marks.role == .item && marks.item?.number == nil
            bullets = bullets && isItem && marks.item?.box == nil
            tasks = tasks && isItem && marks.item?.box != nil
        }
        if styles.count == 1, let level = styles.first, level >= 0 { state.style = MarkdownStyle.of(level: level) }
        state.bullets = any && bullets
        state.checklist = any && tasks
        let spans = marks(outline.line(at: selection.location)).spans
        func holds(_ kind: MarkdownSpan.Kind) -> Bool {
            spans.contains { $0.kind == kind && Self.within(selection, $0.words) }
        }
        state.bold = holds(.strong)
        state.italic = holds(.emphasis)
        state.code = holds(.code)
        state.link = holds(.link) || holds(.reference)
        return state
    }

    /// Whether `selection` stands inside `words`, its ends included.
    static func within(_ selection: NSRange, _ words: NSRange) -> Bool {
        selection.location >= words.location && NSMaxRange(selection) <= NSMaxRange(words)
    }

    // MARK: The caret

    /// Where a collapsed caret moved from `previous` to `selection` rests: past the marks before a line's words, and out of any
    /// hidden mark it would stand inside, on the side it was moving to. A selection is left as it is.
    public func snap(_ selection: NSRange, from previous: NSRange) -> NSRange {
        guard selection.length == 0 else { return selection }
        let caret = selection.location
        let index = outline.line(at: caret)
        let marks = marks(index)
        let forward = caret >= previous.location
        switch marks.role {
        case .underline, .rule:
            if forward, index + 1 < outline.lines.count { return NSRange(location: outline.lines[index + 1].start, length: 0) }
            if index > 0 { return NSRange(location: outline.lines[index - 1].end, length: 0) }
            return selection
        default:
            break
        }
        if marks.lead.length > 0, caret >= marks.lead.location, caret < NSMaxRange(marks.lead) {
            return NSRange(location: NSMaxRange(marks.lead), length: 0)
        }
        for run in Self.merged(marks.hidden) where run.location < caret && caret < NSMaxRange(run) {
            return NSRange(location: forward ? NSMaxRange(run) : run.location, length: 0)
        }
        return selection
    }

    static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var out: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = out.last, range.location <= NSMaxRange(last) {
                out[out.count - 1] = NSRange(location: last.location, length: max(NSMaxRange(last), NSMaxRange(range)) - last.location)
            } else {
                out.append(range)
            }
        }
        return out
    }

    // MARK: Inline styles

    /// Bold, italic or code on or off: off where the selection stands in a run of it (its marks taken away, its words kept); on, the
    /// selection's words wrapped in the file's marker (the word at a collapsed caret, or a pair to type between); code across lines
    /// is a fence round them.
    public func toggle(_ style: MarkdownInlineStyle, _ selection: NSRange) -> MarkdownChange? {
        let kind: MarkdownSpan.Kind = style == .bold ? .strong : style == .italic ? .emphasis : .code
        let span = lines(selection).lowerBound == lines(selection).upperBound
            ? marks(outline.line(at: selection.location)).spans.first { $0.kind == kind && Self.covers(selection, $0) } : nil
        if let span { return unwrap(span, selection) }
        let range = lines(selection)
        if range.count > 1 {
            return style == .code ? fence(range) : wrapLines(range, selection, mark: marker(style))
        }
        let marks = marks(range.lowerBound)
        guard marks.styled || marks.role == .blank else { return nil }
        let mark = marker(style)
        var words = trimmed(NSIntersectionRange(selection, NSRange(location: marks.line.start, length: marks.line.end - marks.line.start)), marks: marks)
        if words.length == 0, selection.length == 0 { words = word(at: selection.location, marks: marks) ?? words }
        guard words.location >= NSMaxRange(marks.lead) || marks.lead.length == 0 else { return nil }
        let length = (mark as NSString).length
        if words.length == 0 {
            let edit = MarkdownEdit(range: NSRange(location: selection.location, length: 0), text: mark + mark)
            return MarkdownChange(edits: [edit], selection: NSRange(location: selection.location + length, length: 0))
        }
        let edits = [MarkdownEdit(range: NSRange(location: words.location, length: 0), text: mark), MarkdownEdit(range: NSRange(location: NSMaxRange(words), length: 0), text: mark)]
        let moved = selection.length == 0 ? NSRange(location: selection.location + length, length: 0) : NSRange(location: words.location + length, length: words.length)
        return MarkdownChange(edits: edits, selection: moved)
    }

    /// Whether `selection` stands in `span`: inside its words, or over the whole of it, marks and all.
    static func covers(_ selection: NSRange, _ span: MarkdownSpan) -> Bool {
        within(selection, span.words) || within(selection, span.whole) && selection.length > 0
    }

    private func unwrap(_ span: MarkdownSpan, _ selection: NSRange) -> MarkdownChange {
        let edits = [MarkdownEdit(range: span.open, text: ""), MarkdownEdit(range: span.close, text: "")]
        let start = max(selection.location, span.words.location) - span.open.length
        let end = min(NSMaxRange(selection), NSMaxRange(span.words)) - span.open.length
        let moved = selection.length == 0 ? NSRange(location: selection.location - span.open.length, length: 0) : NSRange(location: start, length: max(0, end - start))
        return MarkdownChange(edits: edits, selection: moved)
    }

    /// The selection within one line's words, with the spaces at its ends left out (marks that touch a space do not close).
    private func trimmed(_ selection: NSRange, marks: MarkdownLineMarks) -> NSRange {
        var start = max(selection.location, marks.words.location)
        var end = min(NSMaxRange(selection), NSMaxRange(marks.words))
        guard start < end else { return NSRange(location: max(selection.location, marks.words.location), length: 0) }
        while start < end, MarkdownInline.isSpace(text.character(at: start)) { start += 1 }
        while end > start, MarkdownInline.isSpace(text.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    /// The word the caret stands in or at the end of, in the line's words.
    func word(at caret: Int, marks: MarkdownLineMarks) -> NSRange? {
        func letter(_ index: Int) -> Bool {
            guard index >= marks.words.location, index < NSMaxRange(marks.words) else { return false }
            let unit = text.character(at: index)
            return !MarkdownInline.isSpace(unit) && !MarkdownInline.isASCIIPunctuation(unit)
        }
        var start = caret, end = caret
        while letter(start - 1) { start -= 1 }
        while letter(end) { end += 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    private func wrapLines(_ range: ClosedRange<Int>, _ selection: NSRange, mark: String) -> MarkdownChange? {
        var edits: [MarkdownEdit] = []
        for index in range {
            let marks = marks(index)
            guard marks.styled else { continue }
            let words = trimmed(selection, marks: marks)
            guard words.length > 0 else { continue }
            edits.append(MarkdownEdit(range: NSRange(location: words.location, length: 0), text: mark))
            edits.append(MarkdownEdit(range: NSRange(location: NSMaxRange(words), length: 0), text: mark))
        }
        guard !edits.isEmpty else { return nil }
        let grown = (mark as NSString).length * edits.count
        return MarkdownChange(edits: edits, selection: NSRange(location: selection.location, length: selection.length + grown))
    }

    private func fence(_ range: ClosedRange<Int>) -> MarkdownChange {
        let first = outline.lines[range.lowerBound], last = outline.lines[range.upperBound]
        let breaks = lineBreak
        let opening = MarkdownEdit(range: NSRange(location: first.start, length: 0), text: "```" + breaks)
        let closing = MarkdownEdit(range: NSRange(location: last.end, length: 0), text: breaks + "```")
        let opened = ("```" + breaks as NSString).length
        return MarkdownChange(edits: [opening, closing], selection: NSRange(location: first.start + opened, length: last.end - first.start))
    }

    /// The mark the file already uses for `style` (its first strong run's, its first emphasis's), else `**`, `*`, a backtick.
    func marker(_ style: MarkdownInlineStyle) -> String {
        switch style {
        case .code: return "`"
        case .bold: return firstMark(.strong) ?? "**"
        case .italic: return firstMark(.emphasis) ?? "*"
        }
    }

    private func firstMark(_ kind: MarkdownSpan.Kind) -> String? {
        for index in outline.lines.indices.prefix(Self.marksRead) {
            let marks = marks(index)
            if let span = marks.spans.first(where: { $0.kind == kind }) { return string(span.open) }
        }
        return nil
    }

    /// How many lines are read for the file's own marks.
    static let marksRead = 2000

    // MARK: Links

    /// The inline link the selection stands in: its words and its address, for the link sheet.
    public func link(at selection: NSRange) -> (text: String, address: String)? {
        guard let span = linkSpan(selection), let address = span.address else { return nil }
        return (string(span.words), string(address))
    }

    private func linkSpan(_ selection: NSRange) -> MarkdownSpan? {
        marks(outline.line(at: selection.location)).spans.first { ($0.kind == .link || $0.kind == .reference) && Self.covers(selection, $0) }
    }

    /// A link to `address`: an inline link's address changed (or, where `address` is empty, the link taken away, its words kept); else
    /// the selection's words (or the word at the caret) linked, or the address itself put in as a link. A reference link's address
    /// is in its definition and is not rewritten here.
    public func link(_ address: String, _ selection: NSRange) -> MarkdownChange? {
        let written = Self.written(address)
        if let span = linkSpan(selection) {
            guard span.kind == .link, let at = span.address else { return nil }
            if written.isEmpty { return unwrap(span, selection) }
            let edit = MarkdownEdit(range: at, text: written)
            return MarkdownChange(edits: [edit], selection: NSRange(location: NSMaxRange(span.whole) + (written as NSString).length - at.length, length: 0))
        }
        guard !written.isEmpty, lines(selection).count == 1 else { return nil }
        let marks = marks(outline.line(at: selection.location))
        guard marks.styled || marks.role == .blank else { return nil }
        var words = trimmed(selection, marks: marks)
        if words.length == 0, selection.length == 0 { words = word(at: selection.location, marks: marks) ?? words }
        if words.length == 0 {
            let link = "[" + address + "](" + written + ")"
            let edit = MarkdownEdit(range: NSRange(location: selection.location, length: 0), text: link)
            return MarkdownChange(edits: [edit], selection: NSRange(location: selection.location + (link as NSString).length, length: 0))
        }
        let tail = "](" + written + ")"
        let edits = [MarkdownEdit(range: NSRange(location: words.location, length: 0), text: "["), MarkdownEdit(range: NSRange(location: NSMaxRange(words), length: 0), text: tail)]
        return MarkdownChange(edits: edits, selection: NSRange(location: NSMaxRange(words) + 1 + (tail as NSString).length, length: 0))
    }

    /// An address as a link's destination is written: trimmed, and in angle brackets where it holds a space or a bracket.
    static func written(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: { $0 == " " || $0 == "(" || $0 == ")" || $0 == "<" || $0 == ">" }) else { return trimmed }
        return "<" + trimmed.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E") + ">"
    }
}
