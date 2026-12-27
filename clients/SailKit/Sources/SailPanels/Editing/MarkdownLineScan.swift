import Foundation

/// One line's words, read for what block it starts or goes on with: how far it is indented, and the tests the block reader and the
/// editor ask of it. Each test reads the line alone, and only as far as it must: the line is read from the text where it stands, its
/// first units held, so a long line (a minified file's one line) is never copied to be classified.
struct MarkdownLineScan {
    private let text: NSString
    /// Where the line starts in the text, and how many units its words are.
    let start: Int
    let count: Int
    /// Where the words start: past the leading spaces and tabs.
    let lead: Int
    /// The leading whitespace's width in columns, a tab to the next stop of four.
    let columns: Int
    private let head: [UInt16]

    static let space: UInt16 = 32, tab: UInt16 = 9, hash: UInt16 = 35, star: UInt16 = 42, dash: UInt16 = 45, plus: UInt16 = 43
    static let under: UInt16 = 95, equals: UInt16 = 61, tick: UInt16 = 96, tilde: UInt16 = 126, greater: UInt16 = 62, less: UInt16 = 60
    static let open: UInt16 = 91, close: UInt16 = 93, colon: UInt16 = 58, pipe: UInt16 = 124, dot: UInt16 = 46, paren: UInt16 = 41
    static let caret: UInt16 = 94, bang: UInt16 = 33, slash: UInt16 = 47, question: UInt16 = 63, backslash: UInt16 = 92
    /// How many of a line's first units are held.
    static let held = 256

