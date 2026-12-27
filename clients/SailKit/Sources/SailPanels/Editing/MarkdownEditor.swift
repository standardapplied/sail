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

    /// `edits` in the order they stand in the text; two at one place keep the order they were given in.
    public init(edits: [MarkdownEdit], selection: NSRange) {
        self.edits = edits.enumerated().sorted { ($0.element.range.location, $0.offset) < ($1.element.range.location, $1.offset) }.map(\.element)
        self.selection = selection
    }

    /// The edits from the last to the first, so each one's range still stands where it was: the order a text view applies them in.
    public var lastFirst: [MarkdownEdit] {
        edits.reversed()
    }

    /// Whether the change is the text view's own edit of `range` to `words`, and nothing more.
    public func isPlain(_ range: NSRange, _ words: String) -> Bool {
        edits == [MarkdownEdit(range: range, text: words)]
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

/// A link the selection stands in: its words, its address, and whether the editor may change the address (an inline link's; a
/// reference link's stands in its definition).
public struct MarkdownLinkFound: Equatable, Sendable {
    public let text: String
    public let address: String
    public let editable: Bool
}

/// The rich editor's acts on a Markdown file, each a ``MarkdownChange`` of the text it is given, never the text itself: the text view
/// makes the change (as one step of its undo) and tells its ``MarkdownOutline`` what changed. Every act edits only the lines of the
/// blocks it acts on, and only the marks it is for: a list keeps its marker, numbering and indent, a heading its style (ATX or
/// setext), emphasis the file's own marker, a line break the file's own (`\n`, `\r\n` or `\r`). No edit the text view makes touches
/// part of a mark (``replace(_:with:selection:)``, ``backspace(_:)``). Acts with nothing to do answer nil.
public struct MarkdownEditor {
    public let text: NSString
    public let outline: MarkdownOutline

    public init(text: NSString, outline: MarkdownOutline? = nil) {
        self.text = text
        self.outline = outline ?? MarkdownOutline(text)
    }

    /// The file's line break, as its first line ends: `\r\n`, `\r` or `\n`.
    public var lineBreak: String {
        guard let first = outline.lines.first, first.next > first.end else { return "\n" }
        if first.next - first.end == 2 { return "\r\n" }
        return text.character(at: first.end) == 13 ? "\r" : "\n"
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

    /// `words` with the file's line break for each line break in it.
    public func broken(_ words: String) -> String {
        let breaks = lineBreak
        guard words.contains(where: \.isNewline) else { return words }
        let plain = words.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return breaks == "\n" ? plain : plain.replacingOccurrences(of: "\n", with: breaks)
    }

    // MARK: State

    /// How many lines at each end of a selection its state reads: a selection of thousands of lines is judged by its ends, so a
    /// select-all costs no more than a screen.
    static let stateLines = 200

    public func state(_ selection: NSRange) -> MarkdownState {
        var state = MarkdownState()
        var styles = Set<Int>()
        var bullets = true, tasks = true, any = false
        let range = lines(selection)
        let read = range.count <= Self.stateLines * 2
            ? Array(range) : Array(range.prefix(Self.stateLines)) + Array(range.suffix(Self.stateLines))
        for index in read {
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

    /// Whether the selection starts in code, or in a block drawn as it is written: where the keyboard should not correct words.
    public func inCode(_ selection: NSRange) -> Bool {
        switch marks(outline.line(at: selection.location)).role {
        case .code, .fence, .opaque: true
        default: false
        }
    }

    // MARK: The caret

    /// Where a collapsed caret moved from `previous` to `selection` rests: past the marks before a line's words; out of any hidden
    /// mark it would stand inside, on the side it was moving to; never between an escape's backslash and its character; and, come to
    /// the end of a bold, italic or struck run from anywhere but its closing marks, inside the run, so what is typed next goes on
    /// in its style (stepping on past the marks leaves it). A selection is left as it is.
    public func snap(_ selection: NSRange, from previous: NSRange) -> NSRange {
        guard selection.length == 0 else { return selection }
        let caret = selection.location
        let index = outline.line(at: caret)
        let marks = marks(index)
        let forward = caret >= previous.location
        switch marks.role {
        case .underline, .rule:
            if forward, index + 1 < outline.lines.count {
                let next = NSRange(location: outline.lines[index + 1].start, length: 0)
                return snap(next, from: NSRange(location: outline.lines[index].start, length: 0))
            }
            if !forward, index > 0 { return NSRange(location: outline.lines[index - 1].end, length: 0) }
            return NSRange(location: forward ? marks.line.end : marks.line.start, length: 0)
        default:
            break
        }
        let leadEnd = NSMaxRange(marks.lead)
        let back = !forward && index > 0 ? NSRange(location: outline.lines[index - 1].end, length: 0) : NSRange(location: leadEnd, length: 0)
        if marks.lead.length > 0, caret >= marks.lead.location, caret < leadEnd {
            guard back.location == leadEnd else { return back }
            return snap(back, from: NSRange(location: marks.lead.location, length: 0))
        }
        for span in marks.spans where span.kind == .escape && caret == NSMaxRange(span.open) {
            let ahead = forward && previous.location <= span.open.location
            return NSRange(location: ahead ? NSMaxRange(span.words) : span.open.location, length: 0)
        }
        if marks.spans.contains(where: { $0.kind == .escape && $0.open.location == caret }) { return selection }
        let runs = Self.merged(marks.hidden)
        for run in runs where run.location < caret && caret < NSMaxRange(run) {
            if forward {
                let end = NSMaxRange(run)
                if let escape = marks.spans.first(where: { $0.kind == .escape && NSMaxRange($0.open) == end }) { return NSRange(location: escape.open.location, length: 0) }
                return NSRange(location: end, length: 0)
            }
            return run.location <= leadEnd && marks.lead.length > 0 ? back : NSRange(location: run.location, length: 0)
        }
        if let run = runs.first(where: { NSMaxRange($0) == caret }), marks.spans.contains(where: { Self.styled($0) && $0.close.location == run.location }) {
            let stepping = previous.location >= run.location && previous.location <= caret
            if !stepping { return NSRange(location: run.location, length: 0) }
        }
        return selection
    }

    /// A run whose words what is typed at its end goes on in: bold, italic, struck.
    static func styled(_ span: MarkdownSpan) -> Bool {
        span.kind == .strong || span.kind == .emphasis || span.kind == .strike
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

    /// Bold, italic or code on or off: off where the selection stands in a run of it (its marks taken away, its words kept), or,
    /// for a collapsed caret at the run's end, the caret stepped out past its closing marks so what is typed next is plain; on, the
    /// selection's words wrapped in the file's marker (the word at a collapsed caret); code across lines is a fence round them where
    /// every line is plain words. Nil for a collapsed caret in no word: the style waits for what is typed next
    /// (``typing(_:at:styled:)``), so no empty marks are ever put in.
    public func toggle(_ style: MarkdownInlineStyle, _ selection: NSRange) -> MarkdownChange? {
        acted(toggling(style, whole(selection)), inline: true)
    }

    private func toggling(_ style: MarkdownInlineStyle, _ selection: NSRange) -> MarkdownChange? {
        let kind: MarkdownSpan.Kind = style == .bold ? .strong : style == .italic ? .emphasis : .code
        let range = lines(selection)
        if range.count == 1, let span = marks(range.lowerBound).spans.first(where: { $0.kind == kind && Self.covers(selection, $0) }) {
            if selection.length == 0, selection.location == NSMaxRange(span.words), span.close.length > 0 {
                return MarkdownChange(edits: [], selection: NSRange(location: NSMaxRange(span.close), length: 0))
            }
            return unwrap(span, selection)
        }
        if range.count > 1 {
            return style == .code ? fence(range) : wrapLines(range, selection, style: style)
        }
        let marks = marks(range.lowerBound)
        guard marks.styled || marks.role == .blank, marks.line.end - marks.line.start <= MarkdownInline.longest else { return nil }
        let whole = grown(selection, over: marks.spans)
        var words = trimmed(NSIntersectionRange(whole, NSRange(location: marks.line.start, length: marks.line.end - marks.line.start)), marks: marks)
        if words.length == 0, selection.length == 0 { words = word(at: selection.location, marks: marks) ?? words }
        guard words.location >= NSMaxRange(marks.lead) || marks.lead.length == 0 else { return nil }
        let mark = marker(style, around: words)
        let length = (mark as NSString).length
        if words.length == 0 { return nil }
        let edits = [MarkdownEdit(range: NSRange(location: words.location, length: 0), text: mark), MarkdownEdit(range: NSRange(location: NSMaxRange(words), length: 0), text: mark)]
        let moved = selection.length == 0 ? NSRange(location: selection.location + length, length: 0) : NSRange(location: words.location + length, length: words.length)
        let change = MarkdownChange(edits: edits, selection: moved)
        return keepsWords(change, lines: range) ? change : nil
    }

    /// `selection` grown to hold whole every run it reaches into but does not stand inside, so new marks never fall inside old ones.
    private func grown(_ selection: NSRange, over spans: [MarkdownSpan]) -> NSRange {
        guard selection.length > 0 else { return selection }
        var start = selection.location, end = NSMaxRange(selection)
        for span in spans {
            let whole = span.whole
            guard NSIntersectionRange(whole, NSRange(location: start, length: end - start)).length > 0 || (whole.length > 0 && whole.location < end && NSMaxRange(whole) > start) else { continue }
            if Self.within(NSRange(location: start, length: end - start), span.words) { continue }
            start = min(start, whole.location)
            end = max(end, NSMaxRange(whole))
        }
        return NSRange(location: start, length: end - start)
    }

    /// Whether `change` leaves the words lines `lines` show as they were: its new marks read as marks, so only how the words look
    /// changes. A wrap the inline reading would not take (marks touching punctuation inside a word) is refused rather than shown.
    func keepsWords(_ change: MarkdownChange, lines: ClosedRange<Int>) -> Bool {
        for index in lines {
            let words = marks(index).words
            let before = string(words)
            let after = NSMutableString(string: before)
            for edit in change.lastFirst where edit.range.location >= words.location && NSMaxRange(edit.range) <= NSMaxRange(words) {
                after.replaceCharacters(in: NSRange(location: edit.range.location - words.location, length: edit.range.length), with: edit.text)
            }
            guard Self.shown(before) == Self.shown(after as String) else { return false }
        }
        return true
    }

    /// Words as the rich editor shows them: their inline marks taken out.
    static func shown(_ words: String) -> String {
        let units = Array(words.utf16)
        let out = NSMutableString(string: words)
        let hidden = MarkdownInline.spans(units, from: 0, to: units.count, base: 0).flatMap { [$0.open, $0.close] }.filter { $0.length > 0 }
        for range in hidden.sorted(by: { $0.location > $1.location }) {
            out.replaceCharacters(in: range, with: "")
        }
        return out as String
    }

    /// `words` typed at a collapsed caret in the styles waiting for them: wrapped in the file's marks, the caret after the words,
    /// inside the marks, so typing goes on in those styles.
    public func typing(_ words: String, at selection: NSRange, styled styles: [MarkdownInlineStyle]) -> MarkdownChange {
        let at = NSRange(location: selection.location, length: 0)
        let marks = styles.map { marker($0, around: at) }
        let open = marks.joined(), close = marks.reversed().joined()
        let typed = broken(words)
        let edit = MarkdownEdit(range: at, text: open + typed + close)
        let caret = at.location + (open as NSString).length + (typed as NSString).length
        return kept(MarkdownChange(edits: [edit], selection: NSRange(location: caret, length: 0)), typed: true)
    }

    /// Whether `selection` stands in `span`: inside its words, or over the whole of it, marks and all.
    static func covers(_ selection: NSRange, _ span: MarkdownSpan) -> Bool {
        within(selection, span.words) || within(selection, span.whole) && selection.length > 0
    }

    func unwrap(_ span: MarkdownSpan, _ selection: NSRange) -> MarkdownChange {
        let edits = [MarkdownEdit(range: span.open, text: ""), MarkdownEdit(range: span.close, text: "")]
        let start = max(selection.location, span.words.location) - span.open.length
        let end = min(NSMaxRange(selection), NSMaxRange(span.words)) - span.open.length
        let moved = selection.length == 0 ? NSRange(location: max(span.open.location, selection.location - span.open.length), length: 0) : NSRange(location: start, length: max(0, end - start))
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

    private func wrapLines(_ range: ClosedRange<Int>, _ selection: NSRange, style: MarkdownInlineStyle) -> MarkdownChange? {
        var edits: [MarkdownEdit] = []
        for index in range {
            let marks = marks(index)
            guard marks.styled, marks.line.end - marks.line.start <= MarkdownInline.longest else { continue }
            let words = trimmed(grown(selection, over: marks.spans), marks: marks)
            guard words.length > 0 else { continue }
            let mark = marker(style, around: words)
            edits.append(MarkdownEdit(range: NSRange(location: words.location, length: 0), text: mark))
            edits.append(MarkdownEdit(range: NSRange(location: NSMaxRange(words), length: 0), text: mark))
        }
        guard !edits.isEmpty else { return nil }
        let grown = edits.reduce(0) { $0 + ($1.text as NSString).length }
        let change = MarkdownChange(edits: edits, selection: NSRange(location: selection.location, length: selection.length + grown))
        return keepsWords(change, lines: range) ? change : nil
    }

    /// Lines as a fenced code block, where every line is a paragraph's plain words outside code: the file's own fence (its first
    /// code block's character), longer than any run of that character the lines hold.
    private func fence(_ range: ClosedRange<Int>) -> MarkdownChange? {
        guard range.allSatisfy({ marks($0).role == .paragraph }) else { return nil }
        let unit = fileFence
        var longest = 2
        for index in range {
            let scan = MarkdownLineScan(text, outline.lines[index])
            var at = 0
            while at < scan.count {
                let run = scan.run(of: unit, from: at)
                longest = max(longest, run)
                at += max(1, run)
            }
        }
        let fence = String(repeating: Character(Unicode.Scalar(unit) ?? "`"), count: longest + 1)
        let first = outline.lines[range.lowerBound], last = outline.lines[range.upperBound]
        let breaks = lineBreak
        let opening = MarkdownEdit(range: NSRange(location: first.start, length: 0), text: fence + breaks)
        let closing = MarkdownEdit(range: NSRange(location: last.end, length: 0), text: breaks + fence)
        let opened = (fence + breaks as NSString).length
        return MarkdownChange(edits: [opening, closing], selection: NSRange(location: first.start + opened, length: last.end - first.start))
    }

    /// The fence character the file's code blocks use: its first one's, else the backtick.
    private var fileFence: UInt16 {
        for block in outline.blocks where block.kind == .code {
            if let fence = MarkdownLineScan(text, outline.lines[block.lines.lowerBound]).fence(anyIndent: true) { return fence.unit }
        }
        return MarkdownLineScan.tick
    }

    /// The mark the file already uses for `style` (its first strong run's, its first emphasis's), else `**`, `*`, a backtick; the
    /// star where the file's is the underscore and `words` touch a letter or a digit, inside which CommonMark reads no underscore.
    func marker(_ style: MarkdownInlineStyle, around words: NSRange? = nil) -> String {
        let mark: String
        switch style {
        case .code: return "`"
        case .bold: mark = firstMark(.strong) ?? "**"
        case .italic: mark = firstMark(.emphasis) ?? "*"
        }
        guard mark.hasPrefix("_"), let words, inWord(words) else { return mark }
        return String(repeating: "*", count: mark.count)
    }

    /// Whether the units either side of `words` are a letter or a digit.
    private func inWord(_ words: NSRange) -> Bool {
        func alphanumeric(_ index: Int) -> Bool {
            guard index >= 0, index < text.length, let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
            return scalar.properties.isAlphabetic || ("0" ... "9").contains(scalar)
        }
        return alphanumeric(words.location - 1) || alphanumeric(NSMaxRange(words))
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

    /// The link the selection stands in, for the link sheet: an inline link's words and address, which may be changed; a reference
    /// link's words and the address its definition gives, which may not be changed here.
    public func link(at selection: NSRange) -> MarkdownLinkFound? {
        guard let span = linkSpan(selection) else { return nil }
        if let address = span.address { return MarkdownLinkFound(text: string(span.words), address: string(address), editable: true) }
        let close = string(span.close)
        var label = String(close.dropFirst(2).dropLast())
        if label.isEmpty { label = string(span.words) }
        return MarkdownLinkFound(text: string(span.words), address: definition(of: label) ?? "", editable: false)
    }

    /// The address a reference definition gives `label`, labels matched without case and with their spaces collapsed.
    private func definition(of label: String) -> String? {
        let wanted = Self.normalised(label)
        for block in outline.blocks where block.kind == .opaque(.definition) {
            let line = string(outline.range(ofLines: block.lines)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]"), line[line.index(after: close)...].hasPrefix(":") else { continue }
            guard Self.normalised(String(line[line.index(after: line.startIndex) ..< close])) == wanted else { continue }
            var rest = line[line.index(close, offsetBy: 2)...].trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("<"), let end = rest.firstIndex(of: ">") { return String(rest[rest.index(after: rest.startIndex) ..< end]) }
            if let space = rest.firstIndex(where: \.isWhitespace) { rest = String(rest[..<space]) }
            return rest
        }
        return nil
    }

    private static func normalised(_ label: String) -> String {
        label.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func linkSpan(_ selection: NSRange) -> MarkdownSpan? {
        marks(outline.line(at: selection.location)).spans.first { ($0.kind == .link || $0.kind == .reference) && Self.covers(selection, $0) }
    }

    /// A link to `address`: an inline link's whole destination replaced (or, where `address` is empty, the link taken away, its words
    /// kept); else the selection's words (or the word at the caret) linked, or the address itself put in as a link. A reference
    /// link's address is in its definition and is not rewritten here.
    public func link(_ address: String, _ selection: NSRange) -> MarkdownChange? {
        acted(linking(address, whole(selection)), inline: true)
    }

    private func linking(_ address: String, _ selection: NSRange) -> MarkdownChange? {
        let written = Self.written(address)
        if let span = linkSpan(selection) {
            guard span.kind == .link, let at = span.target else { return nil }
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
            let change = MarkdownChange(edits: [edit], selection: NSRange(location: selection.location + (link as NSString).length, length: 0))
            return kept(change, typed: true).edits.isEmpty ? nil : change
        }
        let tail = "](" + written + ")"
        let edits = [MarkdownEdit(range: NSRange(location: words.location, length: 0), text: "["), MarkdownEdit(range: NSRange(location: NSMaxRange(words), length: 0), text: tail)]
        let change = MarkdownChange(edits: edits, selection: NSRange(location: NSMaxRange(words) + 1 + (tail as NSString).length, length: 0))
        return keepsWords(change, lines: lines(selection)) ? change : nil
    }

    /// An address as a link's destination is written: trimmed, and in angle brackets where it holds a space or a bracket.
    static func written(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: { $0 == " " || $0 == "(" || $0 == ")" || $0 == "<" || $0 == ">" }) else { return trimmed }
        return "<" + trimmed.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E") + ">"
    }
}