    init(_ text: NSString, _ line: MarkdownOutline.Line) {
        self.text = text
        start = line.start
        count = line.end - line.start
        var head = [UInt16](repeating: 0, count: min(count, Self.held))
        head.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress, !buffer.isEmpty { text.getCharacters(base, range: NSRange(location: line.start, length: buffer.count)) }
        }
        self.head = head
        var at = 0, columns = 0
        while at < count {
            let unit = at < head.count ? head[at] : text.character(at: line.start + at)
            guard unit == Self.space || unit == Self.tab else { break }
            columns = unit == Self.tab ? columns + 4 - columns % 4 : columns + 1
            at += 1
        }
        lead = at
        self.columns = columns
    }

    /// The unit at `index` of the line.
    subscript(index: Int) -> UInt16 {
        index < head.count ? head[index] : text.character(at: start + index)
    }

    /// Every unit of the line, copied: for reading its inline runs.
    var units: [UInt16] {
        guard count > head.count else { return head }
        var all = [UInt16](repeating: 0, count: count)
        all.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress { text.getCharacters(base, range: NSRange(location: start, length: count)) }
        }
        return all
    }

    var isBlank: Bool {
        lead == count
    }

    private func at(_ index: Int) -> UInt16? {
        index < count ? self[index] : nil
    }

    private static func isSpace(_ unit: UInt16?) -> Bool {
        unit == nil || unit == space || unit == tab
    }

    /// How many of `unit` stand in a row from `index`.
    func run(of unit: UInt16, from index: Int) -> Int {
        var end = index
        while end < count, self[end] == unit { end += 1 }
        return end - index
    }

    /// Whether only spaces and tabs stand from `index` to the end.
    func blank(from index: Int) -> Bool {
        var at = index
        while at < count {
            if !Self.isSpace(self[at]) { return false }
            at += 1
        }
        return true
    }

    // MARK: Block starts

    /// An ATX heading: its level, where its hashes start, where its words start, and where its closing hashes (with the spaces before
    /// them and after) start, or the end.
    struct Heading: Equatable {
        let level: Int
        let hashes: Int
        let words: Int
        let closing: Int
    }

    func heading() -> Heading? {
        guard columns <= 3 else { return nil }
        let level = run(of: Self.hash, from: lead)
        guard (1 ... 6).contains(level), Self.isSpace(at(lead + level)) else { return nil }
        var words = lead + level
        while words < count, Self.isSpace(self[words]) { words += 1 }
        var end = count
        while end > words, Self.isSpace(self[end - 1]) { end -= 1 }
        var hashes = end
        while hashes > words, self[hashes - 1] == Self.hash { hashes -= 1 }
        var closing = count
        if hashes < end, hashes == words || Self.isSpace(self[hashes - 1]) {
            closing = hashes
            while closing > words, Self.isSpace(self[closing - 1]) { closing -= 1 }
        }
        return Heading(level: level, hashes: lead, words: words, closing: closing)
    }

    /// A code fence: its character, how many, and how far it is indented.
    struct Fence: Equatable {
        let unit: UInt16
        let count: Int
    }

    func fence(anyIndent: Bool = false) -> Fence? {
        guard anyIndent || columns <= 3, let unit = at(lead), unit == Self.tick || unit == Self.tilde else { return nil }
        let length = run(of: unit, from: lead)
        guard length >= 3 else { return nil }
        if unit == Self.tick {
            var at = lead + length
            while at < count {
                if self[at] == Self.tick { return nil }
                at += 1
            }
        }
        return Fence(unit: unit, count: length)
    }

    /// Whether this line closes a fence opened by `open`.
    func closes(_ open: Fence) -> Bool {
        guard let unit = at(lead), unit == open.unit else { return false }
        let length = run(of: unit, from: lead)
        return length >= open.count && blank(from: lead + length)
    }

    /// Three or more of one of `-`, `*`, `_`, with only spaces between.
    func isRule() -> Bool {
        guard columns <= 3, let unit = at(lead), unit == Self.dash || unit == Self.star || unit == Self.under else { return false }
        var marks = 0
        for index in lead ..< count {
            if self[index] == unit { marks += 1 } else if !Self.isSpace(self[index]) { return false }
        }
        return marks >= 3
    }

    /// A setext heading's underline: 1 for `=`, 2 for `-`.
    func underline() -> Int? {
        guard columns <= 3, let unit = at(lead), unit == Self.equals || unit == Self.dash else { return nil }
        let length = run(of: unit, from: lead)
        guard blank(from: lead + length) else { return nil }
        return unit == Self.equals ? 1 : 2
    }

    /// A list item's marker: where the marker starts and ends, its bullet or its number and delimiter, where its words start, and
    /// the task box (where its `[` stands, and whether it is ticked), if it has one.
    struct Item: Equatable {
        let marker: Range<Int>
        let bullet: UInt16?
        let number: Int?
        let delimiter: UInt16?
        let words: Int
        let box: Int?
        let ticked: Bool

        /// The item has no words.
        func empty(_ scan: MarkdownLineScan) -> Bool {
            scan.blank(from: words)
        }
    }

    func item(anyIndent: Bool) -> Item? {
        guard anyIndent || columns <= 3, let first = at(lead) else { return nil }
        var markerEnd = lead
        var bullet: UInt16?, number: Int?, delimiter: UInt16?
        if first == Self.dash || first == Self.star || first == Self.plus {
            bullet = first
            markerEnd = lead + 1
        } else {
            var digits = lead
            var value = 0
            while digits < count, digits - lead < 9, (48 ... 57).contains(self[digits]) {
                value = value * 10 + Int(self[digits] - 48)
                digits += 1
            }
            guard digits > lead, let unit = at(digits), unit == Self.dot || unit == Self.paren else { return nil }
            number = value
            delimiter = unit
            markerEnd = digits + 1
        }
        guard Self.isSpace(at(markerEnd)) else { return nil }
        var words = markerEnd
        while words < count, Self.isSpace(self[words]), words - markerEnd < 4 { words += 1 }
        var box: Int?, ticked = false
        if at(words) == Self.open, let inside = at(words + 1), inside == Self.space || inside == 120 || inside == 88, at(words + 2) == Self.close,
           Self.isSpace(at(words + 3)) {
            box = words
            ticked = inside != Self.space
            words = min(count, words + 4)
        }
        return Item(marker: lead ..< markerEnd, bullet: bullet, number: number, delimiter: delimiter, words: words, box: box, ticked: ticked)
    }

    /// A quote's marks: how many `>` and where the words after them start.
    func quote() -> (depth: Int, words: Int)? {
        guard columns <= 3, at(lead) == Self.greater else { return nil }
        var at = lead, depth = 0
        while at < count, self[at] == Self.greater {
            depth += 1
            at += 1
            if at < count, self[at] == Self.space { at += 1 }
            while at < count, self[at] == Self.space, at + 1 < count, self[at + 1] == Self.greater { at += 1 }
        }
        return (depth, at)
    }

    /// An HTML block's start, and whether it may break a paragraph (a comment, a declaration, or one of the block tags).
    func html() -> (starts: Bool, breaks: Bool, comment: Bool) {
        guard columns <= 3, at(lead) == Self.less, let next = at(lead + 1) else { return (false, false, false) }
        if next == Self.bang || next == Self.question {
            let comment = at(lead + 2) == Self.dash && at(lead + 3) == Self.dash
            return (true, true, comment)
        }
        var name = lead + 1
        if next == Self.slash { name += 1 }
        var end = name
        while end < count, end - name < 16, Self.isLetter(self[end]) || (end > name && (48 ... 57).contains(self[end])) { end += 1 }
        guard end > name else { return (false, false, false) }
        let tag = String(decoding: (name ..< end).map { self[$0] }, as: UTF16.self).lowercased()
        return (true, Self.blockTags.contains(tag), false)
    }

    private static func isLetter(_ unit: UInt16) -> Bool {
        (65 ... 90).contains(unit) || (97 ... 122).contains(unit)
    }

    static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "center", "details", "dialog", "div", "dl", "fieldset", "figure", "footer",
        "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "html", "iframe", "li", "main", "nav", "ol", "p", "pre", "script",
        "section", "style", "summary", "table", "tbody", "td", "textarea", "tfoot", "th", "thead", "tr", "ul",
    ]

    /// Whether the line holds `-->`.
    var closesComment: Bool {
        text.range(of: "-->", options: .literal, range: NSRange(location: start, length: count)).location != NSNotFound
    }

    /// A link reference definition (`[label]: …`), or a footnote's (`[^label]: …`).
    func definition() -> (starts: Bool, footnote: Bool) {
        guard columns <= 3, at(lead) == Self.open else { return (false, false) }
        let footnote = at(lead + 1) == Self.caret
        var index = lead + 1
        while index < count, self[index] != Self.close {
            if self[index] == Self.open { return (false, false) }
            if self[index] == Self.backslash { index += 1 }
            index += 1
        }
        guard index > lead + 1, at(index + 1) == Self.colon else { return (false, false) }
        return (true, footnote)
    }

    /// A pipe table's delimiter row: cells of dashes with optional colons, at least one pipe.
    func isTableDelimiter() -> Bool {
        guard columns <= 3, !isBlank else { return false }
        var dashes = false, pipes = false
        for index in lead ..< count {
            switch self[index] {
            case Self.dash: dashes = true
            case Self.pipe: pipes = true
            case Self.colon, Self.space, Self.tab: continue
            default: return false
            }
        }
        return dashes && pipes
    }

    var hasPipe: Bool {
        text.range(of: "|", options: .literal, range: NSRange(location: start, length: count)).location != NSNotFound
    }

    /// Front matter's fence (`---` for YAML, `+++` for TOML), on the file's first line.
    var frontMatterFence: UInt16? {
        guard lead == 0, count >= 3 else { return nil }
        let unit = self[0]
        guard unit == Self.dash || unit == Self.plus, run(of: unit, from: 0) == 3, blank(from: 3) else { return nil }
        return unit
    }

    /// Whether this line closes front matter opened by `unit`.
    func closesFrontMatter(_ unit: UInt16) -> Bool {
        guard lead == 0, count >= 3 else { return false }
        if run(of: unit, from: 0) == 3, blank(from: 3) { return true }
        return unit == Self.dash && run(of: Self.dot, from: 0) == 3 && blank(from: 3)
    }
}
